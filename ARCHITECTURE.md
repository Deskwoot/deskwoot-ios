# Architecture

The Deskwoot iOS SDK is a native visitor chat client of Deskwoot's public widget API. It is not a WebView. Deskwoot's Android SDK has the same layers, type names and behaviour.

Comments cite Deskwoot's widget API specification as `spec 2.2`, `spec C4.1` and so on, and the specification of the messenger's design as `design 2.10.1`; both are Deskwoot's own documents.

## Layers

```
Deskwoot (public facade)              Deskwoot.swift, DeskwootUser.swift
  └─ ChatSession                      Engine/ChatSession.swift
       ├─ ConversationEngine          Engine/ConversationEngine*.swift (+Push: the phone's registration)
       ├─ WidgetApi                   API/WidgetApi.swift, API/WidgetApiResults.swift
       │    └─ HttpClient             API/HttpClient.swift, API/URLSessionHttpClient.swift
       ├─ RealtimeClient              Realtime/ (Ably over SSE)
       ├─ VisitorStore                Store/VisitorStore.swift, Store/KeychainVisitorStore.swift
       ├─ DiskCache                   Store/DiskCache.swift, Store/FileDiskCache.swift
       └─ HelpCenterClient            Help/HelpCenterClient.swift
Models/   immutable value types (WidgetConfig, Message, ThreadState, ...)
Common/   JSONValue, ISODate, SessionClock, IdGenerator, Log, Redacted, MainThread
PrivacyInfo.xcprivacy                 the privacy manifest, copied into the resource bundle
```

- **Deskwoot** is the only public type besides `DeskwootUser`. Nothing runs before `setup(widgetToken:)`. The `present...` calls show the native messenger (see UI below).
- **ChatSession** is one per widget token for the life of the process. It owns the engine and the help center client, publishes `SessionState` to observers (at most once per main loop turn) and offers every action. `observe` returns a `SessionObservation`; releasing it removes the observer at once. `onVisitorEnded` tells the facade synchronously when a visitor ends (see "The end of a visitor").
- **ConversationEngine** is the state machine of one visitor. It is split by area: lifecycle, restore, list, storage and derived state in `ConversationEngine.swift`; the stored identity, `identify`, logout, the end of a visitor and cookieless mode in `+Identity`; the poll and list loops in `+Polling`; realtime events in `+Realtime`; sends, retries and the gate in `+Sending`; open on load, uploads, typing, end, resolve, CSAT, transcript and switching in `+Actions`; push registrations and removals in `+Push`. Pure rules live next to it: `MessageMerge`, `VisitorRules`, `PreChatGate`, `EmailCheck`, `SendRetryPolicy`, `TypingThrottle`, `Language`.
- **WidgetApi** has one typed call per endpoint. Every call returns `ApiResult`: `.success(value)`, `.failure(ApiError)` (status, code, retryAfter, missingFields, needsEmail, hasJSONBody) or `.networkFailure`. Retries live in the engine, never in the HTTP layer. A 2xx counts only with the JSON object its route promises (its mandatory keys checked per route; a config needs `businessName`, `brandColor` and `widgetLocale`); anything else, a redirect, a body over 16 MiB, JSON nested deeper than 64 levels or with more than 250,000 values is `.networkFailure(.invalidResponse)`. Every GET sends the visitor's bearer in the `X-Deskwoot-Contact` header and never in the URL (`WidgetApi.bearerInHeader`, on); POST bodies carry it. Each try has a total deadline (`URLSessionHttpClient.withDeadline`), not only the idle timeout of `URLRequest`: 15 s for JSON calls; an upload's try ends after 30 s without a byte sent (`idleTimeout`) or after 60 s plus 1 s per 20 KB of the file.
- **RealtimeClient** is `AblySseRealtimeClient`. No Ably SDK. The backoff starts over only after a delivered message or 30 s of stream life; any 401 drops the cached token; an error event clears the resume position; any stream error is a drop; a lone CR ends a line, and a line over 1 MiB or an event whose data lines add up to more than 1 MiB drops the stream.
- **VisitorStore** keeps the bearer in the Keychain (service `com.deskwoot.sdk`, account = widget token, `AfterFirstUnlockThisDeviceOnly`) and the verified id, read marker and last conversation in a marker file in Application Support (`completeUntilFirstUserAuthentication`). A Keychain entry is deleted only when the marker file does not exist (a previous install); a marker that exists but cannot be read (a locked device) makes `load()` answer nil, and the engine then runs as a new visitor in memory, writes nothing and reads again on the next refresh. The app's language override is never stored. Marker and cache are written by `DurableFile`: a temporary file next to the target, `F_FULLFSYNC`, rename, directory fsync; leftovers of a crash go on load and on clear. `DurableWrites` records the protection each write asked for (a simulator keeps none on disk; tests read it there).
- **Pending push removals**: a bearer that leaves the store (cleared or replaced by another one) becomes a pending removal only when a registration was sent for it (`StoredVisitor.pushSent`, in the marker file, written before the first registration leaves). Records live in the same Keychain service (account `push-removals|<widget token>`, a JSON array of `{bearer, at}`, at most 8, oldest first, never printed) and are deleted when the server confirmed their removal or after 30 days unsent. A bearer found without its marker after a reinstall goes without a record. The engine adds the bearers it holds in memory (a dormant user) itself, only those in `pushSentBearers`; a cookieless inbox keeps its records in `memoryRemovals`, never on disk.
- **One queue** (`KeychainVisitorStore.queue`) runs every store and cache read and write of every widget token, so a wipe queued by a session that is stopped or replaced right after runs to its end before any later read. `logout()` before `setup` runs `KeychainVisitorStore.wipeEveryToken()` at once: every widget token with a stored visitor (Keychain accounts and marker files) is cleared in one step of that queue, with its records. With a running session it runs for every widget token but the session's own, which the session wipes itself. Records of other widget tokens are sent with their own token by `sendPendingRemovals`.
- **DiskCache** keeps the raw config, the conversation list and the last 200 rows of the thread in Caches for an instant first paint.
- Store and cache read and write on their own serial queues: `setup` does no disk or network work on the main thread. The provisioning profile (the APNs environment) is read off the main thread when the first registration goes out.
- Nothing is written before the config says whether the inbox is cookieless. A cookieless inbox stores nothing, deletes what was stored for the token and reads no list.
- A stored verified identity is dormant until the app calls `identify` (same user: used at once, verified again in the background) or `logout` (deleted). Meanwhile the session runs as a new anonymous visitor in memory; an anonymous first send ends the dormant user.

