#if canImport(UIKit)
import UIKit

/// Klartext's sub header (design 2.6 `k-head`): back, an optional face,
/// title and sub line, an optional extra button, close; 1 pt line under it.
final class SubHeaderView: UIView, MessengerHeader {
    var onBack: (() -> Void)?
    var onClose: (() -> Void)?

    private let back = IconButton(.chevronLeft, iconSize: 22, stroke: 2)
    private let close = IconButton(.close, iconSize: 20, stroke: 1.8)
    private var extraButton: IconButton?
    private var extraAction: (() -> Void)?
    private let face = FaceView()
    private let title = TextLabel(size: 15, weight: .semibold, lines: 1, maxScale: MessengerFont.chromeScale)
    private let subline = TextLabel(size: 12.5, lines: 1, maxScale: MessengerFont.chromeScale)
    private let dot = DotView(size: 8)
    private let subRow = UIStackView()
    private let titleColumn = UIStackView()
    private let row = HitStack()
    private let extraSlot = HitStack()
    private let line = Hairline()

    override init(frame: CGRect) {
        super.init(frame: frame)
        back.accessibilityIdentifier = "deskwoot.back"
        close.accessibilityIdentifier = "deskwoot.close"
        back.onTap = { [weak self] in self?.onBack?() }
        close.onTap = { [weak self] in self?.onClose?() }
        face.translatesAutoresizingMaskIntoConstraints = false
        face.widthAnchor.constraint(equalToConstant: 36).isActive = true
        face.heightAnchor.constraint(equalToConstant: 36).isActive = true
        subRow.axis = .horizontal
        subRow.spacing = 6
        subRow.alignment = .center
        subRow.addArrangedSubview(dot)
        subRow.addArrangedSubview(subline)
        titleColumn.axis = .vertical
        titleColumn.spacing = 1
        titleColumn.addArrangedSubview(title)
        titleColumn.addArrangedSubview(subRow)
        titleColumn.isAccessibilityElement = true
        titleColumn.accessibilityTraits = .header
        titleColumn.accessibilityIdentifier = "deskwoot.header.title"
        extraSlot.axis = .horizontal
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 10
        for view in [back, face, titleColumn, extraSlot, close] { row.addArrangedSubview(view) }
        row.setCustomSpacing(4, after: extraSlot)
        addSubview(row)
        addSubview(line)
        row.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            row.bottomAnchor.constraint(equalTo: line.topAnchor, constant: -10),
            row.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 10),
            row.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -10),
            heightAnchor.constraint(greaterThanOrEqualToConstant: 62),
            line.leadingAnchor.constraint(equalTo: leadingAnchor),
            line.trailingAnchor.constraint(equalTo: trailingAnchor),
            line.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        subline.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleColumn.setContentHuggingPriority(.defaultLow, for: .horizontal)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(_ content: HeaderContent, context: MessengerContext) {
        let theme = context.theme
        let strings = context.strings
        backgroundColor = theme.bg
        line.backgroundColor = theme.line
        back.apply(theme)
        close.apply(theme)
        back.accessibilityLabel = strings(.back)
        close.accessibilityLabel = strings(.close)
        back.isHidden = !content.showsBack
        title.set(content.title, color: theme.ink)
        if let sub = content.subline, !sub.isEmpty {
            subRow.isHidden = false
            subline.set(sub, color: theme.ink3)
        } else {
            subRow.isHidden = true
        }
        dot.isHidden = !content.online
        dot.backgroundColor = theme.ok
        if let faceValue = content.face {
            face.isHidden = false
            face.configure(faceValue, theme: theme, media: context.media)
        } else {
            face.isHidden = true
        }
        titleColumn.accessibilityLabel = [content.title, content.subline].compactMap { $0 }.joined(separator: ", ")
        extraSlot.arrangedSubviews.forEach { $0.removeFromSuperview() }
        extraAction = content.extra?.action
        if let extra = content.extra {
            let button = IconButton(extra.icon, iconSize: 19, stroke: 1.8)
            button.apply(theme)
            button.accessibilityLabel = extra.label
            button.accessibilityIdentifier = extra.identifier
            button.onTap = { [weak self] in self?.extraAction?() }
            extraSlot.addArrangedSubview(button)
            extraButton = button
        }
        extraSlot.isHidden = content.extra == nil
    }
}

