#if canImport(UIKit)
import UIKit
import XCTest
@_spi(Internal) @testable import Deskwoot

/// The open messenger across changes it does not start itself: a
/// notification tap before the visitor is loaded, a change of the inbox's
/// look, the language's direction on Direkt's sheets, and the end of a
/// visitor right before the app's next call. Against a scripted session on
/// the simulator.
@MainActor
final class MessengerLifecycleUITests: XCTestCase {
    private var window: UIWindow!
    private var chat: ChatSession!
    private var harness: Harness?

    override func setUp() async throws {
        window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        window.rootViewController = UIViewController()
        window.makeKeyAndVisible()
        UIView.setAnimationsEnabled(false)
        DraftStore.clearAll()
        ThreadMemory.clearAll()
    }

    override func tearDown() async throws {
        UIView.setAnimationsEnabled(true)
        window.rootViewController?.presentedViewController?.dismiss(animated: false)
        window.isHidden = true
        window = nil
        Deskwoot.resetForTesting()
        Deskwoot.makeSession = { token, base in ChatSession.live(widgetToken: token, baseURL: base) }
        DraftStore.clearAll()
        ThreadMemory.clearAll()
    }

    // MARK: - Helpers

    private func makeHarness(_ config: [String: JSONValue] = [:], stored: StoredVisitor = StoredVisitor(bearer: Fixtures.bearer), language: String = "en") -> Harness {
        let h = Harness(config: Fixtures.config(config.merging(["greeting": .null, "helpCenterEnabled": true]) { $1 }), stored: stored, language: language)
        harness = h
        h.restoreOpen()
        h.http.on(.get, "/api/widget/messages", .ok(Fixtures.poll([])))
        h.http.on(.get, "/api/widget/articles", .ok(["categories": [["id": "k1", "name": "Orders", "slug": "orders", "articleCount": 2]]]))
        return h
    }

    private func present(_ h: Harness, entry: MessengerEntry, start: Bool = true) async -> MessengerViewController {
        let session = ChatSession(baseURL: URL(string: "https://deskwoot.test")!, dependencies: h.engine.deps)
        chat = session
        if start { await session.start() }
        let messenger = MessengerViewController(session: session, entry: entry, hostStyle: .light)
        window.rootViewController = messenger
        messenger.loadViewIfNeeded()
        window.layoutIfNeeded()
        await settle()
        return messenger
    }

    private func find(_ identifier: String, in root: UIView? = nil) -> UIView? {
        guard let start = root ?? window else { return nil }
        if start.accessibilityIdentifier == identifier && !start.isHidden { return start }
        for subview in start.subviews where !subview.isHidden {
            if let hit = find(identifier, in: subview) { return hit }
        }
        return nil
    }

    private func navigation(_ messenger: MessengerViewController) -> UINavigationController? {
        messenger.children.first as? UINavigationController
    }

    private func lists(_ h: Harness, _ ids: [String]) {
        h.http.on(.get, "/api/widget/conversations") { request in
            if request.queryValue("list") == "1" {
                let rows: [JSONValue] = ids.map { ["id": .string($0), "status": "OPEN", "lastActivityAt": .string(Fixtures.date(1)), "unread": 0] }
                return .ok(["conversations": .array(rows)])
            }
            return .ok(["conversationId": "c1", "status": "OPEN", "resolvedAt": nil, "unreadCount": 0, "latestAgentMessage": nil])
        }
    }

    // MARK: - A notification tap opens on load

    func testATapShowsTheLoadingStateUntilTheVisitorIsLoadedThenItsConversation() async {
        let h = makeHarness()
        let restore = Gate()
        h.http.on(.get, "/api/widget/conversations") { request in
            if request.queryValue("list") == "1" {
                return .ok(["conversations": [["id": "c1", "status": "OPEN", "unread": 0], ["id": "c2", "status": "OPEN", "unread": 0]]])
            }
            await restore.wait()
            return .ok(["conversationId": "c1", "status": "OPEN", "resolvedAt": nil, "unreadCount": 0, "latestAgentMessage": nil])
        }
        let messenger = await present(h, entry: .conversationId("c2"), start: false)
        XCTAssertNotNil(chat.state.config, "the inbox's settings are there")
        XCTAssertEqual(chat.state.pendingOpen, "c2", "the visitor's conversations are not")
        XCTAssertNil(find("deskwoot.thread"), "nothing but the loading state meanwhile")
        XCTAssertNil(find("deskwoot.start"), "not the start page either")
        XCTAssertNotNil(find("deskwoot.close"), "it can be closed meanwhile")
        restore.open()
        await waitUntil { self.chat.state.pendingOpen == nil }
        await settle()
        window.layoutIfNeeded()
        XCTAssertEqual(chat.state.thread?.conversationId, "c2")
        XCTAssertTrue(navigation(messenger)?.topViewController is ThreadViewController, "the tapped conversation")
    }

