#if canImport(UIKit)
import UIKit

/// A control that dims or tints itself while pressed.
class PressableControl: UIControl {
    var onTap: (() -> Void)?
    /// The pressed look; subclasses override.
    func applyPressed(_ pressed: Bool) {}

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = true
        accessibilityTraits = .button
        // A closure action: it reaches the control without the app's
        // responder chain (also in tests without a host app).
        addAction(UIAction { [weak self] _ in self?.onTap?() }, for: .touchUpInside)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isHighlighted: Bool {
        didSet { if isHighlighted != oldValue { applyPressed(isHighlighted) } }
    }

    override var isEnabled: Bool {
        didSet {
            accessibilityTraits = isEnabled ? .button : [.button, .notEnabled]
            enabledChanged()
        }
    }

    func enabledChanged() {}

    /// Every control keeps a 44 pt touch target, whatever it draws.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let dx = max(0, (44 - bounds.width) / 2)
        let dy = max(0, (44 - bounds.height) / 2)
        return bounds.insetBy(dx: -dx, dy: -dy).contains(point)
    }
}

/// The primary button (design 2.2): full width, 48 high, radius 12, the
/// brand fill, 15/600 text in the on brand color, an optional icon.
final class PrimaryButton: PressableControl {
    private let label = UILabel()
    private let leadingIcon: IconView?
    private let trailingIcon: IconView?
    private let stack = UIStackView()
    private let overlay = UIView()
    private var theme: MessengerTheme?
    /// A pill as wide as its content (Empfang's floating "New conversation"
    /// and its ask bar button): radius half the height, padding 0 22, room
    /// for a shadow.
    var pill = false {
        didSet {
            clipsToBounds = !pill
            overlay.layer.cornerRadius = pill ? 0 : 0
            setNeedsLayout()
            invalidateIntrinsicContentSize()
        }
    }
    /// The pill's side padding (22 for the floating button, 18 in a bar).
    var pillPadding: CGFloat = 22 { didSet { invalidateIntrinsicContentSize() } }
    /// As wide as its title plus the side padding (16), with the usual
    /// corners: a compact button next to a field (the transcript's Send).
    var compact = false { didSet { invalidateIntrinsicContentSize() } }
    /// A shorter button (Empfang's ask bar: 42).
    var minHeight: CGFloat = 48 { didSet { minHeightConstraint.constant = minHeight; invalidateIntrinsicContentSize() } }
    private var minHeightConstraint: NSLayoutConstraint!

    init(leading: Icon? = nil, trailing: Icon? = nil, iconSize: CGFloat = 18) {
        leadingIcon = leading.map { IconView($0) }
        trailingIcon = trailing.map { IconView($0) }
        super.init(frame: .zero)
        layer.cornerRadius = 12
        layer.cornerCurve = .continuous
        clipsToBounds = true
        label.font = MessengerFont.font(15, .semibold, maxScale: MessengerFont.chromeScale)
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 0
        label.textAlignment = .center
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 8
        stack.isUserInteractionEnabled = false
        for icon in [leadingIcon].compactMap({ $0 }) { stack.addArrangedSubview(icon) }
        stack.addArrangedSubview(label)
        for icon in [trailingIcon].compactMap({ $0 }) { stack.addArrangedSubview(icon) }
        for icon in [leadingIcon, trailingIcon].compactMap({ $0 }) {
            // Grows with the title beside it.
            icon.sizeWithText(iconSize, maxScale: MessengerFont.chromeScale)
        }
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .vertical)
        overlay.backgroundColor = UIColor.white.withAlphaComponent(0.1)
        overlay.alpha = 0
        overlay.isUserInteractionEnabled = false
        addSubview(overlay)
        addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        overlay.translatesAutoresizingMaskIntoConstraints = false
        minHeightConstraint = heightAnchor.constraint(greaterThanOrEqualToConstant: 48)
        NSLayoutConstraint.activate([
            minHeightConstraint,
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 16),
            stack.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 12),
            overlay.leadingAnchor.constraint(equalTo: leadingAnchor),
            overlay.trailingAnchor.constraint(equalTo: trailingAnchor),
            overlay.topAnchor.constraint(equalTo: topAnchor),
            overlay.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    var title: String? {
        get { label.text }
        set {
            label.text = newValue
            accessibilityLabel = newValue
            invalidateIntrinsicContentSize()
        }
    }