## Push

- `setPushToken` keeps the token in memory. The phone is registered (`PushJob.register`) whenever a token and a bearer the server knows exist, again after a bearer, token or language change; `pushKey` names the visitor generation, token, bearer and language. An empty token (the app took it back) queues an unrecorded removal of the current visitor with the old token.
- Registrations and removals run through one serial queue (`pushJobs`, `pushWorker`) in call order. A registration still on its way when its visitor ends is followed by that visitor's removal, and only a registration whose key is still the current one is remembered as done.
- Pending removals go out whenever a token is known: at once when a visitor ends, when the token arrives, at every start and at every return to the foreground. A failure keeps the record for the next try.
- A push is ours with the `deskwoot` object (a `conversationId` and a `widgetToken`) and, after `setup`, our widget token (`PushPayload`, `Deskwoot.isDeskwootNotification`, nonisolated and usable in app extensions). No banner while that thread is on screen or for a reply the in app card already showed.
- Every push names its visitor: `deskwoot.visitor` is `VisitorKey.of(bearer)`, the first 16 hex characters of the SHA-256 of the bearer it was registered with. `pushOwner(visitorKey:)` answers `current` (the active visitor, also under a bearer the same user's verification replaced in this process, and the stored user from the moment `identify` names them), `dormant` (the stored user while this launch has not named them), `forgotten` (any other key, or none) or `unknown` (the store not read yet). A forgotten visitor's push shows nothing in front (`presentationOptions` answers no options, also while `unknown`), opens the start page on a tap, and sends a pending removal of that bearer at once (`forgottenPushArrived`).
- A tap (only `UNNotificationDefaultActionIdentifier`) opens the messenger with `.conversationId(id, source: .push(visitorKey:))`, which asks the engine to open it on load (see below).
- Delivered notifications (`DeliveredNotifications`, through a `NotificationShade`): every end of a visitor removes this widget token's delivered Deskwoot notifications, and a logout also those of the other widget tokens whose stored visitor it wiped (`wipeEveryToken` names them); a conversation that comes on screen in the foreground (`onConversationOnScreen`) removes its own.

## The end of a visitor

Every end of a visitor runs at once, inside the call that causes it, in this order: pending removals for the bearers that go, a new `visitorGeneration`, the state reset, then `onVisitorEnded` to the facade before the app's next call is handled.

- `wipeVisitor()` (`VisitorEnd.shown`): the visitor in memory and on screen ends: `logout()`, `identify` of another user than the active verified one (decided synchronously when the ticket is taken), an identity the server refused on a background check, a stored anonymous visitor a cookieless inbox does not take up. The facade clears drafts and `ThreadMemory`, purges the media caches and file copies, removes the in app card and starts an open messenger over on its start page, closing everything it presents.
- `wipeDormant()` (`VisitorEnd.stored`): a stored verified user who never showed in this process ends: `identify` of another user, an anonymous first send. Their stored data, the image cache on disk and file copies go; the screen and the drafts stay.

## Open on load

A notification tap or the in app card asks for a conversation with `requestOpen` (`SessionState.pendingOpen`, the newest wins; `logout()` drops it). It is decided once the visitor has settled (`visitorSettled`: the store read, the config there, no dormant user, no identify of this launch on its way, no verify running or blocked, the visitor's conversations loaded). A tap's visitor key decides at once whose it is (`pendingOpenDecision`): the current visitor's opens once `identitySettled`; the dormant user's waits for `identify`, at most 10 s (`dormantTapWait`), and is dropped at another user, a logout or the 10 s; a forgotten one is dropped at once. The in app card's request opens only when the restore, the list or the thread show it is the visitor's own (`ownsConversation`: nil until the visitor has settled, then true or false); any other id leaves the thread as it is and is never stored. Until then the messenger shows its loading state; afterwards it shows that conversation, or the start page. A conversation opened on a tap's key alone is stored as the last one only once a poll shows its rows: the server answers another contact's conversation with an empty list, so its first empty poll clears the thread and the messenger shows the start page (`tappedUnconfirmed`, `refuseTap`). When a dormant tap's 10 s run out, a messenger that was open before the tap builds the screens it showed again (`tapWaitRanOut`); one the tap opened shows the start page.

## UI

The messenger is UIKit only (no SwiftUI, no web view except for a help article's authored body), drawn from `SessionState` and calling `ChatSession` actions. It lives in `Sources/Deskwoot/UI/`.

### Two halves

```
UI/Logic/   platform neutral, tested with `swift test` on the Mac
  Palette.swift        the web's palette algorithm (safeColor, mixHex, readableOn, brandPalette, fillEdge) and the neutral tokens
  Strings.swift        one lookup type: the session's locale, du or Sie, 10 languages, `%1$@` arguments, CLDR plural forms, sentence helpers
  SVGPath.swift        SVG path data (M L H V C S Q T A Z) to CGPath; Icons.swift holds the 27 icons as path data
  Markdown.swift       bubbleText (HTML of team replies to text), a GFM subset parser, preview text, link cards
  MarkdownRenderer.swift  parsed markdown to NSAttributedString (UIFont on iOS, NSFont on the Mac test host)
  Formatting.swift     clock times, day lines, list times, divider dates, delivery days, "updated" ages, reading time
  People.swift         who speaks: faces and names of a row, the header person, the start page faces (design 2.4)
  ThreadRows.swift     ThreadState + config -> [ThreadItem]: grouping, day lines, dividers, activity wording,
                       pending and failed sends, uploads, buttons, typing, inline CSAT, with stable ids;
                       DerivedText caches what each message's text becomes
  ScreenModels.swift   start page, header sub line, conversation rows, help texts
  ArticleSanitizer.swift  the article's allow list in one forward pass, and where its links go
  PhotoScaler.swift    photos to JPEG at most 2560 px (transparency on white), animated GIFs as they are
UI/Kit/     iOS only: the theme as dynamic UIColors and scaled fonts, IconView, FaceView, buttons,
            HitStack and HitView (small controls keep 44 pt targets past their parents), Speech (queued
            announcements), the segmented control, the powered line, the media loader
UI/Messenger/  the container, the navigator, the design seam, the headers and Direct's SheetHost
UI/Thread/     the thread: ThreadViewController, ThreadLayout (a list layout with exact, cached heights),
               the cells, BubbleView, ComposerView, the bottom bar, emoji popover, attachment picker, viewers
UI/Screens/    start page (Plain, Welcome), conversation list, steps before a chat, help, collection, article
UI/Overlay/    the launcher and the in app card (their own pass through window)
```

### Structure

1. `Deskwoot.present...` builds a `MessengerViewController` per open and presents it as a page sheet (large detent only, no grabber) on iPhone and a form sheet (440 x 760) on iPad, from the top of the app's presented chain. Closing it releases every view; the session keeps running.
2. `MessengerViewController` is a container: it sets the light or dark style (`Deskwoot.theme`: system follows the presenting screen, else light, dark or the inbox's setting) and the layout direction (right to left for Arabic) as trait overrides on each child, the `UINavigationController` with a hidden bar and the system swipe back, and Direct's `SheetHost`. Its entry is used once, by the first build; while a requested conversation waits (`pendingOpen`) it shows its loading state with a close button. The failed state shows whenever the session failed, also over screens it already built.
3. `MessengerContext` is what every screen gets: the session, the theme, the strings, the design, the navigator, the media loader and the drafts. Screens observe the session through it; nothing else is global.
4. `MessengerNavigator` follows the web's navigation rules (design 3.1): the start page and the help are top level (a new trail), a form replaces itself with the thread, back goes to the parent when the trail is empty.
5. `MessengerDesign` is the seam for the inbox's 3 looks (`DesignKind` from `config.widgetDesign`: `klartext` for Plain, `empfang` for Welcome, `direkt` for Direct; Plain when unknown; the types keep the code names): it makes the start screen and the help's top screen, the header of every other screen (`ScreenKind`), the section bar (`SectionBar`), presents the list and the help, and holds `DesignStyle`, the data the shared screens read. Screens read the style; none branches on the design in its own layout code.
   - Plain: the start page with the tab switch, screens pushed on one stack.
   - Welcome (design 2.7, 2.18): the band behind the header with the inverted logo and the team faces (team first, the bot last), cards on a grey canvas, a tab bar at the bottom (`EmpfangTabBar`, in each screen's section bar slot: it comes and goes with the help center, follows the language and the theme, and is a VoiceOver tab bar with the current tab selected), the chat's header on the band, pill choice buttons, the question bar under an article.
   - Direct (design 2.10.13, 2.15): the chat is the first screen (`StartThreadViewController`) with the business in its header, a badge on the conversations button, the greeting block and the open conversation banner above a fresh chat, the article tray while typing. The conversations, the help, a collection and an article open in `SheetHost`, a child container over the chat; under a sheet the chat counts as not on screen (no `seen=1`).
6. A change of the look while the messenger shows (`rebuildInNewLook`) reads the routes of the screens on the stack and in the sheet (`currentTrail`) and builds them again in the new look: the same conversation, list, help, collection or article. Drafts are in `DraftStore`; the reply target, a rating with its comment and the transcript's email in `ThreadMemory`, both per conversation, so a screen built anew starts from them.
7. The thread is a `UICollectionView` with a diffable data source keyed by stable row ids (`ThreadItem.id`: a sent message keeps the id of its pending copy, a typing placeholder the id of its row), and `ThreadLayout`, a one column layout that asks the cells' static `height(for:width:)` and caches it per id and model, so the content height is exact, the bottom stays anchored and nothing jumps. Rows that arrive after the first paint fade up; history does not animate.
8. Rows are value models (`ThreadItem`) built by `ThreadRowBuilder` from `ThreadState`; cells only draw them. The thread builds its rows only when what they are built from changed (`RowInputs`: the thread, the config, the language, the minute, the greeting block and its button states); a changed model reconfigures its cell in place, so the bot's placeholder becomes its answer without a second row.
9. The bottom of the thread: status lines (offline, queue, waiting), the composer (or the closed line, or "Start a new conversation"), riding on `keyboardLayoutGuide`; under it "End conversation" and the powered line, pinned to the safe area and covered by the keyboard.
10. Landscape: every header's content, the thread, the composer, the forms, the help, the lists, the tab bar and the sheets keep inside `safeAreaLayoutGuide` at the sides; backgrounds reach the edges. The emoji grid gets the room above the field and scrolls when it is lower than the grid.
11. Theme: `Palette` computes the light and the dark palette once; `MessengerTheme` turns them into dynamic `UIColor`s, so a change of appearance needs no reload. A brand fill under 3:1 against the panel gets a 1 pt edge in `Palette.fillEdge`: the fill moved towards black or white until it has 3:1 against both panel surfaces. Fonts are system fonts scaled with `UIFontMetrics` (Dynamic Type), capped where a layout would break.
12. Strings: every visible text and every accessibility label goes through `Strings`, made from the session's locale (never the device's) and the inbox's form of address; Arabic switches the layout direction. Counts use the language's CLDR plural forms (`Strings.unreadCount`).

### Native decisions on the web's inconsistencies (design 6)

- A single line break inside a message is kept (the web shows it as a space); paragraphs get a small gap.
- Headings, lists, block quotes and code in replies get real, compact styles; images in replies are capped to the bubble's width.
- Bubble tails follow the group rule in both directions (the web puts a tail on every bubble in Arabic).
- Every time and date uses the widget's language (the web uses the device locale for the visitor's own times and the article date).
- An error border stays red while its field is focused; the "End conversation" failure line is red.
- A failed send stays in the thread as a pale bubble with "Not sent", "Try again" and "Delete" (the web removes it and puts the text back into the field). Retrying keeps its id, a deleted one never goes out.
- The rating card and the transcript offer scroll with the thread at its end in both modes, so a phone keeps room for the conversation; "Start a new conversation" stays in the bottom bar.
- The return key makes a new line on the on screen keyboard; Return on a hardware keyboard sends (Shift+Return: new line), except while an input method composes.
- The powered line counts the SDK as a floating chat (it shows whenever the plan shows it).
- In Arabic every interface text starts at the right (the web's `dir="rtl"` on the panel); a message bubble keeps the direction of its own text, so an English reply still reads left to right.
- A tap on the thread or outside a form's fields puts the keyboard away; a focused form field scrolls into view; choosing from a select's menu closes the keyboard.
- A picked photo keeps one row from the pick to the stored message (the upload's `messageId`), with its local preview until the stored copy has loaded.

### Rules the UI relies on

| What | Where |
|---|---|
| Every session action goes through one adapter that never waits for delivery; refusals keep the text and say why | `UI/Messenger/SessionActions.swift` |
| Texts held for the step before the chat go back into the field when the visitor leaves the step (Cancel, back, a swipe back, closing), and when they could not be sent after the step went away by itself | `MessengerContext.leaveGate`, `GateViewController`, `ThreadViewController.render` |
| The failed state words each `SessionFailure` and offers a retry only where it helps | `SessionActions.failure`, `MessengerViewController.showFailure` |
| Row ids stay stable (`u:<uuid>`, `m:<id>`, `qr:<answer>`, `up:<upload>`, the typing row takes its placeholder's id) | `ThreadRowBuilder.key`, `ThreadRows.swift` |
| Heights are measured with the same text the cell draws (`DrawnLabel` draws like `measured(width:)`) | `MessageLayout`, `MessageSubviews.swift` |
| Nothing is measured before the list has a width; the first scroll to the end waits for the first real layout | `ThreadViewController.metrics`, `viewDidLayoutSubviews` |
| The composer rides on `keyboardLayoutGuide`; "End conversation" and the powered line stay under it | `ThreadViewController.viewDidLoad` constraints |
| Controls use closure actions (they work without the app's responder chain, also in tests) and keep 44 pt targets past their rows and cells | `PressableControl`, `HitStack`, `HitView`, `MessageCell.hitTest` |
| Every VoiceOver announcement is queued | `Speech.announce` |
| The article body: no scripts, a content security policy, an allow list of tags and attributes in one forward pass (every other `<` becomes `&lt;`), links to the help center open inside, others outside, height from the web view's scroll view | `ArticleViewController`, `ArticleHTML`, `ArticleSanitizer`, `ArticleLinks` |
| The overlay's window answers with the app's top screen's status bar (`.default` resolved against that screen's light or dark), orientations and gestures, and looks at the app's top screen before every wait of the main run loop | `OverlayRootViewController`, `Overlay.startWatching` |
| A reply is news for the in app card only after the visitor's conversations arrived and only when it is newer, by server time, than the newest reply known | `Overlay.news`, `SessionState.visitorLoaded` |

## Developer log

`Deskwoot.logLevel` (`none`, `errors`, `debug`), off by default. At `errors` the SDK prints one line, prefixed `[Deskwoot]`, for each thing a developer must fix: an unknown widget token, a refused identity verification with the server's reason. Every line passes through `Log.redacted`; bearers, signatures and tokens are never printed.

## Threading

All state is `@MainActor`. Network calls (`HttpClient`, `EventStreamClient`), the decoding of every answer (inside the nonisolated `WidgetApi` calls), multipart bodies and store and cache work run off the main thread. Models are `Sendable` values. The package builds with strict concurrency checking on, without warnings. The public entry points check the thread at run time (`MainThread.check`): a caller off the main thread gets a log line and the call hops to the main thread. `isDeskwootNotification`, `unreadCount` and `logLevel` are nonisolated.

The package builds for app extensions (`APPLICATION_EXTENSION_API_ONLY=YES`): everything that needs `UIApplication` is unavailable there.

Every timer waits on `SessionClock`. Durations, deadlines and stale answer guards use its monotonic `uptime()` (`CLOCK_MONOTONIC`, counts on while the device sleeps); `now()` (the wall clock) is only for values the server reads or rows the device makes itself. Server times are compared only with server times: the read marker is the newest seen row's `createdAt`, the bot hold follows row order. Tests drive a fake clock by hand and can skew its wall clock. `logout()` and `stop()` cancel every task: the poll loop, the bot hold, typing timers, sends and uploads in flight, the first verify, and the realtime stream with its watchdog; `stop()` also ends the push queue (pending removals stay in the store).

## Commands and answers

- `identify` and `logout` take a ticket at the moment the app calls them; an identify whose ticket a later command replaced stops at its next step, so a logout always wins over an earlier identify. An identify equal to the last command's payload while it is being verified or active is ignored, and a malformed user is ignored before anything else (no ticket). Calls before `setup` run in call order at `setup`; a logout before `setup` wipes the stored data then.
- `send`, `retry`, `pressButton`, `submitPreChat` and `submitEmail` answer at once; delivery runs in an engine owned task (`waitForDeliveries()` for tests). `send` answers `SendOutcome`: `.queued(uuid:)`, `.held` or `.refused(SendRefusal)` (`empty`, `closed`, `notReady`, `tooLong`); no text is dropped silently.
- Held texts are a list in the order written (`thread.heldMessages`); a gate recovery moves every unsent message of the new visitor into it and ends any bot typing hold. When the step before the chat goes away without the visitor leaving it (a late `identify` verified them, the inbox switched the step off, a conversation was opened while it showed), the engine sends the held texts itself, in order, into the conversation that shows.
- "Start a new conversation" (`forceNew`) and the step's answers (`collectedValues`) go out with the first send that leaves after them (`forceNewCarrier`, `collectedCarrier`) and are cleared only by that send's success.
- A pending row carries the conversation it was written in and shows only in that thread; rows of other conversations wait in `parkedPending` (opening a conversation, a restore that switches the thread, clearing the thread). Rows of a thread without a conversation that the visitor left for a new one (`leftFreshRows`) show in no later thread, and their answer never moves the thread. Answers to writes in flight (send, upload, end, resolved, CSAT, transcript) are applied to their own conversation and never move the thread; a rating or transcript of a conversation the visitor left shows when it opens again.
- A conversation epoch is bumped by every change of what the thread shows; a restore or poll answer from an older epoch is dropped (a restore dropped while a conversation shows is no failed lookup).
- `SessionState.failure` names why `phase == .failed`: `unknownWidget`, `noConnection`, `identityCheck`, `server`. A config answered with 404 fails the session as `unknownWidget` also over a cached config (`widgetRefused`), and sends are refused, until a config arrives again.
- `startNewConversation` on an empty thread only sets `forceNew`: a restore on its way drops its answer and a refresh skips the restore while it is set, so a late restore never pulls the visitor back into the open conversation. The `.conversation` entry enters an empty thread without it until the visitor's conversations are known.
- A message written from a help center article (its ask) carries `context` (`hc_source: help_center`, `hc_article_url`, `hc_article_title`, the help center chat's shape) on every try (`PendingSend.helpArticle`); its row shows the article's card. The composer shows the article (`ComposerArticleChip`, kept in `ThreadMemory.article` per draft key) until the message is sent or its x takes it off.
- A send refused with `pre_chat_required` while the config in hand asks no form fetches the config once past every cache (`fresh=<uuid>` in the query), then shows the step it names, or fails the message as refused.
- An upload under an id that already has a row (a retry) replaces that row in place and keeps its place in the thread (`putUpload`).
- Every call of the engine reports whether the server answered (`noteReachability`): a call without an answer (offline or timeout) raises `offline`, any answer, a refusal included, clears it.
- A pushed reply that ended the wait for the team wins over polls for 6 s (`waitEndPushAt`); a new pushed wait ends that.
- `refresh` asked within 1 s of a running one is answered by it; one asked later runs once more after it. Every `present...` refreshes; the messenger's own refresh as it appears joins that one.
- `ChatSession.state` always reads the engine's current state; observers hear once per main loop turn. A screen built right after a change reads the new state, so no screen waits for a pending state or draws again in a loop.
- A file the visitor opens downloads straight to disk (`MediaLoader.localFile`, a download task with a session of its own) and is dropped past 50 MB; it is never held in memory whole. Pictures take the same path (`CappedDownload`, 15 MB). Every download's try ends after 30 s without a byte or after 60 s plus 1 s per 20 KB of the announced size (`DownloadDeadline`).
- Media on disk: writes check the visitor generation on `MediaLoader.diskQueue`, where a purge's deletions also run. The picture cache is off in a cookieless inbox and until the config says whether the inbox is one (`diskEnabled`); Quick Look's named copies go when the preview closes, when the messenger closes and at every `setup`.
- A picture to upload (`PhotoScaler.prepare`, for the library, the camera and a picture chosen as a file) that needs scaling or carries location metadata goes as an upright JPEG without metadata; any other, an animated GIF and undecodable bytes go as they are.
- VoiceOver: Direct's sheet, the emoji panel (`ModalLayer`) and the image viewer are modal; the content under them is hidden, focus moves in and back to the opener (`AccessibilityFocus`).

## Where each rule lives

| Rule | Spec | Code |
|---|---|---|
| Lower case placeholder, bearer adopted from the first send | 2.2, 2.3 | `ConversationEngine.newPlaceholder`, `+Sending adoptBearer` |
| One send at a time until the bearer is confirmed, and while the message has no conversation yet | 2.2 | `+Sending acquireLeadSlot` |
| Sends answer at once, held list, ids per message | | `+Sending queueMessage`, `sendHeldMessages`, `lastFailedSend` |
| Held texts go out when the step goes away by itself | 7.1 | `ConversationEngine.commit` (`heldWaitForStep`) |
| Writes in flight stay with their conversation | | `+Sending runDelivery`, `+Actions`, `parkedPending`, `ratedConversations`, `transcriptsSent` |
| Identity commands in call order, refusal only 400/401/404 with JSON | 2.4 | `+Identity issueIdentityCommand`, `identifyTicket`, `verifyNow`; `Deskwoot.setup` |
| The end of a visitor, at once | 2.5 | `+Identity wipeVisitor`, `wipeDormant`; `Deskwoot.visitorEnded` |
| Open on load, only the visitor's own conversation | | `+Actions requestOpen`, `applyPendingOpen`, `ownsConversation` |
| Bearer of a GET in `X-Deskwoot-Contact` | | `WidgetApi.get`, `bearerInHeader` |
| Upload names get their type's extension; an unreadable file fails; limits grow with the file | A2.4 | `UploadNaming`, `+Actions runUpload`, `HttpRequest.uploadTimeout` |
| Foreground seeded from the app at setup | 5.4 | `Deskwoot.appStateIsInFront` |
| Secrets never print | | `Common/Redacted.swift` |
| Idempotency key, retry on 5xx and no answer, `Retry-After`, 120 s budget | 4.9 | `SendRetryPolicy`, `+Sending sendWithRetry` |
| Retry and discard of a failed message (same id; a discarded id never goes out) | 4.9 | `+Sending retry`, `discard` |
| Gate before the first message (form, email step, bot collects, verified), trimmed answers | 7.1, C4.1 | `PreChatGate`, `+Sending submitPreChat`, `submitEmail` |
| 400 with `missingFields` or `email_required`: fresh visitor, form or email step, replay | C4.6 | `+Sending recoverGate` |
| Restore on every start, branches, 429 is not "no conversation"; stale answers dropped; refresh restores off screen and after a failure | 1.2, 3.2, 14.1.5 | `ConversationEngine.restore`, `refresh` |
| Poll cadence 0.8 s, 5 s, 30 s hidden, `seen` only on screen | 5.4, 5.6 | `+Polling nextPollDelay`, `pollOnce` |
| List every 30 s while the thread is not on screen | 1.3 | `+Polling syncListLoop` |
| Realtime in the foreground while a conversation runs (not in the end state) | 5.2 | `+Realtime syncRealtime` |
| Snapshot merge, no downgrade, pushed rows kept, empty answer ignored | 4.10 | `MessageMerge.applySnapshot`, `+Polling apply` |
| Push merge by id, pending send replaced by `clientAssignedUuid` | 4.10 | `MessageMerge.applyPush`, `dropConfirmed` |
| Stale answer guards (close, status, queue push 6 s, handover, turn ended), on the monotonic clock | 5.4 | `+Polling apply`, `deriveBotState` |
| Bot typing hold, `botWillReply`, `bot.turn_ended`, 35 s limit; per message, by row order; a pushed placeholder polls at once | 4.8 | `+Polling holdForBot`, `deriveBotState`, `+Realtime follows` |
| Realtime events and visibility of pushed rows | 5.3, C1.2 | `+Realtime handleRealtime`, `VisitorRules` |
| Follow the server after a write; reopen | 3.5 | `+Sending followWrite`, `ConversationEngine.patchStatus` |
| End state, continuous chat, `continuesAfterResolve` | 3.6, C2.12 | `ConversationEngine.recomputeDerived` |
| Closed for the visitor (403 code, `closed: true`, event) | C2.13 | `ConversationEngine.markClosed`, `setClosed` |
| Uploads, size and type checked first, error codes | 6, A2.5 | `+Actions upload`, `UploadErrorCode` |
| End, "question resolved", CSAT, transcript | 8, C2.11 | `+Actions` |
| Typing throttle (3 s, stop after 4 s) | A1.3 | `TypingThrottle` |
| Identity verification, dormant stored identity, user switch, refusal vs no answer | 2.4, 2.5 | `+Identity identify`, `reverify`, `wipeVisitor` |
| Cookieless inbox | 2.6 | `+Identity applyStoragePolicy`, `ConversationEngine.persistVisitor`, `persistCache` |
| Read marker (newest seen row's server time, never back) and unread count | 3.8 | `ConversationEngine.markRead`, `recomputeDerived` |
| CSAT state back to idle when the conversation is no longer resolved | A1.9 | `ConversationEngine.recomputeDerived` |
| Heartbeat once per process after the first config, `debug` for a debug build | A1.5 | `ConversationEngine.sendHeartbeatOnce` |
| Ably token exchange, SSE, backoff, renewal, refused channel | 5.2, D1.5 | `AblySseRealtimeClient` |
| Language for config, articles and `widgetLocale` | L2, L3 | `Language` |
| Help center calls and votes | 11 | `HelpCenterClient` |
| A realtime reply while the thread is on screen polls at once (with `seen=1`), so the reply is read and no push follows | | `+Realtime handlePushedRow` |
| Push device: register when a token and a confirmed bearer exist, again after a bearer, token or language change; one queue for registrations and removals; pending removals kept in the Keychain and sent until confirmed; cookieless registers too | | `+Push syncPushRegistration`, `forgetPushRegistration`, `sendPendingRemovals`; `KeychainVisitorStore` |
| APNs environment: sandbox in a simulator; on a device sandbox when the embedded profile says `development`, else production; read off the main thread | | `PushEnvironment.read`, `+Push run` |
| A push is ours with the `deskwoot` object and our widget token; a tap is the default action only | | `PushPayload`, `Deskwoot.isDeskwootNotification`, `handleNotification` |
| An empty push token removes the current registration | | `+Push setPushToken` |
| A new conversation on an empty thread still sets `forceNew` | 3.6 | `+Actions startNewConversation`, `MessengerViewController.startConversation` |
| A message from an article carries its `context`; the composer's article card | C2.7 | `+Sending runDelivery`, `ComposerArticleChip`, `ThreadMemory` |
| `pre_chat_required` with a config without a form: one fetch past the cache | C4.6 | `+Sending runDelivery`, `ConversationEngine.loadConfig(fresh:)` |
| An upload retry replaces its row in place | | `+Actions putUpload` |
| Offline from every call | | `ConversationEngine.noteReachability` |
| A pushed end of the wait wins over polls for 6 s | 5.4 | `+Polling apply`, `+Realtime handlePushedRow` |
| Refreshes within 1 s join; every present refreshes | | `ConversationEngine.refresh`, `Deskwoot.show` |
| Files to disk with a 50 MB cap | | `MediaLoader.localFile`, `CappedDownload` |
| A push names its visitor; a forgotten visitor's push shows and opens nothing | | `VisitorKey`, `+Push pushOwner`, `forgottenPushArrived`; `Deskwoot.presentationOptions` |
| Delivered notifications follow the visitor and the reading | | `DeliveredNotifications`; `Deskwoot.visitorEnded` |
| A tap for the dormant user waits for identify, at most 10 s | | `+Actions pendingOpenDecision`, `requestOpen` |
| Records only where a registration was sent, 30 days | | `KeychainVisitorStore`, `+Push forgetPushRegistration`, `run(.register)` |
| A wipe is never cancelled or overtaken; logout before setup | | `KeychainVisitorStore.queue`, `wipeEveryToken`; `MediaLoader.diskQueue` |
| Cookieless: nothing durable | | `MediaLoader.diskEnabled`, `removeFileCopy` |
| VoiceOver inside what lies on top | | `AccessibilityFocus`, `ModalLayer`, `SheetHost` |
| Download deadlines | | `DownloadDeadline`, `CappedDownload` |
| Pictures upright, without location | | `PhotoScaler.prepare`, `AttachmentPicker` |

## Shared shapes (the same in the Android SDK)

- `SessionState`: `phase` (loading, ready, failed), `failure` (unknownWidget, noConnection, identityCheck, server; nil unless failed), `config`, `identity` (anonymousNew, anonymousKnown, verified(externalId)), `conversations`, `thread`, `unreadCount`, `locale`, `offline`, `visitorGeneration` (moves on every end of a visitor), `pendingOpen` (a requested conversation while the visitor settles), `visitorLoaded` (false from every switch of the visitor until its conversations arrived).
- `VisitorEnd`: `shown`, `stored`.
- The visitor key of a push: the first 16 characters of the lower case hex SHA-256 of the bearer's UTF-8 bytes (`wb_` plus 43 times `a` gives `b543967f6eccfbc8`).
- `SendOutcome`: `queued(uuid)`, `held`, `refused(SendRefusal)`; `SendRefusal`: `empty`, `closed`, `notReady`, `tooLong` (over 20,000 UTF-16 units).
- `ThreadState` holds the stored fields (`conversationId`, `status`, `messages`, `pending`, `uploads`, `segments`, `botThinking`, `botTool`, `agentTyping`, `queuePosition`, `waitingForTeam`, `resolved`, `closed`, `continuesAfterResolve`, `endedLocally`, `showCsat`, `csatState`, `emailKnown`, `heldMessages`, `missingFields`, `transcriptState`, `ending`) and derived fields the engine recomputes before every publish (`hasAgentReply`, `gate`, `inEndState`, `canSend`, `canAttach`, `canEnd`, `csatDue`, `transcriptOffered`, `fynnEndMessageId`, `choicesMessageId`).
- Timeouts (total per try): 120 s for a new visitor's first message, 30 s per send try afterwards, 15 s for every other JSON call; an upload ends after 30 s without a byte sent or after 60 s plus 1 s per 20 KB of the file.
- Disk cache JSON (version 1): see the comment on `CachedSession` in `Store/DiskCache.swift`.
- Visitor marker JSON: see `Store/KeychainVisitorStore.swift` (no `language` field). Android keeps the same object plus `"bearer"` in one file in its no backup files folder.

## Tests

```sh
swift build
swift test
xcodebuild -scheme Deskwoot -destination 'generic/platform=iOS Simulator' -derivedDataPath .build/xcode build
Example/check-snippets.sh
```

The unit tests run the engine against a scripted `FakeHttpClient`, a `FakeClock`, an in memory store and cache, fake realtime clients and a fake event stream (`Tests/DeskwootTests/Support`). The real `URLSessionHttpClient` and `URLSessionEventStreamClient` run against `StubURLProtocol` (scripted status, headers, chunks, a hang or a trickle). By area: `PushTests` (registrations, pending removals and when they exist, the queue's order, launches, the Keychain store, other widget tokens), `VisitorSettleTests` (open on load, the visitor key of a tap, held texts, a new conversation's send, a visitor's end), `StoreTests` (the marker, the records and their 30 days, the one queue, the wipe of every token), `FacadeTests` (the public calls, a forgotten visitor's push, delivered notifications), `SessionEdgeTests` and `CoreRegressionTests` (answers, limits, writes in flight, call order, time, deadlines, secrets, the store's files), `SessionRulesTests`, `IdentityTests`, `RestoreTests`, `PollMergeTests` and the others named after their area. `PrivacyManifestTests` reads the manifest from the built bundle. No test touches the network.

The live smoke test (`LiveSmokeTests`) runs only when the environment names a server:

```sh
DESKWOOT_TEST_BASE_URL=https://deskwoot.com DESKWOOT_TEST_WIDGET_TOKEN=<test inbox token> swift test --filter LiveSmokeTests
```

It loads the config, sends a first message (answering the gate if the inbox has one), polls until the row is back and restores the conversation from a fresh engine that shares the store.

`Example/check-snippets.sh` type checks the README's push code (`Example/Snippets/`) in the Swift 5 and the Swift 6 language mode and builds the package with `APPLICATION_EXTENSION_API_ONLY=YES`; the example app embeds a notification service extension that calls `isDeskwootNotification`.

### UI tests

`swift test` runs the UI's logic on the Mac (palette with the web's vectors and the edge rule, strings and plural forms in every language, the SVG parser, markdown, the article sanitizer, photo preparation, date formats, who speaks, the thread's rows, the screen models, the designs' logic, `MessengerRegressionTests`). `MessengerUITests`, `DesignUITests`, `MessengerLifecycleUITests`, `SurfacesUITests`, `MessengerRegressionUITests` and `StateShotTests` drive the real view controllers against the scripted session on the iOS simulator (`FileDownloadTests` runs the file download against `StubURLProtocol` there); `StateShotTests` also writes pictures of states a server cannot make on demand when `TEST_RUNNER_DW_SHOTS=<folder>` is set:

```sh
xcodebuild test -scheme Deskwoot -destination 'platform=iOS Simulator,name=<simulator>'
```

The example app (`Example/`, `xcodegen`) talks to deskwoot.com unless `-DWServer` names another server (the flows name a local test server); `Example/maestro/*.yaml` are Maestro flows for the main paths (first message with the email step, help center, rating and transcript, pre chat form, identified user, conversation list, photo upload, reply, emoji and image viewer), the Welcome and Direct tours (Direct's ends with a question about an article), push (permission, banner tap, logout, a tap that starts the app), the status bar over the launcher, the keyboard across a bot turn, a dark first open, states and rating styles, rotation, a change of the look while the messenger is open, a held message with a late identify, Arabic and landscape with the keyboard in every look. Each flow takes the inbox's widget token as `DW_TOKEN` and says in its first lines what the inbox needs before the run.
