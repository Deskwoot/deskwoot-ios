import Foundation

/// The state machine of one visitor of one inbox: identity, restore, the
/// conversation list, the thread, sends, uploads, typing, the bot hold,
/// queue, resolve, CSAT, transcript and read state. It follows the web
/// widget (`useConversation.ts`) and the native Flutter client, as written
/// down in the widget API spec; where the two differ, the web client wins
/// unless the spec's trap list says otherwise.
///
/// All state lives on the main actor; network and disk work run off it.
/// Every timer runs on `SessionClock` and stops on `logout()` and `stop()`.
///
/// The engine is split over several files by area:
/// - this file: lifecycle, restore, the list, storage, derived state;
/// - `+Identity`: the stored identity, `identify`, logout, cookieless mode;
/// - `+Polling`: the poll and list loops, snapshot merge, the bot's typing;
/// - `+Realtime`: the conversation's realtime channel;
/// - `+Sending`: messages, retries, the gate before the first message;
/// - `+Actions`: uploads, typing, end, resolve, CSAT, transcript, switching.
@MainActor
final class ConversationEngine {
    struct Dependencies {
        var widgetToken: String
        var api: WidgetApi
        var store: VisitorStore
        var cache: DiskCache
        var realtime: RealtimeClientFactory?
        var clock: SessionClock
        var ids: IdGenerator
        var language: AppLanguageProvider
        /// 0..<1, for the retry jitter.
        var random: @Sendable () -> Double
        var retryPolicy = SendRetryPolicy()
        /// The host app's bundle id, for the heartbeat.
        var appId: String = Bundle.main.bundleIdentifier ?? "unknown"
        /// A debug build of the app: its heartbeat says so and the server
        /// drops it. A Swift package is compiled with
        /// the app's own configuration, so `DEBUG` is the app's.
        var debugBuild: Bool = Dependencies.isDebugBuild
        /// "sandbox" or "production": which APNs the app's pushes go through.
        /// Asked off the main thread when the first registration goes out
        /// (reading the provisioning profile is disk work).
        var pushEnvironment: @Sendable () -> String = { PushEnvironment.current }
    }

    // Cadences and limits (spec 5.4, 4.8, 5.3, 1.1).
    static let pollThinking: TimeInterval = 0.8
    static let pollVisible: TimeInterval = 5
    static let pollHidden: TimeInterval = 30
    static let listInterval: TimeInterval = 30
    static let pendingReplyMax: TimeInterval = 35
    static let agentTypingMax: TimeInterval = 6
    static let queuePushWins: TimeInterval = 6
    /// A refresh asked within this time of a running one is answered by it.
    static let refreshJoin: TimeInterval = 1
    /// A tap for the stored user waits this long for `identify`.
    static let dormantTapWait: TimeInterval = 10
    static let configRetryDelays: [TimeInterval] = [0, 1, 3, 8]

    let deps: Dependencies
    /// Written only by the engine (its extensions live in other files).
    var state = SessionState()
    /// Called after every change (the session coalesces the notifications).
    var onChange: (@MainActor () -> Void)?

    // MARK: Identity

    /// The `contactIdentifier` sent on every call: a placeholder until the
    /// server hands out a bearer.
    var bearer: String?
    var bearerIsPlaceholder = true
    /// The bearer came from the store in this process (not from the server).
    var bearerFromStorage = false
    /// The bearer the server confirmed in this session: a send answered
    /// with it, or the verify returned it. A stored anonymous bearer is not
    /// confirmed until its first send (spec 2.2).
    var confirmedBearer: String?
    var contactExists = false
    /// Every identity switch moves this on; an answer that comes back for an
    /// older identity is not adopted (spec 2.5).
    var identityEpoch = 0 {
        didSet { state.visitorLoaded = false }
    }
    var identifySequence = 0
    /// Moves on with every `identify` and `logout` the app issues.
    var identityCommands = 0
    /// The payload verified in this process: verified only once (spec 2.4).
    var verifiedPayload: DeskwootUser?
    /// The user whose first verify got no usable answer: the chat waits
    /// instead of going anonymous (spec 2.4 step 5).
    var identityBlocked: DeskwootUser?
    /// The active verified user whose background verify got no answer; the
    /// next refresh tries again.
    var reverifyUser: DeskwootUser?
    /// The first verify of a user without a stored identity. Restores and
    /// sends wait for it.
    var verifyTask: Task<Void, Never>?
    /// A stored verified identity the app has not named yet: neither used,
    /// shown nor deleted until `identify` or `logout`.
    var dormant: StoredVisitor?
    var dormantCache: CachedSession?
    /// What the store holds for the identity in use (in memory while
    /// nothing may be written).
    var stored = StoredVisitor.empty
    /// The host app's language; never stored.
    var languageOverride: String?
    /// The bearer the last successful restore lookup was made for, and the
    /// conversation it named.
    var restoredBearer: String?
    var restoredConversationId: String?
    /// The last restore lookup got no usable answer.
    var restorePending = false
    /// Why the last config request failed.
    var configFailure: SessionFailure?
    /// The last config request answered 404: the session fails until a
    /// config arrives again, also with a cached one.
    var widgetRefused: Bool { configFailure == .unknownWidget }
    /// The payload being verified right now; the same again is ignored.
    var verifyingPayload: DeskwootUser?
    /// The payload of the last identity command (nil after a logout).
    var commandPayload: DeskwootUser?
    /// Visitor keys of earlier bearers of the verified user in use, which
    /// that user's verification replaced in this process: their pushes are
    /// still this user's.
    var rotatedKeys: Set<String> = []
    /// Identify commands taken but not finished (a notification tap waits
    /// for them).
    var identifyRunning = 0
    /// Called at once when a visitor ends, before the app's next call: the
    /// UI forgets what it kept of them.
    var onVisitorEnded: (@MainActor (VisitorEnd) -> Void)?
    /// A conversation came on screen (its delivered notifications go).
    var onConversationOnScreen: (@MainActor (String) -> Void)?
    /// The conversation last reported on screen.
    var reportedOnScreen: String?
    /// Moves on whenever the thread changes what it shows; restore and poll
    /// answers from an older one are dropped.
    var conversationEpoch = 0