    /// 48 high, or taller when large text needs it; never stretched by a stack.
    override var intrinsicContentSize: CGSize {
        let icons = [leadingIcon, trailingIcon].compactMap { $0 }.reduce(CGFloat(0)) { $0 + ($1.textScaledSide ?? 18) + 8 }
        if pill {
            let text = label.sizeThatFits(CGSize(width: 600, height: CGFloat.greatestFiniteMagnitude))
            return CGSize(width: ceil(text.width) + icons + 2 * pillPadding, height: max(minHeight, ceil(text.height) + 20))
        }
        if compact {
            let text = label.sizeThatFits(CGSize(width: 600, height: CGFloat.greatestFiniteMagnitude))
            return CGSize(width: ceil(text.width) + icons + 32, height: max(minHeight, ceil(text.height) + 24))
        }
        let width = bounds.width > 0 ? bounds.width - 32 - icons : 300
        let text = label.sizeThatFits(CGSize(width: max(40, width), height: CGFloat.greatestFiniteMagnitude))
        return CGSize(width: UIView.noIntrinsicMetric, height: max(minHeight, ceil(text.height) + 24))
    }

    private var measuredWidth: CGFloat = 0

    override func layoutSubviews() {
        super.layoutSubviews()
        if pill {
            layer.cornerRadius = bounds.height / 2
            overlay.layer.cornerRadius = bounds.height / 2
        }
        // A new width can wrap the label: measure again, once per width.
        if bounds.width != measuredWidth {
            measuredWidth = bounds.width
            invalidateIntrinsicContentSize()
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        invalidateIntrinsicContentSize()
        applyEdge()
    }

    func apply(_ theme: MessengerTheme) {
        self.theme = theme
        backgroundColor = theme.fill
        label.textColor = theme.onBrand
        leadingIcon?.tintColor = theme.onBrand
        trailingIcon?.tintColor = theme.onBrand
        applyEdge()
    }

    /// The edge a fill without contrast gets.
    private func applyEdge() {
        guard let theme else { return }
        let edge = theme.fillEdge.resolvedColor(with: traitCollection)
        layer.borderWidth = edge.cgColor.alpha > 0 ? 1 : 0
        layer.borderColor = edge.cgColor
    }

    override func applyPressed(_ pressed: Bool) {
        UIView.animate(withDuration: 0.15) {
            self.overlay.alpha = pressed ? 1 : 0
            self.transform = pressed ? CGAffineTransform(scaleX: 0.98, y: 0.98) : .identity
        }
    }

    override func enabledChanged() {
        alpha = isEnabled ? 1 : 0.55
    }
}

/// The small icon button of the headers (design 2.2 `.ib`): 36 x 36,
/// radius 10, the icon in ink 2; pressed: the bg 3 tile and ink.
final class IconButton: PressableControl {
    let iconView: IconView
    private var theme: MessengerTheme?
    private let side: CGFloat
    private let iconSide: CGFloat
    /// Color of the icon at rest (ink 2 by default).
    var restColor: ((MessengerTheme) -> UIColor) = { $0.ink2 }
    /// Background and icon while pressed (bg 3 and ink by default; on
    /// Empfang's band `on-band` at 14 % and `on-band`).
    var pressedLook: ((MessengerTheme) -> (background: UIColor, icon: UIColor)) = { ($0.bg3, $0.ink) }

