import Foundation

/// One chat per widget token, for the life of the process. Owns the engine
/// and the help center client, publishes the state to observers (at most
/// once per main loop turn) and offers every action of the chat. The UI
/// reads `state` and calls the actions; nothing here draws.
@MainActor
final class ChatSession {
    let widgetToken: String
    let baseURL: URL
    let engine: ConversationEngine
    let help: HelpCenterClient

    private var observers: [Int: Observer] = [:]
    private var nextObserverId = 0
    private var notifyScheduled = false

    private struct Observer {
        weak var token: SessionObservation?
        let handler: @MainActor (SessionState) -> Void
    }

    init(baseURL: URL, dependencies: ConversationEngine.Dependencies) {
        widgetToken = dependencies.widgetToken
        self.baseURL = baseURL
        engine = ConversationEngine(dependencies: dependencies)
        let engine = self.engine
        help = HelpCenterClient(api: dependencies.api) { [weak engine] in
            HelpCenterClient.Context(
                locale: engine?.pageLanguage,
                portalSlug: engine?.state.config?.helpCenterPortalSlug,
                bearer: engine?.realBearer,
                featuredArticles: engine?.state.config?.featuredArticles ?? [],
                featuredArticlesLocale: engine?.state.config?.featuredArticlesLocale
            )
        }
        engine.onChange = { [weak self] in self?.scheduleNotify() }
        engine.onVisitorEnded = { [weak self] end in self?.onVisitorEnded?(end) }
        engine.onConversationOnScreen = { [weak self] id in self?.onConversationOnScreen?(id) }
    }

    /// Called at once when a visitor ends (before the app's next call).
    var onVisitorEnded: (@MainActor (VisitorEnd) -> Void)?
    /// A conversation came on screen in the foreground.
    var onConversationOnScreen: (@MainActor (String) -> Void)?

    /// The production session: URLSession, Keychain, Caches, Ably over SSE.
    static func live(widgetToken: String, baseURL: URL) -> ChatSession {
        let http = URLSessionHttpClient(baseURL: baseURL)
        let clock = SystemSessionClock()
        let streams = URLSessionEventStreamClient()
        let session = ChatSession(baseURL: baseURL, dependencies: .init(
            widgetToken: widgetToken,
            api: WidgetApi(http: http, widgetToken: widgetToken),
            store: KeychainVisitorStore(widgetToken: widgetToken),
            cache: FileDiskCache(widgetToken: widgetToken),
            realtime: { tokenProvider in
                AblySseRealtimeClient(tokenProvider: tokenProvider, http: http, streams: streams, clock: clock)
            },
            clock: clock,
            ids: RandomIdGenerator(),
            language: BundleLanguageProvider(),
            random: { Double.random(in: 0..<1) }
        ))
        return session
    }

    // MARK: - State

    var state: SessionState { engine.state }

    /// Calls `handler` with the state now and after every change, until the
    /// returned token is released or cancelled.
    func observe(_ handler: @escaping @MainActor (SessionState) -> Void) -> SessionObservation {
        nextObserverId += 1
        let token = SessionObservation(id: nextObserverId, session: self)
        observers[nextObserverId] = Observer(token: token, handler: handler)
        handler(state)
        return token
    }

    fileprivate func removeObserver(_ id: Int) {
        observers[id] = nil
    }

    /// Observers registered now (tests).
    var observerCount: Int { observers.count }

    /// Changes in one main loop turn become one notification.
    private func scheduleNotify() {
        guard !notifyScheduled else { return }
        notifyScheduled = true
        Task { @MainActor [weak self] in self?.notify() }
    }

    private func notify() {
        notifyScheduled = false
        let current = state
        for (id, observer) in observers {
            guard observer.token != nil else {
                observers[id] = nil
                continue
            }
            observer.handler(current)
        }
    }

    // MARK: - Actions