/// Klartext's top bar on the start page and the help (design 2.7): the
/// logo, the business name and close; under it the "Conversation | Help"
/// switch when the help center is on.
final class KlartextTopBar: UIView {
    var onClose: (() -> Void)?
    var onSection: ((Int) -> Void)?

    private let logo = FaceView()
    private let name = TextLabel(size: 15, weight: .semibold, lines: 1, maxScale: MessengerFont.chromeScale)
    private let close = IconButton(.close, iconSize: 20, stroke: 1.8)
    private var segments: SegmentedSwitch?
    private let stack = HitStack()
    private let selected: Int

    init(context: MessengerContext, selected: Int) {
        self.selected = selected
        super.init(frame: .zero)
        let brandRow = HitStack(arrangedSubviews: [logo, name, close])
        brandRow.axis = .horizontal
        brandRow.alignment = .center
        brandRow.spacing = 10
        logo.translatesAutoresizingMaskIntoConstraints = false
        logo.widthAnchor.constraint(equalToConstant: 30).isActive = true
        logo.heightAnchor.constraint(equalToConstant: 30).isActive = true
        brandRow.heightAnchor.constraint(greaterThanOrEqualToConstant: 36).isActive = true
        name.isAccessibilityElement = true
        name.accessibilityTraits = .header
        close.accessibilityIdentifier = "deskwoot.close"
        close.onTap = { [weak self] in self?.onClose?() }
        stack.axis = .vertical
        stack.spacing = 12
        stack.addArrangedSubview(brandRow)
        addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            stack.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
        ])
        apply(context)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Every word and the switch anew: the language or the help center may
    /// change while the messenger is open.
    func apply(_ context: MessengerContext) {
        let theme = context.theme
        let strings = context.strings
        backgroundColor = theme.bg
        close.accessibilityLabel = strings(.close)
        let wantsSwitch = context.config?.helpCenterEnabled == true
        if wantsSwitch, segments == nil {
            let control = SegmentedSwitch(
                titles: [strings(.tabConversation), strings(.help)],
                identifiers: ["deskwoot.tab.conversation", "deskwoot.tab.help"]
            )
            control.select(selected, animated: false)
            control.onChange = { [weak self] index in self?.onSection?(index) }
            stack.addArrangedSubview(control)
            segments = control
        } else if !wantsSwitch, let control = segments {
            control.removeFromSuperview()
            segments = nil
        }
        segments?.setTitles([strings(.tabConversation), strings(.help)])
        segments?.accessibilityLabel = strings(.sections)
        guard let models = context.models else { return }
        logo.configure(models.people.businessLogo, theme: theme, media: context.media)
        name.set(models.people.businessName, color: theme.ink)
        close.apply(theme)
        segments?.apply(theme)
    }
}

/// A band colored background that also reaches up behind the top edge
/// (Empfang's hero and chat header), so a pull never shows a gap.
final class BandBacking: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Pins itself to `host`, from far above it down to its bottom.
    func pin(in host: UIView) {
        host.insertSubview(self, at: 0)
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            topAnchor.constraint(equalTo: host.topAnchor, constant: -400),
            bottomAnchor.constraint(equalTo: host.bottomAnchor),
            leadingAnchor.constraint(equalTo: host.leadingAnchor),
            trailingAnchor.constraint(equalTo: host.trailingAnchor),
        ])
    }
}

/// An icon button on Empfang's band: `on-band` at 88 %, pressed a 14 % tint.
@MainActor
func bandButton(_ icon: Icon, iconSize: CGFloat, stroke: CGFloat) -> IconButton {
    let button = IconButton(icon, iconSize: iconSize, stroke: stroke)
    button.restColor = { $0.onBand.withAlphaComponent(0.88) }
    button.pressedLook = { ($0.onBand.withAlphaComponent(0.14), $0.onBand) }
    return button
}

/// Empfang's bar (design 2.18 `e-bar`): back, the title 16/650 (an
/// article: its collection's name 14/600 in ink 2), an extra icon, close;
/// padding 10, at least 60 high, `bg`, a line under it.
final class EmpfangBar: UIView, MessengerHeader {
    var onBack: (() -> Void)?
    var onClose: (() -> Void)?

