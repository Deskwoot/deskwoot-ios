#if canImport(UIKit)
import UIKit

/// The help's search field (design 2.14.1): 48 high, bg 2, the search
/// icon, a clear button while there is text; focused: the brand border.
final class HelpSearchField: UIView, UITextFieldDelegate {
    let field = UITextField()
    private let icon = IconView(.search, stroke: 1.8)
    private let clear = IconButton(.close, size: 32, iconSize: 16, stroke: 1.8)
    private var theme: MessengerTheme?
    var onChange: ((String) -> Void)?
    var onSubmit: (() -> Void)?
    /// On Empfang's band the field keeps fixed light colors in both themes
    /// (white, ink #16162b, placeholder #82829a, a white focus border).
    var fixedLight = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = 12
        layer.cornerCurve = .continuous
        layer.borderWidth = 1
        field.returnKeyType = .search
        field.clearButtonMode = .never
        field.autocorrectionType = .no
        field.delegate = self
        field.adjustsFontForContentSizeCategory = true
        field.accessibilityIdentifier = "deskwoot.help.search"
        clear.accessibilityIdentifier = "deskwoot.help.clearSearch"
        clear.onTap = { [weak self] in
            self?.field.text = ""
            self?.changed()
        }
        field.addAction(UIAction { [weak self] _ in self?.changed() }, for: .editingChanged)
        field.addAction(UIAction { [weak self] _ in self?.restyle(focused: true) }, for: .editingDidBegin)
        field.addAction(UIAction { [weak self] _ in self?.restyle(focused: false) }, for: .editingDidEnd)
        for view in [icon, field, clear] {
            addSubview(view)
            view.translatesAutoresizingMaskIntoConstraints = false
        }
        icon.sizeWithText(19)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(greaterThanOrEqualToConstant: 48),
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            field.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 10),
            field.topAnchor.constraint(equalTo: topAnchor),
            field.bottomAnchor.constraint(equalTo: bottomAnchor),
            clear.leadingAnchor.constraint(equalTo: field.trailingAnchor, constant: 4),
            clear.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            clear.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(context: MessengerContext, text: String) {
        let theme = context.theme
        let strings = context.strings
        self.theme = theme
        field.font = MessengerFont.font(15)
        let ink = fixedLight ? RGBA(hex: "#16162b").uiColor : theme.ink
        let muted = fixedLight ? RGBA(hex: "#82829a").uiColor : theme.ink3
        field.textColor = ink
        field.tintColor = fixedLight ? RGBA(hex: "#16162b").uiColor : theme.brandText
        field.attributedPlaceholder = NSAttributedString(string: strings(.searchPlaceholder), attributes: [.foregroundColor: muted])
        field.accessibilityLabel = strings(.searchHelpAria)
        if field.text != text { field.text = text }
        icon.tintColor = muted
        clear.apply(theme)
        if fixedLight {
            clear.restColor = { _ in RGBA(hex: "#4e4e66").uiColor }
            clear.apply(theme)
        }
        clear.accessibilityLabel = strings(.clearSearch)
        clear.isHidden = text.isEmpty
        restyle(focused: field.isFirstResponder)
    }

    private func changed() {
        let text = String((field.text ?? "").prefix(HelpCenterClient.maxSearchLength))
        if field.text != text { field.text = text }
        clear.isHidden = text.isEmpty
        onChange?(text)
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        restyle(focused: field.isFirstResponder)
    }

    private func restyle(focused: Bool) {
        guard let theme else { return }
        if fixedLight {
            backgroundColor = .white
            layer.borderColor = (focused ? UIColor.white : UIColor.clear).cgColor
            return
        }
        backgroundColor = focused ? theme.bg : theme.bg2
        layer.borderColor = (focused ? theme.brandText : UIColor.clear).resolvedColor(with: traitCollection).cgColor
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        onSubmit?()
        return false
    }
}

/// How a row of the help looks in a design (design 2.14.1, 2.14.3,
/// 2.10.13): its padding, how far its pressed tint reaches past the text,
/// its line, the folder tile and where the article count goes.
struct HelpRowLook {
    enum Line { case none, below, above }
    enum Count { case end, thirdLine }

