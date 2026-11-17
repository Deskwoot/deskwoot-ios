#if canImport(UIKit)
import UIKit

// MARK: - Day lines, activity lines, dividers (design 2.10.3)

final class SystemLineCell: UICollectionViewCell {
    static let reuseId = "line"
    private let label = DrawnLabel()
    private let lineStart = UIView()
    private let lineEnd = UIView()
    private var isDivider = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        label.numberOfLines = 0
        label.textAlignment = .center
        for view in [lineStart, lineEnd, label] { contentView.addSubview(view) }
        isAccessibilityElement = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(_ content: ThreadItem.Content, env: ThreadEnvironment) {
        let theme = env.theme
        isDivider = false
        switch content {
        case .dayLine(let text):
            label.attributedText = env.text(text, font: env.fonts.day, color: theme.ink3, alignment: .center, kern: 0.02)
            accessibilityTraits = .header
            accessibilityIdentifier = "deskwoot.dayLine"
        case .activity(let text):
            label.attributedText = env.text(text, font: env.fonts.line, color: theme.ink3, alignment: .center)
            accessibilityTraits = .staticText
            accessibilityIdentifier = "deskwoot.activity"
        case .divider(let text):
            isDivider = true
            label.attributedText = env.text(text, font: env.fonts.divider, color: theme.ink3, lineHeight: 1.3, alignment: .center)
            accessibilityTraits = .header
            accessibilityIdentifier = "deskwoot.divider"
        default:
            break
        }
        lineStart.isHidden = !isDivider
        lineEnd.isHidden = !isDivider
        lineStart.backgroundColor = theme.line
        lineEnd.backgroundColor = theme.line
        accessibilityLabel = label.attributedText?.string
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let bounds = contentView.bounds
        let padding: CGFloat = isDivider ? 0 : 20
        let maxText = isDivider ? bounds.width - 2 * (16 + 10) : bounds.width - 2 * padding
        let size = label.attributedText?.measured(width: maxText) ?? .zero
        label.frame = CGRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
        if isDivider {
            lineStart.frame = CGRect(x: 0, y: bounds.midY, width: max(16, label.frame.minX - 10), height: 1)
            lineEnd.frame = CGRect(x: label.frame.maxX + 10, y: bounds.midY, width: max(16, bounds.width - label.frame.maxX - 10), height: 1)
        }
    }

    static func height(_ content: ThreadItem.Content, width: CGFloat, env: ThreadEnvironment) -> CGFloat {
        switch content {
        case .dayLine(let text):
            return env.text(text, font: env.fonts.day, color: .label, alignment: .center).measured(width: width - 40).height
        case .activity(let text):
            return env.text(text, font: env.fonts.line, color: .label, alignment: .center).measured(width: width - 40).height + 16
        case .divider(let text):
            return env.text(text, font: env.fonts.divider, color: .label, lineHeight: 1.3, alignment: .center).measured(width: width - 52).height
        default:
            return 0
        }
    }
}

// MARK: - Typing (design 2.10.9)

