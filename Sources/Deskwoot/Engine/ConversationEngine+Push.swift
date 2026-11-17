import CryptoKit
import Foundation

/// One step of the push queue.
enum PushJob: Sendable {
    /// This phone takes the replies of `bearer`'s visitor. `key` names the
    /// visitor generation, token, bearer and language it was made for.
    case register(key: String, bearer: String, token: String, locale: String?)
    /// This phone no longer takes the replies of a forgotten visitor
    /// (`recorded`: a removal of the store's list), or of the current one
    /// with a token the app took back (not recorded).
    case remove(bearer: String, token: String, recorded: Bool)
}

/// Push registration: the phone is registered whenever the app gave its
/// token and the server knows the visitor's bearer, again after every
/// bearer change (the first message of a new visitor, a verification, a
/// switch of user), after a token change and after a language change.
///
/// A visitor the device forgets (logout, another user, a refused identity,
/// a cookieless inbox) leaves a pending removal in the store before the
/// wipe, also while no token is known yet. Pending removals go out whenever
/// a token is known: at once, when the token arrives, at every start and at
/// every return to the foreground, until the server confirmed them.
///
/// Registrations and removals run one after the other in call order, so a
/// registration still on its way when its visitor ends is always followed
/// by that visitor's removal, and only a registration of the current
/// visitor is remembered as done. Failures are tried again later and are
/// never shown.
extension ConversationEngine {
    /// The app's token, hex, lower case. Nil (the app took its token back)
    /// removes the registration of the current visitor with the old token;
    /// not recorded in the store, since no later removal could name this
    /// phone without a token.
    func setPushToken(_ token: String?) {
        guard token != pushToken else { return }
        let old = pushToken
        pushToken = token
        pushFailedKey = nil
        guard token != nil else {
            pushRegisteredKey = nil
            if let old, let bearer = pushBearer, !stopped {
                enqueuePush(.remove(bearer: bearer, token: old, recorded: false))
            }
            return
        }
        syncPushRegistration()
        sendPendingRemovals()
    }

    /// The bearer to register: one the server knows (a stored, minted or
    /// verified one). A cookieless inbox registers too: its bearer lives in
    /// memory, the registration is the server's.
    var pushBearer: String? {
        guard contactExists, let bearer = realBearer, dormant == nil else { return nil }
        return bearer
    }

    /// The registration the current visitor needs, by visitor generation,
    /// token, bearer and language.
    var pushKey: String? {
        guard let token = pushToken, let bearer = pushBearer else { return nil }
        return "\(state.visitorGeneration)|\(token)|\(bearer)|\(state.locale ?? "")"
    }

    /// Also in the background: a new visitor who left the app before the
    /// answer that brought their bearer still gets the team's reply.
    func syncPushRegistration() {
        guard !stopped, let key = pushKey, let token = pushToken, let bearer = pushBearer else { return }
        guard key != pushRegisteredKey, key != pushFailedKey, !pushQueuedKeys.contains(key) else { return }
        pushQueuedKeys.insert(key)
        // A bearer in use again is no longer one that was removed.
        pushRemovalsDone.remove(bearer)
        enqueuePush(.register(key: key, bearer: bearer, token: token, locale: state.locale))
    }

    /// A visitor ends: their phone registration goes, when one was sent for
    /// them. The record is in the store before anything of theirs is
    /// deleted; a cookieless inbox keeps it in memory only.
    func forgetPushRegistration(of bearer: String) {
        guard pushSentBearers.contains(bearer) else { return }
        if cookieless {
            if !memoryRemovals.contains(bearer) { memoryRemovals.append(bearer) }
        } else {
            deps.store.recordRemoval(bearer)
        }
        pushRegisteredKey = nil
        pushRemovalsDone.remove(bearer)
        // Always a removal of its own, behind everything queued for this
        // bearer: a registration of the same bearer may be waiting.
        queueRemoval(bearer, again: true)
    }

    /// Sends every pending removal of the store (start, foreground, a token,
    /// after a wipe). The store answers after the writes queued before. A
    /// record of the bearer the current visitor uses again (the same user
    /// signed in again) is obsolete: it goes without a request.
    func sendPendingRemovals() {
        guard !stopped, let token = pushToken else { return }
        let store = deps.store
        Task { [weak self] in
            let pending = await store.pendingRemovals()
            guard let self, !self.stopped else { return }
            for bearer in pending + self.memoryRemovals {
                if bearer == self.realBearer, self.contactExists {
                    store.removalDone(bearer)
                    self.memoryRemovals.removeAll { $0 == bearer }
                    continue
                }
                self.queueRemoval(bearer, again: false)
            }
            // Records of other widget tokens this app had (a logout before
            // setup, a setup with another token since): sent too.
            let others = await store.pendingRemovalsOfOtherTokens()
            guard !self.stopped, !others.isEmpty else { return }
            let http = self.api.http
            for (widgetToken, bearers) in others.sorted(by: { $0.key < $1.key }) {
                let api = WidgetApi(http: http, widgetToken: widgetToken)
                for bearer in bearers {
                    let result = await api.removePushDevice(bearer: bearer, token: token)
                    guard !self.stopped else { return }
                    self.noteReachability(result)
                    if case .success = result { store.removalDone(bearer, widgetToken: widgetToken) }
                }
            }
        }
    }

