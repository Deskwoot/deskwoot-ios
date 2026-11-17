#if canImport(UIKit)
import UIKit

/// Direkt's greeting block at the top of the chat (design 2.10.13): the
/// open conversation banner in a fresh chat, the bot's or the business's
/// face 48, the welcome 24/700, the greeting (its line breaks kept), the
/// team's faces with the team line.
final class LeadCell: UICollectionViewCell {
    static let reuseId = "lead"
    var onBanner: ((String) -> Void)?

    private let column = UIStackView()
    private let banner = OpenConversationBanner()
    private let face = FaceView()
    private let title = TextLabel(size: 24, weight: .bold, lineHeight: 1.2)
    private let greeting = TextLabel(size: 15, lineHeight: 1.5)
    private let teamFaces = FaceStackView()
    private let teamLine = TextLabel(size: 13, lineHeight: 1.45)
    private let teamRow = UIStackView()
    private var bannerId: String?

    override init(frame: CGRect) {
        super.init(frame: frame)
        title.kernEm = -0.015
        title.accessibilityTraits = .header
        face.translatesAutoresizingMaskIntoConstraints = false
        face.widthAnchor.constraint(equalToConstant: 48).isActive = true
        face.heightAnchor.constraint(equalToConstant: 48).isActive = true
        teamFaces.size = 22
        teamFaces.setContentHuggingPriority(.required, for: .horizontal)
        teamRow.axis = .horizontal
        teamRow.alignment = .center
        teamRow.spacing = 8
        teamRow.addArrangedSubview(teamFaces)
        teamRow.addArrangedSubview(teamLine)
        teamRow.isAccessibilityElement = true
        let hello = UIStackView(arrangedSubviews: [face, title, greeting, teamRow])
        hello.axis = .vertical
        hello.alignment = .leading
        hello.spacing = 10
        hello.setCustomSpacing(16, after: face)
        hello.setCustomSpacing(12, after: greeting)
        hello.isLayoutMarginsRelativeArrangement = true
        hello.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 2, bottom: 2, trailing: 2)
        column.axis = .vertical
        column.spacing = 14
        column.addArrangedSubview(banner)
        column.addArrangedSubview(hello)
        banner.onTap = { [weak self] in if let id = self?.bannerId { self?.onBanner?(id) } }
        banner.accessibilityIdentifier = "deskwoot.direkt.openConversation"
        contentView.addSubview(column)
        column.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: contentView.topAnchor),
            column.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            column.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            column.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
        ])
        accessibilityIdentifier = "deskwoot.direkt.greeting"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(_ lead: LeadItem, env: ThreadEnvironment) {
        let theme = env.theme
        let context = env.context
        bannerId = lead.banner?.id
        banner.isHidden = lead.banner == nil
        if let row = lead.banner { banner.configure(row, context: context) }
        face.configure(lead.face, theme: theme, media: env.media)
        title.set(lead.title, color: theme.ink)
        title.isHidden = lead.title.isEmpty
        greeting.set(lead.text, color: theme.ink2)
        greeting.isHidden = lead.text == nil
        teamFaces.configure(lead.teamFaces, theme: theme, media: env.media, ring: theme.gCanvas)
        teamLine.set(lead.teamLine, color: theme.ink3)
        teamRow.accessibilityLabel = lead.teamLine
    }
}

/// "Open conversation with Miriam": the newest conversation that still
/// runs, offered above a fresh chat (padding 10/12, radius 14, `bg`, a line).
final class OpenConversationBanner: PressableControl {
    private let face = FaceView()
    private let title = TextLabel(size: 13.5, weight: UIFont.Weight(0.35), lines: 2)
    private let preview = TextLabel(size: 13, lines: 1)
    private let dot = DotView(size: 9)
    private let chevron = IconView(.chevronRight, stroke: 1.8)
    private var theme: MessengerTheme?

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = 14
        layer.cornerCurve = .continuous
        layer.borderWidth = 1
        let text = UIStackView(arrangedSubviews: [title, preview])
        text.axis = .vertical
        let row = UIStackView(arrangedSubviews: [face, text, dot, chevron])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 12
        row.isUserInteractionEnabled = false
        addSubview(row)
        for view in [row, face, chevron] { view.translatesAutoresizingMaskIntoConstraints = false }
        chevron.sizeWithText(16)
        NSLayoutConstraint.activate([
            face.widthAnchor.constraint(equalToConstant: 32),
            face.heightAnchor.constraint(equalToConstant: 32),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
        ])
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        preview.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    func configure(_ row: ConversationRowModel, context: MessengerContext) {
        let theme = context.theme
        let strings = context.strings
        self.theme = theme
        backgroundColor = theme.bg
        face.configure(row.face, theme: theme, media: context.media)
        title.set(strings(.openConversationWith, row.name), color: theme.ink)
        preview.set(row.preview, color: theme.ink2)
        dot.backgroundColor = theme.fill
        dot.isHidden = !row.unread
        chevron.tintColor = theme.ink3
        var parts = [strings(.openConversationWith, row.name), row.preview]
        if row.unread { parts.append(strings.unreadCount(row.unreadCount)) }
        accessibilityLabel = parts.joined(separator: ", ")
        applyPressed(false)
    }

