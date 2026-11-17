import Foundation

/// `GET /api/widget/config`: the inbox's settings, texts and flags as a
/// native chat uses them (spec 9).
///
/// Decoding is tolerant: unknown fields are ignored and a missing field
/// takes the default the web widget uses (`config-fetcher.ts`). `raw` keeps
/// the answer as it came, for the disk cache.
struct WidgetConfig: Sendable, Equatable {
    /// Whether an answer carries the fields the server always sends.
    static func isComplete(_ json: JSONValue) -> Bool {
        json["businessName"]?.stringValue != nil && json["brandColor"]?.stringValue != nil && json["widgetLocale"]?.stringValue != nil
    }

    let raw: JSONValue

    // Branding and look (spec 9.1)
    let brandColor: String
    let backgroundColor: String?
    let widgetTheme: String
    let widgetDesign: String
    let widgetSounds: Bool
    let showBranding: Bool
    let poweredByUrl: String?
    let platformSupportInbox: Bool
    /// The launcher's side: `left` or `right` (the web's `widgetPosition`).
    let widgetPosition: String
    /// The owner's launcher label; empty: the SDK's default text.
    let launcherTitle: String?
    let inboxAvatarUrl: String?
    let agentAvatarUrl: String?
    let companyLogoUrl: String?
    let featureUseInboxAvatar: Bool
    let team: [TeamMember]

    // Texts (spec 9.2)
    let businessName: String
    let inboxName: String
    let welcomeTitle: String
    let welcomeTagline: String
    let greeting: String?
    let greetingButtons: [String]
    let replyTime: String
    let outOfOfficeMessage: String?
    let formOfAddress: String
    /// `"auto"` or the inbox's fixed widget language (spec L2).
    let widgetLocale: String

    // Steps before the chat (spec 9.3)
    let preChatFormEnabled: Bool
    let preChatFields: [PreChatField]
    let letBotCollectPreChatFields: Bool
    let emailCollectEnabled: Bool
    let available: Bool

    // Features and lifecycle (spec 9.4)
    let featureFilePicker: Bool
    let featureEmojiPicker: Bool
    let featureEndConversation: Bool
    let featureTranscriptEmail: Bool
    let allowedFileTypes: [String]
    let maxUploadBytes: Int
    let continuousChat: Bool
    let persistentConversations: Bool
    let allowMessagesAfterResolved: Bool
    let conversationContinuityEmail: Bool
    let cookielessEnabled: Bool
    let csat: CsatConfig
    let bot: BotConfig
    let fynnStartEvents: [String]

    // Help center (spec 9.5, H3)
    let helpCenterEnabled: Bool
    let helpCenterPortalSlug: String?
    let helpCenterBaseUrl: String?
    let featuredArticles: [HelpArticleSummary]
    let featuredArticlesLocale: String?

    /// The visitor upload limit when the server names none (5 MiB, spec A2.3).
    static let defaultMaxUploadBytes = 5 * 1024 * 1024
    /// What the config reports for an inbox without its own list (spec 9.4).
    static let defaultAllowedFileTypes = ["image/*", "application/pdf", "text/*"]

    /// A bot answers the inbox: `bot.enabled && bot.agentBotId` (the web's
    /// `botActive`, spec C1.3). A hint before sending only.
    var botActive: Bool { bot.enabled && bot.agentBotId != nil }

    /// The bot asks for the pre chat fields in the thread instead of a form
    /// (spec C4.7).
    var botCollectsFields: Bool { letBotCollectPreChatFields && botActive }

