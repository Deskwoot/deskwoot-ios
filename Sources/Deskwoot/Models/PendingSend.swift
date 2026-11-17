import Foundation

/// A message the visitor sent that the thread does not hold as a server
/// row yet. It leaves the list once a row carries its `uuid` as
/// `clientAssignedUuid` (or, for "question resolved", the resolve line's
/// id), spec 4.10.
struct PendingSend: Sendable, Equatable, Identifiable {
    enum State: String, Sendable {
        /// On its way, retried on its own after a 5xx or no answer.
        case sending
        /// The server took it; its row has not arrived yet.
        case sent
        /// Not sent; the visitor can retry (same uuid) or discard it.
        case failed
    }

    /// Lower case UUID: the `Idempotency-Key` and `client_assigned_uuid` of
    /// every try, so the server stores the message once (spec 4.9).
    let uuid: String
    let text: String
    var state: State
    var error: SendFailure?
    let createdAt: Date
    /// The message it answers; every try sends it.
    let replyTo: MessageQuote?
    /// `team` for Fynn's team button (spec C2.3).
    let fynnAction: String?
    /// The visitor's tap on "question resolved", shown as their choice.
    let questionResolved: Bool
    /// The resolve line a "question resolved" tap became.
    var lineId: String?
    /// The conversation it was written in (nil until the first send created
    /// one): it shows only in that thread and goes only there (shared
    /// decision 3).
    var conversationId: String?
    /// The help center article the message was written from: it goes as
    /// the send's `context` and its card shows on the row.
    var helpArticle: HelpArticleRef?

    var id: String { uuid }
}

/// What became of a message the visitor sent. `send`
/// answers at once and never waits for the delivery.
enum SendOutcome: Sendable, Equatable {
    /// A pending row carries the text (`thread.pending`, this uuid); its
    /// state tells how the delivery goes.
    case queued(uuid: String)
    /// The text waits in `thread.heldMessages` for the step before the chat.
    case held
    /// Nothing was taken: the text stays with the caller.
    case refused(SendRefusal)
}

/// Why `send` took nothing.
enum SendRefusal: String, Sendable, Equatable {
    case empty
    /// The chat is closed for the visitor, or the conversation is over.
    case closed
    /// No session yet, or the identity check failed.
    case notReady
    /// Over the server's 20,000 characters.
    case tooLong
}

/// Why a message was not sent.
enum SendFailure: String, Sendable, Equatable {
    /// No answer, or a 5xx, for the whole retry budget (spec 4.9).
    case notSent = "not_sent"
    /// 429 from the message limits.
    case rateLimited = "rate_limited"
    /// 413 `message_too_long` (over 20,000 characters).
    case messageTooLong = "message_too_long"
    /// 429 `new_conversation_limit`.
    case newConversationLimit = "new_conversation_limit"
    /// 403 `monthly_conversation_limit`.
    case monthlyConversationLimit = "monthly_conversation_limit"
    /// 409: the conversation is resolved and takes no more messages.
    case conversationResolved = "conversation_resolved"
    /// Any other refusal.
    case rejected
}
