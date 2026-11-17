import Foundation

/// Who the visitor is: the stored identity, `identify`, logout and the
/// cookieless mode (spec 2).
extension ConversationEngine {
    // MARK: - What the device keeps

    /// Reads the store and the cache once, off the main thread.
    func ensureLocalLoaded() async {
        if localLoaded { return }
        if let localTask {
            await localTask.value
            return
        }
        let task = Task { [weak self] in _ = await self?.loadLocal() }
        localTask = task
        await task.value
    }

    private func loadLocal() async {
        let epoch = identityEpoch
        let read = await deps.store.load()
        let cached = await deps.cache.load()
        guard !stopped else { return }
        localLoaded = true
        // A logout while the disk was read: what was read is gone.
        guard epoch == identityEpoch, bearer == nil else { return }
        guard let loaded = read else {
            // Locked device: run as a new visitor in memory, write nothing,
            // and read again on the next refresh.
            storeUnavailable = true
            newPlaceholder()
            state.identity = .anonymousNew
            return
        }
        storeUnavailable = false
        let cache = cached?.widgetToken == widgetToken ? cached : nil
        // A registration was sent for the stored bearer in an earlier launch.
        if let saved = loaded.bearer, loaded.pushSent { pushSentBearers.insert(saved) }

        if let externalId = loaded.verifiedExternalId, loaded.bearer != nil {
            // Dormant until the app names its user: the session runs as a new
            // anonymous visitor in memory meanwhile.
            dormant = loaded
            dormantCache = cache?.verifiedExternalId == externalId ? cache : nil
            newPlaceholder()
            state.identity = .anonymousNew
            paint(cache, withThread: false)
        } else if let saved = loaded.bearer {
            stored = loaded
            bearer = saved
            bearerIsPlaceholder = false
            bearerFromStorage = true
            contactExists = true
            state.identity = .anonymousKnown
            paint(cache, withThread: cache?.verifiedExternalId == nil)
        } else {
            newPlaceholder()
            state.identity = .anonymousNew
            paint(cache, withThread: false)
        }
    }

    /// A fresh placeholder for a new visitor, kept in memory only.
    func newPlaceholder() {
        bearer = deps.ids.makeUUID()
        bearerIsPlaceholder = true
        bearerFromStorage = false
        confirmedBearer = nil
        contactExists = false
    }

    /// Cookieless inbox: nothing about the visitor is written,
    /// and anything stored earlier for the token goes. A stored anonymous
    /// visitor is not taken up (the web starts a new one): that visitor
    /// ends like at a logout. A user verified in this process stays, in
    /// memory. Back out of cookieless mode, a waiting write goes out.
    func applyStoragePolicy() {
        guard let config = state.config else { return }
        guard config.cookielessEnabled else {
            cookielessApplied = false
            if visitorDirty { persistVisitor() }
            return
        }
        guard !cookielessApplied else { return }
        cookielessApplied = true
        visitorDirty = false
        if bearerFromStorage && !state.identity.isVerified {
            wipeVisitor()
        } else {
            if dormant != nil { wipeDormant() }
            // The visitor in memory stays: their registration too.
            deleteStoredData(keeping: realBearer)
        }
        // The list is not read in this mode (as on the web).
        state.conversations = []
    }

    // MARK: - identify

    /// The host app names its user (spec 2.4).
    /// - The user whose identity is stored: it is used at once (instant
    ///   paint) and verified again in the background.
    /// - Another user than the stored or active one: the stored data goes
    ///   first, so nothing of the previous user ever shows under the new one.
    /// - No stored identity for the user: restores and sends wait for the
    ///   verification. A refusal continues anonymous; no answer shows the
    ///   failed state and never goes anonymous (a second contact would never
    ///   see the replies).
    func identify(_ user: DeskwootUser) async {
        guard let ticket = identifyTicket(for: user) else { return }
        await identify(user, ticket: ticket)
    }