    override func applyPressed(_ pressed: Bool) {
        guard let theme else { return }
        layer.borderColor = (pressed ? theme.line2 : theme.line).resolvedColor(with: traitCollection).cgColor
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        applyPressed(isHighlighted)
    }
}

/// Direkt's tray under the composer (design 2.10.13): "This might already
/// help" and up to 2 articles that fit what the visitor types; a card on
/// `bg` with a line, radius 16 and the soft shadow, fading in 180 ms.
final class ArticleTrayView: UIView {
    var onOpen: ((HelpArticleSummary) -> Void)?
    private let card = UIView()
    private let label = TextLabel(size: 12.5, lines: 1)
    private let rows = UIStackView()
    private var shown: [HelpArticleSummary] = []
    private weak var context: MessengerContext?

    override init(frame: CGRect) {
        super.init(frame: frame)
        card.layer.cornerRadius = 16
        card.layer.cornerCurve = .continuous
        card.layer.borderWidth = 1
        rows.axis = .vertical
        let labelWrap = UIView()
        labelWrap.addSubview(label)
        let stack = UIStackView(arrangedSubviews: [labelWrap, rows])
        stack.axis = .vertical
        card.addSubview(stack)
        addSubview(card)
        for view in [card, stack, label] { view.translatesAutoresizingMaskIntoConstraints = false }
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: labelWrap.topAnchor),
            label.bottomAnchor.constraint(equalTo: labelWrap.bottomAnchor, constant: -4),
            label.leadingAnchor.constraint(equalTo: labelWrap.leadingAnchor, constant: 10),
            label.trailingAnchor.constraint(equalTo: labelWrap.trailingAnchor, constant: -10),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 10),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -6),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 6),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -6),
            card.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            card.bottomAnchor.constraint(equalTo: bottomAnchor),
            card.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            card.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
        ])
        accessibilityIdentifier = "deskwoot.direkt.tray"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ articles: [HelpArticleSummary], context: MessengerContext) {
        self.context = context
        guard articles.map(\.id) != shown.map(\.id) else { return }
        shown = articles
        let theme = context.theme
        card.backgroundColor = theme.bg
        card.layer.borderColor = theme.line.resolvedColor(with: traitCollection).cgColor
        theme.applySoftShadow(to: card.layer, traits: traitCollection)
        label.set(context.strings(.mightHelp), color: theme.ink3)
        rows.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for article in articles {
            let row = HelpRowView(look: .tray)
            row.configureArticle(article, showsDescription: false, highlight: nil, context: context, separator: false)
            row.onTap = { [weak self] in self?.onOpen?(article) }
            rows.addArrangedSubview(row)
        }
        let showing = !articles.isEmpty
        guard showing == isHidden else { return }
        isHidden = !showing
        if showing {
            UIAccessibility.post(notification: .layoutChanged, argument: self)
            guard !UIAccessibility.isReduceMotionEnabled else { return }
            alpha = 0
            transform = CGAffineTransform(translationX: 0, y: 6)
            UIView.animate(withDuration: 0.18, delay: 0, options: [.curveEaseOut]) {
                self.alpha = 1
                self.transform = .identity
            }
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard let theme = context?.theme else { return }
        card.layer.borderColor = theme.line.resolvedColor(with: traitCollection).cgColor
        theme.applySoftShadow(to: card.layer, traits: traitCollection)
    }
}
#endif