    // MARK: Lifecycle and storage

    var started = false
    var stopped = false
    var startTask: Task<Void, Never>?
    /// The running refresh, when it began, and whether a later call asks
    /// for one more after it.
    var refreshTask: Task<Void, Never>?
    var refreshStartedAt: TimeInterval = -.infinity
    var refreshAgain = false
    var localLoaded = false
    var localTask: Task<Void, Never>?
    /// The store could not be read (a locked device): nothing is written
    /// until a later read succeeds.
    var storeUnavailable = false
    var visible = false
    /// The app is in front. `Deskwoot.setup` seeds it from the app's real
    /// state; lifecycle notifications move it.
    var foreground = true
    /// A visitor change waits for the config: a cookieless inbox stores
    /// nothing.
    var visitorDirty = false
    var cookielessApplied = false
    var heartbeatSent = false

    // MARK: Push (push contract)

    /// The phone's APNs token as lower case hex. In memory only: the app
    /// hands it over at every start.
    var pushToken: String?
    /// The registration the server has (`pushKey`), and one that failed
    /// (tried again on the next start or foreground, never shown).
    var pushRegisteredKey: String?
    var pushFailedKey: String?
    /// Registrations and removals, one after the other in call order.
    var pushJobs: [PushJob] = []
    var pushWorker: Task<Void, Never>?
    var pushQueuedKeys: Set<String> = []
    /// Removals queued per bearer.
    var pushQueuedRemovals: [String: Int] = [:]
    /// Removals the server confirmed in this process.
    var pushRemovalsDone: Set<String> = []
    /// Bearers a registration was sent for: only their end leaves a
    /// removal. Seeded from the stored record's flag.
    var pushSentBearers: Set<String> = []
    /// A cookieless inbox's removal records: in memory only.
    var memoryRemovals: [String] = []

    // MARK: Thread bookkeeping