    func testATapForAConversationThatIsNotTheVisitorsShowsTheStartPage() async {
        let h = makeHarness()
        lists(h, ["c1"])
        let messenger = await present(h, entry: .conversationId("c_of_someone_else"))
        window.layoutIfNeeded()
        XCTAssertTrue(navigation(messenger)?.topViewController is StartScreen, "the start page")
        XCTAssertEqual(chat.state.thread?.conversationId, "c1")
    }

    /// A tap whose visitor key names this visitor opens its conversation;
    /// when the server shows no row of it, the start page takes its place.
    func testATappedConversationTheServerShowsNoRowOfEndsOnTheStartPage() async {
        let h = makeHarness()
        lists(h, ["c1"])
        let messenger = await present(h, entry: .conversationId("c_of_ben", source: .push(visitorKey: VisitorKey.of(Fixtures.bearer))))
        await waitUntil { h.pollCount(of: "c_of_ben") >= 1 }
        await waitUntil { self.window.layoutIfNeeded(); return self.navigation(messenger)?.topViewController is StartScreen }
        XCTAssertTrue(chat.tapRefused("c_of_ben"))
        XCTAssertNotEqual(chat.state.thread?.conversationId, "c_of_ben")
    }

    /// A stored user's tap whose 10 s for identify ran out: a messenger that
    /// was open shows the screens it showed before the tap; one the tap
    /// opened shows its start page.
    func testATapWhoseWaitRanOutLeavesAnOpenMessengerOnItsScreens() async throws {
        let h = makeHarness(stored: StoredVisitor(bearer: Fixtures.bearer, verifiedExternalId: "u_42"))
        let key = VisitorKey.of(Fixtures.bearer)
        let messenger = await present(h, entry: .start)
        messenger.show(.conversations, animated: false)
        await settle()
        window.layoutIfNeeded()
        XCTAssertTrue(navigation(messenger)?.topViewController is ConversationListViewController)
        messenger.open(.conversationId("c2", source: .push(visitorKey: key)))
        await settle()
        window.layoutIfNeeded()
        XCTAssertEqual(chat.state.pendingOpen, "c2", "waits for the app's identify")
        XCTAssertNil(find("deskwoot.conversations"), "the loading state meanwhile")
        await h.clock.advance(by: 10.5)
        await waitUntil { self.chat.state.pendingOpen == nil }
        await settle()
        window.layoutIfNeeded()
        XCTAssertTrue(navigation(messenger)?.topViewController is ConversationListViewController, "the screens of before the tap")

        let tapped = MessengerViewController(session: chat, entry: .conversationId("c3", source: .push(visitorKey: key)), hostStyle: .light)
        window.rootViewController = tapped
        tapped.loadViewIfNeeded()
        window.layoutIfNeeded()
        await settle()
        XCTAssertEqual(chat.state.pendingOpen, "c3")
        await h.clock.advance(by: 10.5)
        await waitUntil { self.chat.state.pendingOpen == nil }
        await settle()
        window.layoutIfNeeded()
        XCTAssertTrue(navigation(tapped)?.topViewController is StartScreen, "a messenger the tap opened: the start page")
    }

    /// The help center asked for on an open messenger of an inbox without
    /// one: the start page shows.
    func testTheHelpCenterOfAnInboxWithoutOneShowsTheStartPage() async {
        let h = Harness(config: Fixtures.config(["greeting": .null, "helpCenterEnabled": false]), stored: StoredVisitor(bearer: Fixtures.bearer), language: "en")
        harness = h
        h.restoreOpen()
        h.http.on(.get, "/api/widget/messages", .ok(Fixtures.poll([])))
        let messenger = await present(h, entry: .start)
        messenger.show(.conversations, animated: false)
        await settle()
        window.layoutIfNeeded()
        XCTAssertTrue(navigation(messenger)?.topViewController is ConversationListViewController)
        messenger.open(.help)
        await settle()
        window.layoutIfNeeded()
        XCTAssertTrue(navigation(messenger)?.topViewController is StartScreen, "the start page")
    }

    // MARK: - The failed state