final class TypingCell: UICollectionViewCell {
    static let reuseId = "typing"
    private let face = FaceView()
    private let chip = UIView()
    private let chipShape = CAShapeLayer()
    private let dots = (0..<3).map { _ in UIView() }
    private let pill = UIView()
    private let toolLabel = DrawnLabel()
    private let shimmer = CAGradientLayer()
    private var item: TypingItem?
    private weak var env: ThreadEnvironment?

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.addSubview(face)
        contentView.addSubview(chip)
        chip.layer.addSublayer(chipShape)
        for dot in dots {
            dot.layer.cornerRadius = 3
            chip.addSubview(dot)
        }
        contentView.addSubview(pill)
        pill.layer.borderWidth = 1
        pill.addSubview(toolLabel)
        isAccessibilityElement = true
        accessibilityTraits = .updatesFrequently
        accessibilityIdentifier = "deskwoot.typing"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(_ item: TypingItem, env: ThreadEnvironment) {
        self.item = item
        self.env = env
        let theme = env.theme
        face.configure(item.face, theme: theme, media: env.media)
        chipShape.fillColor = env.incomingBubble.resolvedColor(with: traitCollection).cgColor
        for dot in dots { dot.backgroundColor = theme.ink3 }
        let tool = item.toolLine
        chip.isHidden = tool != nil
        pill.isHidden = tool == nil
        if let tool {
            pill.backgroundColor = theme.bg2
            pill.layer.borderColor = theme.line.resolvedColor(with: traitCollection).cgColor
            toolLabel.attributedText = env.text(tool, font: env.fonts.tool, color: theme.ink3, lineHeight: 1.3)
        }
        accessibilityLabel = tool ?? env.strings(.isTyping, item.name)
        setNeedsLayout()
        startAnimating()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let env else { return }
        let rtl = env.rightToLeft
        let width = contentView.bounds.width
        let height = contentView.bounds.height
        var faceFrame = CGRect(x: 0, y: height - 28, width: 28, height: 28)
        var chipFrame = CGRect(x: 36, y: height - 34, width: 6 * 3 + 5 * 2 + 30, height: 34)
        let toolSize = toolLabel.attributedText?.measured(width: width - 36 - 24) ?? .zero
        var pillFrame = CGRect(x: 36, y: height - toolSize.height - 12, width: toolSize.width + 24, height: toolSize.height + 12)
        if rtl {
            faceFrame = faceFrame.mirrored(in: width)
            chipFrame = chipFrame.mirrored(in: width)
            pillFrame = pillFrame.mirrored(in: width)
        }
        face.frame = faceFrame
        chip.frame = chipFrame
        pill.frame = pillFrame
        pill.layer.cornerRadius = pillFrame.height / 2
        toolLabel.frame = CGRect(x: 12, y: 6, width: toolSize.width, height: toolSize.height)
        chipShape.path = cornerPath(chip.bounds, topLeft: 18, topRight: 18, bottomRight: rtl ? 6 : 18, bottomLeft: rtl ? 18 : 6).cgPath
        for (index, dot) in dots.enumerated() {
            dot.frame = CGRect(x: 15 + CGFloat(index) * 11, y: 14, width: 6, height: 6)
        }
        shimmer.frame = toolLabel.bounds.insetBy(dx: -toolLabel.bounds.width, dy: 0)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { startAnimating() }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if let item, let env { configure(item, env: env) }
    }

    /// Dots bounce in 1.2 s, 0.15 s apart; the tool line shimmers in 2 s (design 1.8).
    private func startAnimating() {
        guard !UIAccessibility.isReduceMotionEnabled, let env else { return }
        for (index, dot) in dots.enumerated() where dot.layer.animation(forKey: "bounce") == nil {
            let bounce = CAKeyframeAnimation(keyPath: "transform.translation.y")
            bounce.values = [0, -4, 0, 0]
            bounce.keyTimes = [0, 0.3, 0.6, 1]
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = [0.45, 1, 0.45, 0.45]
            fade.keyTimes = [0, 0.3, 0.6, 1]
            let group = CAAnimationGroup()
            group.animations = [bounce, fade]
            group.duration = 1.2
            group.repeatCount = .infinity
            group.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            group.beginTime = CACurrentMediaTime() + Double(index) * 0.15
            dot.layer.add(group, forKey: "bounce")
        }
        if !pill.isHidden {
            let ink = env.theme.ink.resolvedColor(with: traitCollection)
            shimmer.colors = [UIColor.black.withAlphaComponent(0.45).cgColor, UIColor.black.cgColor, UIColor.black.withAlphaComponent(0.45).cgColor]
            shimmer.locations = [0.35, 0.5, 0.65]
            shimmer.startPoint = CGPoint(x: 0, y: 0.5)
            shimmer.endPoint = CGPoint(x: 1, y: 0.5)
            toolLabel.layer.mask = shimmer
            toolLabel.attributedText = toolLabel.attributedText.map { text in
                let copy = NSMutableAttributedString(attributedString: text)
                copy.addAttribute(.foregroundColor, value: ink, range: NSRange(location: 0, length: copy.length))
                return copy
            }
            if shimmer.animation(forKey: "sweep") == nil {
                let sweep = CABasicAnimation(keyPath: "transform.translation.x")
                sweep.fromValue = -toolLabel.bounds.width
                sweep.toValue = toolLabel.bounds.width
                sweep.duration = 2
                sweep.repeatCount = .infinity
                shimmer.add(sweep, forKey: "sweep")
            }
        }
    }