    var padding: CGFloat
    /// The pressed tint reaches this far past the text on each side.
    var outset: CGFloat
    var radius: CGFloat
    var line: Line
    /// The line keeps this far from the tint's edges.
    var lineInset: CGFloat
    /// The folder tile of a collection (0: none).
    var tile: CGFloat
    var tileRadius: CGFloat
    var tileGap: CGFloat
    var count: Count
    var collectionDetail: (size: CGFloat, lineHeight: CGFloat)
    var articleTitle: (size: CGFloat, weight: UIFont.Weight)
    /// A card of its own (Empfang's collections): `e-card` with a line.
    var card: Bool

    /// Klartext: rows on the page, an inset line under each.
    static let klartext = HelpRowLook(padding: 13, outset: 10, radius: 12, line: .below, lineInset: 10, tile: 0, tileRadius: 0, tileGap: 12,
                                      count: .end, collectionDetail: (13.5, 1.4), articleTitle: (14.5, .medium), card: false)
    /// Direkt's sheets: a folder tile 36 and the count at the end; articles
    /// get the line above the next one.
    static let direktCollection = HelpRowLook(padding: 12, outset: 8, radius: 12, line: .none, lineInset: 10, tile: 36, tileRadius: 10, tileGap: 12,
                                              count: .end, collectionDetail: (13, 1.45), articleTitle: (14.5, .medium), card: false)
    static let direktArticle = HelpRowLook(padding: 12, outset: 8, radius: 12, line: .above, lineInset: 10, tile: 0, tileRadius: 0, tileGap: 12,
                                           count: .end, collectionDetail: (13, 1.45), articleTitle: (14.5, .medium), card: false)
    /// Empfang: each collection a card with a folder tile 42 and the count
    /// as a 3rd line; articles inside one card.
    static let empfangCollection = HelpRowLook(padding: 14, outset: 0, radius: 16, line: .none, lineInset: 0, tile: 42, tileRadius: 12, tileGap: 14,
                                               count: .thirdLine, collectionDetail: (13, 1.4), articleTitle: (14.5, .medium), card: true)
    static let empfangArticle = HelpRowLook(padding: 11, outset: 0, radius: 10, line: .above, lineInset: 10, tile: 0, tileRadius: 0, tileGap: 12,
                                            count: .end, collectionDetail: (13, 1.45), articleTitle: (14.5, .medium), card: false)
    /// Empfang's start page: the suggested articles in the help card, no lines.
    static let empfangSuggested = HelpRowLook(padding: 11, outset: 0, radius: 10, line: .none, lineInset: 10, tile: 0, tileRadius: 0, tileGap: 12,
                                              count: .end, collectionDetail: (13, 1.45), articleTitle: (14.5, .medium), card: false)
    /// Direkt's tray under the composer: 14/600 titles, no lines.
    static let tray = HelpRowLook(padding: 9, outset: 0, radius: 10, line: .none, lineInset: 10, tile: 0, tileRadius: 0, tileGap: 12,
                                  count: .end, collectionDetail: (13, 1.45), articleTitle: (14, .semibold), card: false)
}

/// A row of the help: a collection (title, description, count) or an
/// article (title, description in results), a chevron, a line, as the
/// design's look says.
final class HelpRowView: PressableControl {
    private let look: HelpRowLook
    private let title = TextLabel(size: 15, weight: .semibold)
    private let detail: TextLabel
    private let count = TextLabel(size: 12.5, lines: 1)
    private let countLine = TextLabel(size: 12.5)
    private let tile = UIView()
    private let tileIcon = IconView(.folder, stroke: 1.8)
    private let chevron = IconView(.chevronRight, stroke: 1.8)
    private let highlight = UIView()
    private let separator = Hairline()
    private var theme: MessengerTheme?