    init(_ icon: Icon, size: CGFloat = 36, iconSize: CGFloat, stroke: CGFloat? = nil) {
        iconView = IconView(icon, stroke: stroke)
        side = size
        iconSide = iconSize
        super.init(frame: .zero)
        layer.cornerRadius = 10
        layer.cornerCurve = .continuous
        addSubview(iconView)
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: size),
            heightAnchor.constraint(equalToConstant: size),
        ])
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        iconView.frame = CGRect(x: (bounds.width - iconSide) / 2, y: (bounds.height - iconSide) / 2, width: iconSide, height: iconSide)
    }

    func apply(_ theme: MessengerTheme) {
        self.theme = theme
        iconView.tintColor = restColor(theme)
        backgroundColor = .clear
    }

    override func applyPressed(_ pressed: Bool) {
        guard let theme else { return }
        let look = pressedLook(theme)
        UIView.animate(withDuration: 0.15) {
            self.backgroundColor = pressed ? look.background : .clear
            self.iconView.tintColor = pressed ? look.icon : self.restColor(theme)
        }
    }

    override func enabledChanged() {
        alpha = isEnabled ? 1 : 0.55
    }
}

/// Klartext's "Conversation | Help" switch (design 2.5): a bg 3 track with
/// the selected segment raised on bg.
final class SegmentedSwitch: UIView {
    private let track = UIView()
    private let thumb = UIView()
    private var buttons: [UIButton] = []
    private(set) var selectedIndex = 0
    var onChange: ((Int) -> Void)?
    private var theme: MessengerTheme?

    init(titles: [String], identifiers: [String]) {
        super.init(frame: .zero)
        track.layer.cornerRadius = 12
        track.layer.cornerCurve = .continuous
        thumb.layer.cornerRadius = 9
        thumb.layer.cornerCurve = .continuous
        addSubview(track)
        track.addSubview(thumb)
        for (index, title) in titles.enumerated() {
            let button = UIButton(type: .custom)
            button.setTitle(title, for: .normal)
            button.titleLabel?.font = MessengerFont.font(14, .semibold, maxScale: MessengerFont.chromeScale)
            button.titleLabel?.adjustsFontForContentSizeCategory = true
            button.titleLabel?.adjustsFontSizeToFitWidth = true
            button.titleLabel?.minimumScaleFactor = 0.7
            button.tag = index
            button.accessibilityIdentifier = identifiers[index]
            button.addAction(UIAction { [weak self, weak button] _ in if let button { self?.tapped(button) } }, for: .touchUpInside)
            track.addSubview(button)
            buttons.append(button)
        }
        accessibilityTraits = .tabBar
        accessibilityElements = buttons
        isAccessibilityElement = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var intrinsicContentSize: CGSize {
        let font = buttons.first?.titleLabel?.font ?? .systemFont(ofSize: 14)
        return CGSize(width: UIView.noIntrinsicMetric, height: max(42, ceil(font.lineHeight * 1.45) + 22))
    }

    func apply(_ theme: MessengerTheme) {
        self.theme = theme
        track.backgroundColor = theme.bg3
        thumb.backgroundColor = theme.bg
        thumb.layer.borderWidth = 1
        thumb.layer.borderColor = theme.line.resolvedColor(with: traitCollection).cgColor
        thumb.layer.shadowColor = UIColor(red: 20 / 255, green: 20 / 255, blue: 50 / 255, alpha: 1).cgColor
        thumb.layer.shadowOpacity = traitCollection.userInterfaceStyle == .dark ? 0.3 : 0.08
        thumb.layer.shadowRadius = 2
        thumb.layer.shadowOffset = CGSize(width: 0, height: 1)
        updateSelection(animated: false)
    }

    func select(_ index: Int, animated: Bool) {
        selectedIndex = index
        updateSelection(animated: animated)
    }

    /// New words (the language changed while the messenger is open).
    func setTitles(_ titles: [String]) {
        for (button, title) in zip(buttons, titles) where button.title(for: .normal) != title {
            button.setTitle(title, for: .normal)
        }
    }

    private func updateSelection(animated: Bool) {
        guard let theme else { return }
        for (index, button) in buttons.enumerated() {
            let selected = index == selectedIndex
            button.setTitleColor(selected ? theme.ink : theme.ink2, for: .normal)
            button.setTitleColor(theme.ink, for: .highlighted)
            button.accessibilityTraits = selected ? [.button, .selected] : .button
        }
        if animated {
            UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseOut]) { self.layoutThumb() }
        } else {
            layoutThumb()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        track.frame = bounds
        let inner = bounds.insetBy(dx: 3, dy: 3)
        let width = inner.width / CGFloat(max(1, buttons.count))
        let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
        for (index, button) in buttons.enumerated() {
            let slot = rtl ? buttons.count - 1 - index : index
            button.frame = CGRect(x: inner.minX + CGFloat(slot) * width, y: inner.minY, width: width, height: inner.height)
        }
        layoutThumb()
    }