    /// "Start a new conversation": the next send skips reopening.
    var forceNew = false
    /// The send that went out with `forceNew`; only its success clears it.
    var forceNewCarrier: String?
    var collectedValues: PreChatGate.Values?
    /// The send that went out with `collectedValues`; only its success clears them.
    var collectedCarrier: String?
    /// A conversation a notification tap asked for, until the visitor has
    /// settled (open on load).
    var pendingOpen: String? {
        didSet {
            state.pendingOpen = pendingOpen
            if pendingOpen == nil {
                pendingOpenTimer?.cancel()
                pendingOpenTimer = nil
            }
        }
    }
    /// Who asked for `pendingOpen`, when, and the wait of a dormant tap.
    var pendingOpenSource = OpenRequest.card
    var pendingOpenAt: TimeInterval = 0
    var pendingOpenTimer: Task<Void, Never>?
    /// A conversation a notification tap opened on its visitor key before
    /// the server showed a row of it. The server shows a conversation's
    /// rows only to its own contact, and every conversation has rows: its
    /// first empty answer means it is not this visitor's.
    var tappedUnconfirmed: String?
    /// The tapped conversation the server showed no row of.
    var refusedTap: String?
    /// The conversation of the last tap whose wait for `identify` ran out:
    /// a messenger that was open before the tap shows what it showed then.
    var tapWaitRanOut: String?
    var serverAskedGate = false
    /// The server answered `email_required`: the email step shows.
    var serverAskedEmail = false
    /// The step before the chat showed at the last commit.
    var heldWaitForStep = false
    var serverAgentReplied: Bool?
    /// A send a bot will answer whose reply has not arrived (spec 4.8):
    /// its message, when the hold began on the monotonic clock, and the
    /// newest server row the thread had then (a reply sorts after it).
    var pendingReply: (uuid: String, since: TimeInterval, after: Date?)?
    /// The newest bot or team row of the last snapshot or push is the bot's
    /// typing placeholder.
    var placeholderComposing = false
    /// Messages the visitor discarded: never sent again.
    var discardedUuids: Set<String> = []
    /// The newest failed message, whose id an immediate resend of the same
    /// text reuses.
    var lastFailedSend: (uuid: String, text: String, conversationId: String?)?
    /// Rows written while a first identity check runs; they wait for it.
    var waitingForVerify: Set<String> = []
    /// Rows that failed because that check got no answer, with the user
    /// they were written for: they belong to that user once verified, to
    /// nobody else.
    var rowsOfBlockedIdentity: Set<String> = []
    var rowsOfBlockedIdentityUser: String?
    /// Conversations of this visitor whose rating or transcript went
    /// through while another one was on screen: their thread shows it when
    /// it opens again.
    var ratedConversations: Set<String> = []
    var transcriptsSent: Set<String> = []
    /// Pending rows of conversations not on screen.
    var parkedPending: [PendingSend] = []
    /// Rows written in a thread without a conversation that the visitor
    /// left for a newer one ("Start a new conversation"), by the number of
    /// that thread (`freshThread` when they were left). They never show in
    /// a later thread, and their answers never move it.
    var leftFreshRows: [String: Int] = [:]
    /// Counts the threads without a conversation the visitor left.
    var freshThread = 0
    // Stale answer guards (spec 5.4): a poll requested before these moments
    // does not undo what they did. All on the monotonic clock (shared
    // decision 9): a device clock that jumps never makes an old answer new.
    var botTurnEndedAt: TimeInterval = -.infinity
    var closedAt: TimeInterval = -.infinity
    var localStatusAt: TimeInterval = -.infinity
    var queuePushAt: TimeInterval = -.infinity
    var waitingPushAt: TimeInterval = -.infinity
    /// A pushed reply ended the wait for the team: for 6 s a poll that still
    /// says "waiting" (the server not caught up yet) does not bring it back.
    var waitEndPushAt: TimeInterval = -.infinity
    var uploadSentAt: [String: TimeInterval] = [:]
    var lastReadSavedAt: TimeInterval = -.infinity
    /// The read marker moved since it was last written.
    var readMarkUnsaved = false

    // MARK: Tasks and loops

    var pollLoop: Task<Void, Never>?
    /// Moves on with every loop restart, so a cancelled poll's end does not
    /// clear the flag of the one that replaced it.
    var pollGeneration = 0
    var polling = false
    var pollAgain = false
    var pollLoopKey: String?
    var listLoop: Task<Void, Never>?
    var listLoopKey: String?
    var botHoldTask: Task<Void, Never>?
    var agentTypingTask: Task<Void, Never>?
    var sendTasks: [String: Task<Void, Never>] = [:]
    var uploadTasks: [String: Task<UploadErrorCode?, Never>] = [:]
    var leadSendBusy = false
    var leadSendWaiters: [CheckedContinuation<Void, Never>] = []
    var realtime: RealtimeClient?
    var realtimeKey: String?
    lazy var typing = TypingThrottle(clock: deps.clock) { [weak self] conversationId, isTyping in
        self?.postTyping(conversationId: conversationId, isTyping: isTyping)
    }

    init(dependencies: Dependencies) {
        deps = dependencies
    }

    var widgetToken: String { deps.widgetToken }
    var clock: SessionClock { deps.clock }
    var api: WidgetApi { deps.api }
    var continuous: Bool { state.config?.continuousChat ?? false }
    var cookieless: Bool { state.config?.cookielessEnabled ?? false }

    /// The bearer, unless it is still a placeholder.
    var realBearer: String? { bearerIsPlaceholder ? nil : bearer }

    var isBearerConfirmed: Bool {
        guard let confirmedBearer, let bearer else { return false }
        return confirmedBearer == bearer
    }

    /// The raw language for config and help center requests (spec L2).
    var pageLanguage: String? {
        Language.pageLanguage(override: languageOverride, provider: deps.language)
    }

    /// The UI language, also sent as `widgetLocale` on every message.
    var effectiveLocale: String? {
        Language.effective(config: state.config, page: pageLanguage)
    }

    /// Mutates the thread, creating it if needed.
    func updateThread(_ change: (inout ThreadState) -> Void) {
        var thread = state.thread ?? ThreadState()
        change(&thread)
        state.thread = thread
    }

    var thread: ThreadState { state.thread ?? ThreadState() }

    // MARK: - Start

    /// Config, identity, restore and the list. Idempotent: a second call
    /// waits for the first; after a failure it tries again.
    func start() async {
        if stopped { return }
        if let startTask {
            await startTask.value
            return
        }
        if started && state.phase != .failed { return }
        let task = Task { [weak self] in _ = await self?.boot() }
        startTask = task
        await task.value
        startTask = nil
    }