    /// The ticket of an identify, or nil when it changes nothing (shared
    /// decision 8): the last command was this same payload and it is being
    /// verified right now, or it is verified and active. An ignored identify
    /// takes no ticket, so it never stops the one already running; any
    /// other identify or a logout in between makes it count again.
    func identifyTicket(for user: DeskwootUser) -> Int? {
        // A malformed user is ignored before anything else: it never stops
        // an identify that is still being verified.
        guard user.isWellFormed else {
            Log.error(Self.malformedUser)
            return nil
        }
        if user == commandPayload {
            if user == verifyingPayload { return nil }
            if user == verifiedPayload, state.identity.externalId == user.trimmedIdentifier,
               identityBlocked == nil, reverifyUser == nil { return nil }
        }
        let ticket = issueIdentityCommand(for: user)
        identifyRunning += 1
        // A verification still on its way is for an older command.
        identifySequence += 1
        endReplacedVisitor(by: user)
        return ticket
    }

    /// Another user than the active or the stored one: that user ends now,
    /// before the app's next call, so nothing of theirs is left for the
    /// next one (a text the app hands over right after this call stays).
    private func endReplacedVisitor(by user: DeskwootUser) {
        guard user.isWellFormed, !stopped else { return }
        let id = user.trimmedIdentifier
        if let active = state.identity.externalId, active != id {
            verifiedPayload = nil
            wipeVisitor()
            if state.config != nil { settlePhase() }
            commit()
        } else if let sleeping = dormant, sleeping.verifiedExternalId != id {
            wipeDormant()
            commit()
        }
    }

    /// Every `identify` and `logout` takes a ticket at the moment the app
    /// issues it, before any await. An identify whose ticket a later command
    /// replaced stops at its next step, so a logout issued after it always
    /// wins, even while the identify still waits for the disk or the server.
    @discardableResult
    func issueIdentityCommand(for user: DeskwootUser? = nil) -> Int {
        identityCommands += 1
        commandPayload = user
        return identityCommands
    }

    func identify(_ user: DeskwootUser, ticket: Int) async {
        defer {
            identifyRunning -= 1
            // A notification tap may wait for this identify (open on load).
            applyPendingOpen()
        }
        guard !stopped, ticket == identityCommands else { return }
        guard user.isWellFormed else {
            Log.error(Self.malformedUser)
            return
        }
        await ensureLocalLoaded()
        guard !stopped, ticket == identityCommands else { return }
        let id = user.trimmedIdentifier
        if user == verifiedPayload, state.identity.externalId == id, identityBlocked == nil, reverifyUser == nil { return }

        if let sleeping = dormant {
            if sleeping.verifiedExternalId == id {
                wakeDormant(sleeping)
                await afterIdentityChange()
                guard ticket == identityCommands else { return }
                await reverify(user)
                return
            }
            // Another user than the stored one, found once the store was read.
            wipeDormant()
        }
        if let bound = state.identity.externalId {
            if bound == id {
                // The same user with another payload: verify again, keep working.
                await reverify(user)
                return
            }
            // User A to user B: A goes first (spec 2.5).
            wipeVisitor()
            commit()
        }
        await firstVerify(user)
    }

    static let malformedUser = "identify ignored: identifier must be 1 to 128 characters and identifierHash 64 hex characters."

    /// The first verification of a user without a stored identity.
    private func firstVerify(_ user: DeskwootUser) async {
        identifySequence += 1
        let sequence = identifySequence
        identityBlocked = nil
        reverifyUser = nil
        let task = Task { [weak self] in
            guard let self else { return }
            self.verifyingPayload = user
            let outcome = await self.verifyNow(user)
            if self.verifyingPayload == user { self.verifyingPayload = nil }
            guard sequence == self.identifySequence, !self.stopped else { return }
            switch outcome {
            case .verified(let verified):
                self.verifiedPayload = user
                self.adoptVerified(externalId: user.trimmedIdentifier, bearer: verified)
            case .refused:
                // Continues anonymous, as the web does.
                self.verifiedPayload = nil
            case .noAnswer:
                self.identityBlocked = user
            }
            self.commit()
        }
        verifyTask = task
        await task.value
        if verifyTask == task { verifyTask = nil }
        guard sequence == identifySequence, !stopped else { return }
        if identityBlocked == nil {
            await afterIdentityChange()
        } else {
            settlePhase()
            commit()
        }
    }