    static func height(_ item: TypingItem, width: CGFloat, env: ThreadEnvironment) -> CGFloat {
        if let tool = item.toolLine {
            return max(28, env.text(tool, font: env.fonts.tool, color: .label, lineHeight: 1.3).measured(width: width - 60).height + 12)
        }
        return 34
    }
}

// MARK: - Choice, start and fixed buttons (design 2.10.10)

final class ButtonsCell: UICollectionViewCell {
    static let reuseId = "buttons"
    weak var delegate: ThreadCellDelegate?
    private var buttons: [ChatOptionButton] = []
    private let failure = DrawnLabel()
    private var item: ButtonsItem?
    private weak var env: ThreadEnvironment?

    override init(frame: CGRect) {
        super.init(frame: frame)
        failure.numberOfLines = 0
        contentView.addSubview(failure)
        accessibilityIdentifier = "deskwoot.buttons"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(_ item: ButtonsItem, env: ThreadEnvironment) {
        self.item = item
        self.env = env
        while buttons.count < item.buttons.count {
            let button = ChatOptionButton()
            contentView.addSubview(button)
            buttons.append(button)
        }
        for (index, button) in buttons.enumerated() {
            guard index < item.buttons.count else {
                button.isHidden = true
                continue
            }
            let model = item.buttons[index]
            button.isHidden = false
            button.configure(model, kind: item.kind, env: env)
            button.isEnabled = !item.busy
            button.onTap = { [weak self] in
                Haptics.tap()
                self?.delegate?.press(model.action)
            }
        }
        failure.isHidden = !item.failed
        failure.attributedText = env.text(env.strings(.sendFailed), font: env.fonts.small, color: env.theme.error, lineHeight: 1.4)
        var elements: [Any] = Array(buttons.prefix(item.buttons.count))
        if item.failed { elements.append(failure) }
        accessibilityElements = elements
        accessibilityLabel = env.strings(.chatOptions)
        accessibilityContainerType = .semanticGroup
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let item, let env else { return }
        let frames = ButtonsCell.frames(item, width: contentView.bounds.width, env: env)
        for (button, frame) in zip(buttons, frames.buttons) {
            button.frame = env.rightToLeft ? frame.mirrored(in: contentView.bounds.width) : frame
        }
        if let rect = frames.failure {
            failure.frame = env.rightToLeft ? rect.mirrored(in: contentView.bounds.width) : rect
        }
    }

    /// Klartext indents by the face (36); choices stack, fixed buttons wrap.
    /// Empfang's pills sit at the end edge (design 2.10.10).
    static func frames(_ item: ButtonsItem, width: CGFloat, env: ThreadEnvironment) -> (buttons: [CGRect], failure: CGRect?, height: CGFloat) {
        let indent: CGFloat = env.style.choices == .outlined ? 36 : 0
        let available = width - indent
        let atEnd = env.style.fixedAtEnd
        var frames: [CGRect] = []
        var y: CGFloat = 0
        switch item.kind {
        case .choices:
            for button in item.buttons {
                let size = ChatOptionButton.size(button, kind: .choices, maxWidth: available, env: env)
                let x = env.style.choices == .pill ? width - size.width : indent
                frames.append(CGRect(x: x, y: y, width: env.style.choices == .pill ? size.width : available, height: size.height))
                y += size.height + 8
            }
            y -= 8
        case .fixed:
            var x = indent
            var rowHeight: CGFloat = 0
            var rowStart = 0
            func closeRow(_ end: Int) {
                // Empfang: each row of pills moves to the end edge.
                guard atEnd, end > rowStart else { return }
                let used = frames[end - 1].maxX - indent
                let shift = available - used
                for index in rowStart..<end { frames[index].origin.x += shift }
            }
            for button in item.buttons {
                let size = ChatOptionButton.size(button, kind: .fixed, maxWidth: available, env: env)
                if x > indent && x + size.width > width {
                    closeRow(frames.count)
                    rowStart = frames.count
                    x = indent
                    y += rowHeight + 8
                    rowHeight = 0
                }
                frames.append(CGRect(x: x, y: y, width: size.width, height: size.height))
                x += size.width + 8
                rowHeight = max(rowHeight, size.height)
            }
            closeRow(frames.count)
            y += rowHeight
        }
        var failure: CGRect?
        if item.failed {
            let size = env.text(env.strings(.sendFailed), font: env.fonts.small, color: .label, lineHeight: 1.4).measured(width: available)
            failure = CGRect(x: indent, y: y + 6, width: available, height: size.height)
            y += 6 + size.height
        }
        return (frames, failure, ceil(y))
    }

    static func height(_ item: ButtonsItem, width: CGFloat, env: ThreadEnvironment) -> CGFloat {
        frames(item, width: width, env: env).height
    }
}

/// One option: Klartext's outlined row with a chevron, or a fixed button with its icon.
final class ChatOptionButton: PressableControl {
    private let label = DrawnLabel()
    private let icon = IconView(.chevronRight)
    private var kind: ButtonsItem.Kind = .choices
    private var model: ButtonsItem.Button?
    private weak var env: ThreadEnvironment?