    private func layoutThumb() {
        guard buttons.indices.contains(selectedIndex) else { return }
        thumb.frame = buttons[selectedIndex].frame
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if let theme { apply(theme) }
        invalidateIntrinsicContentSize()
    }

    private func tapped(_ sender: UIButton) {
        guard sender.tag != selectedIndex else { return }
        select(sender.tag, animated: true)
        onChange?(sender.tag)
    }
}

/// "Powered by Deskwoot" (design 3.9): 11.5 ink 3, the name in 650 ink 2.
final class PoweredByView: PressableControl {
    private let label = UILabel()
    private(set) var url: URL?

    override init(frame: CGRect) {
        super.init(frame: frame)
        label.numberOfLines = 0
        label.textAlignment = .center
        label.adjustsFontForContentSizeCategory = true
        addSubview(label)
        label.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor),
        ])
        accessibilityIdentifier = "deskwoot.poweredBy"
        accessibilityTraits = .link
    }

    func configure(url: URL?, strings: Strings, theme: MessengerTheme) {
        self.url = url
        isHidden = url == nil
        let small = MessengerFont.font(11.5, maxScale: MessengerFont.chromeScale)
        let strong = MessengerFont.font(11.5, .semibold, maxScale: MessengerFont.chromeScale)
        let text = NSMutableAttributedString(string: strings(.poweredBy) + " ", attributes: [.font: small, .foregroundColor: theme.ink3])
        text.append(NSAttributedString(string: strings(.deskwoot), attributes: [.font: strong, .foregroundColor: theme.ink2]))
        label.attributedText = text
        accessibilityLabel = text.string
    }

    override func applyPressed(_ pressed: Bool) {
        alpha = pressed ? 0.6 : 1
    }
}

/// A 1 pt line in the line color.
final class Hairline: UIView {
    init(color: UIColor? = nil) {
        super.init(frame: .zero)
        backgroundColor = color
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 1).isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

/// A round dot: unread (9, fill) or online (8, ok).
final class DotView: UIView {
    init(size: CGFloat) {
        super.init(frame: .zero)
        layer.cornerRadius = size / 2
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: size),
            heightAnchor.constraint(equalToConstant: size),
        ])
        isAccessibilityElement = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

/// A label with the web's line height, kept in step with Dynamic Type.
final class TextLabel: UILabel {
    var lineHeightMultiple: CGFloat = 1.45
    var kernEm: CGFloat = 0
    private var baseSize: CGFloat = 14
    private var weight: UIFont.Weight = .regular
    private var maxScale: CGFloat = MessengerFont.contentScale
    private var color: UIColor = .label
    private var alignmentValue: NSTextAlignment = .natural

    convenience init(size: CGFloat, weight: UIFont.Weight = .regular, lines: Int = 0, maxScale: CGFloat = MessengerFont.contentScale, lineHeight: CGFloat = 1.45) {
        self.init(frame: .zero)
        baseSize = size
        self.weight = weight
        self.maxScale = maxScale
        lineHeightMultiple = lineHeight
        numberOfLines = lines
        adjustsFontForContentSizeCategory = false
    }

    func set(_ text: String?, color: UIColor, alignment: NSTextAlignment = .natural) {
        self.color = color
        alignmentValue = alignment
        render(text)
        accessibilityLabel = text
    }

    private var rawText: String?

