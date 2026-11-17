import Foundation

/// `GET /api/widget/conversations`: the conversation to show on start
/// (spec 1.2).
struct RestoreResult: Sendable, Equatable {
    let conversationId: String?
    let status: ConversationStatus?
    let resolvedAt: Date?
    let unreadCount: Int
    let continuesAfterResolve: Bool
    let emailKnown: Bool
    /// The team closed the chat for this visitor.
    let closed: Bool

    /// Nil unless the answer names a conversation or says it has none.
    init?(json: JSONValue) {
        guard let id = json["conversationId"], id.isNull || id.stringValue != nil else { return nil }
        conversationId = json["conversationId"]?.text
        status = ConversationStatus.parse(json["status"]?.text)
        resolvedAt = ISODate.parse(json["resolvedAt"]?.stringValue)
        unreadCount = max(0, json["unreadCount"]?.intValue ?? 0)
        continuesAfterResolve = json["continuesAfterResolve"]?.isTrue ?? false
        emailKnown = json["emailKnown"]?.isTrue ?? false
        closed = json["closed"]?.isTrue ?? false
    }
}

/// `GET /api/widget/conversations?list=1` (spec 1.3).
struct ConversationListResult: Sendable, Equatable {
    let conversations: [ConversationSummary]
    let closed: Bool

    init?(json: JSONValue) {
        guard let list = ConversationSummary.parseList(json["conversations"]) else { return nil }
        conversations = list
        closed = json["closed"]?.isTrue ?? false
    }
}

/// `GET /api/widget/messages`: one poll of a conversation (spec 1.5).
struct PollResult: Sendable, Equatable {
    let messages: [Message]
    let resolved: Bool
    let continuesAfterResolve: Bool
    let showCsatSurvey: Bool
    let queuePosition: Int?
    let waiting: Bool
    /// Nil on an older server that does not send it.
    let hasAgentReply: Bool?
    /// Continuous chat only; nil when absent, so the caller keeps its list.
    let conversations: [ConversationSummary]?
    let closed: Bool

    /// Nil unless the answer carries its `messages` list.
    init?(json: JSONValue, conversationId: String) {
        guard json["messages"]?.arrayValue != nil else { return nil }
        messages = json["messages"]?.arrayValue?
            .filter { !VisitorRules.isHiddenRow($0) }
            .compactMap { Message.parse($0, conversationId: conversationId) } ?? []
        resolved = json["resolved"]?.isTrue ?? false
        continuesAfterResolve = json["continuesAfterResolve"]?.isTrue ?? false
        showCsatSurvey = json["showCsatSurvey"]?.isTrue ?? false
        queuePosition = json["queue"]?["position"]?.intValue
        waiting = json["waiting"]?.isTrue ?? false
        hasAgentReply = json["hasAgentReply"]?.boolValue
        conversations = ConversationSummary.parseList(json["conversations"])
        closed = json["closed"]?.isTrue ?? false
    }
}

/// `POST /api/widget/messages` (spec 1.4).
struct SendMessageResult: Sendable, Equatable {
    let messageId: String?
    let conversationId: String?
    let reopened: Bool
    let newConversation: Bool
    let botWillReply: Bool
    /// The visitor's bearer; on the first send the newly minted one.
    let contactIdentifier: String?
    let emailKnown: Bool
    let quarantined: Bool

    /// Nil unless the answer names the stored message (or says it was
    /// quarantined) and the visitor's bearer.
    init?(json: JSONValue) {
        let stored = json["messageId"]?.text != nil || json["quarantined"]?.isTrue == true
        guard stored, json["contactIdentifier"]?.text != nil else { return nil }
        messageId = json["messageId"]?.text
        conversationId = json["conversationId"]?.text
        reopened = json["reopened"]?.isTrue ?? false
        newConversation = json["newConversation"]?.isTrue ?? false
        botWillReply = json["botWillReply"]?.isTrue ?? false
        contactIdentifier = json["contactIdentifier"]?.text
        emailKnown = json["emailKnown"]?.isTrue ?? false
        quarantined = json["quarantined"]?.isTrue ?? false
    }
}

/// `POST /api/widget/attachments` (spec A1.1).
struct UploadResult: Sendable, Equatable {
    let messageId: String?
    let conversationId: String?
    let reopened: Bool
    let newConversation: Bool

    /// Nil unless the answer names the stored message, or says it was
    /// quarantined.
    init?(json: JSONValue) {
        guard json["messageId"]?.text != nil || json["quarantined"]?.isTrue == true else { return nil }
        messageId = json["messageId"]?.text
        conversationId = json["conversationId"]?.text
        reopened = json["reopened"]?.isTrue ?? false
        newConversation = json["newConversation"]?.isTrue ?? false
    }
}

/// `POST /api/widget/identity/verify` (spec 1.6).
struct VerifyResult: Sendable, Equatable {
    let contactIdentifier: String
    let name: String?
    let email: String?

    init?(json: JSONValue) {
        guard let bearer = json["contactIdentifier"]?.text else { return nil }
        contactIdentifier = bearer
        name = json["name"]?.text
        email = json["email"]?.text
    }
}

/// `POST /api/widget/conversations/{id}/resolved` (spec A1.7).
struct ResolvedResult: Sendable, Equatable {
    let alreadyResolved: Bool
    /// The resolve line the tap became.
    let lineId: String?
    let lineCreatedAt: Date?

    /// Nil unless the answer says `ok`.
    init?(json: JSONValue) {
        guard json["ok"]?.isTrue == true else { return nil }
        alreadyResolved = json["alreadyResolved"]?.isTrue ?? false
        lineId = json["line"]?["id"]?.text
        lineCreatedAt = ISODate.parse(json["line"]?["createdAt"]?.stringValue)
    }
}
