import Foundation

/// A row of "Your conversations" (design 2.8).
struct ConversationRowModel: Sendable, Equatable, Identifiable {
    let id: String
    let name: String
    let face: Face
    let preview: String
    let time: String
    /// Replies the visitor has not seen in it.
    let unreadCount: Int
    var unread: Bool { unreadCount > 0 }
}

/// The thread's header (design 2.6).
struct HeaderModel: Sendable, Equatable {
    let name: String
    let face: Face
    let subline: String
    let online: Bool
}

/// The start page's contents (design 2.7).
struct StartModel: Sendable, Equatable {
    let businessName: String
    let logo: Face
    let welcomeTitle: String
    let welcomeTagline: String
    let faces: [Face]
    /// "Fynn answers right away." in bold, then the team's line.
    let teamLead: String
    let teamRest: String?
    /// The 2 newest conversations.
    let rows: [ConversationRowModel]
    /// "See all {n}" when there are more than 2.
    let seeAllCount: Int?
    let helpCenter: Bool
    let poweredBy: URL?
}

/// The inbox's look (`config.widgetDesign`, design 0): Klartext for anything else.
enum DesignKind: String, Sendable, Equatable {
    case klartext, empfang, direkt

    init(config: WidgetConfig?) {
        self = DesignKind(rawValue: config?.widgetDesign ?? "") ?? .klartext
    }
}

/// Direkt's greeting block at the top of the chat (design 2.10.13): the
/// open conversation banner in a fresh chat, the bot's or the business's
/// face, the welcome, the greeting, the team.
struct LeadItem: Sendable, Equatable {
    let banner: ConversationRowModel?
    let face: Face
    let title: String
    let text: String?
    let teamFaces: [Face]
    let teamLine: String
}

/// What the screens show, built from the session state by the web's rules
/// (`Messenger.tsx:1225-1300`).
struct ScreenModels {
    let config: WidgetConfig
    let strings: Strings
    let people: People

    init(config: WidgetConfig, strings: Strings) {
        self.config = config
        self.strings = strings
        people = People(config: config, fallbackName: strings(.support))
    }

    /// `replyMinutes`, `replyHours`, `replyDay`; nil for an unknown reply time.
    var replyKey: L? {
        switch config.replyTime {
        case "in_a_few_minutes": return .replyMinutes
        case "in_a_few_hours": return .replyHours
        case "in_a_day": return .replyDay
        default: return nil
        }
    }

    private var teamKey: L {
        switch replyKey {
        case .replyHours?: return .teamHours
        case .replyDay?: return .teamDay
        default: return .teamMinutes
        }
    }

    /// "{bot} answers right away." with a bot.
    var botAnswers: String? {
        people.botActive ? strings(.botAnswersNow, people.botName ?? people.businessName) : nil
    }

    /// The team line: lead and rest (start page), or one line (ask cards).
    var teamLine: (lead: String, rest: String?) {
        if let botAnswers { return (botAnswers, strings(teamKey)) }
        return (strings(replyKey ?? .replyMinutes), nil)
    }

    var replyLine: String {
        let line = teamLine
        guard let rest = line.rest else { return line.lead }
        return strings.twoSentences(strings.sentence(line.lead), strings.sentence(rest))
    }

    /// The help's ask button: "Ask Fynn" with a bot, else "Write to us".
    var askButton: String {
        people.botActive ? strings(.askName, people.botName ?? people.businessName) : strings(.writeToUs)
    }

    var poweredBy: URL? {
        guard config.showBranding else { return nil }
        let link = config.poweredByUrl ?? ""
        return URL(string: link.hasPrefix("https://deskwoot.com/") ? link : "https://deskwoot.com/")
    }

    func row(_ entry: ConversationSummary, formatting: DateFormatting, now: Date) -> ConversationRowModel {
        let last = entry.lastMessage
        let author = last.flatMap { $0.role != .visitor ? people.author(of: $0) : nil } ?? people.firstAnswerer
        let text = last.map { MessageText.preview($0, strings: strings) } ?? ""
        let preview = last?.role == .visitor ? strings(.youSaid, text) : text
        return ConversationRowModel(
            id: entry.id,
            name: author.name,
            face: author.face,
            preview: preview,
            time: formatting.listTime(entry.lastActivityAt ?? last?.createdAt, now: now),
            unreadCount: max(0, entry.unread)
        )
    }