    override init(frame: CGRect) {
        super.init(frame: frame)
        label.numberOfLines = 0
        addSubview(label)
        addSubview(icon)
        layer.cornerCurve = .continuous
    }

    func configure(_ model: ButtonsItem.Button, kind: ButtonsItem.Kind, env: ThreadEnvironment) {
        self.model = model
        self.kind = kind
        self.env = env
        accessibilityLabel = model.label
        switch model.action {
        case .fynnResolved: accessibilityIdentifier = "deskwoot.fynn.resolved"
        case .fynnTeam: accessibilityIdentifier = "deskwoot.fynn.team"
        case .greeting: accessibilityIdentifier = "deskwoot.startButton"
        case .choice: accessibilityIdentifier = "deskwoot.choice"
        }
        restyle(pressed: false)
    }

    private func restyle(pressed: Bool) {
        guard let env, let model else { return }
        let theme = env.theme
        let style = env.style.choices
        switch kind {
        case .choices:
            icon.icon = .chevronRight
            icon.strokeWidth = 1.8
            switch style {
            case .outlined:
                // Klartext: a row in `bg`, a `line-2` border, the label in the brand's text color.
                layer.cornerRadius = 12
                layer.borderWidth = pressed ? 0 : 1
                layer.borderColor = theme.line2.resolvedColor(with: traitCollection).cgColor
                backgroundColor = pressed ? theme.brandSoft : theme.bg
                label.attributedText = env.text(model.label, font: env.fonts.choice, color: theme.brandText, lineHeight: 1.4)
                icon.tintColor = theme.brandText.withAlphaComponent(0.7)
                icon.isHidden = false
            case .pill:
                // Empfang: a pill with a 1.5 pt border in the brand's text color, no chevron.
                layer.cornerRadius = bounds.height / 2
                layer.borderWidth = 1.5
                layer.borderColor = theme.brandText.resolvedColor(with: traitCollection).cgColor
                backgroundColor = pressed ? theme.brandSoft : theme.eCard
                label.attributedText = env.text(model.label, font: ChatOptionButton.pillFont(env), color: theme.brandText, lineHeight: 1.4)
                icon.isHidden = true
            case .card:
                // Direkt: a full width card in `bg`, a line, the label in ink; pressed the brand border.
                layer.cornerRadius = 14
                layer.borderWidth = 1
                layer.borderColor = (pressed ? theme.brandText : theme.line).resolvedColor(with: traitCollection).cgColor
                backgroundColor = theme.bg
                label.attributedText = env.text(model.label, font: env.fonts.choice, color: theme.ink, lineHeight: 1.4)
                icon.tintColor = theme.ink3
                icon.isHidden = false
            }
        case .fixed:
            switch style {
            case .outlined:
                layer.cornerRadius = 10
                layer.borderWidth = 0
                backgroundColor = pressed ? theme.bg3 : theme.bg2
            case .pill:
                // Empfang: a pill on `e-card` with a `line-2` border, the label in ink.
                layer.cornerRadius = bounds.height / 2
                layer.borderWidth = 1
                layer.borderColor = theme.line2.resolvedColor(with: traitCollection).cgColor
                backgroundColor = pressed ? theme.bg3 : theme.eCard
            case .card:
                // Direkt: `bg` with a line.
                layer.cornerRadius = 10
                layer.borderWidth = 1
                layer.borderColor = theme.line.resolvedColor(with: traitCollection).cgColor
                backgroundColor = pressed ? theme.bg3 : theme.bg
            }
            let ink = style == .pill || pressed ? theme.ink : theme.ink2
            label.attributedText = env.text(model.label, font: env.fonts.fixed, color: ink, lineHeight: 1.3)
            switch model.icon {
            case .check:
                icon.icon = .check
                icon.strokeWidth = 2
            case .person:
                icon.icon = .person
                icon.strokeWidth = 1.8
            case .none:
                break
            }
            icon.isHidden = model.icon == .none
            icon.tintColor = theme.ink3
        }
    }

