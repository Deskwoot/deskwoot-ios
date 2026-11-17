#if canImport(UIKit)
import UIKit

/// Where the messenger goes (design 3.1 views).
enum MessengerRoute: Equatable {
    case start
    case conversations
    /// The session's current thread.
    case thread
    /// The pre chat form or the email step of the current thread.
    case gate
    case help(focusSearch: Bool)
    case collection(HelpCollection)
    case article(slug: String, title: String?)

    /// Top level views start a new trail (design 3.1).
    var isTopLevel: Bool {
        switch self {
        case .start, .help: return true
        default: return false
        }
    }
}

/// Which screen a header is for (design 2.18): each design draws its own.
enum ScreenKind: Equatable {
    case thread, conversations, help, collection, article, form
}

/// The two sections of the messenger (`sectionOf`, design 2.5).
enum MessengerSection: Equatable {
    case conversation, help
}

/// What a screen's header shows.
struct HeaderContent {
    var title: String
    var subline: String?
    var face: Face?
    var online = false
    var showsBack = true
    /// An extra icon button before the close button ("open in help center").
    var extra: (icon: Icon, label: String, identifier: String, action: () -> Void)?
    /// The collection the screen shows or the article belongs to: Empfang
    /// titles a collection and an article with it, Direkt's sheet a collection.
    var collectionName: String?
    /// Direkt's chat header: the other conversations with an unread reply.
    var badge = 0
}

/// A screen's header, as the design draws it.
@MainActor
protocol MessengerHeader: UIView {
    var onBack: (() -> Void)? { get set }
    var onClose: (() -> Void)? { get set }
    func configure(_ content: HeaderContent, context: MessengerContext)
}

/// The composer's surroundings per design (design 2.11).
struct ComposerLook {
    /// A 1 pt line above the composer (Klartext, Empfang).
    var topLine: Bool
    var paddingTop: CGFloat
    var paddingBottom: CGFloat
    /// The strip behind the composer; nil: the canvas shows through.
    var wrapper: KeyPath<MessengerTheme, UIColor>?
    /// The bar at rest (focused it is always `bg` with the brand border).
    var barRest: KeyPath<MessengerTheme, UIColor>
    /// A border at rest (Direkt: `line-2`).
    var barBorder: KeyPath<MessengerTheme, UIColor>?
    /// Direkt's soft shadow under the bar.
    var barShadow: Bool
}

/// The values of the thread, the composer, the forms and the article that
/// differ per design, as data: those screens read them and never ask which
/// design runs (design 2.9 to 2.14, 2.18).
struct DesignStyle {
    enum ChoiceStyle {
        /// Klartext: full rows with a chevron, indented by the face.
        case outlined
        /// Empfang: end aligned pills.
        case pill
        /// Direkt: full width cards.
        case card
    }

    /// What closes an article (design 2.14.4).
    enum ArticleAsk {
        /// Klartext: the ask card under the article, then the powered line.
        case card
        /// Empfang: a fixed bar with "Still have questions?" and a pill.
        case questionBar
        /// Direkt: a fixed bar with one full width button.
        case buttonBar
    }

    var incomingBubble: KeyPath<MessengerTheme, UIColor>
    /// The background of the views (Empfang's canvas behind its cards,
    /// Direkt's faint brand tint).
    var canvas: KeyPath<MessengerTheme, UIColor>
    var choices: ChoiceStyle
    /// Fynn's fixed buttons: Empfang's pills sit at the end.
    var fixedAtEnd: Bool
    /// The greeting is a bubble in the thread (Direkt shows it above the thread).
    var greetingInThread: Bool
    var composer: ComposerLook
    /// Behind the queue line, "End conversation" and the powered line
    /// (Empfang: `bg` under its canvas thread); nil: the canvas.
    var bottomBackground: KeyPath<MessengerTheme, UIColor>?
    /// The queue and waiting line's tint (Empfang: `bg`).
    var queueBackground: KeyPath<MessengerTheme, UIColor>
    /// The chat header names the business, not the person (Direkt).
    var headerNamesBusiness: Bool
    /// The composer's placeholder in a fresh chat (Direkt: "Write your question…").
    var freshPlaceholder: L?
    /// Articles that fit what the visitor types, under the composer (Direkt).
    var articleTray: Bool
    var articleTitleSize: CGFloat
    var articleTitleWeight: UIFont.Weight
    var articleAsk: ArticleAsk
    /// The list, the help, a collection and an article lie as a sheet over
    /// the chat, and the chat is the start (Direkt, design 2.15).
    var sheets: Bool
}

/// The seam for the inbox's 3 looks (design 2.18). A design decides what
/// the start screen and the help's top screen are, which header every
/// screen gets and whether a section bar sits at the bottom; its style
/// carries the values the shared screens read. The thread, composer, forms
/// and article code never branch on the design.
@MainActor
protocol MessengerDesign: AnyObject {
    var kind: DesignKind { get }
    var style: DesignStyle { get }
    func makeStartScreen(_ context: MessengerContext) -> UIViewController
    func makeHelpScreen(_ context: MessengerContext, focusSearch: Bool) -> UIViewController
    func makeHeader(_ context: MessengerContext, for screen: ScreenKind) -> MessengerHeader
    /// The bar that switches between the sections (Empfang's tab bar); nil: none.
    func makeSectionBar(_ context: MessengerContext, section: MessengerSection) -> SectionBar?
}

extension MessengerDesign {
    func makeSectionBar(_ context: MessengerContext, section: MessengerSection) -> SectionBar? { nil }
}