    func start(conversations: [ConversationSummary], formatting: DateFormatting, now: Date) -> StartModel {
        let line = teamLine
        let rows = conversations.prefix(2).map { row($0, formatting: formatting, now: now) }
        return StartModel(
            businessName: people.businessName,
            logo: people.businessLogo,
            welcomeTitle: config.welcomeTitle,
            welcomeTagline: config.welcomeTagline,
            faces: people.startFaces(),
            teamLead: line.lead,
            teamRest: line.rest,
            rows: Array(rows),
            seeAllCount: conversations.count > 2 ? conversations.count : nil,
            helpCenter: config.helpCenterEnabled,
            poweredBy: poweredBy
        )
    }

    /// The thread header: who answers now, and what they do.
    func header(thread: ThreadState) -> HeaderModel {
        let person = people.headerAuthor(thread.messages)
        let sub: String
        var online = false
        if thread.waitingForTeam && !thread.resolved {
            sub = strings(.connecting)
        } else if person.role == .person && thread.inEndState {
            sub = people.businessName
        } else if person.role == .person {
            sub = "\(people.businessName) · \(strings(.inTheChat))"
            online = config.available
        } else if person.role == .bot {
            sub = "\(strings(.aiAssistant)) · \(strings(.answersRightAway))"
        } else {
            let key = thread.hasAgentReply ? nil : replyKey
            sub = key.map { strings($0) } ?? (config.available ? strings(.online) : strings(.away))
            online = config.available
        }
        return HeaderModel(name: person.name, face: person.face, subline: sub, online: online)
    }

    /// Direkt's chat header (design 2.18 `g-head`): the business, and a
    /// sub line that names the person in the chat or says the bot answers
    /// at once (with the online dot for the bot too).
    func direktHeader(thread: ThreadState) -> HeaderModel {
        let person = people.headerAuthor(thread.messages)
        let base = header(thread: thread)
        var sub = base.subline
        var online = base.online
        if !(thread.waitingForTeam && !thread.resolved) && !(person.role == .person && thread.inEndState) {
            if person.role == .person {
                sub = strings(.isInTheChat, person.name)
            } else if person.role == .bot {
                sub = strings.withoutFullStop(strings(.botAnswersNow, person.name))
                online = true
            }
        }
        return HeaderModel(name: people.businessName, face: people.businessLogo, subline: sub, online: online)
    }

    /// A thread without a conversation and without a word of the visitor.
    static func isFresh(_ thread: ThreadState) -> Bool {
        thread.conversationId == nil && !thread.messages.contains { $0.role == .visitor } && thread.pending.isEmpty
    }

    /// Direkt's greeting block. The banner offers the newest conversation
    /// that still runs while the chat is a fresh one.
    func lead(thread: ThreadState, conversations: [ConversationSummary], formatting: DateFormatting, now: Date) -> LeadItem {
        var banner: ConversationRowModel?
        if Self.isFresh(thread), let open = conversations.first(where: { $0.status != .resolved && $0.lastMessage != nil }) {
            banner = row(open, formatting: formatting, now: now)
        }
        let greeting = (config.greeting ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let tagline = config.welcomeTagline.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = greeting.isEmpty ? tagline : greeting
        let line = teamLine
        return LeadItem(
            banner: banner,
            face: people.firstAnswerer.face,
            title: config.welcomeTitle,
            text: text.isEmpty ? nil : text,
            teamFaces: people.startFaces(includeBot: false),
            teamLine: line.rest ?? line.lead
        )
    }

    /// Direkt's badge: the other conversations with an unread reply.
    static func unreadElsewhere(_ list: [ConversationSummary], current: String?) -> Int {
        list.filter { $0.unread > 0 && $0.id != current }.count
    }

    /// Empfang's hero: the team first, the bot's face last (`Empfang.tsx:42-43`).
    func heroFaces() -> [Face] {
        let faces = people.startFaces()
        let bot = faces.filter { if case .fynn = $0 { return true } else { return false } }
        return faces.filter { if case .fynn = $0 { return false } else { return true } } + bot
    }

    /// The word Direkt's tray looks articles up for while the visitor types
    /// (`trayQuery`, help-data.ts): the last word with at least 4 letters or
    /// digits, without its punctuation. Empty when there is none.
    static func trayQuery(_ text: String) -> String {
        let words = text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        let long = words.filter { word in word.unicodeScalars.filter { CharacterSet.letters.contains($0) || CharacterSet.decimalDigits.contains($0) }.count >= 4 }
        guard let last = long.last else { return "" }
        return String(String.UnicodeScalarView(last.unicodeScalars.filter { CharacterSet.letters.contains($0) || CharacterSet.decimalDigits.contains($0) || $0 == "-" }))
    }

    /// The conversation a "present conversation" opens: the newest one that
    /// is not resolved.
    static func runningConversation(_ list: [ConversationSummary]) -> ConversationSummary? {
        list.first { $0.status != .resolved }
    }
}
