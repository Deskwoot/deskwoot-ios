import Foundation

/// What the SDK keeps about the visitor of one widget token. The host app's
/// language setting is not part of it: that lives in memory only.
struct StoredVisitor: Sendable, Equatable {
    /// The visitor's bearer (`contactIdentifier`): a secret. Only a bearer
    /// the server handed out is stored, never a placeholder (spec 2.2).
    var bearer: String?
    /// The host app's user id the bearer was verified for.
    var verifiedExternalId: String?
    /// When the visitor last had the thread on screen (spec 1.2 `lastReadAt`).
    var lastReadAt: Date?
    /// A cache only: the restore lookup decides the thread (spec 2.6).
    var lastConversationId: String?
    /// A push registration was sent for this bearer: only then does
    /// its end leave a removal record.
    var pushSent = false

    static let empty = StoredVisitor()
}

/// The visitor's secrets and markers for one widget token. Logout and a
/// change of the identified user clear all of it.
///
/// No call touches the disk on the caller's thread: `load` reads on the
/// store's own queue and `save` and `clear` are queued there in order, so a
/// `load` always sees the writes made before it.
///
/// Pending push removals: a bearer that leaves the store (cleared or
/// replaced by another one) and had a push registration sent is kept
/// in a list of bearers whose phone registration must still be removed,
/// in the same protected storage, until the server confirmed the removal,
/// at most 30 days. It survives a restart of the app; it is the only place
/// a forgotten bearer still exists and it is never printed. A bearer found
/// without its marker after a reinstall is deleted without a record.
protocol VisitorStore: AnyObject, Sendable {
    /// Nil: the store exists but cannot be read now (the device is locked
    /// and the file is protected). Nothing may be written then, and nothing
    /// is deleted.
    func load() async -> StoredVisitor?
    func save(_ visitor: StoredVisitor)
    /// Deletes everything; the stored bearer becomes a pending removal when
    /// a registration was sent for it, unless it is `keeping` (a visitor
    /// who stays in memory).
    func clear(keeping: String?)
    /// Adds a bearer the device forgets to the pending removals.
    func recordRemoval(_ bearer: String)
    /// The pending removals, oldest first; records older than 30 days go
    /// unsent.
    func pendingRemovals() async -> [String]
    /// The server confirmed the removal: the record goes.
    func removalDone(_ bearer: String)
    /// Returns once every write queued before has run.
    func flush() async
    /// Pending removals of the other widget tokens this app has stored data
    /// for, by widget token.
    func pendingRemovalsOfOtherTokens() async -> [String: [String]]
    /// The server confirmed a removal of another widget token.
    func removalDone(_ bearer: String, widgetToken: String)
}

extension VisitorStore {
    func clear() { clear(keeping: nil) }
}

/// The pending removals kept at most (the oldest goes first).
enum PushRemovals {
    static let limit = 8
    /// A record older than this is deleted unsent.
    static let maxAge: TimeInterval = 30 * 24 * 3600

    /// `list` with `bearer` added at its end, without repeats, capped.
    static func adding(_ bearer: String, to list: [String]) -> [String] {
        guard !list.contains(bearer) else { return list }
        return Array((list + [bearer]).suffix(limit))
    }
}

/// A store that forgets everything with the process (tests).
final class InMemoryVisitorStore: VisitorStore, @unchecked Sendable {
    private let lock = NSLock()
    private var visitor: StoredVisitor
    private var removals: [String]
    private var saves = 0
    /// Other widget tokens' pending removals.
    private var others: [String: [String]]

    init(_ visitor: StoredVisitor = .empty, removals: [String] = [], otherTokens: [String: [String]] = [:]) {
        self.visitor = visitor
        self.removals = removals
        self.others = otherTokens
    }

    var otherTokens: [String: [String]] {
        lock.lock()
        defer { lock.unlock() }
        return others
    }

    /// What the store holds right now.
    var current: StoredVisitor {
        lock.lock()
        defer { lock.unlock() }
        return visitor
    }

    /// The pending removals right now.
    var removalList: [String] {
        lock.lock()
        defer { lock.unlock() }
        return removals
    }

    var saveCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return saves
    }

    private var loads = 0

    var loadCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return loads
    }

    /// Tests: the store cannot be read, as on a locked device.
    var unavailable: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return isUnavailable
        }
        set {
            lock.lock()
            isUnavailable = newValue
            lock.unlock()
        }
    }

    private var isUnavailable = false

    func load() async -> StoredVisitor? { counted() }

    private func counted() -> StoredVisitor? {
        lock.lock()
        defer { lock.unlock() }
        loads += 1
        return isUnavailable ? nil : visitor
    }

    func save(_ visitor: StoredVisitor) {
        lock.lock()
        if let old = self.visitor.bearer, old != visitor.bearer, self.visitor.pushSent { removals = PushRemovals.adding(old, to: removals) }
        self.visitor = visitor
        saves += 1
        lock.unlock()
    }

    func clear(keeping: String?) {
        lock.lock()
        if let old = visitor.bearer, old != keeping, visitor.pushSent { removals = PushRemovals.adding(old, to: removals) }
        visitor = .empty
        lock.unlock()
    }

    func recordRemoval(_ bearer: String) {
        lock.lock()
        removals = PushRemovals.adding(bearer, to: removals)
        lock.unlock()
    }

    func pendingRemovals() async -> [String] { removalList }

    func removalDone(_ bearer: String) {
        lock.lock()
        removals.removeAll { $0 == bearer }
        lock.unlock()
    }

    func flush() async {}

    func pendingRemovalsOfOtherTokens() async -> [String: [String]] { otherTokens }

    func removalDone(_ bearer: String, widgetToken: String) {
        lock.lock()
        others[widgetToken]?.removeAll { $0 == bearer }
        if others[widgetToken]?.isEmpty == true { others[widgetToken] = nil }
        lock.unlock()
    }
}
