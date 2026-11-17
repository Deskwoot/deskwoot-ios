import Foundation

/// Everything a chat UI reads, as one value. `ChatSession` publishes a new
/// one after every change (at most one notification per main loop turn).
struct SessionState: Sendable, Equatable {
    var phase: SessionPhase = .loading
    var config: WidgetConfig?
    var identity: VisitorIdentity = .anonymousNew
    /// The visitor's conversations, newest first, with their unread replies.
    var conversations: [ConversationSummary] = []
    /// Nil until the first config (or a conversation) arrived.
    var thread: ThreadState?
    /// Team replies the visitor has not seen, across conversations.
    var unreadCount = 0
    /// The language tag the UI draws its strings in: the inbox's fixed
    /// widget language, else the host app's override, else the app's own
    /// language (spec L2). Nil when none is known: English.
    var locale: String?
    /// The last request got no answer because the device is offline. The
    /// next answer clears it; the poll keeps trying meanwhile, so the chat
    /// recovers by itself. The UI shows a quiet line, never an error page.
    var offline = false
    /// Why the session failed; nil unless `phase == .failed` (shared
    /// decision 10). The UI words each one differently.
    var failure: SessionFailure?
    /// Moves on every end of a visitor (a logout, another user, a refused
    /// verification, a stored user replaced, a cookieless inbox). The UI is
    /// told at once through `VisitorEnd` and deletes what it kept of them.
    var visitorGeneration = 0
    /// A conversation a notification tap asked for, while the visitor is
    /// not settled yet (the store not read, an identify on its way, the
    /// conversations not loaded). The messenger shows its loading state
    /// meanwhile; then the conversation opens if it is the visitor's own,
    /// else the start page shows.
    var pendingOpen: String?
    /// The current visitor's conversations arrived (or there were none to
    /// load). False from every switch of the visitor (start, identify,
    /// logout) until then: replies that come in with that load were there
    /// before, so the in app card does not take them for news.
    var visitorLoaded = false
}

/// How far the end of a visitor reaches.
enum VisitorEnd: Sendable, Equatable {
    /// The visitor in memory and on screen: their thread, drafts, images,
    /// file copies and the read marker go, and the UI starts over.
    case shown
    /// A stored verified user who never showed in this process: their
    /// stored data, image cache and file copies go; the visitor on screen
    /// and their drafts stay.
    case stored
}

/// Why a session could not show a chat.
enum SessionFailure: String, Sendable, Equatable {
    /// The server knows no inbox for the widget token, or its widget is off.
    case unknownWidget
    /// No answer from the server (offline, a timeout, a captive portal).
    case noConnection
    /// The identified user could not be verified for a reason that is not a
    /// refusal; the chat never falls back to anonymous then.
    case identityCheck
    /// The server answered with an error.
    case server
}

/// Whether the session can show a chat.
enum SessionPhase: String, Sendable {
    /// Config, identity and restore are not done yet (a cached copy may
    /// already show).
    case loading
    case ready
    /// Nothing loaded, or the identified user could not be verified for a
    /// reason that is not a refusal (offline, 429, 5xx). `refresh()` tries
    /// again. The chat never falls back to anonymous then (spec 2.4 step 5).
    case failed
}