    /// `again`: a new removal even when one is queued (a visitor ended once
    /// more); else only when none is queued or done in this process.
    private func queueRemoval(_ bearer: String, again: Bool) {
        guard !stopped, let token = pushToken else { return }
        if !again {
            guard pushQueuedRemovals[bearer, default: 0] == 0, !pushRemovalsDone.contains(bearer) else { return }
        }
        pushQueuedRemovals[bearer, default: 0] += 1
        enqueuePush(.remove(bearer: bearer, token: token, recorded: true))
    }

    private func enqueuePush(_ job: PushJob) {
        pushJobs.append(job)
        guard pushWorker == nil else { return }
        pushWorker = Task { [weak self] in
            while let job = self?.nextPushJob() {
                await self?.run(job)
            }
        }
    }

    /// The next job, or nil (and the worker ends) when the queue is empty.
    private func nextPushJob() -> PushJob? {
        guard !stopped, !pushJobs.isEmpty else {
            pushWorker = nil
            return nil
        }
        return pushJobs.removeFirst()
    }

    private func run(_ job: PushJob) async {
        let api = self.api
        switch job {
        case .register(let key, let bearer, let token, let locale):
            // A registration of a visitor who ended before it left is never
            // sent: nothing to remove later.
            guard key == pushKey else {
                pushQueuedKeys.remove(key)
                syncPushRegistration()
                return
            }
            // The flag is on disk before the request leaves: a crash
            // right after it still leaves the record the end needs.
            if !pushSentBearers.contains(bearer) {
                pushSentBearers.insert(bearer)
                if bearer == stored.bearer {
                    persistVisitor()
                    await deps.store.flush()
                }
            }
            let appId = deps.appId
            let readEnvironment = deps.pushEnvironment
            // The provisioning profile is read off the main thread, once.
            let environment = await Task.detached(priority: .utility) { readEnvironment() }.value
            let result = await api.registerPushDevice(bearer: bearer, token: token, appId: appId, environment: environment, locale: locale)
            noteReachability(result)
            pushQueuedKeys.remove(key)
            guard !stopped else { return }
            // Only a registration of the visitor who is current now counts:
            // one of a visitor who ended meanwhile is followed by its removal.
            let current = key == pushKey
            switch result {
            case .success:
                if current {
                    pushRegisteredKey = key
                    Log.debug("push: this phone takes the visitor's replies")
                }
            case .failure(let error):
                if current { pushFailedKey = key }
                Log.debug("push: registration refused (\(error.status)), tried again on the next start")
            case .networkFailure:
                if current { pushFailedKey = key }
            }
            // The bearer, the token or the language may have changed meanwhile.
            syncPushRegistration()
        case .remove(let bearer, let token, let recorded):
            let result = await api.removePushDevice(bearer: bearer, token: token)
            noteReachability(result)
            guard recorded else { return }
            pushQueuedRemovals[bearer, default: 1] -= 1
            let later = pushQueuedRemovals[bearer, default: 0]
            if later <= 0 { pushQueuedRemovals[bearer] = nil }
            if case .success = result, later <= 0 {
                memoryRemovals.removeAll { $0 == bearer }
                // A list the store read before this answer may still name it.
                // With a later removal of the same bearer queued, the record
                // stays for that one.
                pushRemovalsDone.insert(bearer)
                deps.store.removalDone(bearer)
            } else {
                Log.debug("push: a removal is tried again on the next start or foreground")
            }
        }
    }

    /// Stops the queue (logout keeps it; `stop` ends it). Pending removals
    /// stay in the store for the next start.
    func stopPushQueue() {
        pushWorker?.cancel()
        pushWorker = nil
        pushJobs = []
        pushQueuedKeys = []
        pushQueuedRemovals = [:]
        pushRemovalsDone = []
    }

    /// Whose a push of this inbox is, by its visitor key.
    func pushOwner(visitorKey: String?) -> PushOwner {
        guard localLoaded else { return .unknown }
        guard let key = visitorKey, !key.isEmpty else { return .forgotten }
        if let bearer = realBearer, VisitorKey.of(bearer) == key { return .current }
        // A bearer the same user's verification replaced in this process:
        // pushes still on their way carry its key.
        if rotatedKeys.contains(key) { return .current }
        if let sleeping = dormant, let bearer = sleeping.bearer, VisitorKey.of(bearer) == key {
            // The app named this very user: the stored identity is theirs
            // from that call on, and a tap waits for it without a time limit.
            return identifyNamesDormant ? .current : .dormant
        }
        return .forgotten
    }

