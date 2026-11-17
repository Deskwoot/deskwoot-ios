import Foundation

/// One row of a conversation as the poll, the conversation list and the
/// realtime push send it (one serializer feeds all three, spec 4.1), read
/// the way the web widget reads it (`mapServerMessageToWidget`).
struct Message: Sendable, Equatable, Identifiable {
    /// The server's row as it came, for the disk cache.
    let raw: JSONValue

    let id: String
    let conversationId: String?
    let type: MessageType
    let role: MessageRole
    /// The text; nil for a file without text and for the visitor's own
    /// "question resolved" line, `""` for the bot's typing placeholder.
    let content: String?
    /// `TEXT` or `HTML` in practice; unknown values read as `TEXT`.
    let contentType: String
    /// Server time; the sort key. Epoch 0 when the server sent none.
    let createdAt: Date
    let sender: MessageSender
    let attachments: [Attachment]

    // contentAttributes (spec 4.4)
    let isTyping: Bool
    let botId: String?
    /// The tool Fynn runs right now, only on his typing placeholder.
    let botTool: String?
    /// Fynn's thanks after collecting a field; the answer still follows.
    let replayFollows: Bool
    let clientAssignedUuid: String?
    /// Fynn's choice buttons, at most 5 (spec C2.2).
    let buttons: [String]
    let fynnEnd: FynnEnd?
    let readback: ReadbackList?
    let trackingCard: TrackingCard?
    let activityKind: String?
    let agentName: String?
    /// `assigned`, `queued` or `waiting` on a `bot_handoff` line.
    let handoff: String?
    let activityEmail: String?
    /// An OUTGOING row the server wrote on its own (out of office reply).
    let automated: Bool
    let replyTo: MessageQuote?
    let helpArticle: HelpArticleRef?
    let chatTriggerId: String?
    /// The visitor's own "question resolved" tap (spec C1.1).
    let questionResolved: Bool
    /// A push too large for realtime: never painted, the poll reads it.
    let contentOmitted: Bool

