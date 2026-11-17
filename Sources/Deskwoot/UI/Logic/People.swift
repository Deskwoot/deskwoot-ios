import Foundation

/// A face beside a message, in a header or on the start page (design 2.3).
enum Face: Sendable, Equatable, Hashable {
    /// A team member's photo (a person glyph on the initials colors when it fails).
    case photo(url: String, initials: String)
    case initials(String)
    /// The bot: its picture, else Fynn's mark on the brand fill.
    case fynn(url: String?)
    /// An AI agent: the robot on the brand gradient.
    case robot
    /// The business: its logo, else its first letter on the brand fill (a rounded square).
    case logo(url: String?, letter: String)

    var imageURL: String? {
        switch self {
        case .photo(let url, _): return url
        case .fynn(let url): return url
        case .logo(let url, _): return url
        case .initials, .robot: return nil
        }
    }
}

/// Who wrote a row, as the thread, the list and the cards name them.
struct Author: Sendable, Equatable {
    enum Role: Sendable, Equatable {
        case person, bot, ai, business
    }

    let name: String
    let face: Face
    let role: Role
}

/// Who speaks (`people.ts`): one rule for the thread, the list, the header
/// and the cards.
struct People: Sendable, Equatable {
    let businessName: String
    let logoUrl: String?
    let botActive: Bool
    let botName: String?
    let botAvatarUrl: String?
    /// The inbox's picture where the owner chose it for the team's replies.
    let inboxAvatarForTeam: String?
    /// A reply an older server names nobody for: this photo.
    let teamFallbackPhoto: String?
    /// A Widget 2.0 server names every reply's writer.
    let sendersNamed: Bool
    let team: [TeamMember]

    /// `fallbackName`: the word "Support" in the visitor's language, for an
    /// inbox that names neither the business nor itself.
    init(config: WidgetConfig, fallbackName: String) {
        let business = config.businessName.trimmingCharacters(in: .whitespacesAndNewlines)
        let inbox = config.inboxName.trimmingCharacters(in: .whitespacesAndNewlines)
        businessName = !business.isEmpty ? business : (!inbox.isEmpty ? inbox : fallbackName)
        logoUrl = config.companyLogoUrl ?? config.inboxAvatarUrl
        botActive = config.botActive
        let name = config.bot.name?.trimmingCharacters(in: .whitespacesAndNewlines)
        botName = (name?.isEmpty ?? true) ? nil : name
        botAvatarUrl = config.botActive ? config.bot.avatarUrl : nil
        inboxAvatarForTeam = config.featureUseInboxAvatar ? config.inboxAvatarUrl : nil
        let photos = config.featureUseInboxAvatar
            ? [config.inboxAvatarUrl, config.agentAvatarUrl, config.companyLogoUrl]
            : [config.agentAvatarUrl, config.inboxAvatarUrl, config.companyLogoUrl]
        teamFallbackPhoto = photos.compactMap { $0 }.first
        sendersNamed = config.raw["team"]?.arrayValue != nil
        team = config.team
    }

    /// "Jonas Keller" is "JK", "Miriam" is "M", nothing is "?".
    static func initials(_ name: String) -> String {
        let words = name.split(whereSeparator: { $0.isWhitespace }).prefix(2)
        let letters = words.compactMap { $0.first.map(String.init) }.joined().uppercased()
        return letters.isEmpty ? "?" : letters
    }

    var businessLogo: Face {
        .logo(url: logoUrl, letter: String(People.initials(businessName).prefix(1)))
    }

    var business: Author {
        Author(name: businessName, face: businessLogo, role: .business)
    }

    func bot(sender: MessageSender? = nil) -> Author {
        let name = sender?.name ?? botName ?? businessName
        return Author(name: name, face: .fynn(url: sender?.avatarUrl ?? botAvatarUrl), role: .bot)
    }

    /// Who answers before anybody did.
    var firstAnswerer: Author { botActive ? bot() : business }

    /// The author of a reply (`authorOf`). `isGreeting`: the synthetic greeting speaks for the bot.
    func author(of message: Message, isGreeting: Bool = false) -> Author {
        if message.sender.kind == .aiAgent, let name = message.sender.name {
            return Author(name: name, face: .robot, role: .ai)
        }
        if message.chatTriggerId != nil { return firstAnswerer }
        if message.role == .bot {
            let named = message.sender.name != nil
            return named || !sendersNamed || isGreeting ? bot(sender: named ? message.sender : nil) : business
        }
        if message.sender.kind == .agent, let name = message.sender.name {
            let src = inboxAvatarForTeam ?? message.sender.avatarUrl
            let initials = People.initials(name)
            return Author(name: name, face: src.map { .photo(url: $0, initials: initials) } ?? .initials(initials), role: .person)
        }
        if !message.automated && !sendersNamed, let photo = teamFallbackPhoto {
            return Author(name: businessName, face: .photo(url: photo, initials: String(People.initials(businessName).prefix(1))), role: .business)
        }
        return business
    }

    /// The header: whoever answered last, before any answer the bot or the business.
    func headerAuthor(_ messages: [Message]) -> Author {
        for message in messages.reversed() {
            if message.isTyping || message.chatTriggerId != nil || message.automated { continue }
            if message.role == .agent || message.role == .bot { return author(of: message) }
        }
        return firstAnswerer
    }

    /// The start page's faces: the bot first, then the team, at most 3; nobody: the logo.
    /// `includeBot` false: the team alone (Direkt's team line).
    func startFaces(max: Int = 3, includeBot: Bool = true) -> [Face] {
        var faces: [Face] = botActive && includeBot ? [bot().face] : []
        for person in team where faces.count < max {
            let initials = People.initials(person.name)
            faces.append(person.avatarUrl.map { .photo(url: $0, initials: initials) } ?? .initials(initials))
        }
        if faces.isEmpty { faces.append(businessLogo) }
        return faces
    }

    /// The typing row's face: the bot while it thinks, else the newest human reply's writer, else the business.
    func typingAuthor(botThinking: Bool, messages: [Message]) -> Author {
        if botThinking && botActive { return bot() }
        for message in messages.reversed() where message.role == .agent && !message.isTyping
            && message.chatTriggerId == nil && !message.automated {
            return author(of: message)
        }
        return business
    }
}