    /// The active user verified again; the session keeps working meanwhile.
    /// A refusal resets to a new anonymous visitor and deletes the stored
    /// data; no answer keeps the identity and the next refresh tries again.
    func reverify(_ user: DeskwootUser) async {
        identifySequence += 1
        let sequence = identifySequence
        verifyingPayload = user
        let outcome = await verifyNow(user)
        if verifyingPayload == user { verifyingPayload = nil }
        guard sequence == identifySequence, !stopped, state.identity.externalId == user.trimmedIdentifier else { return }
        switch outcome {
        case .verified(let verified):
            verifiedPayload = user
            reverifyUser = nil
            if verified != bearer {
                // The same user under a new bearer: pushes that name the
                // bearer it replaces are still theirs.
                if let old = realBearer { rotatedKeys.insert(VisitorKey.of(old)) }
                adoptVerified(externalId: user.trimmedIdentifier, bearer: verified)
                await afterIdentityChange()
            }
        case .refused:
            verifiedPayload = nil
            reverifyUser = nil
            wipeVisitor()
            settlePhase()
            commit()
        case .noAnswer:
            reverifyUser = user
        }
    }

    enum VerifyOutcome {
        case verified(String)
        case refused
        case noAnswer
    }

    /// `POST /api/widget/identity/verify`. Only 400, 401 or 404 with the
    /// API's JSON body is a refusal, explained in the log; anything else
    /// (no answer, a firewall's 403 page, 408, 429, 5xx) is "no answer"
    /// and keeps a stored identity.
    func verifyNow(_ user: DeskwootUser) async -> VerifyOutcome {
        let answer = await api.verify(user: user.json)
        noteReachability(answer)
        switch answer {
        case .success(let answer):
            return .verified(answer.contactIdentifier)
        case .failure(let error) where [400, 401, 404].contains(error.status) && error.hasJSONBody:
            let reason = error.code ?? error.message ?? "no reason given"
            Log.error("Identity verification refused (\(error.status) \(reason)). identifierHash must be the hex HMAC-SHA256 of the identifier with the inbox's identity secret, made on your server.")
            return .refused
        case .failure(let error):
            Log.debug("identity verification got no usable answer (\(error.status)); trying again later")
            return .noAnswer
        case .networkFailure:
            return .noAnswer
        }
    }

    /// The stored identity of the user the app named, used at once.
    private func wakeDormant(_ sleeping: StoredVisitor) {
        guard let saved = sleeping.bearer, let externalId = sleeping.verifiedExternalId else { return }
        let cache = dormantCache
        // The anonymous visitor of the meantime had no bearer; its thread goes.
        identityEpoch += 1
        haltAll()
        restoredBearer = nil
        restoredConversationId = nil
        clearThread()
        updateThread { $0.pending = []; $0.uploads = []; $0.closed = false; $0.emailKnown = false }
        resetConversationMarkers()
        dormant = nil
        dormantCache = nil
        stored = sleeping
        bearer = saved
        bearerIsPlaceholder = false
        bearerFromStorage = true
        // A verified bearer counts as confirmed (spec 2.2).
        confirmedBearer = saved
        contactExists = true
        state.identity = .verified(externalId: externalId)
        collectedValues = nil
        paint(cache, withThread: cache?.verifiedExternalId == externalId)
        commit()
    }

    /// The server verified `externalId` with this bearer.
    func adoptVerified(externalId: String, bearer verified: String) {
        let sameIdentity = verified == bearer && state.identity.externalId == externalId
        if !sameIdentity, verified != bearer, let previous = realBearer, contactExists {
            // The visitor before (an anonymous one the server knew, also one
            // of a cookieless inbox that lives in memory only) is forgotten.
            forgetPushRegistration(of: previous)
        }
        if !sameIdentity {
            // Another contact: the local thread was someone else's (an
            // anonymous visitor's) and goes from view, not merged (spec 2.4).
            identityEpoch += 1
            restoredBearer = nil
            restoredConversationId = nil
            haltConversationWork()
            // Messages written while this verification (or an earlier try
            // of it that got no answer) ran go out as the verified user;
            // everything else was the previous visitor's.
            let blockedRows = rowsOfBlockedIdentityUser == externalId ? rowsOfBlockedIdentity : []
            let waiting = waitingForVerify.union(blockedRows)
            rowsOfBlockedIdentity = []
            rowsOfBlockedIdentityUser = nil
            let kept = (thread.pending + parkedPending).filter { waiting.contains($0.uuid) }.map { row -> PendingSend in
                var row = row
                row.conversationId = nil
                return row
            }
            clearThread()
            updateThread { thread in
                thread.pending = kept
                thread.uploads = []
                thread.closed = false
                thread.emailKnown = false
            }
            state.conversations = []
            parkedPending = []
            lastFailedSend = nil
            resetConversationMarkers()
            deps.cache.clear()
            stored = StoredVisitor()
        }
        bearer = verified
        bearerIsPlaceholder = false
        bearerFromStorage = false
        confirmedBearer = verified
        contactExists = true
        state.identity = .verified(externalId: externalId)
        collectedValues = nil
        serverAskedGate = false
        serverAskedEmail = false
        stored.bearer = verified
        stored.verifiedExternalId = externalId
        persistVisitor()
    }