    override func applyPressed(_ pressed: Bool) { restyle(pressed: pressed) }
    override func enabledChanged() { alpha = isEnabled ? 1 : 0.6 }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        restyle(pressed: isHighlighted)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
        let style = env?.style.choices ?? .outlined
        if style == .pill { layer.cornerRadius = bounds.height / 2 }
        // The icon grows with the text beside it.
        let side = env?.iconSide(16) ?? 16
        switch kind {
        case .choices:
            let padding = ChatOptionButton.choicePadding(style)
            let inner = bounds.inset(by: padding)
            let chevron: CGFloat = style == .pill ? 0 : side + 10
            label.frame = CGRect(x: inner.minX, y: inner.minY, width: inner.width - chevron, height: inner.height)
            icon.frame = CGRect(x: inner.maxX - side, y: bounds.midY - side / 2, width: side, height: side)
        case .fixed:
            let iconWidth: CGFloat = icon.isHidden ? 0 : side + 6
            icon.frame = CGRect(x: 12, y: bounds.midY - side / 2, width: side, height: side)
            let width = bounds.width - 24 - iconWidth
            let height = label.attributedText?.measured(width: width).height ?? 0
            label.frame = CGRect(x: 12 + iconWidth, y: (bounds.height - height) / 2, width: width, height: height)
        }
        if rtl {
            label.frame = label.frame.mirrored(in: bounds.width)
            icon.frame = icon.frame.mirrored(in: bounds.width)
        }
    }

    /// Klartext 11/14, Empfang's pill 9/15, Direkt's card 10/12/10/14.
    static func choicePadding(_ style: DesignStyle.ChoiceStyle) -> UIEdgeInsets {
        switch style {
        case .outlined: return UIEdgeInsets(top: 11, left: 14, bottom: 11, right: 14)
        case .pill: return UIEdgeInsets(top: 9, left: 15, bottom: 9, right: 15)
        case .card: return UIEdgeInsets(top: 10, left: 14, bottom: 10, right: 12)
        }
    }

    @MainActor
    static func pillFont(_ env: ThreadEnvironment) -> UIFont {
        MessengerFont.font(14, .semibold, traits: env.traits)
    }

    @MainActor
    static func size(_ model: ButtonsItem.Button, kind: ButtonsItem.Kind, maxWidth: CGFloat, env: ThreadEnvironment) -> CGSize {
        switch kind {
        case .choices:
            let style = env.style.choices
            let padding = choicePadding(style)
            if style == .pill {
                // Empfang: as wide as its words, up to the row.
                let text = env.text(model.label, font: pillFont(env), color: .label, lineHeight: 1.4).measured(width: maxWidth - padding.left - padding.right)
                return CGSize(width: min(maxWidth, text.width + padding.left + padding.right + 1), height: max(text.height, 16) + padding.top + padding.bottom)
            }
            let side = env.iconSide(16)
            let text = env.text(model.label, font: env.fonts.choice, color: .label, lineHeight: 1.4).measured(width: maxWidth - padding.left - padding.right - side - 10)
            return CGSize(width: maxWidth, height: max(text.height, side) + padding.top + padding.bottom)
        case .fixed:
            let iconWidth: CGFloat = model.icon == .none ? 0 : env.iconSide(16) + 6
            let text = env.text(model.label, font: env.fonts.fixed, color: .label, lineHeight: 1.3).measured(width: maxWidth - 24 - iconWidth)
            return CGSize(width: min(maxWidth, text.width + 24 + iconWidth), height: max(34, text.height + 14))
        }
    }
}
#endif