    func start() async { await engine.start() }
    func refresh() async { await engine.refresh() }
    func setVisible(threadOnScreen: Bool) { engine.setVisible(threadOnScreen) }
    func setForeground(_ inFront: Bool) async { await engine.setForeground(inFront) }
    func openConversation(id: String) { engine.openConversation(id) }
    /// A notification tap or the in app card: opens when the visitor has settled.
    func requestOpen(id: String, source: OpenRequest = .card) { engine.requestOpen(id, source: source) }
    /// Whose a push of this inbox is.
    func pushOwner(visitorKey: String?) -> PushOwner { engine.pushOwner(visitorKey: visitorKey) }
    /// A push for a visitor this device forgot: its pending removal goes now.
    func forgottenPushArrived(visitorKey: String?) { engine.forgottenPushArrived(visitorKey: visitorKey) }
    func cancelOpen() { engine.cancelOpen() }
    /// The thread shows tapped conversation `id`, and the server has not
    /// shown a row of it yet.
    func tapUnconfirmed(_ id: String) -> Bool { engine.tappedUnconfirmed == id }
    /// The server showed no row of tapped conversation `id`: it is not the
    /// visitor's.
    func tapRefused(_ id: String) -> Bool { engine.refusedTap == id }
    /// The tap of conversation `id` waited for `identify` until its 10 s
    /// ran out.
    func tapWaitRanOut(_ id: String) -> Bool { engine.tapWaitRanOut == id }
    func startNewConversation() { engine.startNewConversation() }
    func setPushToken(_ token: String?) { engine.setPushToken(token) }
    func isOnScreen(conversationId: String) -> Bool { engine.isOnScreen(conversationId: conversationId) }

    /// Answers at once; the delivery runs in the background (shared
    /// decision 1).
    @discardableResult
    func send(_ text: String, action: SendAction? = nil, replyTo: MessageQuote? = nil, article: HelpArticleRef? = nil) -> SendOutcome {
        engine.send(text, action: action, replyTo: replyTo, article: article)
    }

    func retry(pendingUuid: String) { engine.retry(pendingUuid: pendingUuid) }
    func discard(pendingUuid: String) { engine.discard(pendingUuid: pendingUuid) }

    @discardableResult
    func upload(_ source: UploadSource, fileName: String, mimeType: String, id: String? = nil) async -> UploadErrorCode? {
        await engine.upload(source, fileName: fileName, mimeType: mimeType, id: id)
    }

    func dismissUpload(id: String) { engine.dismissUpload(id: id) }
    func setTyping(_ isTyping: Bool) { engine.setTyping(isTyping) }

    @discardableResult
    func pressButton(_ button: ChatButton) -> SendOutcome { engine.pressButton(button) }

    @discardableResult
    func submitPreChat(_ values: [String: String]) -> [String: PreChatGate.FieldError] {
        engine.submitPreChat(values)
    }

    @discardableResult
    func submitEmail(_ email: String) -> EmailCheck { engine.submitEmail(email) }
    func cancelGate() { engine.cancelGate() }

    @discardableResult
    func endConversation() async -> Bool { await engine.endConversation() }

    @discardableResult
    func markResolved() async -> ResolveResult { await engine.markResolved() }

    @discardableResult
    func submitCsat(rating: Int, comment: String?) async -> Bool {
        await engine.submitCsat(rating: rating, comment: comment)
    }

    func requestTranscript(email: String?) async { await engine.requestTranscript(email: email) }
    func identify(_ user: DeskwootUser) async { await engine.identify(user) }

    /// For callers that start the identify later (in a task): the ticket is
    /// taken now, so a logout issued after this call always wins.
    func identifyLater(_ user: DeskwootUser) -> Task<Void, Never>? {
        guard let ticket = engine.identifyTicket(for: user) else { return nil }
        let engine = self.engine
        return Task { await engine.identify(user, ticket: ticket) }
    }

    func logout() {
        help.reset()
        engine.logout()
    }

    func setLanguage(_ tag: String?) async { await engine.setLanguage(tag) }

    /// Ends the session for good (another widget token took over).
    func stop() {
        engine.stop()
        observers = [:]
    }
}

/// Keeps an observation alive; releasing it (or `cancel()`) removes the
/// observer at once, not only at the next notification, so a
/// released screen's handler and what it captured do not stay in memory.
@MainActor
final class SessionObservation {
    private let id: Int
    private weak var session: ChatSession?
    /// Removes the observer from any thread: the release of the last
    /// reference may happen off the main thread.
    private let remover: @Sendable () -> Void

    fileprivate init(id: Int, session: ChatSession) {
        self.id = id
        self.session = session
        let target = WeakSession(session)
        remover = {
            Task { @MainActor in target.value?.removeObserver(id) }
        }
    }

    func cancel() {
        session?.removeObserver(id)
        session = nil
    }

    deinit {
        remover()
    }
}

/// A weak reference to the session that may cross threads.
private final class WeakSession: @unchecked Sendable {
    // Read only on the main actor.
    weak var value: ChatSession?

    init(_ value: ChatSession) {
        self.value = value
    }
}
