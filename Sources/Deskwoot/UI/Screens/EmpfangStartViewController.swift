#if canImport(UIKit)
import UIKit

/// Empfang's colored field on top of the start page and the help (design
/// 2.7, 2.14.1): the band with its text in `on-band`. On the start page the
/// inverted logo, the team's faces (the bot last), close, the welcome and
/// the tagline; on the help "Help" and the search field in fixed light
/// colors.
final class EmpfangHero: UIView {
    var onClose: (() -> Void)?
    let search = HelpSearchField()

    private let help: Bool
    private let logo = FaceView()
    private let faces = FaceStackView()
    private let close = bandButton(.close, iconSize: 20, stroke: 1.8)
    private let title: TextLabel
    private let tagline = TextLabel(size: 15, lineHeight: 1.45)
    private let backing = BandBacking()

    init(help: Bool) {
        self.help = help
        title = help
            ? TextLabel(size: 22, weight: .bold, lineHeight: 1.18)
            : TextLabel(size: 26, weight: .bold, lineHeight: 1.18)
        super.init(frame: .zero)
        backing.pin(in: self)
        title.kernEm = -0.015
        title.accessibilityTraits = .header
        close.accessibilityIdentifier = "deskwoot.close"
        close.onTap = { [weak self] in self?.onClose?() }
        logo.invertedLogo = true
        logo.translatesAutoresizingMaskIntoConstraints = false
        logo.widthAnchor.constraint(equalToConstant: 32).isActive = true
        logo.heightAnchor.constraint(equalToConstant: 32).isActive = true
        faces.size = 32
        faces.setContentHuggingPriority(.required, for: .horizontal)
        let top = UIStackView()
        top.axis = .horizontal
        top.alignment = .center
        top.spacing = 12
        top.heightAnchor.constraint(greaterThanOrEqualToConstant: 36).isActive = true
        let stack = UIStackView()
        stack.axis = .vertical
        if help {
            top.addArrangedSubview(title)
            top.addArrangedSubview(FlexibleWidth())
            top.addArrangedSubview(close)
            stack.addArrangedSubview(top)
            stack.setCustomSpacing(14, after: top)
            stack.addArrangedSubview(search)
            search.fixedLight = true
        } else {
            top.addArrangedSubview(logo)
            top.addArrangedSubview(FlexibleWidth())
            top.addArrangedSubview(faces)
            top.addArrangedSubview(close)
            stack.addArrangedSubview(top)
            stack.setCustomSpacing(26, after: top)
            stack.addArrangedSubview(title)
            stack.setCustomSpacing(8, after: title)
            stack.addArrangedSubview(tagline)
        }
        addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 16),
            stack.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -20),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: help ? -18 : -26),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(context: MessengerContext) {
        guard let models = context.models else { return }
        let theme = context.theme
        backgroundColor = theme.band
        backing.backgroundColor = theme.band
        close.apply(theme)
        close.accessibilityLabel = context.strings(.close)
        if help {
            title.set(context.strings(.help), color: theme.onBand)
            search.configure(context: context, text: context.helpQuery)
            return
        }
        logo.configure(models.people.businessLogo, theme: theme, media: context.media)
        faces.configure(models.heroFaces(), theme: theme, media: context.media, ring: theme.band)
        title.set(context.config?.welcomeTitle, color: theme.onBand)
        title.isHidden = (context.config?.welcomeTitle ?? "").isEmpty
        let tag = context.config?.welcomeTagline ?? ""
        tagline.set(tag, color: theme.onBand.withAlphaComponent(0.82))
        tagline.isHidden = tag.isEmpty
    }
}

