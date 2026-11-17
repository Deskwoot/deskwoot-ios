import Foundation

/// Who a row speaks for, by the web's role rule (spec 4.2, C1.1).
enum MessageRole: String, Sendable {
    /// INCOMING, and the visitor's own "question resolved" line.
    case visitor
    /// OUTGOING with `contentAttributes.bot_id`.
    case bot
    /// Any other OUTGOING: a person, an AI agent or the inbox itself.
    case agent
    /// ACTIVITY: a system line.
    case system
}

/// The wire's `messageType`. Anything else (TEMPLATE, missing) reads as
/// OUTGOING, which is what the web's role rule does with it (spec 15.1 #7).
enum MessageType: String, Sendable {
    case incoming = "INCOMING"
    case outgoing = "OUTGOING"
    case activity = "ACTIVITY"
}

/// The author of a row as the thread names it.
struct MessageSender: Sendable, Equatable {
    enum Kind: String, Sendable {
        case visitor
        case bot
        /// A team member the server names (`sender`).
        case agent
        /// An AI agent (`aiAgent`), shown with an AI badge.
        case aiAgent
        /// The inbox itself: an automatic message, a trigger, a row without
        /// a named sender.
        case business
        case system
    }

    /// A person's first name or the bot's name; nil where the business
    /// speaks or for the visitor.
    let name: String?
    let avatarUrl: String?
    let kind: Kind
}

/// The earlier message a row answers (`contentAttributes.reply_to`): the
/// quoted message's id and the start of its text, all the server sends.
struct MessageQuote: Sendable, Equatable {
    let messageId: String
    let text: String
}

/// Fynn's fixed buttons under his answer (`contentAttributes.fynnEnd`,
/// spec C2.3). Labels arrive in the visitor's language.
struct FynnEnd: Sendable, Equatable {
    /// "Question resolved"; nil under an answer that waits for the visitor.
    let resolved: String?
    let team: String?
    /// The team button's label while `config.available` is false.
    let teamAway: String?
}

/// A Fynn workflow's readback, drawn instead of the text (spec C2.5).
struct ReadbackList: Sendable, Equatable {
    struct Row: Sendable, Equatable {
        let label: String
        let value: String
    }

    let intro: String
    let rows: [Row]
    let ask: String
}

/// The bot's parcel tracking card (spec C2.6).
struct TrackingCard: Sendable, Equatable {
    enum Status: String, Sendable {
        case shipped
        case outForDelivery = "out_for_delivery"
    }

    /// Always an http or https URL.
    let url: String
    let status: Status?
    let carrier: String?
    let orderNumber: String?
    /// "YYYY-MM-DD", only a real date.
    let expectedDay: String?
}

/// The help center article a visitor's message was sent from
/// (`contentAttributes.hc_article`, spec C2.7).
struct HelpArticleRef: Sendable, Equatable {
    let url: String
    let title: String
}