    init(look: HelpRowLook = .klartext) {
        self.look = look
        detail = TextLabel(size: look.collectionDetail.size, lineHeight: look.collectionDetail.lineHeight)
        super.init(frame: .zero)
        highlight.layer.cornerRadius = look.radius
        highlight.layer.cornerCurve = .continuous
        highlight.isUserInteractionEnabled = false
        addSubview(highlight)
        if look.card {
            layer.cornerRadius = look.radius
            layer.cornerCurve = .continuous
            layer.borderWidth = 1
        }
        tile.layer.cornerRadius = look.tileRadius
        tile.layer.cornerCurve = .continuous
        tile.addSubview(tileIcon)
        tile.isHidden = true
        tile.isUserInteractionEnabled = false
        let column = UIStackView(arrangedSubviews: [title, detail, countLine])
        column.axis = .vertical
        column.spacing = 2
        countLine.isHidden = true
        let row = UIStackView(arrangedSubviews: [tile, column, count, chevron])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 10
        row.setCustomSpacing(look.tileGap, after: tile)
        row.isUserInteractionEnabled = false
        count.setContentHuggingPriority(.required, for: .horizontal)
        count.setContentCompressionResistancePriority(.required, for: .horizontal)
        addSubview(row)
        addSubview(separator)
        for view in [row, highlight, chevron, tile, tileIcon] { view.translatesAutoresizingMaskIntoConstraints = false }
        // Inside its own card the text keeps the padding on every side;
        // else it sits on the page's edge and only the tint reaches past it.
        let side: CGFloat = look.card ? look.padding : (look.outset == 0 ? 10 : 0)
        chevron.sizeWithText(18)
        NSLayoutConstraint.activate([
            tile.widthAnchor.constraint(equalToConstant: max(look.tile, 1)),
            tile.heightAnchor.constraint(equalToConstant: max(look.tile, 1)),
            tileIcon.centerXAnchor.constraint(equalTo: tile.centerXAnchor),
            tileIcon.centerYAnchor.constraint(equalTo: tile.centerYAnchor),
            tileIcon.widthAnchor.constraint(equalToConstant: 21),
            tileIcon.heightAnchor.constraint(equalToConstant: 21),
            row.topAnchor.constraint(equalTo: topAnchor, constant: look.padding),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -look.padding),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: side),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -side),
            highlight.leadingAnchor.constraint(equalTo: leadingAnchor, constant: -look.outset),
            highlight.trailingAnchor.constraint(equalTo: trailingAnchor, constant: look.outset),
            highlight.topAnchor.constraint(equalTo: topAnchor),
            highlight.bottomAnchor.constraint(equalTo: bottomAnchor),
            separator.leadingAnchor.constraint(equalTo: leadingAnchor, constant: look.lineInset - look.outset),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor, constant: look.outset - look.lineInset),
            look.line == .above ? separator.topAnchor.constraint(equalTo: topAnchor) : separator.bottomAnchor.constraint(equalTo: bottomAnchor),
            heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// A collection: title 15/600, description, the article count.
    func configureCollection(_ collection: HelpCollection, context: MessengerContext, separator showsLine: Bool) {
        let theme = context.theme
        let strings = context.strings
        self.theme = theme
        title.set(collection.name, color: theme.ink)
        detail.set(collection.description, color: theme.ink2)
        detail.isHidden = (collection.description ?? "").isEmpty
        let countText = collection.articleCount == 1 ? strings(.articleCountOne) : strings(.articleCount, String(collection.articleCount))
        count.set(countText, color: theme.ink3)
        count.isHidden = look.count != .end
        countLine.set(countText, color: theme.ink3)
        countLine.isHidden = look.count != .thirdLine
        tile.isHidden = look.tile == 0
        tile.backgroundColor = theme.brandSoft
        tileIcon.tintColor = theme.brandText
        if look.card {
            backgroundColor = theme.eCard
            layer.borderColor = theme.line.resolvedColor(with: traitCollection).cgColor
        }
        finish(theme: theme, separator: showsLine)
        accessibilityLabel = [collection.name, collection.description, countText].compactMap { $0 }.joined(separator: ", ")
        accessibilityIdentifier = "deskwoot.help.collection"
    }

    /// An article: title 14.5/500, the description in results and collections.
    func configureArticle(_ article: HelpArticleSummary, showsDescription: Bool, highlight query: String?, context: MessengerContext, separator showsLine: Bool) {
        let theme = context.theme
        self.theme = theme
        let font = MessengerFont.font(look.articleTitle.size, look.articleTitle.weight, traits: traitCollection)
        let text = NSMutableAttributedString(attributedString: .styled(article.title, font: font, color: theme.ink, lineHeight: 1.45, direction: context.strings.isRightToLeft ? .rightToLeft : .natural))
        if let query, !query.isEmpty {
            let range = (article.title as NSString).range(of: query, options: [.caseInsensitive, .diacriticInsensitive])
            if range.location != NSNotFound { text.addAttribute(.backgroundColor, value: theme.brandSoft, range: range) }
        }
        title.attributedText = text
        title.accessibilityLabel = article.title
        let description = showsDescription ? (article.description ?? "") : ""
        detail.set(description, color: theme.ink2)
        detail.isHidden = description.isEmpty
        count.isHidden = true
        countLine.isHidden = true
        tile.isHidden = true
        finish(theme: theme, separator: showsLine)
        accessibilityLabel = [article.title, description.isEmpty ? nil : description].compactMap { $0 }.joined(separator: ", ")
        accessibilityIdentifier = "deskwoot.help.article"
    }

    private func finish(theme: MessengerTheme, separator showsLine: Bool) {
        chevron.tintColor = theme.ink3
        separator.backgroundColor = theme.line
        separator.isHidden = !showsLine || look.line == .none
    }

    override func applyPressed(_ pressed: Bool) {
        guard let theme else { return }
        if look.card {
            // A card answers with a stronger border (`hover: line-2`).
            layer.borderColor = (pressed ? theme.line2 : theme.line).resolvedColor(with: traitCollection).cgColor
            return
        }
        highlight.backgroundColor = pressed ? theme.bg2 : .clear
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if look.card, let theme { layer.borderColor = theme.line.resolvedColor(with: traitCollection).cgColor }
    }
}

