import Foundation
@testable import Deskwoot

/// Server answers for the tests, shaped like the spec says.
enum Fixtures {
    static let widgetToken = "wt_test"
    static let bearer = "wb_" + String(repeating: "a", count: 43)
    static let otherBearer = "wb_" + String(repeating: "b", count: 43)
    static let hash = String(repeating: "ab", count: 32)

    /// A config with no gate, no bot, files, end, transcript and CSAT on.
    static func config(_ overrides: [String: JSONValue] = [:]) -> JSONValue {
        var object: [String: JSONValue] = [
            "businessName": "Acme",
            "inboxName": "Support",
            "brandColor": "#112233",
            "widgetLocale": "auto",
            "replyTime": "in_a_few_minutes",
            "greeting": "Hi there",
            "preChatFormEnabled": false,
            "preChatFormFields": ["fields": []],
            "letBotCollectPreChatFields": false,
            "emailCollectEnabled": false,
            "available": true,
            "featureFilePicker": true,
            "featureEndConversation": true,
            "featureTranscriptEmail": true,
            "allowedFileTypes": ["image/*", "application/pdf"],
            "maxUploadBytes": 5_242_880,
            "continuousChat": false,
            "persistentConversations": false,
            "csat": ["enabled": true, "ratingStyle": "STARS", "promptText": nil],
            "bot": ["enabled": false, "mode": "SUPPORT", "agentBotId": nil, "name": nil, "avatarUrl": nil],
        ]
        for (key, value) in overrides { object[key] = value }
        return .object(object)
    }

    static let botOn: [String: JSONValue] = [
        "bot": ["enabled": true, "mode": "SUPPORT", "agentBotId": "bot1", "name": "Fynn", "avatarUrl": nil],
    ]

    static func date(_ seconds: TimeInterval) -> String {
        ISODate.format(Date(timeIntervalSince1970: 1_800_000_000 + seconds))
    }

    /// One message row as poll and push send it.
    static func row(
        _ id: String,
        _ type: String = "OUTGOING",
        content: JSONValue = "Hello",
        at seconds: TimeInterval = 0,
        conversationId: String = "c1",
        attrs: [String: JSONValue]? = nil,
        sender: JSONValue? = nil,
        attachments: [JSONValue]? = nil
    ) -> JSONValue {
        var object: [String: JSONValue] = [
            "id": .string(id),
            "conversationId": .string(conversationId),
            "messageType": .string(type),
            "content": content,
            "contentType": "TEXT",
            "createdAt": .string(date(seconds)),
            "contentAttributes": attrs.map { .object($0) } ?? .null,
            "attachments": .array(attachments ?? []),
        ]
        if let sender { object["sender"] = sender }
        return .object(object)
    }

    static func visitorRow(_ id: String, uuid: String, content: String = "Hello", at seconds: TimeInterval = 0, conversationId: String = "c1") -> JSONValue {
        row(id, "INCOMING", content: .string(content), at: seconds, conversationId: conversationId, attrs: ["clientAssignedUuid": .string(uuid)])
    }

    static func agentRow(_ id: String, content: String = "Hi, Mia here", at seconds: TimeInterval = 0, conversationId: String = "c1") -> JSONValue {
        row(id, content: .string(content), at: seconds, conversationId: conversationId, sender: ["name": "Mia", "avatarUrl": nil])
    }

    static func botTyping(_ id: String, at seconds: TimeInterval = 0, tool: String? = nil) -> JSONValue {
        var attrs: [String: JSONValue] = ["bot_id": "bot1", "isTyping": true, "ai_generated": false]
        if let tool { attrs["bot_tool"] = .string(tool) }
        return row(id, content: "", at: seconds, attrs: attrs)
    }

    static func botReply(_ id: String, content: String = "Your order ships today.", at seconds: TimeInterval = 0, extra: [String: JSONValue] = [:]) -> JSONValue {
        var attrs: [String: JSONValue] = ["bot_id": "bot1"]
        for (key, value) in extra { attrs[key] = value }
        return row(id, content: .string(content), at: seconds, attrs: attrs, sender: ["name": "Fynn", "avatarUrl": nil])
    }

    static func poll(_ rows: [JSONValue], extra: [String: JSONValue] = [:]) -> JSONValue {
        var object: [String: JSONValue] = [
            "messages": .array(rows),
            "conversationId": "c1",
            "resolved": false,
            "showCsatSurvey": false,
            "queue": nil,
            "waiting": false,
            "hasAgentReply": false,
        ]
        for (key, value) in extra { object[key] = value }
        return .object(object)
    }

    static func sendAnswer(
        conversationId: String = "c1",
        bearer: String = Fixtures.bearer,
        botWillReply: Bool = false,
        reopened: Bool = false,
        emailKnown: Bool = false
    ) -> JSONValue {
        var object: [String: JSONValue] = [
            "messageId": "m1",
            "conversationId": .string(conversationId),
            "reopened": .bool(reopened),
            "newConversation": true,
            "botWillReply": .bool(botWillReply),
            "contactIdentifier": .string(bearer),
        ]
        if emailKnown { object["emailKnown"] = true }
        return .object(object)
    }
}