    private func boot() async {
        started = true
        await ensureLocalLoaded()
        guard !stopped else { return }
        // Removals a previous launch could not send.
        sendPendingRemovals()
        let epoch = identityEpoch

        // With a cached config the chat already shows: one try, and the
        // restore is not held up by the retries.
        let configLoaded = await loadConfig(retrying: state.config == nil)
        guard !stopped else { return }
        // No config, or the server refused the widget (switched off, the
        // workspace suspended, the inbox deleted): a cached copy is not used.
        if !configLoaded && (state.config == nil || widgetRefused) {
            settlePhase()
            Log.error("The chat could not load (\(state.failure?.rawValue ?? "unknown")).")
            commit()
            return
        }
        // A first verify restores for its own identity once it is done.
        if let verifyTask { await verifyTask.value }
        if epoch == identityEpoch && identityBlocked == nil {
            await restore()
            await refreshList()
            state.visitorLoaded = true
        }
        guard !stopped else { return }
        settlePhase()
        persistCache()
        commit()
        pollNow()
    }

    /// Again: config, a pending verify, restore, the list and a poll. The UI
    /// calls it when the chat opens; the app's return to the foreground
    /// calls it too. A refresh that began less than 1 s ago answers the call
    /// (a present right after the app came to the front, the messenger's own
    /// refresh as it opens: one config fetch); an older one runs once more
    /// after it ends, so nothing changed meanwhile is missed.
    func refresh() async {
        guard started, !stopped else {
            await start()
            return
        }
        if let running = refreshTask {
            if clock.uptime() - refreshStartedAt >= Self.refreshJoin { refreshAgain = true }
            await running.value
            return
        }
        let task = Task { [weak self] in
            guard let self else { return }
            repeat {
                self.refreshAgain = false
                self.refreshStartedAt = self.clock.uptime()
                await self.refreshOnce()
            } while self.refreshAgain && !self.stopped
            self.refreshTask = nil
        }
        refreshTask = task
        await task.value
    }

    private func refreshOnce() async {
        if let startTask { await startTask.value }
        await retryLocalLoadIfNeeded()
        _ = await loadConfig(retrying: false)
        if let blocked = identityBlocked {
            await identify(blocked)
        } else {
            if let user = reverifyUser { await reverify(user) }
            // A thread already shown stays (its poll keeps it current): a
            // restore could replace an end state the visitor still reads.
            // The restore runs unless the thread is on screen (an end state
            // the visitor reads stays), and again after a failed one.
            // Never over a new conversation the visitor asked for ("Start a
            // new conversation", `presentNewConversation`): the restore
            // would put the open one back.
            if !forceNew, !visible || thread.conversationId == nil || restorePending { await restore() }
            await refreshList()
        }
        state.visitorLoaded = true
        settlePhase()
        persistCache()
        commit()
        pollNow()
    }

    /// Ends the session for good: every task, timer and stream stops.
    func stop() {
        stopped = true
        identityEpoch += 1
        identifySequence += 1
        identityCommands += 1
        verifyTask?.cancel()
        verifyTask = nil
        haltAll()
        stopPushQueue()
        onChange = nil
    }

    func settlePhase() {
        if state.config == nil || widgetRefused {
            state.phase = .failed
            state.failure = configFailure ?? .noConnection
        } else if identityBlocked != nil {
            state.phase = .failed
            state.failure = .identityCheck
        } else {
            state.phase = .ready
            state.failure = nil
        }
    }

    /// `GET /api/widget/config`, at boot with the web's tries after 0, 1, 3
    /// and 8 s (spec 1.1). A failure keeps a cached config. `fresh` asks
    /// past every cache (the edge's and URLSession's key on the query).
    @discardableResult
    func loadConfig(retrying: Bool, fresh: Bool = false) async -> Bool {
        let delays = retrying ? Self.configRetryDelays : [0]
        for delay in delays {
            if delay > 0 {
                do { try await clock.sleep(seconds: delay) } catch { return false }
            }
            guard !stopped else { return false }
            let answer = await api.config(locale: pageLanguage, fresh: fresh)
            noteReachability(answer)
            switch answer {
            case .success(let config):
                guard !stopped else { return false }
                configFailure = nil
                state.config = config
                if state.thread == nil { state.thread = ThreadState() }
                applyStoragePolicy()
                sendHeartbeatOnce()
                commit()
                return true
            case .failure(let error) where error.status == 404:
                configFailure = .unknownWidget
                Log.error("Unknown widget token: the server knows no inbox for it, or its chat widget is switched off. Check the token in the inbox's settings.")
                return false
            case .failure:
                configFailure = .server
                continue
            case .networkFailure:
                configFailure = .noConnection
                continue
            }
        }
        return false
    }

    /// The app's language changed: the server translates the config.
    func setLanguage(_ tag: String?) async {
        let clean = tag?.trimmingCharacters(in: .whitespacesAndNewlines)
        languageOverride = (clean?.isEmpty ?? true) ? nil : clean
        commit()
        guard started, !stopped else { return }
        if await loadConfig(retrying: false) { persistCache() }
    }

