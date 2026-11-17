#if canImport(UIKit)
import UIKit

/// What every screen of one open messenger shares: the session, the theme,
/// the strings, the date formats, the design, the navigator, the media
/// loader and the drafts. Screens observe the session through it, so the
/// theme and the strings are current before a screen draws.
@MainActor
final class MessengerContext {
    let session: ChatSession
    let media: MediaLoader
    /// The inbox's look; set again when the first config arrives (the
    /// messenger may open before it).
    var design: MessengerDesign
    weak var navigator: MessengerNavigator?
    private(set) var theme: MessengerTheme
    private(set) var strings: Strings
    private(set) var formatting: DateFormatting
    /// Called when the language or the brand color changed (the container
    /// updates the layout direction, screens redraw).
    var onLookChange: (() -> Void)?
    /// The help's search text: it survives opening an article and coming
    /// back (design 2.14.1).
    var helpQuery = ""

    init(session: ChatSession, design: MessengerDesign) {
        self.session = session
        self.design = design
        media = MediaLoader.shared(for: session.baseURL)
        let state = session.state
        theme = MessengerTheme(brandColor: state.config?.brandColor ?? Palette.defaultBrand)
        strings = Strings(locale: state.locale, formOfAddress: state.config?.formOfAddress)
        formatting = DateFormatting(strings: strings)
    }

    var state: SessionState { session.state }
    var config: WidgetConfig? { session.state.config }
    var thread: ThreadState { session.state.thread ?? ThreadState() }

    var models: ScreenModels? {
        config.map { ScreenModels(config: $0, strings: strings) }
    }

    /// Calls `handler` now and after every change, with the theme and the
    /// strings already brought up to date.
    func observe(_ handler: @escaping @MainActor (SessionState) -> Void) -> SessionObservation {
        session.observe { [weak self] state in
            self?.sync(state)
            handler(state)
        }
    }

    /// Follows the session's language, form of address and brand color.
    func sync(_ state: SessionState) {
        let nextStrings = Strings(locale: state.locale, formOfAddress: state.config?.formOfAddress)
        let brand = Palette.safeColor(state.config?.brandColor ?? Palette.defaultBrand)
        var changed = false
        if nextStrings != strings {
            strings = nextStrings
            formatting = DateFormatting(strings: nextStrings)
            changed = true
        }
        if brand != theme.brandColor {
            theme = MessengerTheme(brandColor: brand)
            changed = true
        }
        if changed { onLookChange?() }
    }
}

/// Text the visitor typed and did not send, per conversation, for the life
/// of the process (closing the messenger keeps it).
@MainActor
enum DraftStore {
    private static var drafts: [String: String] = [:]

    static func key(widgetToken: String, conversationId: String?) -> String {
        widgetToken + "|" + (conversationId ?? "new")
    }

    static func draft(_ key: String) -> String {
        drafts[key] ?? ""
    }

    static func save(_ text: String, for key: String) {
        drafts[key] = text.isEmpty ? nil : text
    }

    static func clearAll() {
        drafts = [:]
    }
}

/// What a thread's screen keeps besides the draft, per conversation, for
/// the life of the process: the message the visitor replies to, the rating
/// and comment not sent yet, the transcript's email, the help center
/// article the next message carries. A screen built anew
/// (a change of the look, the messenger opened again) starts from it.
@MainActor
enum ThreadMemory {
    struct Entry: Equatable {
        var replyTo: MessageQuote?
        var replyAuthor: String?
        var rating: Int?
        var comment = ""
        var transcriptEmail = ""
        var article: HelpArticleRef?
    }

    /// The article a new question comes from (the ask of an article); nil
    /// takes an earlier one off.
    static func setArticle(_ article: HelpArticleRef?, for key: String) {
        var current = entry(key)
        current.article = article
        save(current, for: key)
    }

    private static var entries: [String: Entry] = [:]

    static func entry(_ key: String) -> Entry {
        entries[key] ?? Entry()
    }

    static func save(_ entry: Entry, for key: String) {
        entries[key] = entry == Entry() ? nil : entry
    }

    static func clearAll() {
        entries = [:]
    }
}
#endif