    private let small: Bool
    private let back = IconButton(.chevronLeft, iconSize: 22, stroke: 2)
    private let close = IconButton(.close, iconSize: 20, stroke: 1.8)
    private let title: TextLabel
    private let titleWrap = UIView()
    private let extraSlot = HitStack()
    private var extraAction: (() -> Void)?
    private let line = Hairline()
    private var titleLead: NSLayoutConstraint!

    init(small: Bool) {
        self.small = small
        title = small
            ? TextLabel(size: 14, weight: .semibold, lines: 1, maxScale: MessengerFont.chromeScale)
            : TextLabel(size: 16, weight: UIFont.Weight(0.35), lines: 1, maxScale: MessengerFont.chromeScale)
        super.init(frame: .zero)
        back.accessibilityIdentifier = "deskwoot.back"
        close.accessibilityIdentifier = "deskwoot.close"
        back.onTap = { [weak self] in self?.onBack?() }
        close.onTap = { [weak self] in self?.onClose?() }
        title.isAccessibilityElement = true
        title.accessibilityTraits = .header
        title.accessibilityIdentifier = "deskwoot.header.title"
        titleWrap.addSubview(title)
        title.translatesAutoresizingMaskIntoConstraints = false
        titleLead = title.leadingAnchor.constraint(equalTo: titleWrap.leadingAnchor, constant: 6)
        NSLayoutConstraint.activate([
            titleLead,
            title.trailingAnchor.constraint(equalTo: titleWrap.trailingAnchor),
            title.topAnchor.constraint(equalTo: titleWrap.topAnchor),
            title.bottomAnchor.constraint(equalTo: titleWrap.bottomAnchor),
        ])
        titleWrap.setContentHuggingPriority(.defaultLow, for: .horizontal)
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        extraSlot.axis = .horizontal
        let row = HitStack(arrangedSubviews: [back, titleWrap, extraSlot, close])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 8
        addSubview(row)
        addSubview(line)
        row.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            row.bottomAnchor.constraint(equalTo: line.topAnchor, constant: -10),
            row.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 10),
            row.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -10),
            heightAnchor.constraint(greaterThanOrEqualToConstant: 60),
            line.leadingAnchor.constraint(equalTo: leadingAnchor),
            line.trailingAnchor.constraint(equalTo: trailingAnchor),
            line.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(_ content: HeaderContent, context: MessengerContext) {
        let theme = context.theme
        let strings = context.strings
        backgroundColor = theme.bg
        line.backgroundColor = theme.line
        back.apply(theme)
        close.apply(theme)
        back.accessibilityLabel = strings(.back)
        close.accessibilityLabel = strings(.close)
        back.isHidden = !content.showsBack
        // The h2 keeps 6 from the edge without a back button (`.e-bar h2`).
        titleLead.constant = content.showsBack ? 0 : 6
        let text = content.collectionName ?? content.title
        title.set(text, color: small ? theme.ink2 : theme.ink)
        extraSlot.arrangedSubviews.forEach { $0.removeFromSuperview() }
        extraAction = content.extra?.action
        if let extra = content.extra {
            let button = IconButton(extra.icon, iconSize: 19, stroke: 1.8)
            button.apply(theme)
            button.accessibilityLabel = extra.label
            button.accessibilityIdentifier = extra.identifier
            button.onTap = { [weak self] in self?.extraAction?() }
            extraSlot.addArrangedSubview(button)
        }
        extraSlot.isHidden = content.extra == nil
    }
}

/// Empfang's chat header on the band (design 2.18 `e-chathead`): back,
/// the face 38, the name 15.5/650 and the sub line in `on-band` 80 %, the
/// online dot with a band colored ring, close; padding 10/10/12, at least 64.
final class EmpfangChatHeader: UIView, MessengerHeader {
    var onBack: (() -> Void)?
    var onClose: (() -> Void)?