/// A bar at the bottom that switches sections; it follows the language,
/// the theme and the help center being switched on or off.
@MainActor
protocol SectionBar: UIView {
    func apply(_ context: MessengerContext)
}

/// Klartext, the default look (design 2.7, 2.18): a plain top bar with the
/// logo and the business name, a "Conversation | Help" switch, the start
/// page as text with one primary button, sub headers everywhere else.
@MainActor
final class KlartextDesign: MessengerDesign {
    let kind = DesignKind.klartext
    let style = DesignStyle(
        incomingBubble: \.incomingBubble,
        canvas: \.bg,
        choices: .outlined,
        fixedAtEnd: false,
        greetingInThread: true,
        composer: ComposerLook(topLine: true, paddingTop: 10, paddingBottom: 0, wrapper: \.bg, barRest: \.bg2, barBorder: nil, barShadow: false),
        bottomBackground: nil,
        queueBackground: \.brandSoft12,
        headerNamesBusiness: false,
        freshPlaceholder: nil,
        articleTray: false,
        articleTitleSize: 25,
        articleTitleWeight: .semibold,
        articleAsk: .card,
        sheets: false
    )

    func makeStartScreen(_ context: MessengerContext) -> UIViewController {
        KlartextStartViewController(context: context)
    }

    func makeHelpScreen(_ context: MessengerContext, focusSearch: Bool) -> UIViewController {
        HelpViewController(context: context, focusSearch: focusSearch)
    }

    func makeHeader(_ context: MessengerContext, for screen: ScreenKind) -> MessengerHeader {
        SubHeaderView()
    }
}

/// Empfang (design 2.7, 2.18): a field in the brand's band color greets
/// with the team's faces, cards on a canvas below it, a tab bar at the
/// bottom; the chat's header sits on the band too.
@MainActor
final class EmpfangDesign: MessengerDesign {
    let kind = DesignKind.empfang
    let style = DesignStyle(
        incomingBubble: \.eCard,
        canvas: \.eCanvas,
        choices: .pill,
        fixedAtEnd: true,
        greetingInThread: true,
        composer: ComposerLook(topLine: true, paddingTop: 10, paddingBottom: 4, wrapper: \.bg, barRest: \.bg2, barBorder: nil, barShadow: false),
        bottomBackground: \.bg,
        queueBackground: \.bg,
        headerNamesBusiness: false,
        freshPlaceholder: nil,
        articleTray: false,
        articleTitleSize: 23,
        articleTitleWeight: .bold,
        articleAsk: .questionBar,
        sheets: false
    )

    func makeStartScreen(_ context: MessengerContext) -> UIViewController {
        EmpfangStartViewController(context: context)
    }

    func makeHelpScreen(_ context: MessengerContext, focusSearch: Bool) -> UIViewController {
        HelpViewController(context: context, focusSearch: focusSearch)
    }

    func makeHeader(_ context: MessengerContext, for screen: ScreenKind) -> MessengerHeader {
        switch screen {
        case .thread: return EmpfangChatHeader()
        case .article: return EmpfangBar(small: true)
        default: return EmpfangBar(small: false)
        }
    }

    func makeSectionBar(_ context: MessengerContext, section: MessengerSection) -> SectionBar? {
        guard context.config?.helpCenterEnabled == true else { return nil }
        let bar = EmpfangTabBar(context: context, selected: section)
        bar.onSection = { [weak context] section in
            context?.navigator?.show(section == .help ? .help(focusSearch: false) : .start, animated: false)
        }
        return bar
    }
}

/// Direkt (design 2.15, 2.18): the chat is the first screen, under a
/// header with the business, the help and the visitor's conversations; the
/// list, the help, a collection and an article lie as a sheet over it.
@MainActor
final class DirektDesign: MessengerDesign {
    let kind = DesignKind.direkt
    let style = DesignStyle(
        incomingBubble: \.gBubble,
        canvas: \.gCanvas,
        choices: .card,
        fixedAtEnd: false,
        greetingInThread: false,
        composer: ComposerLook(topLine: false, paddingTop: 6, paddingBottom: 0, wrapper: nil, barRest: \.bg, barBorder: \.line2, barShadow: true),
        bottomBackground: nil,
        queueBackground: \.brandSoft12,
        headerNamesBusiness: true,
        freshPlaceholder: .writeYourQuestion,
        articleTray: true,
        articleTitleSize: 23,
        articleTitleWeight: .bold,
        articleAsk: .buttonBar,
        sheets: true
    )

    func makeStartScreen(_ context: MessengerContext) -> UIViewController {
        StartThreadViewController(context: context)
    }

    func makeHelpScreen(_ context: MessengerContext, focusSearch: Bool) -> UIViewController {
        HelpViewController(context: context, focusSearch: focusSearch)
    }

    func makeHeader(_ context: MessengerContext, for screen: ScreenKind) -> MessengerHeader {
        switch screen {
        case .thread: return DirektHead()
        case .form: return DirektHead(form: true)
        case .conversations, .help, .collection, .article: return DirektSheetHeader(kind: screen)
        }
    }
}

/// The design an inbox shows (`config.widgetDesign`).
@MainActor
func designFor(_ config: WidgetConfig?) -> MessengerDesign {
    switch DesignKind(config: config) {
    case .klartext: return KlartextDesign()
    case .empfang: return EmpfangDesign()
    case .direkt: return DirektDesign()
    }
}
#endif