/// "Nothing that fits?" (design 2.14.2): starts a conversation with the
/// visitor's words already in the field.
final class AskCardView: UIView {
    private let title = TextLabel(size: 15, weight: .semibold)
    private let text = TextLabel(size: 14, lineHeight: 1.5)
    private let button = PrimaryButton()
    var onAsk: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = 14
        layer.cornerCurve = .continuous
        layer.borderWidth = 1
        let stack = UIStackView(arrangedSubviews: [title, text, button])
        stack.axis = .vertical
        stack.spacing = 2
        stack.setCustomSpacing(12, after: text)
        addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
        ])
        button.accessibilityIdentifier = "deskwoot.ask"
        button.onTap = { [weak self] in
            Haptics.tap()
            self?.onAsk?()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private weak var context: MessengerContext?

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if let context { configure(context: context) }
    }

    private var words: (title: String, text: String)?

    /// The help's ask (`nothingFitting` and the bot line); `words` set
    /// other ones (the article's "Still have questions?" and the team line).
    func configure(context: MessengerContext, words: (title: String, text: String)? = nil) {
        self.context = context
        if let words { self.words = words }
        guard let models = context.models else { return }
        let theme = context.theme
        layer.borderColor = theme.line.resolvedColor(with: traitCollection).cgColor
        title.set(self.words?.title ?? context.strings(.nothingFitting), color: theme.ink)
        text.set(self.words?.text ?? (models.botAnswers ?? models.replyLine), color: theme.ink2)
        button.title = models.askButton
        button.apply(theme)
    }
}

/// Empfang's ask card (design 2.7, `AskCardEmpfang`): one button, a card
/// with the title 15.5/650 over the text 13.5/1.4 and the round send
/// button 40 in the brand fill; pressed the border turns `line-2`.
final class EmpfangAskCard: PressableControl {
    private let title = TextLabel(size: 15.5, weight: UIFont.Weight(0.35))
    private let text = TextLabel(size: 13.5, lineHeight: 1.4)
    private let send = UIView()
    private let glyph = IconView(.send, stroke: 2.2)
    private var theme: MessengerTheme?

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = 16
        layer.cornerCurve = .continuous
        layer.borderWidth = 1
        let column = UIStackView(arrangedSubviews: [title, text])
        column.axis = .vertical
        column.spacing = 3
        send.layer.cornerRadius = 20
        send.addSubview(glyph)
        let row = UIStackView(arrangedSubviews: [column, send])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 14
        row.isUserInteractionEnabled = false
        addSubview(row)
        for view in [row, send, glyph] { view.translatesAutoresizingMaskIntoConstraints = false }
        NSLayoutConstraint.activate([
            send.widthAnchor.constraint(equalToConstant: 40),
            send.heightAnchor.constraint(equalToConstant: 40),
            glyph.centerXAnchor.constraint(equalTo: send.centerXAnchor),
            glyph.centerYAnchor.constraint(equalTo: send.centerYAnchor),
            glyph.widthAnchor.constraint(equalToConstant: 19),
            glyph.heightAnchor.constraint(equalToConstant: 19),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 16),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
        ])
    }

    func configure(title titleText: String, text bodyText: String, label: String, theme: MessengerTheme) {
        self.theme = theme
        backgroundColor = theme.eCard
        title.set(titleText, color: theme.ink)
        text.set(bodyText, color: theme.ink2)
        send.backgroundColor = theme.fill
        glyph.tintColor = theme.onBrand
        accessibilityLabel = [titleText, bodyText].joined(separator: ", ")
        accessibilityHint = label
        applyPressed(false)
        applyEdge()
    }

    /// The round send button, for tests.
    var sendCircle: UIView { send }

    /// A brand fill without contrast against the card (white, yellow) gets
    /// the edge of the edge rule, so the circle never disappears.
    private func applyEdge() {
        guard let theme else { return }
        let edge = theme.fillEdge.resolvedColor(with: traitCollection)
        send.layer.borderWidth = edge.cgColor.alpha > 0 ? 1 : 0
        send.layer.borderColor = edge.cgColor
    }

    override func applyPressed(_ pressed: Bool) {
        guard let theme else { return }
        layer.borderColor = (pressed ? theme.line2 : theme.line).resolvedColor(with: traitCollection).cgColor
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        applyPressed(isHighlighted)
        applyEdge()
    }
}