    /// Once per process, after the first config: "the chat runs in an app".
    /// It names no visitor; failures are ignored.
    private func sendHeartbeatOnce() {
        guard !heartbeatSent else { return }
        heartbeatSent = true
        let api = self.api
        let appId = deps.appId
        let debug = deps.debugBuild
        Task { [weak self] in
            let result = await api.heartbeat(platform: "ios", appId: appId, sdkVersion: DeskwootVersion.current, debug: debug)
            self?.noteReachability(result)
        }
    }

    // MARK: - Restore and list

    /// The restore lookup (spec 1.2, 3.2): which conversation to show. A 429
    /// or no answer changes nothing; it is never read as "no conversation"
    /// (spec 14.1.5).
    func restore() async {
        // A first verification decides whose conversation to look up.
        if let verifyTask { await verifyTask.value }
        guard let bearer = realBearer, !stopped else { return }
        let epoch = identityEpoch
        // An answer that started before the thread changed what it shows
        // (a send created a conversation, the visitor opened one, the
        // thread came on screen) is stale and dropped.
        // While the thread still shows no conversation, asking again is
        // safe, once.
        var result: ApiResult<RestoreResult> = .networkFailure(.other)
        for attempt in 0..<2 {
            let shown = conversationEpoch
            result = await api.restore(bearer: bearer, lastReadAt: stored.lastReadAt)
            noteReachability(result)
            guard epoch == identityEpoch, !stopped else { return }
            if shown == conversationEpoch { break }
            // The thread shows a conversation the visitor chose or wrote
            // into meanwhile: nothing to restore.
            if thread.conversationId != nil { return }
            if attempt == 1 {
                restorePending = true
                return
            }
        }
        guard case .success(let answer) = result else {
            // Tried again on the next refresh, also with the thread on screen.
            restorePending = true
            if thread.conversationId == nil, let last = stored.lastConversationId {
                updateThread { $0.conversationId = last }
            }
            return
        }
        restoredBearer = bearer
        restoredConversationId = answer.conversationId
        restorePending = false
        // The visitor asked for a new conversation while the lookup ran.
        if forceNew { return }
        if answer.closed { markClosed() }
        if answer.emailKnown { updateThread { $0.emailKnown = true } }
        guard let id = answer.conversationId else {
            clearThread()
            return
        }
        let resolved = answer.status == .resolved
        let continuing = resolved && answer.continuesAfterResolve
        // A resolved conversation of a normal inbox shows no thread; its
        // next message may reopen it (spec 3.2).
        if resolved && !continuous && !continuing {
            clearThread()
            return
        }
        if id != thread.conversationId {
            if !continuous { updateThread { $0.messages = [] } }
            conversationEpoch += 1
        }
        forceNew = false
        updateThread { thread in
            thread.conversationId = id
            thread.status = answer.status
            thread.resolved = resolved
            thread.continuesAfterResolve = continuing
        }
        // Rows of another conversation wait parked with it.
        showPending(of: id, keepingUnassigned: true)
        applyAnswersOfLeftConversations()
        rememberConversation(id)
    }

    /// A rating or transcript that went through while the visitor looked at
    /// another conversation shows when its own thread is on screen again.
    func applyAnswersOfLeftConversations() {
        guard let id = thread.conversationId else { return }
        if ratedConversations.contains(id) { updateThread { $0.csatState = .submitted } }
        if transcriptsSent.contains(id) { updateThread { $0.transcriptState = .sent } }
    }

    /// The list is read for a contact that exists, outside continuous chat
    /// and outside cookieless mode (spec 1.3).
    var listReadable: Bool {
        !continuous && !cookieless && realBearer != nil && contactExists && !stopped
    }

    /// The visitor's conversations (spec 1.3).
    func refreshList() async {
        guard listReadable, let bearer = realBearer else { return }
        let epoch = identityEpoch
        let result = await api.conversationList(bearer: bearer)
        noteReachability(result)
        guard epoch == identityEpoch, !stopped, listReadable, case .success(let answer) = result else { return }
        if answer.closed { markClosed() }
        state.conversations = answer.conversations
        state.visitorLoaded = true
    }

    // MARK: - Storage

    /// Writes the visitor record, unless nothing may be written: before the
    /// config says whether the inbox is cookieless (the write waits), in a
    /// cookieless inbox, and while a dormant identity owns the store.
    func persistVisitor() {
        guard !stopped else { return }
        guard state.config != nil else {
            visitorDirty = true
            return
        }
        guard !cookieless, dormant == nil, !storeUnavailable else { return }
        visitorDirty = false
        stored.pushSent = stored.bearer.map { pushSentBearers.contains($0) } ?? false
        deps.store.save(stored)
    }

    /// The store was unreadable at start (a locked device): read it again
    /// while the visitor is still a new one in memory.
    func retryLocalLoadIfNeeded() async {
        guard storeUnavailable, realBearer == nil, dormant == nil, !stopped else { return }
        storeUnavailable = false
        localLoaded = false
        localTask = nil
        bearer = nil
        await ensureLocalLoaded()
        if bearer == nil { newPlaceholder() }
    }