    private let back = bandButton(.chevronLeft, iconSize: 22, stroke: 2)
    private let close = bandButton(.close, iconSize: 20, stroke: 1.8)
    private let face = FaceView()
    private let name = TextLabel(size: 15.5, weight: UIFont.Weight(0.35), lines: 1, maxScale: MessengerFont.chromeScale)
    private let subline = TextLabel(size: 12.5, lines: 1, maxScale: MessengerFont.chromeScale)
    private let dot = DotView(size: 8)
    private let subRow = UIStackView()
    private let column = UIStackView()
    private let backing = BandBacking()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backing.pin(in: self)
        back.accessibilityIdentifier = "deskwoot.back"
        close.accessibilityIdentifier = "deskwoot.close"
        back.onTap = { [weak self] in self?.onBack?() }
        close.onTap = { [weak self] in self?.onClose?() }
        face.translatesAutoresizingMaskIntoConstraints = false
        face.widthAnchor.constraint(equalToConstant: 38).isActive = true
        face.heightAnchor.constraint(equalToConstant: 38).isActive = true
        dot.layer.borderWidth = 2
        subRow.axis = .horizontal
        subRow.spacing = 6
        subRow.alignment = .center
        subRow.addArrangedSubview(dot)
        subRow.addArrangedSubview(subline)
        column.axis = .vertical
        column.addArrangedSubview(name)
        column.addArrangedSubview(subRow)
        column.isAccessibilityElement = true
        column.accessibilityTraits = .header
        column.accessibilityIdentifier = "deskwoot.header.title"
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        subline.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        column.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let row = HitStack(arrangedSubviews: [back, face, column, close])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 10
        addSubview(row)
        row.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
            row.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 10),
            row.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -10),
            heightAnchor.constraint(greaterThanOrEqualToConstant: 64),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(_ content: HeaderContent, context: MessengerContext) {
        let theme = context.theme
        let strings = context.strings
        backgroundColor = theme.band
        backing.backgroundColor = theme.band
        back.apply(theme)
        close.apply(theme)
        back.accessibilityLabel = strings(.back)
        close.accessibilityLabel = strings(.close)
        back.isHidden = !content.showsBack
        name.set(content.title, color: theme.onBand)
        if let sub = content.subline, !sub.isEmpty {
            subRow.isHidden = false
            subline.set(sub, color: theme.onBand.withAlphaComponent(0.8))
        } else {
            subRow.isHidden = true
        }
        dot.isHidden = !content.online
        dot.backgroundColor = theme.ok
        dot.layer.borderColor = theme.band.resolvedColor(with: traitCollection).cgColor
        if let value = content.face {
            face.isHidden = false
            face.configure(value, theme: theme, media: context.media)
        } else {
            face.isHidden = true
        }
        column.accessibilityLabel = [content.title, content.subline].compactMap { $0 }.joined(separator: ", ")
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        dot.layer.borderColor = backgroundColor?.resolvedColor(with: traitCollection).cgColor
    }
}

/// Direkt's header (design 2.18 `g-head`): the business's logo and name, the
/// sub line with the online dot, a "Help" button, the conversations button
/// with the count of other conversations that have an unread reply, close;
/// padding 12/14/10, at least 60, a line under it. The steps before a chat
/// use it with back and "Before we start".
final class DirektHead: UIView, MessengerHeader {
    var onBack: (() -> Void)?
    var onClose: (() -> Void)?

    private let form: Bool
    private let back = IconButton(.chevronLeft, iconSize: 22, stroke: 2)
    private let close = IconButton(.close, iconSize: 20, stroke: 1.8)
    private let logo = FaceView()
    private let name = TextLabel(size: 15, weight: UIFont.Weight(0.35), lines: 1, maxScale: MessengerFont.chromeScale)
    private let subline = TextLabel(size: 12.5, lines: 1, maxScale: MessengerFont.chromeScale)
    private let dot = DotView(size: 8)
    private let subRow = UIStackView()
    private let column = UIStackView()
    private let help = DirektHeaderButton(icon: .book, iconSize: 17)
    private let conversations = DirektHeaderButton(icon: .clock, iconSize: 18)
    private let line = Hairline()
    private weak var context: MessengerContext?

