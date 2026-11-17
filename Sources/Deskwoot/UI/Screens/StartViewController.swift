#if canImport(UIKit)
import UIKit

/// Klartext's start page (design 2.7): the top bar, the welcome, the team
/// line, "Write to us", the visitor's 2 newest conversations and the
/// powered line at the bottom.
final class KlartextStartViewController: MessengerScreen, StartScreen {
    private var topBar: KlartextTopBar?
    private let scroll = FillingScrollView(padding: UIEdgeInsets(top: 18, left: 20, bottom: 0, right: 20))
    private let welcome = TextLabel(size: 28, weight: .semibold, lineHeight: 1.14)
    private let tagline = TextLabel(size: 15, lineHeight: 1.5)
    private let faces = FaceStackView()
    private let teamLead = TextLabel(size: 13.5, weight: .semibold, lineHeight: 1.4)
    private let teamRest = TextLabel(size: 13.5, lineHeight: 1.4)
    private let write = PrimaryButton(trailing: .arrowRight)
    private let sectionHeader = HitStack()
    private let sectionLabel = TextLabel(size: 13, weight: .semibold)
    private let seeAll = TargetButton(type: .custom)
    private let rows = UIStackView()
    private let section = UIStackView()
    private let powered = PoweredByView()
    private var rendered: StartModel?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.accessibilityIdentifier = "deskwoot.start"
        let bar = KlartextTopBar(context: context, selected: 0)
        bar.onClose = { [weak self] in self?.navigator?.close() }
        bar.onSection = { [weak self] index in if index == 1 { self?.navigator?.show(.help(focusSearch: false), animated: false) } }
        topBar = bar
        view.addSubview(bar)
        view.addSubview(scroll)
        bar.translatesAutoresizingMaskIntoConstraints = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            bar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: bar.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        welcome.kernEm = -0.018
        welcome.accessibilityTraits = .header
        let teamText = UIStackView(arrangedSubviews: [teamLead, teamRest])
        teamText.axis = .vertical
        let teamRow = UIStackView(arrangedSubviews: [faces, teamText])
        teamRow.axis = .horizontal
        teamRow.alignment = .center
        teamRow.spacing = 12
        faces.setContentHuggingPriority(.required, for: .horizontal)
        faces.setContentCompressionResistancePriority(.required, for: .horizontal)
        teamRow.isAccessibilityElement = true
        write.accessibilityIdentifier = "deskwoot.start.writeToUs"
        write.onTap = { [weak self] in
            Haptics.tap()
            self?.navigator?.startConversation(draft: nil, article: nil)
        }

        seeAll.titleLabel?.font = MessengerFont.font(13.5, .semibold, maxScale: MessengerFont.chromeScale)
        seeAll.titleLabel?.adjustsFontForContentSizeCategory = true
        seeAll.accessibilityIdentifier = "deskwoot.start.seeAll"
        seeAll.addAction(UIAction { [weak self] _ in self?.navigator?.show(.conversations, animated: true) }, for: .touchUpInside)
        sectionHeader.axis = .horizontal
        sectionHeader.alignment = .firstBaseline
        sectionHeader.addArrangedSubview(sectionLabel)
        sectionHeader.addArrangedSubview(UIView())
        sectionHeader.addArrangedSubview(seeAll)
        sectionLabel.accessibilityTraits = .header
        rows.axis = .vertical
        section.axis = .vertical
        section.spacing = 4
        section.addArrangedSubview(sectionHeader)
        section.addArrangedSubview(rows)

        let content = scroll.content
        content.addArrangedSubview(welcome)
        content.setCustomSpacing(10, after: welcome)
        content.addArrangedSubview(tagline)
        content.setCustomSpacing(22, after: tagline)
        content.addArrangedSubview(teamRow)
        content.setCustomSpacing(16, after: teamRow)
        content.addArrangedSubview(write)
        content.setCustomSpacing(30, after: write)
        content.addArrangedSubview(section)
        content.addArrangedSubview(FlexibleSpace())
        content.addArrangedSubview(powered)
        powered.onTap = { [weak self] in
            if let url = self?.powered.url { self?.navigator?.open(url) }
        }
        powered.translatesAutoresizingMaskIntoConstraints = false
        scroll.contentInsetAdjustmentBehavior = .automatic
        content.setCustomSpacing(8, after: section)
        // Powered line: 8 above, 10 + the home indicator below (design 3.9).
        let bottomPad = spacer(10)
        content.addArrangedSubview(bottomPad)
        startObserving()
        fadeUp(scroll.content)
    }

    override func render(_ state: SessionState) {
        guard let models = context.models else { return }
        let theme = context.theme
        let strings = context.strings
        view.backgroundColor = theme.bg
        topBar?.apply(context)
        let model = models.start(conversations: state.conversations, formatting: context.formatting, now: Date())
        guard model != rendered else { return }
        rendered = model
        welcome.set(model.welcomeTitle, color: theme.ink)
        welcome.isHidden = model.welcomeTitle.isEmpty
        tagline.set(model.welcomeTagline, color: theme.ink2)
        tagline.isHidden = model.welcomeTagline.isEmpty
        faces.size = 32
        faces.configure(model.faces, theme: theme, media: context.media, ring: theme.bg)
        teamLead.set(model.teamLead, color: theme.ink)
        teamRest.set(model.teamRest, color: theme.ink2)
        teamRest.isHidden = model.teamRest == nil
        teamLead.superview?.superview?.accessibilityLabel = [model.teamLead, model.teamRest].compactMap { $0 }.joined(separator: " ")
        write.title = strings(.writeToUs)
        write.apply(theme)

        section.isHidden = model.rows.isEmpty
        sectionLabel.set(strings(.yourConversations), color: theme.ink2)
        if let count = model.seeAllCount {
            seeAll.isHidden = false
            seeAll.setTitle(strings(.seeAllConversations, String(count)), for: .normal)
            seeAll.setTitleColor(theme.brandText, for: .normal)
        } else {
            seeAll.isHidden = true
        }
        rows.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (index, row) in model.rows.enumerated() {
            let view = ConversationRowView()
            view.configure(row, context: context, separator: index < model.rows.count - 1)
            view.onTap = { [weak self] in self?.navigator?.openConversation(id: row.id) }
            rows.addArrangedSubview(view)
        }
        powered.configure(url: model.poweredBy, strings: strings, theme: theme)
    }
}

