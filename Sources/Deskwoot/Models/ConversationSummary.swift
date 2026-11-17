import Foundation

/// A conversation's status as the visitor sees it (spec 3.1).
enum ConversationStatus: String, Sendable {
    case open = "OPEN"
    case pending = "PENDING"
    case snoozed = "SNOOZED"
    case resolved = "RESOLVED"

    /// Unknown values read as live: the visitor never sees SPAM.
    static func parse(_ text: String?) -> ConversationStatus? {
        guard let text, !text.isEmpty else { return nil }
        return ConversationStatus(rawValue: text.uppercased()) ?? .open
    }
}

/// One conversation of the visitor: a row of `?list=1` (spec 1.3), or, in
/// continuous chat, an entry of the poll's `conversations` used for the
/// dividers (spec 1.5).
struct ConversationSummary: Sendable, Equatable, Identifiable {
    let id: String
    var status: ConversationStatus
    var lastActivityAt: Date?
    var resolvedAt: Date?
    var createdAt: Date?
    var lastMessage: Message?
    /// Team replies the visitor has not seen (`floor` of a positive number,
    /// else 0, spec C3.4).
    var unread: Int

    static func parse(_ json: JSONValue) -> ConversationSummary? {
        guard let id = json["id"]?.text, let status = ConversationStatus.parse(json["status"]?.text) else { return nil }
        let lastMessage = json["lastMessage"].flatMap { Message.parse($0, conversationId: id) }
        let unread = json["unread"]?.intValue ?? 0
        return ConversationSummary(
            id: id,
            status: status,
            lastActivityAt: ISODate.parse(json["lastActivityAt"]?.stringValue) ?? lastMessage?.createdAt,
            resolvedAt: ISODate.parse(json["resolvedAt"]?.stringValue),
            createdAt: ISODate.parse(json["createdAt"]?.stringValue),
            lastMessage: lastMessage,
            unread: max(0, unread)
        )
    }

    static func parseList(_ json: JSONValue?) -> [ConversationSummary]? {
        json?.arrayValue?.compactMap(parse)
    }

    /// The same shape the server sends, for the disk cache.
    var json: JSONValue {
        .object([
            "id": .string(id),
            "status": .string(status.rawValue),
            "lastActivityAt": .date(lastActivityAt),
            "resolvedAt": .date(resolvedAt),
            "createdAt": .date(createdAt),
            "lastMessage": lastMessage?.raw ?? .null,
            "unread": .number(Double(unread)),
        ])
    }
}