    var hasText: Bool {
        !(content ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// A reply from the team or the bot with something to show, the kind
    /// that counts as unread.
    var isVisibleReply: Bool {
        (role == .agent || role == .bot) && !isTyping && (hasText || !attachments.isEmpty)
    }

    static let maxButtons = 5
    static let maxReadbackRows = 50

    /// Reads one row; nil for anything without an id. `conversationId`
    /// fills a push that left its own out (spec 4.1).
    static func parse(_ json: JSONValue, conversationId fallback: String? = nil) -> Message? {
        guard json.objectValue != nil, let id = json["id"]?.text else { return nil }
        let attrs = json["contentAttributes"] ?? .null
        let type: MessageType = json["messageType"]?.stringValue.flatMap(MessageType.init(rawValue:)) ?? .outgoing
        let botId = attrs["bot_id"]?.text
        let activityKind = attrs["activityKind"]?.text
        let questionResolved = type == .activity && activityKind == "resolved_by_contact"
            && attrs["source"]?.stringValue == "fynn_resolved"

        let role: MessageRole
        if questionResolved || type == .incoming {
            role = .visitor
        } else if type == .activity {
            role = .system
        } else {
            role = botId != nil ? .bot : .agent
        }

        let isTyping = attrs["isTyping"]?.isTrue ?? false
        let outgoing = type == .outgoing
        let senderJSON = outgoing ? json["sender"] : nil
        let senderName = senderJSON?["name"]?.text
        let aiAgent = outgoing ? json["aiAgent"]?.text : nil
        let automated = outgoing && activityKind != nil

        let sender: MessageSender
        switch role {
        case .visitor:
            sender = MessageSender(name: nil, avatarUrl: nil, kind: .visitor)
        case .system:
            sender = MessageSender(name: nil, avatarUrl: nil, kind: .system)
        case .bot:
            sender = MessageSender(name: senderName, avatarUrl: senderJSON?["avatarUrl"]?.text, kind: .bot)
        case .agent:
            if let aiAgent {
                sender = MessageSender(name: aiAgent, avatarUrl: nil, kind: .aiAgent)
            } else if let senderName, !automated {
                sender = MessageSender(name: senderName, avatarUrl: senderJSON?["avatarUrl"]?.text, kind: .agent)
            } else {
                sender = MessageSender(name: nil, avatarUrl: nil, kind: .business)
            }
        }

        return Message(
            raw: json,
            id: id,
            conversationId: json["conversationId"]?.text ?? fallback,
            type: type,
            role: role,
            content: questionResolved ? nil : json["content"]?.stringValue,
            contentType: json["contentType"]?.stringValue?.uppercased() == "HTML" ? "HTML" : "TEXT",
            createdAt: ISODate.parse(json["createdAt"]?.stringValue) ?? Date(timeIntervalSince1970: 0),
            sender: sender,
            attachments: json["attachments"]?.arrayValue?.compactMap(Attachment.parse) ?? [],
            isTyping: isTyping,
            botId: botId,
            botTool: isTyping ? attrs["bot_tool"]?.text : nil,
            replayFollows: attrs["replay_follows"]?.isTrue ?? false,
            clientAssignedUuid: attrs["clientAssignedUuid"]?.text,
            buttons: outgoing ? parseButtons(attrs["buttons"]) : [],
            fynnEnd: outgoing && botId != nil ? parseFynnEnd(attrs["fynnEnd"]) : nil,
            readback: outgoing && botId != nil ? parseReadback(attrs["fynnReadback"]) : nil,
            trackingCard: outgoing ? parseTrackingCard(attrs["trackingCard"]) : nil,
            activityKind: type == .activity || automated ? activityKind : nil,
            agentName: type == .activity ? attrs["agentName"]?.text : nil,
            handoff: type == .activity ? attrs["handoff"]?.stringValue.flatMap { ["assigned", "queued", "waiting"].contains($0) ? $0 : nil } : nil,
            activityEmail: type == .activity ? attrs["email"]?.text : nil,
            automated: automated,
            replyTo: type == .activity ? nil : parseQuote(attrs["reply_to"]),
            helpArticle: type == .incoming ? parseHelpArticle(attrs["hc_article"]) : nil,
            chatTriggerId: attrs["chatTrigger"]?["id"]?.stringValue,
            questionResolved: questionResolved,
            contentOmitted: json["contentOmitted"]?.isTrue ?? false
        )
    }

    // MARK: - contentAttributes parts

    private static func parseButtons(_ json: JSONValue?) -> [String] {
        guard let list = json?.arrayValue else { return [] }
        return Array(list.compactMap { $0["label"]?.text }.prefix(maxButtons))
    }

    private static func parseFynnEnd(_ json: JSONValue?) -> FynnEnd? {
        guard let json, json.objectValue != nil else { return nil }
        let end = FynnEnd(resolved: json["resolved"]?.text, team: json["team"]?.text, teamAway: json["teamAway"]?.text)
        return end.resolved != nil || end.team != nil || end.teamAway != nil ? end : nil
    }

    /// Any malformed part drops the whole list; the row then shows its text.
    private static func parseReadback(_ json: JSONValue?) -> ReadbackList? {
        guard let intro = json?["intro"]?.stringValue, let ask = json?["ask"]?.stringValue,
              let rows = json?["rows"]?.arrayValue, rows.count <= maxReadbackRows
        else { return nil }
        var parsed: [ReadbackList.Row] = []
        for row in rows {
            guard let label = row["label"]?.stringValue, let value = row["value"]?.text else { return nil }
            parsed.append(.init(label: label.trimmingCharacters(in: .whitespacesAndNewlines), value: value))
        }
        return ReadbackList(
            intro: intro.trimmingCharacters(in: .whitespacesAndNewlines),
            rows: parsed,
            ask: ask.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    private static func parseTrackingCard(_ json: JSONValue?) -> TrackingCard? {
        guard let json, let link = json["trackingUrl"]?.text, let url = URL(string: link),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              url.host?.isEmpty == false
        else { return nil }
        let status: TrackingCard.Status?
        switch json["status"]?.text?.lowercased()
            .replacingOccurrences(of: "[\\s-]+", with: "_", options: .regularExpression)
        {
        case "out_for_delivery": status = .outForDelivery
        case "shipped", "in_transit", "fulfilled": status = .shipped
        default: status = nil
        }
        return TrackingCard(
            url: link,
            status: status,
            carrier: json["carrier"]?.text,
            orderNumber: json["orderNumber"]?.text,
            expectedDay: expectedDay(json["estimatedDelivery"]?.text)
        )
    }

    /// "2026-10-27", also from a full timestamp; only a real calendar day.
    private static func expectedDay(_ text: String?) -> String? {
        guard let text, text.count >= 10 else { return nil }
        let day = String(text.prefix(10))
        let rest = text.dropFirst(10)
        guard rest.isEmpty || rest.hasPrefix("T") else { return nil }
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, day.range(of: "^\\d{4}-\\d{2}-\\d{2}$", options: .regularExpression) != nil else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? calendar.timeZone
        let components = DateComponents(year: parts[0], month: parts[1], day: parts[2])
        guard let date = calendar.date(from: components) else { return nil }
        let back = calendar.dateComponents([.year, .month, .day], from: date)
        return back.year == parts[0] && back.month == parts[1] && back.day == parts[2] ? day : nil
    }

    private static func parseQuote(_ json: JSONValue?) -> MessageQuote? {
        guard let id = json?["message_id"]?.text else { return nil }
        return MessageQuote(messageId: id, text: json?["text"]?.stringValue ?? "")
    }

    private static func parseHelpArticle(_ json: JSONValue?) -> HelpArticleRef? {
        guard let link = json?["url"]?.text, let title = json?["title"]?.text, title.count <= 300,
              let scheme = URL(string: link)?.scheme?.lowercased(), scheme == "http" || scheme == "https"
        else { return nil }
        return HelpArticleRef(url: link, title: title)
    }
}