    init(form: Bool = false) {
        self.form = form
        super.init(frame: .zero)
        back.accessibilityIdentifier = "deskwoot.back"
        close.accessibilityIdentifier = "deskwoot.close"
        help.accessibilityIdentifier = "deskwoot.direkt.help"
        conversations.accessibilityIdentifier = "deskwoot.direkt.conversations"
        back.onTap = { [weak self] in self?.onBack?() }
        close.onTap = { [weak self] in self?.onClose?() }
        help.onTap = { [weak self] in self?.context?.navigator?.show(.help(focusSearch: false), animated: true) }
        conversations.onTap = { [weak self] in self?.context?.navigator?.show(.conversations, animated: true) }
        logo.translatesAutoresizingMaskIntoConstraints = false
        logo.widthAnchor.constraint(equalToConstant: 32).isActive = true
        logo.heightAnchor.constraint(equalToConstant: 32).isActive = true
        subRow.axis = .horizontal
        subRow.spacing = 6
        subRow.alignment = .center
        subRow.addArrangedSubview(dot)
        subRow.addArrangedSubview(subline)
        column.axis = .vertical
        column.spacing = 1
        column.addArrangedSubview(name)
        column.addArrangedSubview(subRow)
        column.isAccessibilityElement = true
        column.accessibilityTraits = .header
        column.accessibilityIdentifier = "deskwoot.header.title"
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        subline.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        column.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let views: [UIView] = form ? [back, column, close] : [logo, column, help, conversations, close]
        let row = HitStack(arrangedSubviews: views)
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 8
        addSubview(row)
        addSubview(line)
        row.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            row.bottomAnchor.constraint(equalTo: line.topAnchor, constant: -10),
            row.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -14),
            heightAnchor.constraint(greaterThanOrEqualToConstant: 60),
            line.leadingAnchor.constraint(equalTo: leadingAnchor),
            line.trailingAnchor.constraint(equalTo: trailingAnchor),
            line.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(_ content: HeaderContent, context: MessengerContext) {
        self.context = context
        let theme = context.theme
        let strings = context.strings
        backgroundColor = .clear
        line.backgroundColor = theme.line
        back.apply(theme)
        close.apply(theme)
        back.accessibilityLabel = strings(.back)
        close.accessibilityLabel = strings(.close)
        name.set(content.title, color: theme.ink)
        if let sub = content.subline, !sub.isEmpty, !form {
            subRow.isHidden = false
            subline.set(sub, color: theme.ink3)
        } else {
            subRow.isHidden = true
        }
        dot.isHidden = !content.online
        dot.backgroundColor = theme.ok
        if let face = content.face { logo.configure(face, theme: theme, media: context.media) }
        help.isHidden = form || context.config?.helpCenterEnabled != true
        help.configure(title: strings(.help), badge: 0, context: context)
        help.accessibilityLabel = strings(.help)
        conversations.configure(title: nil, badge: content.badge, context: context)
        conversations.accessibilityLabel = strings(.yourConversations)
        conversations.accessibilityValue = content.badge > 0 ? String(content.badge) : nil
        column.accessibilityLabel = [content.title, form ? nil : content.subline].compactMap { $0 }.joined(separator: ", ")
    }
}

/// A button of Direkt's header: 36 high, radius 10, `bg` with a 1 pt line
/// (`line-2` pressed); "Help" with its book, or the round clock with the
/// count badge at its top end corner.
final class DirektHeaderButton: PressableControl {
    private let icon: IconView
    private let iconSize: CGFloat
    private let label = TextLabel(size: 13.5, weight: .semibold, lines: 1, maxScale: MessengerFont.chromeScale)
    private let badge = UILabel()
    private let stack = UIStackView()
    private var theme: MessengerTheme?
    private var widthConstraint: NSLayoutConstraint!
    private var badgeWidth: NSLayoutConstraint!

    init(icon: Icon, iconSize: CGFloat) {
        self.icon = IconView(icon, stroke: 1.8)
        self.iconSize = iconSize
        super.init(frame: .zero)
        layer.cornerRadius = 10
        layer.cornerCurve = .continuous
        layer.borderWidth = 1
        stack.axis = .horizontal
        stack.spacing = 6
        stack.alignment = .center
        stack.isUserInteractionEnabled = false
        stack.addArrangedSubview(self.icon)
        stack.addArrangedSubview(label)
        addSubview(stack)
        badge.textAlignment = .center
        badge.layer.masksToBounds = true
        badge.layer.cornerRadius = 8.5
        badge.isHidden = true
        badge.isAccessibilityElement = false
        addSubview(badge)
        for view in [stack, self.icon, badge] { view.translatesAutoresizingMaskIntoConstraints = false }
        widthConstraint = widthAnchor.constraint(equalToConstant: 36)
        badgeWidth = badge.widthAnchor.constraint(equalToConstant: 17)
        NSLayoutConstraint.activate([
            badgeWidth,
            heightAnchor.constraint(equalToConstant: 36),
            self.icon.widthAnchor.constraint(equalToConstant: iconSize),
            self.icon.heightAnchor.constraint(equalToConstant: iconSize),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 0),
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            badge.topAnchor.constraint(equalTo: topAnchor, constant: -5),
            badge.trailingAnchor.constraint(equalTo: trailingAnchor, constant: 5),
            badge.heightAnchor.constraint(equalToConstant: 17),
        ])
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    func configure(title: String?, badge count: Int, context: MessengerContext) {
        let theme = context.theme
        self.theme = theme
        backgroundColor = theme.bg
        icon.tintColor = theme.ink2
        if let title {
            label.isHidden = false
            label.set(title, color: theme.ink)
            widthConstraint.isActive = false
            // Padding 0 12 around the book and the word.
            invalidateIntrinsicContentSize()
        } else {
            label.isHidden = true
            widthConstraint.isActive = true
        }
        badge.isHidden = count <= 0
        badge.text = count > 99 ? "99+" : String(count)
        badge.font = UIFont.systemFont(ofSize: 10.5, weight: .bold)
        // At least 17 wide, 4 of padding around the number.
        let textWidth = ((badge.text ?? "") as NSString).size(withAttributes: [.font: badge.font as Any]).width
        badgeWidth.constant = max(17, ceil(textWidth) + 8)
        badge.textColor = theme.onBrand
        badge.backgroundColor = theme.fill
        badge.layer.borderWidth = 2
        restyle(pressed: false)
    }