/// How a conversation row sits in a design (design 2.7, 2.8).
struct ConversationRowLook {
    enum Line { case none, below, above }
    var face: CGFloat
    var padding: CGFloat
    /// The text's distance from the row's edge.
    var inset: CGFloat
    /// The pressed tint reaches this far past the row.
    var outset: CGFloat
    var line: Line
    var lineInset: CGFloat

    /// Klartext: rows on the page, a line under each from 62 to 10.
    static let klartext = ConversationRowLook(face: 40, padding: 12, inset: 0, outset: 10, line: .below, lineInset: 52)
    /// Empfang's start card: the newest one, face 38, no line.
    static let empfangRecent = ConversationRowLook(face: 38, padding: 10, inset: 0, outset: 8, line: .none, lineInset: 0)
    /// Empfang's list: inside one card, a line above every row after the first.
    static let empfangList = ConversationRowLook(face: 40, padding: 12, inset: 8, outset: 0, line: .above, lineInset: 0)
    /// Direkt's sheet: no lines.
    static let direkt = ConversationRowLook(face: 40, padding: 12, inset: 0, outset: 8, line: .none, lineInset: 0)
}

/// One conversation in a list (design 2.8): face 40, name and time,
/// the preview, the unread dot; an inset line under it.
final class ConversationRowView: PressableControl {
    private let look: ConversationRowLook
    private let face = FaceView()
    private let name = TextLabel(size: 14.5, weight: .semibold, lines: 1)
    private let time = TextLabel(size: 12.5, lines: 1)
    private let preview = TextLabel(size: 14, lines: 1)
    private let dot = DotView(size: 9)
    private let separator = Hairline()
    private let highlight = UIView()
    private var theme: MessengerTheme?

    init(look: ConversationRowLook = .klartext) {
        self.look = look
        super.init(frame: .zero)
        accessibilityIdentifier = "deskwoot.conversationRow"
        highlight.layer.cornerRadius = 12
        highlight.isUserInteractionEnabled = false
        addSubview(highlight)
        let top = UIStackView(arrangedSubviews: [name, time])
        top.axis = .horizontal
        top.spacing = 8
        top.alignment = .firstBaseline
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        time.setContentHuggingPriority(.required, for: .horizontal)
        time.setContentCompressionResistancePriority(.required, for: .horizontal)
        let column = UIStackView(arrangedSubviews: [top, preview])
        column.axis = .vertical
        column.spacing = 2
        let row = UIStackView(arrangedSubviews: [face, column, dot])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 12
        row.isUserInteractionEnabled = false
        addSubview(row)
        addSubview(separator)
        for view in [row, highlight, face] { view.translatesAutoresizingMaskIntoConstraints = false }
        NSLayoutConstraint.activate([
            face.widthAnchor.constraint(equalToConstant: look.face),
            face.heightAnchor.constraint(equalToConstant: look.face),
            row.topAnchor.constraint(equalTo: topAnchor, constant: look.padding),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -look.padding),
            // Rows reach into the page's padding (margin 0 -10 and the like).
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: look.inset),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -look.inset),
            highlight.leadingAnchor.constraint(equalTo: leadingAnchor, constant: -look.outset),
            highlight.trailingAnchor.constraint(equalTo: trailingAnchor, constant: look.outset),
            highlight.topAnchor.constraint(equalTo: topAnchor),
            highlight.bottomAnchor.constraint(equalTo: bottomAnchor),
            separator.leadingAnchor.constraint(equalTo: leadingAnchor, constant: look.lineInset),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor),
            look.line == .above ? separator.topAnchor.constraint(equalTo: topAnchor) : separator.bottomAnchor.constraint(equalTo: bottomAnchor),
            heightAnchor.constraint(greaterThanOrEqualToConstant: look.face + 2 * look.padding),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(_ model: ConversationRowModel, context: MessengerContext, separator showsLine: Bool) {
        let theme = context.theme
        self.theme = theme
        face.configure(model.face, theme: theme, media: context.media)
        name.set(model.name, color: theme.ink)
        time.set(model.time, color: theme.ink3)
        preview.set(model.preview, color: model.unread ? theme.ink : theme.ink2)
        if model.unread {
            preview.font = MessengerFont.font(14, .medium, traits: traitCollection)
        }
        dot.backgroundColor = theme.fill
        dot.isHidden = !model.unread
        separator.backgroundColor = theme.line
        separator.isHidden = !showsLine || look.line == .none
        var parts = [model.name, model.preview, model.time]
        if model.unread { parts.append(context.strings.unreadCount(model.unreadCount)) }
        accessibilityLabel = parts.joined(separator: ", ")
    }

    override func applyPressed(_ pressed: Bool) {
        highlight.backgroundColor = pressed ? theme?.bg2 : .clear
    }
}
#endif