    /// The disk copy for the next first paint, under the same rules.
    func persistCache() {
        guard let config = state.config, !stopped, !cookieless, dormant == nil, !storeUnavailable else { return }
        let thread = self.thread
        let rows = thread.messages.filter { !$0.isTyping || $0.hasText }.suffix(CachedSession.maxMessages).map(\.raw)
        let hasThread = realBearer != nil && (thread.conversationId != nil || !rows.isEmpty)
        deps.cache.save(CachedSession(
            widgetToken: widgetToken,
            verifiedExternalId: state.identity.externalId,
            config: config.raw,
            conversations: realBearer == nil ? [] : state.conversations.map(\.json),
            thread: hasThread ? CachedSession.Thread(
                conversationId: thread.conversationId,
                status: thread.status?.rawValue,
                resolved: thread.resolved,
                continuesAfterResolve: thread.continuesAfterResolve,
                messages: Array(rows),
                segments: thread.segments.map(\.json)
            ) : nil
        ))
    }

    /// Everything stored for this widget token goes: the visitor record and
    /// the cache, a dormant identity's included. A stored bearer becomes a
    /// pending push removal, unless it is `keeping` (the visitor in memory
    /// stays), and pending removals go out.
    func deleteStoredData(keeping: String? = nil) {
        deps.store.clear(keeping: keeping)
        deps.cache.clear()
        dormant = nil
        dormantCache = nil
        sendPendingRemovals()
    }

    /// Paints a cached copy: the config always, the list and the thread only
    /// for the identity they belong to.
    func paint(_ cached: CachedSession?, withThread: Bool) {
        guard let cached else { return }
        if state.config == nil, let raw = cached.config { state.config = WidgetConfig(json: raw) }
        if state.thread == nil, state.config != nil { state.thread = ThreadState() }
        guard withThread, realBearer != nil else {
            commit()
            return
        }
        state.conversations = cached.conversations.compactMap(ConversationSummary.parse)
        if let saved = cached.thread {
            updateThread { thread in
                thread.conversationId = saved.conversationId
                thread.status = ConversationStatus.parse(saved.status)
                thread.resolved = saved.resolved
                thread.continuesAfterResolve = saved.continuesAfterResolve
                thread.messages = MessageMerge.sorted(saved.messages.compactMap { Message.parse($0, conversationId: saved.conversationId) })
                thread.segments = saved.segments.compactMap(ConversationSummary.parse)
            }
        }
        commit()
    }

    // MARK: - Reachability

    /// Whether the device reached the server: an offline failure raises
    /// `offline`, any answer (also a refusal) clears it.
    func noteReachability<T>(_ result: ApiResult<T>) {
        switch result {
        case .networkFailure(let failure): noteReachability(failure: failure)
        case .success, .failure: noteReachability(failure: nil)
        }
    }

    func noteReachability(_ result: HttpResult) {
        switch result {
        case .networkFailure(let failure): noteReachability(failure: failure)
        case .success, .failure: noteReachability(failure: nil)
        }
    }

    private func noteReachability(failure: NetworkFailure?) {
        let offline: Bool
        if let failure {
            // A cancelled call or an answer that was not the route's (a
            // captive portal's page) says nothing about the connection.
            guard failure == .offline || failure == .timeout else { return }
            offline = true
        } else {
            offline = false
        }
        guard state.offline != offline else { return }
        state.offline = offline
        commit()
    }

    // MARK: - Shared state changes

    /// A thread without a conversation; the visitor's flags (closed, email
    /// known) and the pending sends stay.
    func clearThread() {
        conversationEpoch += 1
        updateThread { thread in
            thread.conversationId = nil
            thread.status = nil
            thread.messages = []
            thread.segments = []
            thread.resolved = false
            thread.continuesAfterResolve = false
            thread.showCsat = false
            thread.endedLocally = false
            thread.queuePosition = nil
            thread.waitingForTeam = false
            thread.botThinking = false
            thread.botTool = nil
            thread.agentTyping = false
            thread.csatState = .idle
            thread.transcriptState = .idle
        }
        // Rows written into a conversation wait parked with it; those of no
        // conversation yet stay.
        showPending(of: nil)
        serverAgentReplied = nil
        placeholderComposing = false
        pendingReply = nil
        tappedUnconfirmed = nil
        rememberConversation(nil)
    }

    func resetConversationMarkers() {
        serverAgentReplied = nil
        pendingReply = nil
        placeholderComposing = false
        botTurnEndedAt = -.infinity
        closedAt = -.infinity
        localStatusAt = -.infinity
        queuePushAt = -.infinity
        waitingPushAt = -.infinity
        waitEndPushAt = -.infinity
        uploadSentAt = [:]
    }

    func rememberConversation(_ id: String?) {
        guard stored.lastConversationId != id else { return }
        stored.lastConversationId = id
        if realBearer != nil { persistVisitor() }
    }

    /// The team closed the chat for this visitor (spec C2.13): read only,
    /// nothing on its way any more.
    func markClosed() {
        closedAt = clock.uptime()
        pendingReply = nil
        setClosed(true)
    }

