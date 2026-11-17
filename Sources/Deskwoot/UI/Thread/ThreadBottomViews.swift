#if canImport(UIKit)
import UIKit

/// The queue, waiting and offline lines over the composer (design 2.10.12):
/// a tinted box with a pulsing dot.
final class NoticeLine: UIView {
    private let dot = UIView()
    private let label = UILabel()
    private var pulsing = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = 10
        dot.layer.cornerRadius = 4
        label.numberOfLines = 0
        addSubview(dot)
        addSubview(label)
        for view in [dot, label] { view.translatesAutoresizingMaskIntoConstraints = false }
        NSLayoutConstraint.activate([
            dot.widthAnchor.constraint(equalToConstant: 8),
            dot.heightAnchor.constraint(equalToConstant: 8),
            dot.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            dot.centerYAnchor.constraint(equalTo: label.firstBaselineAnchor, constant: -4),
            label.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
        ])
        isAccessibilityElement = true
        accessibilityTraits = [.staticText, .updatesFrequently]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(_ text: String, background: UIColor, dotColor: UIColor, theme: MessengerTheme, pulse: Bool) {
        let changed = label.attributedText?.string != text
        backgroundColor = background
        dot.backgroundColor = dotColor
        label.attributedText = .styled(text, font: MessengerFont.font(12, maxScale: MessengerFont.chromeScale), color: theme.ink3, lineHeight: 1.4)
        accessibilityLabel = text
        if changed && !isHidden { Speech.announce(text) }
        if pulse && !pulsing && !UIAccessibility.isReduceMotionEnabled {
            pulsing = true
            let animation = CABasicAnimation(keyPath: "opacity")
            animation.fromValue = 0.35
            animation.toValue = 1
            animation.duration = 0.8
            animation.autoreverses = true
            animation.repeatCount = .infinity
            animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            dot.layer.add(animation, forKey: "pulse")
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { pulsing = false }
    }
}

/// "New messages": shown while the visitor reads further up and a reply came in.
final class NewMessagesChip: PressableControl {
    private let label = UILabel()
    private let icon = IconView(.chevronDown, stroke: 2)

    override init(frame: CGRect) {
        super.init(frame: frame)
        addSubview(label)
        addSubview(icon)
        for view in [label, icon] { view.translatesAutoresizingMaskIntoConstraints = false }
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            icon.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 6),
            icon.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),
        ])
        accessibilityIdentifier = "deskwoot.newMessages"
    }

    func configure(_ theme: MessengerTheme, strings: Strings) {
        backgroundColor = theme.fill
        label.attributedText = .styled(strings(.newMessages), font: MessengerFont.font(13, .semibold, maxScale: MessengerFont.chromeScale), color: theme.onBrand)
        icon.tintColor = theme.onBrand
        accessibilityLabel = strings(.newMessages)
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.18
        layer.shadowRadius = 8
        layer.shadowOffset = CGSize(width: 0, height: 2)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
    }

    override func applyPressed(_ pressed: Bool) { alpha = pressed ? 0.85 : 1 }
}

/// "End conversation": a quiet text button under the composer (design 2.13.1).
final class EndConversationButton: PressableControl {
    private let label = UILabel()
    private var theme: MessengerTheme?

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = 8
        addSubview(label)
        label.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
        ])
        accessibilityIdentifier = "deskwoot.endConversation"
    }

    func configure(_ text: String, theme: MessengerTheme, busy: Bool) {
        self.theme = theme
        label.attributedText = .styled(text, font: MessengerFont.font(12.5, maxScale: MessengerFont.chromeScale), color: theme.ink3)
        accessibilityLabel = text
        isEnabled = !busy
        accessibilityTraits = busy ? [.button, .notEnabled, .updatesFrequently] : .button
    }

    override func applyPressed(_ pressed: Bool) {
        backgroundColor = pressed ? theme?.bg2 : .clear
    }
}
#endif
