import Foundation

/// What the session paints before the network answers: the config, the
/// visitor's conversation list and the last thread. Raw server JSON, so
/// one parser reads both the network and the cache.
///
/// JSON shape (version 1):
/// ```
/// { "version": 1, "widgetToken": "T", "verifiedExternalId": "u_42" | null,
///   "config": { raw config },
///   "conversations": [ { id, status, lastActivityAt, resolvedAt, createdAt, unread, lastMessage } ],
///   "thread": { "conversationId": "C" | null, "status": "OPEN" | null,
///               "resolved": false, "continuesAfterResolve": false,
///               "messages": [ raw rows, the newest 200, no empty typing rows ],
///               "segments": [ { id, status, resolvedAt, createdAt, ... } ] } | null }
/// ```
struct CachedSession: Sendable, Equatable {
    static let version = 1
    static let maxMessages = 200

    var widgetToken: String
    var verifiedExternalId: String?
    var config: JSONValue?
    var conversations: [JSONValue]
    var thread: Thread?

    struct Thread: Sendable, Equatable {
        var conversationId: String?
        var status: String?
        var resolved: Bool
        var continuesAfterResolve: Bool
        var messages: [JSONValue]
        var segments: [JSONValue]
    }

    var json: JSONValue {
        var object: [String: JSONValue] = [
            "version": .number(Double(Self.version)),
            "widgetToken": .string(widgetToken),
            "verifiedExternalId": .optional(verifiedExternalId),
            "config": config ?? .null,
            "conversations": .array(conversations),
            "thread": .null,
        ]
        if let thread {
            object["thread"] = [
                "conversationId": .optional(thread.conversationId),
                "status": .optional(thread.status),
                "resolved": .bool(thread.resolved),
                "continuesAfterResolve": .bool(thread.continuesAfterResolve),
                "messages": .array(thread.messages),
                "segments": .array(thread.segments),
            ]
        }
        return .object(object)
    }

    init(widgetToken: String, verifiedExternalId: String?, config: JSONValue?, conversations: [JSONValue], thread: Thread?) {
        self.widgetToken = widgetToken
        self.verifiedExternalId = verifiedExternalId
        self.config = config
        self.conversations = conversations
        self.thread = thread
    }

    init?(json: JSONValue) {
        guard json["version"]?.intValue == Self.version, let token = json["widgetToken"]?.stringValue else { return nil }
        widgetToken = token
        verifiedExternalId = json["verifiedExternalId"]?.text
        config = json["config"]?.asObject
        conversations = json["conversations"]?.arrayValue ?? []
        if let raw = json["thread"], raw.objectValue != nil {
            thread = Thread(
                conversationId: raw["conversationId"]?.text,
                status: raw["status"]?.text,
                resolved: raw["resolved"]?.isTrue ?? false,
                continuesAfterResolve: raw["continuesAfterResolve"]?.isTrue ?? false,
                messages: raw["messages"]?.arrayValue ?? [],
                segments: raw["segments"]?.arrayValue ?? []
            )
        } else {
            thread = nil
        }
    }
}

/// The disk cache of one widget token. No call touches the disk on the
/// caller's thread: `load` reads on the cache's own queue, after every write
/// queued before it.
protocol DiskCache: AnyObject, Sendable {
    func load() async -> CachedSession?
    /// An unchanged snapshot is not written again.
    func save(_ snapshot: CachedSession)
    func clear()
}

/// A cache that lives as long as the process (tests).
final class InMemoryDiskCache: DiskCache, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: CachedSession?
    private var saves = 0

    init(_ snapshot: CachedSession? = nil) {
        stored = snapshot
    }

    /// What the cache holds right now.
    var snapshot: CachedSession? {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    var saveCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return saves
    }

    func load() async -> CachedSession? { snapshot }

    func save(_ snapshot: CachedSession) {
        lock.lock()
        defer { lock.unlock() }
        guard snapshot != stored else { return }
        stored = snapshot
        saves += 1
    }

    func clear() {
        lock.lock()
        stored = nil
        lock.unlock()
    }
}