/// A view that takes the width left in a row.
final class FlexibleWidth: UIView {
    init() {
        super.init(frame: .zero)
        setContentHuggingPriority(.init(1), for: .horizontal)
        setContentCompressionResistancePriority(.init(1), for: .horizontal)
        isAccessibilityElement = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

/// Empfang's start page (design 2.7): the hero on the band, then cards on
/// the canvas: the newest conversation with "All {n}", the card that starts
/// a chat, the help card with the search and up to 3 suggested articles;
/// the powered line and the tab bar at the bottom.
final class EmpfangStartViewController: MessengerScreen, StartScreen {
    private let hero = EmpfangHero(help: false)
    private let scroll = FillingScrollView(padding: UIEdgeInsets(top: 14, left: 14, bottom: 0, right: 14))
    private let recent = EmpfangCard(padding: NSDirectionalEdgeInsets(top: 14, leading: 16, bottom: 6, trailing: 16), spacing: 4)
    private let recentLabel = TextLabel(size: 13, weight: .semibold)
    private let allButton = UIButton(type: .custom)
    private let recentRow = UIStackView()
    private let ask = EmpfangAskCard()
    private let helpCard = EmpfangCard(padding: NSDirectionalEdgeInsets(top: 6, leading: 6, bottom: 6, trailing: 6))
    private let searchButton = SearchPlaceholderButton()
    private let suggested = UIStackView()
    private let powered = PoweredByView()
    private var rendered: (StartModel, [HelpArticleSummary])?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.accessibilityIdentifier = "deskwoot.start"
        hero.onClose = { [weak self] in self?.navigator?.close() }
        view.addSubview(hero)
        view.addSubview(scroll)
        let bar = installSectionBar(.conversation)
        for item in [hero, scroll] { item.translatesAutoresizingMaskIntoConstraints = false }
        NSLayoutConstraint.activate([
            hero.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            hero.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            hero.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: hero.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bar.topAnchor),
        ])

        // The recent card: "Your conversation" and "All {n}", the newest row.
        let head = UIStackView(arrangedSubviews: [recentLabel, FlexibleWidth(), allButton])
        head.axis = .horizontal
        head.alignment = .firstBaseline
        recentLabel.accessibilityTraits = .header
        allButton.titleLabel?.font = MessengerFont.font(13, .semibold, maxScale: MessengerFont.chromeScale)
        allButton.accessibilityIdentifier = "deskwoot.start.seeAll"
        allButton.addAction(UIAction { [weak self] _ in self?.navigator?.show(.conversations, animated: true) }, for: .touchUpInside)
        recentRow.axis = .vertical
        recent.stack.addArrangedSubview(head)
        recent.stack.addArrangedSubview(recentRow)

        ask.accessibilityIdentifier = "deskwoot.start.writeToUs"
        ask.onTap = { [weak self] in
            Haptics.tap()
            self?.navigator?.startConversation(draft: nil, article: nil)
        }

        // The help card: the search is a button that opens the help with its field focused.
        searchButton.accessibilityIdentifier = "deskwoot.help.search"
        searchButton.onTap = { [weak self] in self?.navigator?.show(.help(focusSearch: true), animated: false) }
        let searchWrap = UIView()
        searchWrap.addSubview(searchButton)
        searchButton.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            searchButton.topAnchor.constraint(equalTo: searchWrap.topAnchor, constant: 6),
            searchButton.leadingAnchor.constraint(equalTo: searchWrap.leadingAnchor, constant: 6),
            searchButton.trailingAnchor.constraint(equalTo: searchWrap.trailingAnchor, constant: -6),
            searchButton.bottomAnchor.constraint(equalTo: searchWrap.bottomAnchor, constant: -4),
        ])
        suggested.axis = .vertical
        helpCard.stack.addArrangedSubview(searchWrap)
        helpCard.stack.addArrangedSubview(suggested)

        let content = scroll.content
        content.spacing = 12
        content.addArrangedSubview(recent)
        content.addArrangedSubview(ask)
        content.addArrangedSubview(helpCard)
        content.addArrangedSubview(FlexibleSpace())
        content.addArrangedSubview(powered)
        content.setCustomSpacing(0, after: powered)
        content.addArrangedSubview(spacer(10))
        powered.onTap = { [weak self] in if let url = self?.powered.url { self?.navigator?.open(url) } }
        startObserving()
        fadeUp(content)
    }

    override func render(_ state: SessionState) {
        refreshSectionBar()
        guard let models = context.models else { return }
        let theme = context.theme
        let strings = context.strings
        view.backgroundColor = theme.eCanvas
        hero.configure(context: context)
        let model = models.start(conversations: state.conversations, formatting: context.formatting, now: Date())
        let articles = Array(context.session.help.suggestedArticles.prefix(3))
        recent.apply(theme)
        helpCard.apply(theme)
        ask.configure(title: strings(.writeToUs), text: models.replyLine, label: strings(.writeToUs), theme: theme)
        searchButton.configure(context: context)
        powered.configure(url: model.poweredBy, strings: strings, theme: theme)
        helpCard.isHidden = !model.helpCenter
        if let rendered, rendered.0 == model, rendered.1 == articles { return }
        rendered = (model, articles)

        // Only the newest conversation; "All {n}" even for one (`Empfang.tsx:60-62`).
        recent.isHidden = model.rows.isEmpty
        recentLabel.set(strings(.yourConversation), color: theme.ink2)
        allButton.setTitle(strings(.allCount, String(state.conversations.count)), for: .normal)
        allButton.setTitleColor(theme.brandText, for: .normal)
        recentRow.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if let first = model.rows.first {
            let row = ConversationRowView(look: .empfangRecent)
            row.configure(first, context: context, separator: false)
            row.onTap = { [weak self] in self?.navigator?.openConversation(id: first.id) }
            recentRow.addArrangedSubview(row)
        }

        suggested.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for article in articles {
            let row = HelpRowView(look: .empfangSuggested)
            row.configureArticle(article, showsDescription: false, highlight: nil, context: context, separator: false)
            row.onTap = { [weak self] in self?.navigator?.show(.article(slug: article.slug, title: article.title), animated: true) }
            suggested.addArrangedSubview(row)
        }
    }
}

/// Empfang's search on the start page: a field drawn as a button (44 high,
/// radius 12, `bg-2`, the search icon and the placeholder) that opens the
/// help with its field focused.
final class SearchPlaceholderButton: PressableControl {
    private let icon = IconView(.search, stroke: 1.8)
    private let label = TextLabel(size: 15, lines: 1)
    private var theme: MessengerTheme?

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = 12
        layer.cornerCurve = .continuous
        let row = UIStackView(arrangedSubviews: [icon, label])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 10
        row.isUserInteractionEnabled = false
        addSubview(row)
        for view in [row, icon] { view.translatesAutoresizingMaskIntoConstraints = false }
        // 44 high (`.e-help-card .search`), taller only when large text needs it.
        let height = heightAnchor.constraint(equalToConstant: 44)
        height.priority = .init(999)
        icon.sizeWithText(19)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -6),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
            row.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 10),
            heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            height,
        ])
        setContentHuggingPriority(.required, for: .vertical)
    }

    func configure(context: MessengerContext) {
        let theme = context.theme
        self.theme = theme
        backgroundColor = theme.bg2
        icon.tintColor = theme.ink3
        label.set(context.strings(.searchPlaceholder), color: theme.ink3)
        accessibilityLabel = context.strings(.searchHelpAria)
    }

    override func applyPressed(_ pressed: Bool) {
        guard let theme else { return }
        backgroundColor = pressed ? theme.bg3 : theme.bg2
    }
}
#endif