    /// The last `identify` names the stored user who has not been taken
    /// back yet.
    var identifyNamesDormant: Bool {
        guard let named = commandPayload, named.isWellFormed, let sleeping = dormant else { return false }
        return named.trimmedIdentifier == sleeping.verifiedExternalId
    }

    /// A push for a visitor this device forgot: a pending removal of
    /// that bearer goes now.
    func forgottenPushArrived(visitorKey: String?) {
        guard let key = visitorKey, !stopped, pushToken != nil else { return }
        let store = deps.store
        Task { [weak self] in
            let pending = await store.pendingRemovals()
            guard let self, !self.stopped else { return }
            for bearer in pending + self.memoryRemovals where VisitorKey.of(bearer) == key {
                self.queueRemoval(bearer, again: false)
            }
        }
    }

    /// The thread of this conversation is on screen now (no banner for it).
    func isOnScreen(conversationId: String) -> Bool {
        visible && foreground && thread.conversationId == conversationId
    }
}

/// The key a push names its visitor with: the first 16 characters of
/// the lower case hex SHA-256 of the bearer's UTF-8 bytes. It names the
/// visitor without carrying the bearer.
enum VisitorKey {
    static func of(_ bearer: String) -> String {
        SHA256.hash(data: Data(bearer.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }
}

/// Who asked to open a conversation: the in app card (the current
/// visitor's) or a notification tap with its visitor key.
enum OpenRequest: Equatable, Sendable {
    case card
    case push(visitorKey: String?)
}

/// Whose a Deskwoot push of this inbox is.
enum PushOwner: Equatable, Sendable {
    /// The visitor of this session, under its bearer or one the same
    /// user's verification replaced in this process; also the stored user
    /// once `identify` named them.
    case current
    /// The stored verified user, while this launch has not named them.
    case dormant
    /// A visitor this device forgot, or a push without a visitor key.
    case forgotten
    /// The store was not read yet.
    case unknown
}

/// Which APNs the app's pushes go through (push contract, "iOS
/// environment"): sandbox in a simulator, which only ever gets tokens of
/// Apple's sandbox and carries no profile. On a device: sandbox when the
/// app's embedded provisioning profile says `aps-environment` =
/// `development`, else production; App Store and TestFlight builds carry no
/// readable development profile. The server corrects a wrong value by
/// itself, one refused try later. Read once, off the main thread, when the
/// first registration goes out.
enum PushEnvironment {
    static let current: String = {
        #if targetEnvironment(simulator)
        return "sandbox"
        #else
        let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision")
        return read(profile: url.flatMap { try? Data(contentsOf: $0) })
        #endif
    }()

    /// The environment a provisioning profile names. The profile is a CMS
    /// signed property list; the plist sits in it as plain text.
    static func read(profile: Data?) -> String {
        guard let profile,
              let start = profile.range(of: Data("<?xml".utf8)),
              let end = profile.range(of: Data("</plist>".utf8), in: start.lowerBound..<profile.endIndex)
        else { return "production" }
        let plist = profile.subdata(in: start.lowerBound..<end.upperBound)
        guard let object = try? PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any],
              let entitlements = object["Entitlements"] as? [String: Any],
              let environment = entitlements["aps-environment"] as? String
        else { return "production" }
        return environment == "development" ? "sandbox" : "production"
    }
}

/// What a Deskwoot push carries (push contract, "What arrives"): the
/// `deskwoot` object with the conversation, the widget token and the
/// message. A push is ours only when its widget token is the one given to
/// `setup`. Pure and free of any state: usable from any thread and in a
/// notification service extension.
struct PushPayload: Equatable, Sendable {
    /// The key of a Deskwoot push's own object in `userInfo`.
    static let key = "deskwoot"

    let conversationId: String
    let widgetToken: String
    let messageId: String?
    /// The visitor the push is for: `VisitorKey.of` the bearer the
    /// phone was registered with. Missing: a visitor this device forgot.
    let visitor: String?

    init?(userInfo: [AnyHashable: Any]) {
        guard let object = userInfo[Self.key] as? [String: Any],
              let conversationId = object["conversationId"] as? String, !conversationId.isEmpty,
              let widgetToken = object["widgetToken"] as? String, !widgetToken.isEmpty
        else { return nil }
        self.conversationId = conversationId
        self.widgetToken = widgetToken
        messageId = object["messageId"] as? String
        visitor = (object["visitor"] as? String).flatMap { $0.isEmpty ? nil : $0.lowercased() }
    }

    /// An APNs device token as the server wants it: hex, lower case.
    static func hex(_ deviceToken: Data) -> String {
        deviceToken.map { String(format: "%02x", $0) }.joined()
    }
}
