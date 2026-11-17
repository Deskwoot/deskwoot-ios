import Foundation

/// The conversation on screen, or the last one open: its rows and
/// everything the widget tracks around them.
///
/// The fields below `// Derived` are recomputed by the engine before every
/// change is published, so the UI reads them instead of re-deriving the
/// web widget's rules.
struct ThreadState: Sendable, Equatable {
    /// Nil for a fresh thread: the first message creates the conversation.
    var conversationId: String?
    var status: ConversationStatus?
    /// Server rows, merged from poll and push, ordered by `createdAt` then
    /// id (spec C1.3). Typing placeholders stay in; the UI draws them as
    /// the typing indicator, never as a bubble.
    var messages: [Message] = []
    var pending: [PendingSend] = []
    var uploads: [UploadState] = []
    /// Continuous chat: the visitor's earlier requests in this inbox, oldest
    /// first (the poll's `conversations`), for the "new conversation" and
    /// "closed" dividers.
    var segments: [ConversationSummary] = []

    /// The bot composes: the typing indicator, and the composer waits.
    var botThinking = false
    /// While the bot types: the tool it runs right now (`order`, `lookup`,
    /// ...), worded by the UI (spec C2.1).
    var botTool: String?
    /// A person types in the dashboard (realtime only, 6 s at most).
    var agentTyping = false
    /// 1 based place in the inbox queue while waiting for an agent.
    var queuePosition: Int?
    /// The visitor's agent left and the next one has not joined yet.
    var waitingForTeam = false
    var resolved = false
    /// The team closed the chat for this visitor: read only (spec C2.13).
    var closed = false
    /// A resolved chat a ticket still answers the visitor in: the composer
    /// stays (spec 3.6).
    var continuesAfterResolve = false
    /// The visitor ended it here (classic mode end state).
    var endedLocally = false
    /// The poll's `showCsatSurvey`.
    var showCsat = false
    var csatState: CsatState = .idle
    /// The server keeps an email for this visitor: the gate leaves the email
    /// question out (spec C4.4).
    var emailKnown = false
    /// Texts the visitor sent while a gate was due, in the order written;
    /// they go out once the gate is answered, into one conversation
    /// (spec C4.1).
    var heldMessages: [String] = []
    /// Pre chat fields the server said were missing (spec C4.6).
    var missingFields: [String] = []
    var transcriptState: TranscriptState = .idle
    var ending = false

    // Derived
    /// A human agent replied in this conversation (the poll's
    /// `hasAgentReply`, else a local guess, spec C3.3).
    var hasAgentReply = false
    /// The step before the first message (spec C4.1).
    var gate: ThreadGate = .none
    /// Classic mode end state: no composer; CSAT, transcript and "Start a
    /// new conversation" take its place (spec C2.12).
    var inEndState = false
    var canSend = false
    var canAttach = false
    var canEnd = false
    /// The rating card is due (spec A3.1).
    var csatDue = false
    var transcriptOffered = false
    /// The id of Fynn's newest answer whose fixed buttons show, if any.
    var fynnEndMessageId: String?
    /// The id of the bot's newest reply whose choice buttons show, if any.
    var choicesMessageId: String?

    var csatSubmitted: Bool { csatState == .submitted }
}

/// The step before a new visitor's first message (spec C4.1).
enum ThreadGate: Sendable, Equatable {
    case none
    /// The inbox's form, without its email questions when the server knows
    /// an email.
    case preChatForm(fields: [PreChatField])
    case emailCollect
}

enum CsatState: String, Sendable {
    case idle, sending, submitted, failed
}

enum TranscriptState: String, Sendable {
    case idle, sending, sent, failed
    /// The server keeps no email: ask for one and request again.
    case needsEmail
}
