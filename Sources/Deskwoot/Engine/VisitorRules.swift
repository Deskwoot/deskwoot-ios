import Foundation

/// The web widget's rules about which rows a visitor sees and what a row
/// means for the bot's turn, the handover wait and the buttons. Pure
/// functions, shared by the poll and the push path so both agree.
enum VisitorRules {
    /// Activity kinds a visitor may see (spec 4.3, C1.2;
    /// `VISITOR_VISIBLE_ACTIVITY_KINDS`).
    static let visibleActivityKinds: Set<String> = [
        "agent_joined",
        "agent_left",
        "bot_handoff",
        "resolved",
        "continued_via_email",
        "resolved_by_contact",
        "auto_resolved",
        "reopened_by_customer",
        "reopened_by_agent",
    ]

    /// Private notes and bot tool traces. The server never sends them;
    /// the client drops any that slips through (spec C1.2).
    static func isHiddenRow(_ json: JSONValue) -> Bool {
        json["private"]?.isTrue == true || json["contentAttributes"]?["bot_internal"]?.isTrue == true
    }

    /// Whether a pushed ACTIVITY row may show: the poll's own rule, so a
    /// row never shows on the push that the next poll hides (spec C1.2).
    static func isVisibleActivity(_ json: JSONValue) -> Bool {
        guard json["messageType"]?.stringValue == MessageType.activity.rawValue else { return true }
        let content = json["content"]?.stringValue ?? ""
        if let kind = json["contentAttributes"]?["activityKind"]?.text {
            if kind == "status_changed" || kind == "resolved" { return isResolveLine(content) }
            return visibleActivityKinds.contains(kind)
        }
        let text = content.lowercased()
        if text.contains("auto-assigned") || text.contains("auto assigned") { return false }
        if text.hasPrefix("conversation assigned to") || text.contains("re-assigned") { return false }
        if text.hasPrefix("label ") || text.contains("status changed") { return false }
        return text.contains("joined the conversation")
            || text.hasPrefix("bot transferred the conversation")
            || text.contains("conversation resolved")
    }

    /// A resolve line starts with "Conversation resolved" (anchored, so a
    /// team called "Resolved Team" does not pass).
    static func isResolveLine(_ content: String?) -> Bool {
        (content ?? "").range(of: "^conversation resolved\\b", options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// A row that ends the bot's turn for the typing indicator: a finished
    /// reply from the bot or the team, or the bot's handoff line. Fynn's
    /// thanks with `replay_follows` ends nothing (spec 4.8).
    static func endsBotTurn(_ message: Message) -> Bool {
        if message.role == .system { return message.activityKind == "bot_handoff" }
        return message.role != .visitor && !message.isTyping && !message.replayFollows
    }

    /// A row that ends the wait after a handover: a team member's reply or
    /// join line (spec C2.9).
    static func endsHandoverWait(_ message: Message) -> Bool {
        if message.role == .system { return message.activityKind == "agent_joined" }
        return message.role == .agent && !message.isTyping && message.chatTriggerId == nil && !message.automated
    }

    /// The bot's newest reply whose choice buttons show: walking back, a
    /// system line is skipped, anything not from the bot ends the search
    /// (spec C2.2).
    static func choicesMessageId(_ messages: [Message]) -> String? {
        for message in messages.reversed() {
            if message.role == .system { continue }
            if message.role != .bot { return nil }
            if message.isTyping && !message.hasText { continue }
            if !message.buttons.isEmpty { return message.id }
        }
        return nil
    }

    private static let fixedButtonsEnd: Set<String> = [
        "bot_handoff", "agent_joined", "resolved", "auto_resolved", "resolved_by_contact",
    ]

    /// Fynn's newest answer whose fixed buttons show (spec C2.3).
    static func fynnEndMessageId(_ messages: [Message]) -> String? {
        for message in messages.reversed() {
            if message.role == .system {
                if let kind = message.activityKind, fixedButtonsEnd.contains(kind) { return nil }
                if message.activityKind == "status_changed" && isResolveLine(message.content) { return nil }
                continue
            }
            if message.role != .bot { return nil }
            if message.isTyping && !message.hasText { continue }
            if message.fynnEnd != nil { return message.id }
        }
        return nil
    }

    /// The local guess whether a person replied in `conversationId`: an
    /// agent row with text or files, not typing, not a trigger opener
    /// (spec C3.3; used when the poll does not say).
    static func localAgentReplied(_ messages: [Message], conversationId: String?) -> Bool {
        messages.contains { message in
            message.role == .agent && !message.isTyping && message.chatTriggerId == nil && !message.automated
                && (message.hasText || !message.attachments.isEmpty)
                && (conversationId == nil || message.conversationId == nil || message.conversationId == conversationId)
        }
    }
}