    /// The failed state shows also over screens the messenger already
    /// built: an identify whose check gets no answer leaves no empty chat
    /// with a grey send button. Try again brings the chat back.
    func testAFailureShowsAlsoAfterTheMessengerWasBuilt() async throws {
        let h = makeHarness()
        let verify = "/api/widget/identity/verify"
        h.http.on(.post, verify, .refused(503))
        let messenger = await present(h, entry: .conversation)
        await waitUntil { self.navigation(messenger)?.topViewController is ThreadViewController }
        XCTAssertNil(find("deskwoot.retry"))
        _ = chat.identifyLater(DeskwootUser(identifier: "u_77", identifierHash: Fixtures.hash))
        await waitUntil { self.chat.state.phase == .failed }
        await settle()
        window.layoutIfNeeded()
        XCTAssertEqual(chat.state.failure, .identityCheck)
        let retry = try XCTUnwrap(find("deskwoot.retry") as? UIControl, "the failed state over the chat")
        XCTAssertEqual(retry.accessibilityLabel, "Try again")
        XCTAssertEqual(navigation(messenger)?.view.accessibilityElementsHidden, true, "VoiceOver reaches it alone")
        h.http.on(.post, verify, .ok(["contactIdentifier": .string(Fixtures.otherBearer), "name": "Ben", "email": nil]))
        retry.sendActions(for: .touchUpInside)
        await waitUntil { self.chat.state.phase == .ready }
        await settle()
        window.layoutIfNeeded()
        XCTAssertNil(find("deskwoot.retry"), "the chat is back")
        XCTAssertEqual(navigation(messenger)?.view.accessibilityElementsHidden, false)
    }

    /// The server's error answers the config with "Try again", as every
    /// failed state that a retry can help.
    func testTheServerErrorOffersTryAgain() async throws {
        let h = makeHarness()
        h.http.on(.get, "/api/widget/config", .refused(500))
        let session = ChatSession(baseURL: URL(string: "https://deskwoot.test")!, dependencies: h.engine.deps)
        chat = session
        let starting = Task { await session.start() }
        for _ in 0..<12 { await h.clock.advance(by: 30) }
        await starting.value
        XCTAssertEqual(session.state.failure, .server)
        let messenger = MessengerViewController(session: session, entry: .start, hostStyle: .light)
        window.rootViewController = messenger
        messenger.loadViewIfNeeded()
        window.layoutIfNeeded()
        await settle()
        let retry = try XCTUnwrap(find("deskwoot.retry"))
        XCTAssertEqual(retry.accessibilityLabel, "Try again")
        XCTAssertNotNil(findText(Strings(locale: "en")(.serverError)), "the server's error in its own words")
    }

    private func findText(_ text: String, in root: UIView? = nil) -> UILabel? {
        guard let start = root ?? window else { return nil }
        if let label = start as? UILabel, label.text == text, !label.isHidden { return label }
        for subview in start.subviews where !subview.isHidden {
            if let hit = findText(text, in: subview) { return hit }
        }
        return nil
    }

    func testATapWhileTheMessengerStillLoadsIsKeptForItsBuild() async {
        let h = makeHarness()
        lists(h, ["c1", "c2"])
        let messenger = await present(h, entry: .start, start: false)
        messenger.open(.conversationId("c2"))
        await chat.start()
        await settle()
        window.layoutIfNeeded()
        XCTAssertEqual(chat.state.thread?.conversationId, "c2")
        XCTAssertTrue(navigation(messenger)?.topViewController is ThreadViewController, "the tap's conversation, not the start page")
    }

    func testATapThatWaitsDoesNotHoldBackTheNextPresent() async {
        // A stored user the app never names: the tap waits for an identify that never comes.
        let h = makeHarness(stored: StoredVisitor(bearer: Fixtures.bearer, verifiedExternalId: "u_42"))
        let waiting = await present(h, entry: .conversationId("c2"))
        XCTAssertEqual(chat.state.pendingOpen, "c2")
        XCTAssertNil(find("deskwoot.start"), "the tap's messenger waits")
        _ = waiting
        // The visitor closes it; the app opens the messenger again.
        let messenger = MessengerViewController(session: chat, entry: .start, hostStyle: .light)
        window.rootViewController = messenger
        messenger.loadViewIfNeeded()
        window.layoutIfNeeded()
        await settle()
        window.layoutIfNeeded()
        XCTAssertNil(chat.state.pendingOpen, "the newest request wins")
        XCTAssertNotNil(find("deskwoot.start"), "the start page, not the loading state")
    }

    func testHeldTextsComeBackWhenATapForAnotherVisitorsConversationTakesTheStepAway() async throws {
        let h = makeHarness(["widgetDesign": "direkt", "emailCollectEnabled": true], stored: .empty)
        h.http.on(.get, "/api/widget/conversations") { request in
            request.queryValue("list") == "1" ? .ok(["conversations": []]) : .ok(["conversationId": nil])
        }
        let messenger = await present(h, entry: .start)
        let field = try XCTUnwrap(find("deskwoot.composer.field") as? UITextView)
        field.text = "Where is my parcel?"
        field.delegate?.textViewDidChange?(field)
        (find("deskwoot.composer.send") as? UIControl)?.sendActions(for: .touchUpInside)
        await settle()
        window.layoutIfNeeded()
        XCTAssertEqual(chat.state.thread?.heldMessages, ["Where is my parcel?"])
        XCTAssertTrue(navigation(messenger)?.topViewController is GateViewController)
        messenger.open(.conversationId("c_of_someone_else"))
        await settle()
        window.layoutIfNeeded()
        XCTAssertEqual(chat.state.thread?.heldMessages, [], "nothing waits unseen")
        let key = DraftStore.key(widgetToken: chat.widgetToken, conversationId: nil)
        XCTAssertEqual(DraftStore.draft(key), "Where is my parcel?", "the text is back in the field")
    }