    override var intrinsicContentSize: CGSize {
        guard !label.isHidden else { return CGSize(width: 36, height: 36) }
        let width = stack.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).width + 24
        return CGSize(width: width, height: 36)
    }

    private func restyle(pressed: Bool) {
        guard let theme else { return }
        layer.borderColor = (pressed ? theme.line2 : theme.line).resolvedColor(with: traitCollection).cgColor
        // The badge's ring in the canvas color.
        badge.layer.borderColor = theme.gCanvas.resolvedColor(with: traitCollection).cgColor
    }

    override func applyPressed(_ pressed: Bool) { restyle(pressed: pressed) }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        restyle(pressed: isHighlighted)
    }
}

/// The head of one of Direkt's sheets (design 2.15): the grabber (a 36 x 4
/// mark, decoration only), back (in a collection and an article), the title
/// 18/700, close; padding 6/10/8/18.
final class DirektSheetHeader: UIView, MessengerHeader {
    var onBack: (() -> Void)?
    var onClose: (() -> Void)?

    private let kind: ScreenKind
    private let grabber = UIView()
    private let back = IconButton(.chevronLeft, iconSize: 22, stroke: 2)
    private let close = IconButton(.close, iconSize: 20, stroke: 1.8)
    private let title = TextLabel(size: 18, weight: .bold, lines: 1, maxScale: MessengerFont.chromeScale)

    init(kind: ScreenKind) {
        self.kind = kind
        let hasBack = kind == .collection || kind == .article
        super.init(frame: .zero)
        back.accessibilityIdentifier = "deskwoot.back"
        close.accessibilityIdentifier = "deskwoot.sheet.close"
        back.onTap = { [weak self] in self?.onBack?() }
        close.onTap = { [weak self] in self?.onClose?() }
        back.isHidden = !hasBack
        title.kernEm = -0.01
        title.isAccessibilityElement = true
        title.accessibilityTraits = .header
        title.accessibilityIdentifier = "deskwoot.header.title"
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        title.setContentHuggingPriority(.defaultLow, for: .horizontal)
        grabber.layer.cornerRadius = 2
        grabber.isAccessibilityElement = false
        let row = HitStack(arrangedSubviews: [back, title, close])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 4
        if hasBack { row.setCustomSpacing(4, after: back) }
        addSubview(grabber)
        addSubview(row)
        for view in [grabber, row] { view.translatesAutoresizingMaskIntoConstraints = false }
        NSLayoutConstraint.activate([
            grabber.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            grabber.centerXAnchor.constraint(equalTo: centerXAnchor),
            grabber.widthAnchor.constraint(equalToConstant: 36),
            grabber.heightAnchor.constraint(equalToConstant: 4),
            row.topAnchor.constraint(equalTo: grabber.bottomAnchor, constant: 6),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            // The back button pulls 8 into the start padding (`margin-inline-start: -8`).
            row.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: hasBack ? 10 : 18),
            row.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -10),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(_ content: HeaderContent, context: MessengerContext) {
        let theme = context.theme
        let strings = context.strings
        backgroundColor = .clear
        grabber.backgroundColor = theme.line2
        back.apply(theme)
        close.apply(theme)
        back.accessibilityLabel = strings(.back)
        close.accessibilityLabel = strings(.close)
        // A collection's sheet is titled with its name; the article's says "Help".
        title.set(kind == .collection ? (content.collectionName ?? content.title) : content.title, color: theme.ink)
    }
}

/// Empfang's tab bar (design 2.5): "Conversation" and "Help", each an icon
/// 24 over a 12/600 label; the current one in the brand's text color with
/// its icon filled with the soft tint. Padding 6 x 10, 6 + the home
/// indicator at the bottom, `bg`, a line on top. VoiceOver reads it as a
/// tab bar with the current tab selected; its words and colors follow the
/// language and the theme.
final class EmpfangTabBar: UIView, SectionBar {
    var onSection: ((MessengerSection) -> Void)?
    private let line = Hairline()
    private var tabs: [(control: PressableControl, glyph: IconView, label: TextLabel, section: MessengerSection)] = []
    private let selected: MessengerSection