    init(json: JSONValue) {
        raw = json
        func text(_ key: String) -> String? { json[key]?.text }
        func flag(_ key: String, _ fallback: Bool = false) -> Bool { json[key]?.boolValue ?? fallback }
        func strings(_ key: String) -> [String] {
            json[key]?.arrayValue?.compactMap(\.text) ?? []
        }

        brandColor = text("brandColor") ?? "#2563eb"
        backgroundColor = text("backgroundColor")
        widgetTheme = text("widgetTheme") == "dark" ? "dark" : "light"
        let design = text("widgetDesign")
        widgetDesign = ["klartext", "empfang", "direkt"].contains(design ?? "") ? (design ?? "klartext") : "klartext"
        widgetSounds = flag("widgetSounds", true)
        // The credit shows unless the server says otherwise.
        showBranding = flag("showBranding", true)
        poweredByUrl = text("poweredByUrl")
        platformSupportInbox = flag("platformSupportInbox")
        widgetPosition = text("widgetPosition")?.lowercased() == "left" ? "left" : "right"
        launcherTitle = text("launcherTitle")
        inboxAvatarUrl = text("inboxAvatarUrl")
        agentAvatarUrl = text("agentAvatarUrl")
        companyLogoUrl = text("companyLogoUrl") ?? text("logoUrl")
        featureUseInboxAvatar = flag("featureUseInboxAvatar")
        team = json["team"]?.arrayValue?.compactMap(TeamMember.parse) ?? []

        // businessName || inboxName || the word "Support" (spec C1.6); the
        // last one is the UI's, in the visitor's language (`People`).
        let inbox = text("inboxName") ?? ""
        inboxName = inbox
        businessName = text("businessName") ?? inbox
        welcomeTitle = text("welcomeTitle") ?? ""
        welcomeTagline = text("welcomeTagline") ?? ""
        greeting = text("greeting")
        greetingButtons = strings("greetingButtons")
        replyTime = text("replyTime") ?? "in_a_few_minutes"
        outOfOfficeMessage = text("outOfOfficeMessage")
        formOfAddress = text("formOfAddress") == "sie" ? "sie" : "du"
        widgetLocale = text("widgetLocale") ?? "auto"

        preChatFormEnabled = flag("preChatFormEnabled")
        preChatFields = PreChatField.parseList(json["preChatFormFields"])
        letBotCollectPreChatFields = flag("letBotCollectPreChatFields")
        emailCollectEnabled = flag("emailCollectEnabled")
        // Every server sends it; the fixed buttons treat only `false` as away
        // (spec C2.3), so a missing value reads as available.
        available = flag("available", true)

        featureFilePicker = flag("featureFilePicker")
        featureEmojiPicker = flag("featureEmojiPicker")
        featureEndConversation = flag("featureEndConversation")
        featureTranscriptEmail = flag("featureTranscriptEmail")
        let types = json["allowedFileTypes"]?.arrayValue?.compactMap(\.text)
        allowedFileTypes = types ?? Self.defaultAllowedFileTypes
        let max = json["maxUploadBytes"]?.intValue ?? 0
        maxUploadBytes = max > 0 ? max : Self.defaultMaxUploadBytes
        persistentConversations = flag("persistentConversations")
        // Either flag means continuous chat (spec 9.4, `isContinuousChat`).
        continuousChat = flag("continuousChat") || persistentConversations
        allowMessagesAfterResolved = flag("allowMessagesAfterResolved", true)
        conversationContinuityEmail = flag("conversationContinuityEmail")
        cookielessEnabled = flag("cookielessEnabled")
        csat = CsatConfig.parse(json["csat"])
        bot = BotConfig.parse(json["bot"])
        fynnStartEvents = strings("fynnStartEvents")

        helpCenterEnabled = flag("helpCenterEnabled")
        helpCenterPortalSlug = text("helpCenterPortalSlug")
        helpCenterBaseUrl = text("helpCenterBaseUrl")
        featuredArticles = json["featuredArticles"]?.arrayValue?.compactMap(HelpArticleSummary.parse) ?? []
        featuredArticlesLocale = text("featuredArticlesLocale")
    }

    /// Whether the inbox takes a file of this MIME type, by the patterns of
    /// `allowedFileTypes` (exact, `type/*`, `*/*`, `*`, a `.*` subtype glob;
    /// spec A2.4). An empty list takes everything, as the web's file input
    /// without an `accept` filter does.
    func accepts(mimeType: String) -> Bool {
        guard !allowedFileTypes.isEmpty else { return true }
        let type = mimeType.lowercased()
        for raw in allowedFileTypes {
            let pattern = raw.trimmingCharacters(in: .whitespaces).lowercased()
            if pattern == "*/*" || pattern == "*" || pattern == type { return true }
            if pattern.hasSuffix("/*") || pattern.hasSuffix(".*") {
                if type.hasPrefix(String(pattern.dropLast())) { return true }
            }
        }
        return false
    }
}

/// The inbox's bot as the config names it (spec 9.4).
struct BotConfig: Sendable, Equatable {
    /// The inbox's raw switch; the server also needs an active bot and a
    /// plan with AI bots, so the send answer's `botWillReply` is the truth
    /// for the typing hold (spec 14.1.9).
    let enabled: Bool
    let mode: String?
    let agentBotId: String?
    let name: String?
    let avatarUrl: String?

    static let none = BotConfig(enabled: false, mode: nil, agentBotId: nil, name: nil, avatarUrl: nil)

    static func parse(_ json: JSONValue?) -> BotConfig {
        guard let json else { return .none }
        return BotConfig(
            enabled: json["enabled"]?.isTrue ?? false,
            mode: json["mode"]?.text,
            agentBotId: json["agentBotId"]?.text,
            name: json["name"]?.text,
            avatarUrl: json["avatarUrl"]?.text
        )
    }
}

/// One face of the team for the start page and header (spec 9.1).
struct TeamMember: Sendable, Equatable {
    let name: String
    let avatarUrl: String?

    static func parse(_ json: JSONValue) -> TeamMember? {
        guard let name = json["name"]?.text else { return nil }
        return TeamMember(name: name, avatarUrl: json["avatarUrl"]?.text)
    }
}