/// Empfang's card (`e-card`): `e-card` background, a 1 pt line, radius 16.
final class EmpfangCard: UIView {
    let stack = UIStackView()

    init(padding: NSDirectionalEdgeInsets, spacing: CGFloat = 0) {
        super.init(frame: .zero)
        layer.cornerRadius = 16
        layer.cornerCurve = .continuous
        layer.borderWidth = 1
        stack.axis = .vertical
        stack.spacing = spacing
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = padding
        addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private var theme: MessengerTheme?

    func apply(_ theme: MessengerTheme) {
        self.theme = theme
        backgroundColor = theme.eCard
        layer.borderColor = theme.line.resolvedColor(with: traitCollection).cgColor
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if let theme { apply(theme) }
    }
}

/// 3 pulsing placeholder rows while a list loads (design 2.14.5).
final class SkeletonRows: UIStackView {
    init(theme: MessengerTheme) {
        super.init(frame: .zero)
        axis = .vertical
        spacing = 18
        isLayoutMarginsRelativeArrangement = true
        directionalLayoutMargins = NSDirectionalEdgeInsets(top: 18, leading: 0, bottom: 18, trailing: 0)
        for _ in 0..<3 {
            let row = UIView()
            let long = UIView()
            let short = UIView()
            for bar in [long, short] {
                bar.backgroundColor = theme.bg2
                bar.layer.cornerRadius = 6
                row.addSubview(bar)
                bar.translatesAutoresizingMaskIntoConstraints = false
            }
            NSLayoutConstraint.activate([
                long.topAnchor.constraint(equalTo: row.topAnchor),
                long.leadingAnchor.constraint(equalTo: row.leadingAnchor),
                long.widthAnchor.constraint(equalTo: row.widthAnchor, multiplier: 0.8),
                long.heightAnchor.constraint(equalToConstant: 12),
                short.topAnchor.constraint(equalTo: long.bottomAnchor, constant: 8),
                short.leadingAnchor.constraint(equalTo: row.leadingAnchor),
                short.widthAnchor.constraint(equalTo: row.widthAnchor, multiplier: 0.45),
                short.heightAnchor.constraint(equalToConstant: 12),
                short.bottomAnchor.constraint(equalTo: row.bottomAnchor),
            ])
            addArrangedSubview(row)
        }
        isAccessibilityElement = false
        accessibilityElementsHidden = true
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, !UIAccessibility.isReduceMotionEnabled, layer.animation(forKey: "pulse") == nil else { return }
        let pulse = CAKeyframeAnimation(keyPath: "opacity")
        pulse.values = [1, 0.5, 1]
        pulse.duration = 1.4
        pulse.repeatCount = .infinity
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer.add(pulse, forKey: "pulse")
    }
}

/// A section label (`.lbl`, 13/600 ink 2).
@MainActor
func sectionLabel(_ text: String, theme: MessengerTheme) -> TextLabel {
    let label = TextLabel(size: 13, weight: .semibold)
    label.set(text, color: theme.ink2)
    label.accessibilityTraits = .header
    return label
}
#endif