    init(context: MessengerContext, selected: MessengerSection) {
        self.selected = selected
        super.init(frame: .zero)
        let row = HitStack()
        row.axis = .horizontal
        row.distribution = .fillEqually
        row.spacing = 4
        for (section, icon, identifier) in [
            (MessengerSection.conversation, Icon.chat, "deskwoot.tab.conversation"),
            (MessengerSection.help, Icon.book, "deskwoot.tab.help"),
        ] {
            let tab = PressableControl()
            tab.layer.cornerRadius = 12
            tab.accessibilityIdentifier = identifier
            let glyph = IconView(icon, stroke: 1.8)
            let label = TextLabel(size: 12, weight: .semibold, lines: 1, maxScale: MessengerFont.chromeScale)
            label.textAlignment = .center
            label.isAccessibilityElement = false
            let column = UIStackView(arrangedSubviews: [glyph, label])
            column.axis = .vertical
            column.alignment = .center
            column.spacing = 3
            column.isUserInteractionEnabled = false
            tab.addSubview(column)
            for view in [column, glyph] { view.translatesAutoresizingMaskIntoConstraints = false }
            NSLayoutConstraint.activate([
                glyph.widthAnchor.constraint(equalToConstant: 24),
                glyph.heightAnchor.constraint(equalToConstant: 24),
                column.topAnchor.constraint(equalTo: tab.topAnchor, constant: 7),
                column.bottomAnchor.constraint(equalTo: tab.bottomAnchor, constant: -5),
                column.centerXAnchor.constraint(equalTo: tab.centerXAnchor),
                column.leadingAnchor.constraint(greaterThanOrEqualTo: tab.leadingAnchor),
            ])
            tab.onTap = { [weak self] in
                guard let self, section != self.selected else { return }
                Haptics.tap()
                self.onSection?(section)
            }
            row.addArrangedSubview(tab)
            tabs.append((tab, glyph, label, section))
        }
        // A tab bar for VoiceOver: the tabs are its elements.
        isAccessibilityElement = false
        accessibilityTraits = .tabBar
        accessibilityElements = tabs.map(\.control)
        accessibilityIdentifier = "deskwoot.tabBar"
        addSubview(line)
        addSubview(row)
        row.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            line.topAnchor.constraint(equalTo: topAnchor),
            line.leadingAnchor.constraint(equalTo: leadingAnchor),
            line.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            row.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 10),
            row.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -10),
            row.bottomAnchor.constraint(equalTo: safeAreaLayoutGuide.bottomAnchor, constant: -6),
        ])
        apply(context)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// The words, colors and states anew (a language or theme change).
    func apply(_ context: MessengerContext) {
        let theme = context.theme
        let strings = context.strings
        backgroundColor = theme.bg
        line.backgroundColor = theme.line
        accessibilityLabel = strings(.sections)
        for (tab, glyph, label, section) in tabs {
            let title = section == .help ? strings(.help) : strings(.tabConversation)
            let current = section == selected
            tab.accessibilityLabel = title
            tab.accessibilityTraits = current ? [.button, .selected] : .button
            label.set(title, color: current ? theme.brandText : theme.ink3, alignment: .center)
            glyph.tintColor = current ? theme.brandText : theme.ink3
            glyph.outlineFill = current ? theme.brandSoft : nil
        }
    }
}
#endif