    func setClosed(_ closed: Bool) {
        guard thread.closed != closed else { return }
        updateThread { thread in
            thread.closed = closed
            if closed {
                thread.botThinking = false
                thread.botTool = nil
                thread.agentTyping = false
                thread.queuePosition = nil
                thread.waitingForTeam = false
            }
        }
        if closed {
            placeholderComposing = false
            botHoldTask?.cancel()
            agentTypingTask?.cancel()
        }
    }

    /// A status change the visitor made, shown at once; a poll requested
    /// before it does not undo it (`patch-conversation-status`).
    func patchStatus(_ status: ConversationStatus) {
        guard let id = thread.conversationId else { return }
        let now = clock.now()
        localStatusAt = clock.uptime()
        updateThread { thread in
            if let index = thread.segments.firstIndex(where: { $0.id == id }) {
                thread.segments[index].status = status
                thread.segments[index].resolvedAt = status == .resolved ? now : nil
            } else {
                thread.segments.append(ConversationSummary(
                    id: id, status: status, lastActivityAt: now,
                    resolvedAt: status == .resolved ? now : nil, createdAt: now,
                    lastMessage: nil, unread: 0
                ))
            }
            thread.resolved = status == .resolved
            thread.continuesAfterResolve = false
            thread.status = status
        }
    }

    /// Stops the poll and list loops, realtime, the bot hold and typing
    /// timers of the current conversation.
    func haltConversationWork() {
        pollLoop?.cancel()
        pollLoop = nil
        pollLoopKey = nil
        polling = false
        pollAgain = false
        listLoop?.cancel()
        listLoop = nil
        listLoopKey = nil
        botHoldTask?.cancel()
        agentTypingTask?.cancel()
        closeRealtime()
        typing.cancel()
    }

    /// Stops everything, sends included.
    func haltAll() {
        haltConversationWork()
        for task in sendTasks.values { task.cancel() }
        sendTasks = [:]
        for task in uploadTasks.values { task.cancel() }
        uploadTasks = [:]
        releaseLeadSlot()
    }

    // MARK: - Visibility and lifecycle

    /// The thread is on screen (`seen=1`, the read marker, 5 s polls) or not
    /// (`seen=0`, 30 s polls and list refreshes for the unread count).
    func setVisible(_ onScreen: Bool) {
        guard onScreen != visible else { return }
        if onScreen {
            visible = true
            // A poll asked with seen=0 is not applied as what the visitor saw.
            conversationEpoch += 1
            markRead(force: true)
        } else {
            markRead(force: true)
            visible = false
            typing.stop()
        }
        commit()
    }

    /// The app went to the background (no poll, no stream) or came back
    /// (a verify still due, the list and a poll at once, spec 5.4).
    func setForeground(_ inFront: Bool) async {
        guard inFront != foreground else { return }
        foreground = inFront
        // A registration or removal that failed is tried again when the app comes back.
        if inFront {
            pushFailedKey = nil
            sendPendingRemovals()
        }
        commit()
        if inFront { await refresh() }
    }

    /// While the visitor sees the thread, the read marker moves to the
    /// newest row they saw, in the server's own time: a
    /// device clock that runs ahead never hides a later reply. It never
    /// moves back (another conversation may have been read further).
    func markRead(force: Bool = false) {
        guard visible, thread.conversationId != nil else { return }
        if let newest = thread.messages.map(\.createdAt).max(), newest > (stored.lastReadAt ?? .distantPast) {
            stored.lastReadAt = newest
            readMarkUnsaved = true
        }
        guard readMarkUnsaved else { return }
        // Written at most every 5 s while replies stream in.
        let now = clock.uptime()
        if force || now - lastReadSavedAt >= 5 {
            lastReadSavedAt = now
            readMarkUnsaved = false
            if realBearer != nil { persistVisitor() }
        }
    }

    // MARK: - Publishing

    /// Recomputes the derived state, tells the session, and brings the poll
    /// and list loops and the realtime channel in line with the new state.
    func commit() {
        guard !stopped else { return }
        // A notification tap waits until the visitor has settled; deciding
        // it commits again.
        if pendingOpen != nil, pendingOpenDecision() != .wait {
            applyPendingOpen()
            return
        }
        recomputeDerived()
        // The step before the chat went away by itself (a late identify
        // verified the visitor, the inbox switched it off, a conversation
        // was opened while it showed): the texts it held go out now, in
        // order, as the visitor's next messages. Sending them commits.
        let gateIsStep = thread.gate != .none
        if heldWaitForStep, !gateIsStep, thread.hasHeldMessages {
            heldWaitForStep = false
            sendHeldMessages()
            return
        }
        heldWaitForStep = gateIsStep
        let onScreen = visible && foreground ? thread.conversationId : nil
        if onScreen != reportedOnScreen {
            reportedOnScreen = onScreen
            if let onScreen { onConversationOnScreen?(onScreen) }
        }
        onChange?()
        syncPollLoop()
        syncListLoop()
        syncRealtime()
        syncPushRegistration()
    }