    // MARK: - A change of the look keeps what the visitor is doing

    func testALookChangeKeepsTheRunningConversationAndUsesTheAppsTextOnce() async throws {
        let h = makeHarness()
        let messenger = await present(h, entry: .newConversation(draft: "Order 4711"))
        let field = try XCTUnwrap(find("deskwoot.composer.field") as? UITextView)
        XCTAssertEqual(field.text, "Order 4711", "the app's text in the field")
        field.text = "Order 4711 is late"
        field.delegate?.textViewDidChange?(field)
        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer(conversationId: "c9")))
        (find("deskwoot.composer.send") as? UIControl)?.sendActions(for: .touchUpInside)
        await chat.engine.waitForDeliveries()
        await settle()
        XCTAssertEqual(chat.state.thread?.conversationId, "c9")
        h.http.on(.get, "/api/widget/config", .ok(Fixtures.config(["widgetDesign": "empfang", "greeting": .null, "helpCenterEnabled": true])))
        await chat.engine.refresh()
        await settle()
        window.layoutIfNeeded()
        XCTAssertEqual(chat.state.thread?.conversationId, "c9", "the running conversation stays")
        XCTAssertTrue(navigation(messenger)?.topViewController is ThreadViewController, "on the thread, in the new look")
        XCTAssertNotNil(find("deskwoot.header.title"))
        let key = DraftStore.key(widgetToken: chat.widgetToken, conversationId: "c9")
        XCTAssertEqual(DraftStore.draft(key), "", "the app's text is not put back")
        XCTAssertEqual((find("deskwoot.composer.field") as? UITextView)?.text, "")
    }

    func testALookChangeKeepsTheArticleTheVisitorReads() async throws {
        let h = makeHarness()
        let messenger = await present(h, entry: .start)
        messenger.show(.help(focusSearch: false), animated: false)
        messenger.show(.article(slug: "shipping", title: "Shipping"), animated: false)
        await settle()
        h.http.on(.get, "/api/widget/config", .ok(Fixtures.config(["widgetDesign": "direkt", "greeting": .null, "helpCenterEnabled": true])))
        await chat.engine.refresh()
        await settle()
        window.layoutIfNeeded()
        let trail = messenger.currentTrail()
        XCTAssertEqual(trail.last, .article(slug: "shipping", title: "Shipping"), "the article, now in Direkt's sheet: \(trail)")
        XCTAssertTrue(navigation(messenger)?.viewControllers.first is StartThreadViewController, "Direkt's chat under it")
    }

    // MARK: - No screen draws in a loop

    private static func isMessage(_ item: ThreadItem) -> Bool {
        if case .message = item.content { return true }
        return false
    }

    /// The engine publishes every change at once (there is no "state
    /// pending" to wait for): no screen draws again while a config load is
    /// on its way, a screen right after "New conversation" draws nothing of
    /// the old thread, and a wipe draws the emptied thread once.
    func testNoScreenDrawsAgainAndAgainWhileWorkIsOnItsWay() async throws {
        let h = makeHarness()
        h.http.on(.get, "/api/widget/messages", .ok(Fixtures.poll([Fixtures.agentRow("a1", content: "The old answer", at: 0)])))
        let messenger = await present(h, entry: .conversation)
        await waitUntil {
            self.window.layoutIfNeeded()
            return (self.navigation(messenger)?.topViewController as? ThreadViewController)?.rowsForTesting.contains(where: Self.isMessage) == true
        }
        let thread = try XCTUnwrap(navigation(messenger)?.topViewController as? ThreadViewController)
        let answer = Gate()
        h.http.on(.get, "/api/widget/config") { _ in
            await answer.wait()
            return .ok(Fixtures.config(["greeting": .null, "helpCenterEnabled": true]))
        }
        let builds = thread.rowBuilds
        let refreshing = Task { await chat.engine.refresh() }
        for _ in 0..<30 {
            await settle()
            window.layoutIfNeeded()
        }
        XCTAssertEqual(thread.rowBuilds, builds, "nothing drawn again while the config loads")
        answer.open()
        await refreshing.value
        await settle()
        XCTAssertLessThanOrEqual(thread.rowBuilds, builds + 1)

        messenger.startConversation(draft: nil, article: nil)
        window.layoutIfNeeded()
        let fresh = try XCTUnwrap(navigation(messenger)?.topViewController as? ThreadViewController)
        XCTAssertFalse(fresh.rowsForTesting.contains(where: Self.isMessage), "nothing of the old thread")

        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer(conversationId: "c9")))
        _ = chat.send("Hello")
        await chat.engine.waitForDeliveries()
        await settle()
        let beforeWipe = fresh.rowBuilds
        chat.engine.logout()
        for _ in 0..<30 {
            await settle()
            window.layoutIfNeeded()
        }
        XCTAssertLessThanOrEqual(fresh.rowBuilds, beforeWipe + 1, "the emptied thread is drawn once")
        XCTAssertFalse(fresh.rowsForTesting.contains(where: Self.isMessage))
    }

    // MARK: - VoiceOver stays inside what lies on top

    private final class Posts {
        var list: [(UIAccessibility.Notification, Any?)] = []
    }

    private func recordFocus() -> Posts {
        let posts = Posts()
        let saved = AccessibilityFocus.poster
        let savedFocus = AccessibilityFocus.focused
        AccessibilityFocus.poster = { posts.list.append(($0, $1)) }
        addTeardownBlock { @MainActor in
            AccessibilityFocus.poster = saved
            AccessibilityFocus.focused = savedFocus
        }
        return posts
    }

    /// Direkt's sheet: the chat under it is hidden from VoiceOver while it
    /// shows, focus moves in, and back to the control that opened it.
    func testASheetHidesTheChatFromVoiceOverAndGivesTheFocusBack() async throws {
        let posts = recordFocus()
        let h = makeHarness(["widgetDesign": "direkt"])
        let messenger = await present(h, entry: .start)
        let opener = try XCTUnwrap(find("deskwoot.direkt.help"))
        AccessibilityFocus.focused = { opener }
        messenger.show(.help(focusSearch: false), animated: false)
        await settle()
        window.layoutIfNeeded()
        let sheet = try XCTUnwrap(find("deskwoot.sheet"))
        XCTAssertTrue(sheet.accessibilityViewIsModal)
        XCTAssertEqual(navigation(messenger)?.view.accessibilityElementsHidden, true, "the chat under the sheet")
        XCTAssertEqual(posts.list.last?.0, .screenChanged, "focus moves into the sheet")
        let title = try XCTUnwrap(find("deskwoot.header.title", in: sheet))
        XCTAssertTrue(posts.list.last?.1 as? UIView === title, "onto the sheet's title")
        AccessibilityFocus.focused = { nil }
        (find("deskwoot.sheet.close") as? UIControl)?.sendActions(for: .touchUpInside)
        await waitUntil { self.window.layoutIfNeeded(); return self.find("deskwoot.sheet") == nil }
        XCTAssertEqual(navigation(messenger)?.view.accessibilityElementsHidden, false)
        XCTAssertTrue(posts.list.last?.1 as? UIView === opener, "focus goes back to the help button")
    }

    /// A screen that opens over another one inside Direkt's sheet takes
    /// the focus onto its title; back from it, the focus returns to the row
    /// that opened it.
    func testANestedSheetGivesTheFocusBackToTheRowThatOpenedIt() async throws {
        let posts = recordFocus()
        let h = makeHarness(["widgetDesign": "direkt"])
        let messenger = await present(h, entry: .start)
        messenger.show(.help(focusSearch: false), animated: false)
        await settle()
        let host = try XCTUnwrap(messenger.children.compactMap { $0 as? SheetHost }.first)
        let help = try XCTUnwrap(host.navigation.topViewController)
        await waitUntil { self.window.layoutIfNeeded(); return self.find("deskwoot.help.collection", in: help.view) != nil }
        XCTAssertTrue(posts.list.last?.1 as? UIView === find("deskwoot.header.title", in: help.view), "the help's title")
        let row = try XCTUnwrap(find("deskwoot.help.collection", in: help.view) as? UIControl)
        AccessibilityFocus.focused = { row }
        row.sendActions(for: .touchUpInside)
        await settle()
        window.layoutIfNeeded()
        let collection = try XCTUnwrap(host.navigation.topViewController as? CollectionViewController)
        XCTAssertTrue(posts.list.last?.1 as? UIView === find("deskwoot.header.title", in: collection.view), "the collection's title")
        AccessibilityFocus.focused = { nil }
        messenger.back(from: collection)
        await settle()
        XCTAssertTrue(host.navigation.topViewController === help)
        XCTAssertTrue(posts.list.last?.1 as? UIView === row, "back onto the row that opened it")
    }

    /// The emoji panel: the thread is out of VoiceOver's reach while it
    /// shows, its escape closes it, focus goes back to the emoji button.
    func testTheEmojiPanelHoldsTheFocusAndGivesItBack() async throws {
        let posts = recordFocus()
        let h = makeHarness(["featureEmojiPicker": true])
        let messenger = await present(h, entry: .conversation)
        await waitUntil { self.navigation(messenger)?.topViewController is ThreadViewController }
        let thread = try XCTUnwrap(navigation(messenger)?.topViewController as? ThreadViewController)
        window.layoutIfNeeded()
        let button = try XCTUnwrap(find("deskwoot.composer.emoji"))
        thread.toggleEmoji(button)
        let layer = try XCTUnwrap(find("deskwoot.emojiLayer"))
        XCTAssertTrue(layer.accessibilityViewIsModal)
        let focused = try XCTUnwrap(posts.list.last?.1 as? UIButton, "focus moves onto an emoji")
        XCTAssertEqual(focused.accessibilityLabel, "😀", "the first one")
        XCTAssertTrue(focused.isDescendant(of: try XCTUnwrap(find("deskwoot.emojiPicker"))))
        XCTAssertTrue(layer.accessibilityPerformEscape())
        XCTAssertNil(find("deskwoot.emojiLayer"))
        XCTAssertTrue(posts.list.last?.1 as? UIView === button, "focus goes back to the emoji button")
    }

    /// The image viewer: nothing under it is reachable, focus comes back to
    /// the picture that opened it.
    func testTheImageViewerGivesTheFocusBackToItsPicture() async {
        let posts = recordFocus()
        let picture = UIView()
        let viewer = ImageViewerViewController(
            media: MediaLoader(baseURL: URL(string: "https://deskwoot.test")!, directory: nil), key: "f1",
            link: "/f1", name: "Receipt", placeholder: nil, strings: Strings(locale: "en")
        )
        viewer.returnFocus = picture
        viewer.loadViewIfNeeded()
        XCTAssertTrue(viewer.view.accessibilityViewIsModal)
        viewer.viewDidAppear(false)
        let shown = posts.list.last?.1 as? UIImageView
        XCTAssertTrue(shown?.isDescendant(of: viewer.view) == true, "focus lands on the picture in the viewer")
        viewer.viewDidDisappear(false)
        XCTAssertTrue(posts.list.last?.1 as? UIView === picture)
    }

    // MARK: - Nothing durable before the settings; copies only while shown

    /// No picture goes into the cache on disk before the inbox's settings
    /// say whether it is cookieless.
    func testNoPictureGoesToDiskBeforeTheInboxsSettingsAreKnown() async {
        let h = makeHarness()
        let answer = Gate()
        h.http.on(.get, "/api/widget/config") { _ in
            await answer.wait()
            return .ok(Fixtures.config(["greeting": .null, "helpCenterEnabled": true]))
        }
        Deskwoot.makeSession = { _, base in ChatSession(baseURL: base, dependencies: h.engine.deps) }
        let media = MediaLoader.shared(for: Deskwoot.baseURL)
        media.diskEnabled = true
        Deskwoot.setup(widgetToken: Fixtures.widgetToken)
        XCTAssertFalse(media.diskEnabled, "not known yet")
        answer.open()
        await waitUntil { Deskwoot.session?.state.config != nil }
        await settle()
        XCTAssertTrue(media.diskEnabled, "an inbox that is not cookieless")
    }

    /// A copy of a file the visitor opened, as Quick Look gets it.
    private func fileCopy() throws -> URL {
        let folder = MediaLoader.filesDirectory.appendingPathComponent("4711", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("Invoice.pdf")
        try Data("invoice".utf8).write(to: file)
        return file
    }

    /// The copies of files the visitor opened go when the messenger closes,
    /// and at setup.
    func testFileCopiesGoWhenTheMessengerClosesAndAtSetup() async throws {
        let h = makeHarness()
        let messenger = await present(h, entry: .start)
        let copy = try fileCopy()
        // The messenger closes.
        messenger.viewDidDisappear(false)
        MediaLoader.diskQueue.sync {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path), "gone with the messenger")

        let next = try fileCopy()
        Deskwoot.makeSession = { _, base in ChatSession(baseURL: base, dependencies: h.engine.deps) }
        Deskwoot.setup(widgetToken: Fixtures.widgetToken)
        MediaLoader.diskQueue.sync {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: next.path), "and at setup")
    }

    // MARK: - Every present asks for the config again

    /// A present asks for the config, also onto a messenger that already
    /// shows; the messenger's own refresh as it appears is answered by the
    /// present's (one fetch).
    func testEveryPresentAsksForTheConfigOnce() async throws {
        let h = makeHarness()
        Deskwoot.makeSession = { _, base in ChatSession(baseURL: base, dependencies: h.engine.deps) }
        Deskwoot.setup(widgetToken: Fixtures.widgetToken)
        await waitUntil { Deskwoot.session?.state.phase == .ready }
        await settle()
        let config = Fixtures.config(["greeting": .null, "helpCenterEnabled": true])
        let answer = Gate()
        h.http.on(.get, "/api/widget/config") { _ in
            await answer.wait()
            return .ok(config)
        }
        let before = h.http.count(.get, "/api/widget/config")
        Deskwoot.present(from: window.rootViewController)
        await waitUntil { self.window.rootViewController?.presentedViewController is MessengerViewController }
        await settle()
        answer.open()
        await settle()
        XCTAssertEqual(h.http.count(.get, "/api/widget/config"), before + 1, "the present's fetch answers the messenger's own")
        Deskwoot.presentHelpCenter()
        await waitUntil { h.http.count(.get, "/api/widget/config") == before + 2 }
    }

    // MARK: - A question from an article carries the article

    /// The ask of an article: its card waits above the field, the next
    /// message carries it as `context` (the help center chat's shape) and
    /// shows it on its row, then the field is free of it. Its x takes it
    /// off: that message carries nothing.
    func testAQuestionFromAnArticleCarriesTheArticleUntilSent() async throws {
        let h = makeHarness(["widgetDesign": "empfang", "helpCenterBaseUrl": "https://help.acme.com/hc"])
        h.http.on(.get, "/api/widget/articles", .ok(["article": ["id": "x1", "slug": "returns", "title": "Returns", "content": "<p>Send it back.</p>"]]))
        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer(conversationId: "c9")))
        let messenger = await present(h, entry: .start)

        func ask() async throws {
            func loads() -> Int { h.http.requests(.get, "/api/widget/articles").filter { $0.queryValue("articleSlug") == "returns" }.count }
            let before = loads()
            messenger.show(.article(slug: "returns", title: "Returns"), animated: false)
            // The article has loaded: its link is known.
            await waitUntil { loads() > before }
            await settle()
            await waitUntil { self.window.layoutIfNeeded(); return self.find("deskwoot.ask") != nil }
            (find("deskwoot.ask") as? UIControl)?.sendActions(for: .touchUpInside)
            await settle()
            window.layoutIfNeeded()
            XCTAssertTrue(navigation(messenger)?.topViewController is ThreadViewController)
        }
        func send(_ text: String) async throws {
            let field = try XCTUnwrap(find("deskwoot.composer.field") as? UITextView)
            field.text = text
            field.delegate?.textViewDidChange?(field)
            (find("deskwoot.composer.send") as? UIControl)?.sendActions(for: .touchUpInside)
            await chat.engine.waitForDeliveries()
            await settle()
            window.layoutIfNeeded()
        }

        try await ask()
        let chip = try XCTUnwrap(find("deskwoot.composer.article"))
        XCTAssertEqual(chip.accessibilityLabel, "Help center article, Returns")
        XCTAssertNotNil(find("deskwoot.composer.removeArticle"))
        try await send("Can I send it back after 30 days?")
        let context: JSONValue = ["hc_source": "help_center", "hc_article_url": "https://help.acme.com/hc/returns", "hc_article_title": "Returns"]
        XCTAssertEqual(h.sentBody(h.sendCount - 1)?["context"], context)
        XCTAssertNil(find("deskwoot.composer.article"), "the article went with the message")
        XCTAssertNotNil(find("deskwoot.helpArticleCard"), "its card shows on the message")

        try await ask()
        XCTAssertNotNil(find("deskwoot.composer.article"))
        (find("deskwoot.composer.removeArticle") as? UIControl)?.sendActions(for: .touchUpInside)
        window.layoutIfNeeded()
        XCTAssertNil(find("deskwoot.composer.article"))
        try await send("Another question")
        XCTAssertNil(h.sentBody(h.sendCount - 1)?["context"], "taken off: nothing goes with it")
    }

    func testAReplyTargetAndARatingOutliveARebuild() async throws {
        let h = makeHarness()
        h.http.on(.get, "/api/widget/messages", .ok(Fixtures.poll([Fixtures.agentRow("a1", content: "Your order ships today", at: 0)])))
        let messenger = await present(h, entry: .conversation)
        let first = try XCTUnwrap(navigation(messenger)?.topViewController as? ThreadViewController)
        await waitUntil { self.find("deskwoot.message.incoming") != nil }
        guard case .message(let item)? = first.rowsForTesting.first(where: { $0.id == "m:a1" })?.content else { return XCTFail("no row") }
        first.reply(to: item)
        XCTAssertNotNil(find("deskwoot.composer.cancelReply"), "replying")
        h.http.on(.get, "/api/widget/config", .ok(Fixtures.config(["widgetDesign": "empfang", "greeting": .null, "helpCenterEnabled": true])))
        await chat.engine.refresh()
        await settle()
        window.layoutIfNeeded()
        let second = try XCTUnwrap(navigation(messenger)?.topViewController as? ThreadViewController)
        XCTAssertFalse(first === second, "built anew")
        XCTAssertNotNil(find("deskwoot.composer.cancelReply"), "still replying to the same message")
    }

    // MARK: - Right to left on every surface

    func testDirektsSheetFollowsRightToLeft() async throws {
        let h = makeHarness(["widgetDesign": "direkt"], language: "ar")
        let messenger = await present(h, entry: .start)
        let nav = try XCTUnwrap(navigation(messenger))
        XCTAssertEqual(nav.topViewController?.view.effectiveUserInterfaceLayoutDirection, .rightToLeft, "the chat is right to left")
        messenger.show(.help(focusSearch: false), animated: false)
        await settle()
        window.layoutIfNeeded()
        let host = try XCTUnwrap(messenger.children.compactMap { $0 as? SheetHost }.first)
        let screen = try XCTUnwrap(host.navigation.topViewController)
        XCTAssertEqual(screen.view.effectiveUserInterfaceLayoutDirection, .rightToLeft, "the help sheet is right to left too")
    }

    // MARK: - The step before the chat that is no longer needed

    /// A signed in user's first conversation: the messenger opens while the
    /// verification is on its way, so the email step comes up; the user is
    /// verified before it drew. The thread takes its place, never an empty
    /// "Before we start".
    func testTheEmailStepGoesWhenTheUserIsVerifiedBeforeItDrew() async throws {
        let h = makeHarness(["emailCollectEnabled": true], stored: .empty)
        h.http.on(.get, "/api/widget/conversations") { request in
            request.queryValue("list") == "1" ? .ok(["conversations": []]) : .ok(["conversationId": nil])
        }
        let answer = Gate()
        h.http.on(.post, "/api/widget/identity/verify") { _ in
            await answer.wait()
            return .ok(["contactIdentifier": .string(Fixtures.otherBearer), "name": "Anna", "email": nil])
        }
        let session = ChatSession(baseURL: URL(string: "https://deskwoot.test")!, dependencies: h.engine.deps)
        chat = session
        await session.start()
        _ = session.identifyLater(DeskwootUser(identifier: "u_42", identifierHash: Fixtures.hash))
        let messenger = MessengerViewController(session: session, entry: .conversation, hostStyle: .light)
        // Built off screen: the email step is on the stack, not drawn yet.
        messenger.loadViewIfNeeded()
        XCTAssertTrue(navigation(messenger)?.topViewController is GateViewController)
        // The verification answers before the step draws for the first time.
        answer.open()
        await waitUntil { session.state.identity == .verified(externalId: "u_42") }
        window.rootViewController = messenger
        window.layoutIfNeeded()
        await settle()
        window.layoutIfNeeded()
        await waitUntil { self.navigation(messenger)?.topViewController is ThreadViewController }
        XCTAssertFalse(navigation(messenger)?.viewControllers.contains { $0 is GateViewController } ?? true)
    }

    // MARK: - A visitor's end before the app's next call

    func testIdentifyAnotherUserThenANewConversationKeepsTheAppsText() async throws {
        let h = makeHarness(stored: StoredVisitor(bearer: Fixtures.bearer, verifiedExternalId: "u_42"))
        h.http.on(.post, "/api/widget/identity/verify", .ok(["contactIdentifier": .string(Fixtures.bearer), "name": "Anna", "email": nil]))
        Deskwoot.makeSession = { _, base in ChatSession(baseURL: base, dependencies: h.engine.deps) }
        Deskwoot.setup(widgetToken: Fixtures.widgetToken)
        Deskwoot.identify(DeskwootUser(identifier: "u_42", identifierHash: Fixtures.hash))
        await waitUntil { Deskwoot.session?.state.identity == .verified(externalId: "u_42") }
        h.http.on(.post, "/api/widget/identity/verify", .ok(["contactIdentifier": .string(Fixtures.otherBearer), "name": "Ben", "email": nil]))
        // Ben signs in, and the app opens a new conversation with its text at once.
        Deskwoot.identify(DeskwootUser(identifier: "u_7", identifierHash: Fixtures.hash))
        Deskwoot.presentNewConversation(text: "My order for Ben", from: window.rootViewController)
        await waitUntil { Deskwoot.session?.state.identity == .verified(externalId: "u_7") }
        await settle()
        let key = DraftStore.key(widgetToken: Fixtures.widgetToken, conversationId: nil)
        XCTAssertEqual(DraftStore.draft(key), "My order for Ben", "the text is Ben's, after Anna's end")
    }
}

extension ThreadViewController {
    /// The rows on screen (tests).
    var rowsForTesting: [ThreadItem] { itemsForTesting }
}
#endif