    private func render(_ text: String?) {
        rawText = text
        let font = MessengerFont.font(baseSize, weight, maxScale: maxScale, traits: traitCollection)
        guard let text else {
            attributedText = nil
            return
        }
        attributedText = .styled(
            text, font: font, color: color, lineHeight: lineHeightMultiple, kern: kernEm,
            alignment: alignmentValue, lineBreak: numberOfLines == 1 ? .byTruncatingTail : .byWordWrapping,
            direction: effectiveUserInterfaceLayoutDirection == .rightToLeft ? .rightToLeft : .natural
        )
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard rawText != nil else { return }
        if previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory
            || previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle
            || previousTraitCollection?.layoutDirection != traitCollection.layoutDirection {
            render(rawText)
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // The direction is known once the label is in the messenger.
        if window != nil, rawText != nil { render(rawText) }
    }
}

/// A text button whose touch area is at least 44 x 44,
/// whatever it draws.
final class TargetButton: UIButton {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let dx = max(0, (44 - bounds.width) / 2)
        let dy = max(0, (44 - bounds.height) / 2)
        return bounds.insetBy(dx: -dx, dy: -dy).contains(point)
    }
}

extension UIButton {
    /// A plain button with inner padding (the configuration way, iOS 15),
    /// with a touch area of at least 44 x 44.
    static func padded(_ insets: NSDirectionalEdgeInsets) -> UIButton {
        var configuration = UIButton.Configuration.plain()
        configuration.contentInsets = insets
        configuration.titleLineBreakMode = .byWordWrapping
        let button = TargetButton(configuration: configuration)
        button.configurationUpdateHandler = { button in
            button.configuration?.background.backgroundColor = .clear
        }
        return button
    }
}

/// Whether a touch at `point` belongs to one of `view`'s controls whose 44 pt
/// target reaches beyond `view`'s own bounds.
@MainActor
func touchReachesChild(of view: UIView, at point: CGPoint, with event: UIEvent?) -> Bool {
    view.subviews.contains { child in
        !child.isHidden && child.alpha > 0.01 && child.isUserInteractionEnabled
            && child.point(inside: view.convert(point, to: child), with: event)
    }
}

/// A stack that lets its small controls keep their whole 44 pt touch
/// target: a touch just outside the stack still reaches them.
final class HitStack: UIStackView {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        super.point(inside: point, with: event) || touchReachesChild(of: self, at: point, with: event)
    }
}

/// The same for a plain container.
class HitView: UIView {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        super.point(inside: point, with: event) || touchReachesChild(of: self, at: point, with: event)
    }
}

/// What VoiceOver says without a focus change. Queued: a second
/// announcement never cuts off the first.
@MainActor
enum Speech {
    /// Where announcements go (tests read them).
    static var poster: @MainActor (NSAttributedString) -> Void = { UIAccessibility.post(notification: .announcement, argument: $0) }

    static func announce(_ text: String) {
        guard !text.isEmpty else { return }
        poster(NSAttributedString(string: text, attributes: [.accessibilitySpeechQueueAnnouncement: true]))
    }
}

/// Where VoiceOver's focus goes when a layer opens or closes: into a
/// sheet, the viewer or the emoji panel, back to the control that opened
/// it. Tests read the posts.
@MainActor
enum AccessibilityFocus {
    static var poster: @MainActor (UIAccessibility.Notification, Any?) -> Void = { UIAccessibility.post(notification: $0, argument: $1) }

    static func moveTo(_ element: Any?, screen: Bool = true) {
        poster(screen ? .screenChanged : .layoutChanged, element)
    }

    /// The element VoiceOver is on now (nil without VoiceOver; tests set it).
    static var focused: @MainActor () -> UIView? = {
        UIAccessibility.focusedElement(using: .notificationVoiceOver) as? UIView
    }

    static var current: UIView? { focused() }
}

/// A layer over the screen whose content alone VoiceOver reaches while it
/// shows; its escape gesture closes it.
final class ModalLayer: UIView {
    var onEscape: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        accessibilityViewIsModal = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func accessibilityPerformEscape() -> Bool {
        onEscape?()
        return true
    }
}

/// A light tap for sends and button presses (iOS only).
@MainActor
enum Haptics {
    static func tap() {
        let generator = UIImpactFeedbackGenerator(style: .light)
        generator.impactOccurred()
    }
}

extension UIView {
    /// Shows or hides a view only when that changes. A stack view counts
    /// every `isHidden` write made inside an animation, so a view hidden and
    /// shown again in one pass (a cell configured during an animated update)
    /// can end up hidden while it still draws.
    func setShown(_ shown: Bool) {
        if isHidden == shown { isHidden = !shown }
    }
}
#endif