    private func recomputeDerived() {
        state.locale = effectiveLocale
        guard let config = state.config, var thread = state.thread else {
            state.unreadCount = 0
            return
        }
        let continuous = config.continuousChat
        // No survey state without a resolve: a reopened conversation's next
        // resolve gets its own survey.
        if !thread.resolved && (thread.csatState == .submitted || thread.csatState == .failed) {
            thread.csatState = .idle
        }
        thread.inEndState = !continuous && (thread.endedLocally || (thread.resolved && !thread.continuesAfterResolve))
        let fresh = forceNew || (thread.messages.isEmpty && thread.conversationId == nil)
        thread.gate = PreChatGate.gate(.init(
            config: config,
            verified: state.identity.isVerified,
            contactExists: contactExists,
            fresh: fresh,
            emailKnown: thread.emailKnown,
            collected: collectedValues != nil,
            serverAsked: serverAskedGate,
            serverAskedEmail: serverAskedEmail
        ))
        let blocked = identityBlocked != nil
        thread.canSend = !thread.closed && !thread.inEndState && !thread.botThinking && !blocked
        thread.canAttach = config.featureFilePicker && thread.conversationId != nil && thread.canSend
            && !thread.uploads.contains { $0.phase == .uploading }
        thread.canEnd = !thread.closed && config.featureEndConversation && thread.conversationId != nil
            && !thread.resolved && !thread.endedLocally && !thread.inEndState && !thread.ending
        thread.hasAgentReply = serverAgentReplied
            ?? VisitorRules.localAgentReplied(thread.messages, conversationId: thread.conversationId)
        thread.csatDue = !thread.closed && config.csat.enabled && thread.conversationId != nil && thread.resolved
            && (thread.showCsat || thread.csatState == .submitted)
        thread.transcriptOffered = config.featureTranscriptEmail && thread.conversationId != nil && !thread.closed
            && (continuous ? (thread.resolved || config.persistentConversations) : thread.inEndState)
        let buttonsShow = thread.canSend
        thread.choicesMessageId = buttonsShow ? VisitorRules.choicesMessageId(thread.messages) : nil
        thread.fynnEndMessageId = buttonsShow && !thread.resolved ? VisitorRules.fynnEndMessageId(thread.messages) : nil
        state.thread = thread
        state.conversations = mergedConversations(thread: thread, continuous: continuous)
        state.unreadCount = unread(thread: thread, continuous: continuous)
    }

    /// The list with the current thread merged in (`conversation-list.ts`):
    /// its newest shown row, RESOLVED when resolved, unread 0 while on
    /// screen, a new conversation added once it shows a row. In continuous
    /// chat the list is only the live thread.
    private func mergedConversations(thread: ThreadState, continuous: Bool) -> [ConversationSummary] {
        var list = continuous ? [] : state.conversations
        guard let id = thread.conversationId else { return list }
        let last = thread.messages.last { message in
            message.role != .system && !message.isTyping && (message.hasText || !message.attachments.isEmpty)
        }
        if let index = list.firstIndex(where: { $0.id == id }) {
            var entry = list[index]
            if let last {
                entry.lastMessage = last
                entry.lastActivityAt = max(entry.lastActivityAt ?? last.createdAt, last.createdAt)
            }
            if thread.resolved { entry.status = .resolved } else if let status = thread.status { entry.status = status }
            entry.unread = currentUnread(thread: thread, continuous: continuous)
            list[index] = entry
        } else if let last {
            list.append(ConversationSummary(
                id: id, status: thread.resolved ? .resolved : (thread.status ?? .open),
                lastActivityAt: last.createdAt, resolvedAt: nil, createdAt: nil,
                lastMessage: last, unread: currentUnread(thread: thread, continuous: continuous)
            ))
        }
        return list.sorted { ($0.lastActivityAt ?? .distantPast) > ($1.lastActivityAt ?? .distantPast) }
    }

    /// Unread replies of the current conversation: none
    /// while its thread is on screen, else the visible team and bot replies
    /// newer than the local read marker (or, without one, newer than the
    /// visitor's own last message).
    private func currentUnread(thread: ThreadState, continuous: Bool) -> Int {
        guard !visible, let id = thread.conversationId else { return 0 }
        let ownLast = thread.messages.last { $0.role == .visitor }?.createdAt
        let mark = stored.lastReadAt ?? ownLast ?? .distantPast
        return thread.messages.filter { message in
            message.isVisibleReply && message.createdAt > mark
                && (continuous || message.conversationId == nil || message.conversationId == id)
        }.count
    }

    private func unread(thread: ThreadState, continuous: Bool) -> Int {
        let current = currentUnread(thread: thread, continuous: continuous)
        let others = continuous ? 0 : state.conversations
            .filter { $0.id != thread.conversationId }
            .reduce(0) { $0 + $1.unread }
        return current + others
    }
}

extension ConversationEngine.Dependencies {
    static var isDebugBuild: Bool {
        #if DEBUG
        return true
        #else
        return false
        #endif
    }
}