    /// After an identity change: the restore (once the config is there),
    /// the list and a poll.
    func afterIdentityChange() async {
        let sequence = identifySequence
        if let startTask {
            await startTask.value
        } else if state.config == nil {
            await loadConfig(retrying: false)
        }
        guard sequence == identifySequence, !stopped else { return }
        if restoredBearer != realBearer {
            await restore()
            await refreshList()
        }
        guard sequence == identifySequence, !stopped else { return }
        state.visitorLoaded = true
        settlePhase()
        persistCache()
        commit()
        pollNow()
    }

    // MARK: - logout and the end of a visitor

    /// Logout (spec 2.5): no server call; forget the bearer, the verified
    /// id, the conversation, the read marker and the caches (a dormant
    /// identity's included), stop polling and realtime, and start over as a
    /// new visitor. The phone's registration of the visitor is removed (a
    /// pending removal in the store first). The app's language setting is
    /// not the visitor's data and stays.
    func logout() {
        issueIdentityCommand()
        identifySequence += 1
        verifiedPayload = nil
        pendingOpen = nil
        wipeVisitor()
        if state.config != nil { settlePhase() }
        commit()
    }

    /// The visitor in memory ends: logout, another user, a refused
    /// identity, a stored visitor a cookieless inbox does not take up. In
    /// this order: pending removals for their registration, a new visitor
    /// generation, a new anonymous visitor with nothing stored, then the
    /// UI's reset (synchronously, before the app's next call).
    func wipeVisitor() {
        if let bearer = realBearer { forgetPushRegistration(of: bearer) }
        if let bearer = dormant?.bearer { forgetPushRegistration(of: bearer) }
        state.visitorGeneration += 1
        resetIdentity()
        onVisitorEnded?(.shown)
    }

    /// A stored verified user who never showed in this process ends (another
    /// user named, an anonymous visitor's first send): their stored data and
    /// files go; the visitor in memory and on screen stays.
    func wipeDormant() {
        if let bearer = dormant?.bearer { forgetPushRegistration(of: bearer) }
        state.visitorGeneration += 1
        deleteStoredData(keeping: realBearer)
        onVisitorEnded?(.stored)
    }

    /// Back to a new anonymous visitor with nothing stored.
    private func resetIdentity() {
        identityEpoch += 1
        verifyTask?.cancel()
        verifyTask = nil
        haltAll()
        restoredBearer = nil
        restoredConversationId = nil
        deleteStoredData()
        stored = .empty
        visitorDirty = false
        newPlaceholder()
        state.identity = .anonymousNew
        state.conversations = []
        state.unreadCount = 0
        identityBlocked = nil
        reverifyUser = nil
        verifyingPayload = nil
        forceNew = false
        forceNewCarrier = nil
        collectedValues = nil
        collectedCarrier = nil
        serverAskedGate = false
        serverAskedEmail = false
        if state.config != nil { state.thread = ThreadState() } else { state.thread = nil }
        parkedPending = []
        waitingForVerify = []
        rowsOfBlockedIdentity = []
        rowsOfBlockedIdentityUser = nil
        ratedConversations = []
        transcriptsSent = []
        lastFailedSend = nil
        tappedUnconfirmed = nil
        refusedTap = nil
        tapWaitRanOut = nil
        leftFreshRows = [:]
        rotatedKeys = []
        resetConversationMarkers()
        // A new visitor: nothing of theirs to load.
        state.visitorLoaded = true
    }
}
