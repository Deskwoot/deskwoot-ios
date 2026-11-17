#if canImport(UIKit)
import UIKit

/// A round icon button of the composer (attach, send, emoji).
final class CircleButton: UIButton {
    let glyph: IconView
    private let iconSide: CGFloat
    var restBackground: UIColor = .clear { didSet { if !isHighlighted { backgroundColor = restBackground } } }
    var pressedBackground: UIColor?
    var pressScale: CGFloat = 1

    init(_ icon: Icon, size: CGSize, iconSize: CGFloat, stroke: CGFloat) {
        glyph = IconView(icon, stroke: stroke)
        iconSide = iconSize
        super.init(frame: .zero)
        addSubview(glyph)
        layer.cornerRadius = min(size.width, size.height) / 2
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: size.width),
            heightAnchor.constraint(equalToConstant: size.height),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layoutSubviews() {
        super.layoutSubviews()
        glyph.frame = CGRect(x: (bounds.width - iconSide) / 2, y: (bounds.height - iconSide) / 2, width: iconSide, height: iconSide)
    }

    override var isHighlighted: Bool {
        didSet {
            UIView.animate(withDuration: isHighlighted ? 0 : 0.15) {
                self.transform = self.isHighlighted ? CGAffineTransform(scaleX: self.pressScale, y: self.pressScale) : .identity
                self.backgroundColor = self.isHighlighted ? (self.pressedBackground ?? self.restBackground) : self.restBackground
            }
        }
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx: min(0, (bounds.width - 44) / 2), dy: min(0, (bounds.height - 44) / 2)).contains(point)
    }
}

/// The composer's text field: grows to 5 lines, Return on a hardware
/// keyboard sends (Shift+Return: a new line; the on screen return key
/// always makes a new line).
final class GrowingTextView: UITextView {
    var onHardwareReturn: (() -> Void)?

    override var keyCommands: [UIKeyCommand]? {
        // While Japanese or Chinese input composes, Return confirms the
        // composition: no command may take it.
        guard markedTextRange == nil else { return nil }
        let send = UIKeyCommand(input: "\r", modifierFlags: [], action: #selector(hardwareReturn))
        send.wantsPriorityOverSystemBehavior = true
        let newline = UIKeyCommand(input: "\r", modifierFlags: .shift, action: #selector(hardwareNewline))
        newline.wantsPriorityOverSystemBehavior = true
        return [send, newline]
    }

    @objc private func hardwareReturn() {
        if markedTextRange != nil { return }
        onHardwareReturn?()
    }

    @objc private func hardwareNewline() {
        insertText("\n")
    }
}

/// The composer (design 2.11): status and error lines, the reply bar, then
/// the bar with the growing field, emoji, attach and send.
/// The help center article the next message carries, above the field
/// until it is sent or taken off with its x (design 2.10.11, the web's
/// composer card).
final class ComposerArticleChip: UIView {
    private let tile = UIView()
    private let icon = IconView(.doc, stroke: 1.8)
    private let label = UILabel()
    private let title = UILabel()
    private let info = UIView()
    let remove = IconButton(.close, size: 44, iconSize: 14, stroke: 2)

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = 12
        layer.cornerCurve = .continuous
        layer.borderWidth = 1
        tile.layer.cornerRadius = 8
        tile.addSubview(icon)
        title.numberOfLines = 2
        title.lineBreakMode = .byTruncatingTail
        let column = UIStackView(arrangedSubviews: [label, title])
        column.axis = .vertical
        let row = UIStackView(arrangedSubviews: [tile, column])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 10
        info.addSubview(row)
        addSubview(info)
        addSubview(remove)
        info.isAccessibilityElement = true
        info.accessibilityIdentifier = "deskwoot.composer.article"
        remove.accessibilityIdentifier = "deskwoot.composer.removeArticle"
        for view in [tile, icon, row, info, remove] { view.translatesAutoresizingMaskIntoConstraints = false }
        NSLayoutConstraint.activate([
            tile.widthAnchor.constraint(equalToConstant: 32),
            tile.heightAnchor.constraint(equalToConstant: 32),
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),
            icon.centerXAnchor.constraint(equalTo: tile.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: tile.centerYAnchor),
            row.topAnchor.constraint(equalTo: info.topAnchor),
            row.bottomAnchor.constraint(equalTo: info.bottomAnchor),
            row.leadingAnchor.constraint(equalTo: info.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: info.trailingAnchor),
            info.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            info.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
            info.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            info.trailingAnchor.constraint(equalTo: remove.leadingAnchor, constant: -2),
            remove.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            remove.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(greaterThanOrEqualToConstant: 48),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(_ article: HelpArticleRef, context: MessengerContext) {
        let theme = context.theme
        let strings = context.strings
        let direction: NSWritingDirection = strings.isRightToLeft ? .rightToLeft : .natural
        backgroundColor = theme.bg
        layer.borderColor = theme.line.resolvedColor(with: traitCollection).cgColor
        tile.backgroundColor = theme.brandSoft12
        icon.tintColor = theme.brandText
        label.attributedText = .styled(strings(.helpCenterArticle), font: MessengerFont.font(11.5, traits: traitCollection), color: theme.ink2, lineHeight: 1.3, direction: direction)
        title.attributedText = .styled(article.title, font: MessengerFont.font(13.5, .semibold, traits: traitCollection), color: theme.ink, lineHeight: 1.35, lineBreak: .byTruncatingTail, direction: direction)
        info.accessibilityLabel = "\(strings(.helpCenterArticle)), \(article.title)"
        remove.apply(theme)
        remove.accessibilityLabel = strings(.removeArticle)
    }
}

final class ComposerView: UIView, UITextViewDelegate {
    enum Mode: Equatable {
        case enabled
        /// The bot is replying: the field waits with its own placeholder.
        case waiting
    }

    var onSend: ((String) -> Void)?
    var onTextChange: ((String) -> Void)?
    var onEmoji: ((UIView) -> Void)?
    var onCancelReply: (() -> Void)?
    var onRemoveArticle: (() -> Void)?
    var onAttachUnavailable: (() -> Void)?
    var onHeightChange: (() -> Void)?

    let textView = GrowingTextView()
    let emojiButton = CircleButton(.emoji, size: CGSize(width: 34, height: 38), iconSize: 18, stroke: 2)
    let attachButton = CircleButton(.paperclip, size: CGSize(width: 38, height: 38), iconSize: 18, stroke: 2)
    let sendButton = CircleButton(.send, size: CGSize(width: 38, height: 38), iconSize: 18, stroke: 2.2)
    private let topLine = Hairline()
    private let column = UIStackView()
    private let statusStack = UIStackView()
    private let replyBar = UIView()
    private let replyStripe = UIView()
    private let replyAuthor = UILabel()
    private let replyText = UILabel()
    private let replyClose = IconButton(.close, size: 38, iconSize: 16, stroke: 2)
    let articleChip = ComposerArticleChip()
    private var article: HelpArticleRef?
    private let bar = UIView()
    private let placeholder = UILabel()
    private var heightConstraint: NSLayoutConstraint!
    private var mode: Mode = .enabled
    private var canSend = true
    private var hasFocus = false
    private weak var context: MessengerContext?
    private var placeholderKey: L = .typeMessage
    private var look = ComposerLook(topLine: true, paddingTop: 10, paddingBottom: 0, wrapper: \.bg, barRest: \.bg2, barBorder: nil, barShadow: false)
    private var columnTop: NSLayoutConstraint!
    private var columnBottom: NSLayoutConstraint!

    override init(frame: CGRect) {
        super.init(frame: frame)
        addSubview(topLine)
        addSubview(column)
        column.axis = .vertical
        column.spacing = 8
        statusStack.axis = .vertical
        statusStack.spacing = 8
        statusStack.isHidden = true
        column.addArrangedSubview(statusStack)
        column.addArrangedSubview(replyBar)
        column.addArrangedSubview(articleChip)
        column.addArrangedSubview(bar)
        replyBar.isHidden = true
        articleChip.isHidden = true
        articleChip.remove.onTap = { [weak self] in self?.onRemoveArticle?() }

        // Reply bar (design 2.10.8).
        replyBar.layer.cornerRadius = 8
        replyBar.clipsToBounds = true
        for view in [replyStripe, replyAuthor, replyText, replyClose] { replyBar.addSubview(view) }
        replyText.numberOfLines = 1
        replyClose.accessibilityIdentifier = "deskwoot.composer.cancelReply"
        replyClose.onTap = { [weak self] in self?.onCancelReply?() }

        // The bar.
        bar.layer.cornerRadius = 24
        bar.layer.cornerCurve = .continuous
        bar.layer.borderWidth = 1
        let field = UIView()
        field.addSubview(textView)
        field.addSubview(placeholder)
        field.addSubview(emojiButton)
        bar.addSubview(field)
        bar.addSubview(attachButton)
        bar.addSubview(sendButton)
        textView.backgroundColor = .clear
        textView.textContainer.lineFragmentPadding = 0
        textView.isScrollEnabled = false
        textView.delegate = self
        textView.accessibilityIdentifier = "deskwoot.composer.field"
        textView.onHardwareReturn = { [weak self] in self?.sendTapped() }
        placeholder.isAccessibilityElement = false
        placeholder.numberOfLines = 1
        emojiButton.accessibilityIdentifier = "deskwoot.composer.emoji"
        attachButton.accessibilityIdentifier = "deskwoot.composer.attach"
        sendButton.accessibilityIdentifier = "deskwoot.composer.send"
        sendButton.pressScale = 0.94
        emojiButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.onEmoji?(self.emojiButton)
        }, for: .touchUpInside)
        attachButton.addAction(UIAction { [weak self] _ in self?.onAttachUnavailable?() }, for: .touchUpInside)
        sendButton.addAction(UIAction { [weak self] _ in self?.sendTapped() }, for: .touchUpInside)
        let focusTap = UITapGestureRecognizer(target: self, action: #selector(focusField))
        field.addGestureRecognizer(focusTap)

        for view in [topLine, column, field, textView, placeholder, emojiButton, attachButton, sendButton, replyStripe, replyAuthor, replyText, replyClose] {
            view.translatesAutoresizingMaskIntoConstraints = false
        }
        heightConstraint = textView.heightAnchor.constraint(equalToConstant: 38)
        columnTop = column.topAnchor.constraint(equalTo: topAnchor, constant: 10)
        columnBottom = column.bottomAnchor.constraint(equalTo: bottomAnchor)
        NSLayoutConstraint.activate([columnTop, columnBottom])
        NSLayoutConstraint.activate([
            topLine.topAnchor.constraint(equalTo: topAnchor),
            topLine.leadingAnchor.constraint(equalTo: leadingAnchor),
            topLine.trailingAnchor.constraint(equalTo: trailingAnchor),
            column.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            column.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),

            field.topAnchor.constraint(equalTo: bar.topAnchor, constant: 5),
            field.bottomAnchor.constraint(equalTo: bar.bottomAnchor, constant: -5),
            field.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 16),
            attachButton.leadingAnchor.constraint(equalTo: field.trailingAnchor, constant: 2),
            sendButton.leadingAnchor.constraint(equalTo: attachButton.trailingAnchor, constant: 2),
            sendButton.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -5),
            sendButton.bottomAnchor.constraint(equalTo: bar.bottomAnchor, constant: -5),
            attachButton.bottomAnchor.constraint(equalTo: bar.bottomAnchor, constant: -5),

            textView.topAnchor.constraint(equalTo: field.topAnchor),
            textView.bottomAnchor.constraint(equalTo: field.bottomAnchor),
            textView.leadingAnchor.constraint(equalTo: field.leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: emojiButton.leadingAnchor),
            heightConstraint,
            emojiButton.trailingAnchor.constraint(equalTo: field.trailingAnchor),
            emojiButton.bottomAnchor.constraint(equalTo: field.bottomAnchor),
            placeholder.leadingAnchor.constraint(equalTo: textView.leadingAnchor),
            placeholder.trailingAnchor.constraint(equalTo: textView.trailingAnchor),
            placeholder.topAnchor.constraint(equalTo: textView.topAnchor, constant: 9),

            replyStripe.leadingAnchor.constraint(equalTo: replyBar.leadingAnchor),
            replyStripe.topAnchor.constraint(equalTo: replyBar.topAnchor),
            replyStripe.bottomAnchor.constraint(equalTo: replyBar.bottomAnchor),
            replyStripe.widthAnchor.constraint(equalToConstant: 3),
            replyAuthor.topAnchor.constraint(equalTo: replyBar.topAnchor, constant: 6),
            replyAuthor.leadingAnchor.constraint(equalTo: replyBar.leadingAnchor, constant: 10),
            replyAuthor.trailingAnchor.constraint(equalTo: replyClose.leadingAnchor, constant: -4),
            replyText.topAnchor.constraint(equalTo: replyAuthor.bottomAnchor),
            replyText.leadingAnchor.constraint(equalTo: replyAuthor.leadingAnchor),
            replyText.trailingAnchor.constraint(equalTo: replyAuthor.trailingAnchor),
            replyText.bottomAnchor.constraint(equalTo: replyBar.bottomAnchor, constant: -6),
            replyClose.trailingAnchor.constraint(equalTo: replyBar.trailingAnchor, constant: -4),
            replyClose.centerYAnchor.constraint(equalTo: replyBar.centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: - State

    var text: String {
        get { textView.text ?? "" }
        set {
            textView.text = newValue
            textChanged(notify: false)
        }
    }

    /// `look`: the design's surroundings (design 2.11): Klartext a line on
    /// top and padding 10/12/0; Empfang the same on `bg` with 4 below;
    /// Direkt no line, padding 6/12/0 and a bar on `bg` with a `line-2`
    /// border and a soft shadow.
    func apply(context: MessengerContext, mode: Mode, canSend: Bool, attachVisible: Bool, emojiVisible: Bool, placeholder key: L, look: ComposerLook) {
        self.context = context
        self.mode = mode
        self.canSend = canSend
        self.look = look
        placeholderKey = key
        let theme = context.theme
        let strings = context.strings
        backgroundColor = look.wrapper.map { theme[keyPath: $0] } ?? .clear
        topLine.backgroundColor = theme.line
        topLine.isHidden = !look.topLine
        columnTop.constant = look.paddingTop
        columnBottom.constant = -look.paddingBottom
        if look.barShadow {
            theme.applySoftShadow(to: bar.layer, traits: traitCollection)
        } else {
            bar.layer.shadowOpacity = 0
        }
        let font = MessengerFont.font(14.5, traits: traitCollection)
        textView.font = font
        textView.textColor = theme.ink
        textView.tintColor = theme.brandText
        let line = (20 / 14.5 * font.pointSize).rounded()
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = line
        paragraph.maximumLineHeight = line
        textView.typingAttributes = [.font: font, .foregroundColor: theme.ink, .paragraphStyle: paragraph]
        textView.textContainerInset = UIEdgeInsets(top: 9, left: 0, bottom: 9, right: 0)
        textView.accessibilityLabel = strings(.typeYourMessage)
        let waiting = mode == .waiting
        // The field keeps its focus and the keyboard while the bot replies;
        // typing waits (`shouldChangeTextIn`) and send is off (design 2.11.1).
        textView.isEditable = true
        textView.accessibilityHint = waiting ? strings(.botReplying) : nil
        placeholder.text = strings(waiting ? .botReplying : key)
        placeholder.font = font
        placeholder.textColor = theme.ink3
        emojiButton.isHidden = !emojiVisible
        emojiButton.glyph.tintColor = theme.ink3
        emojiButton.accessibilityLabel = strings(.pickEmoji)
        emojiButton.isEnabled = !waiting
        emojiButton.alpha = waiting ? 0.55 : 1
        attachButton.isHidden = !attachVisible
        attachButton.glyph.tintColor = theme.ink3
        attachButton.accessibilityLabel = strings(.attachFile)
        attachButton.isEnabled = !waiting
        attachButton.alpha = waiting ? 0.55 : 1
        sendButton.accessibilityLabel = strings(.sendMessage)
        replyBar.backgroundColor = theme.bg2
        replyStripe.backgroundColor = theme.brand
        replyClose.apply(theme)
        replyClose.accessibilityLabel = strings(.cancelReply)
        if let article { articleChip.configure(article, context: context) }
        restyleBar()
        updateSend()
        updateHeight()
    }

    /// The menu behind the paperclip; nil: a tap says why it is not possible yet.
    func setAttachMenu(_ menu: UIMenu?) {
        attachButton.menu = menu
        attachButton.showsMenuAsPrimaryAction = menu != nil
    }

    func showReply(author: String, text: String, context: MessengerContext) {
        let theme = context.theme
        replyAuthor.attributedText = .styled(author, font: MessengerFont.font(12, .semibold, traits: traitCollection), color: theme.brandText, direction: context.strings.isRightToLeft ? .rightToLeft : .natural)
        replyText.attributedText = .styled(text.replacingOccurrences(of: "\n", with: " "), font: MessengerFont.font(13, traits: traitCollection), color: theme.ink2, lineBreak: .byTruncatingTail, direction: context.strings.isRightToLeft ? .rightToLeft : .natural)
        replyBar.isAccessibilityElement = false
        replyBar.accessibilityLabel = context.strings(.replyingToMessage)
        if replyBar.isHidden {
            replyBar.isHidden = false
            replyBar.alpha = 0
            UIView.animate(withDuration: 0.16) { self.replyBar.alpha = 1 }
        }
        onHeightChange?()
    }

    func hideReply() {
        guard !replyBar.isHidden else { return }
        replyBar.isHidden = true
        onHeightChange?()
    }

    /// The help center article the next message carries, or none.
    func showArticle(_ article: HelpArticleRef?, context: MessengerContext) {
        self.article = article
        if let article { articleChip.configure(article, context: context) }
        guard articleChip.isHidden != (article == nil) else { return }
        articleChip.isHidden = article == nil
        onHeightChange?()
    }

    /// The lines above the bar: uploads, errors (design 2.11.4).
    func setStatusLines(_ lines: [(text: String, error: Bool)], context: MessengerContext) {
        let theme = context.theme
        let current = statusStack.arrangedSubviews.compactMap { ($0 as? StatusLine)?.text }
        guard current != lines.map(\.text) else { return }
        statusStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for line in lines {
            let view = StatusLine()
            view.configure(line.text, error: line.error, theme: theme)
            statusStack.addArrangedSubview(view)
            if line.error { Speech.announce(line.text) }
        }
        statusStack.isHidden = lines.isEmpty
        onHeightChange?()
    }

    private func restyleBar() {
        guard let theme = context?.theme else { return }
        bar.backgroundColor = hasFocus ? theme.bg : theme[keyPath: look.barRest]
        let rest = look.barBorder.map { theme[keyPath: $0] } ?? .clear
        bar.layer.borderColor = (hasFocus ? theme.brandText : rest).resolvedColor(with: traitCollection).cgColor
    }

    private func updateSend() {
        guard let theme = context?.theme else { return }
        let ready = canSend && mode == .enabled && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        sendButton.isEnabled = ready
        UIView.animate(withDuration: 0.15) {
            self.sendButton.restBackground = ready ? theme.fill : theme.bg3
            self.sendButton.glyph.tintColor = ready ? theme.onBrand : theme.ink3
        }
        // A fill without contrast against the panel gets its edge.
        let edge = ready ? theme.fillEdge.resolvedColor(with: traitCollection) : .clear
        sendButton.layer.borderColor = edge.cgColor
        sendButton.layer.borderWidth = edge.cgColor.alpha > 0 ? 1 : 0
    }

    /// One line is 38, each further line 20 more, 5 lines then it scrolls (design 2.11).
    private func updateHeight() {
        guard let font = textView.font else { return }
        let line = (20 / 14.5 * font.pointSize).rounded()
        let minimum = line + 18
        let maximum = line * 5 + 18
        let fitting = textView.sizeThatFits(CGSize(width: max(1, textView.bounds.width), height: .greatestFiniteMagnitude)).height
        let height = min(maximum, max(minimum, ceil(fitting)))
        textView.isScrollEnabled = fitting > maximum
        if heightConstraint.constant != height {
            heightConstraint.constant = height
            onHeightChange?()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateHeight()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        restyleBar()
        updateSend()
        if look.barShadow, let theme = context?.theme { theme.applySoftShadow(to: bar.layer, traits: traitCollection) }
    }

    // MARK: - Editing

    @objc private func focusField() {
        textView.becomeFirstResponder()
        let end = textView.endOfDocument
        textView.selectedTextRange = textView.textRange(from: end, to: end)
    }

    func insert(_ text: String) {
        guard mode == .enabled else { return }
        textView.insertText(text)
    }

    /// The server's limit (20,000 characters, counted as JavaScript does).
    static let maxLength = 20_000

    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        guard mode == .enabled else { return false }
        // Never more than the server takes; a paste over
        // it goes in up to the limit.
        let current = (textView.text ?? "") as NSString
        let room = Self.maxLength - (current.length - range.length)
        let incoming = text as NSString
        if incoming.length <= room { return true }
        if room > 0 {
            // Whole characters only: an emoji is never cut in half.
            var length = room
            let last = incoming.rangeOfComposedCharacterSequence(at: room - 1)
            if last.location + last.length > room { length = last.location }
            let fitting = incoming.substring(to: length)
            if let start = textView.position(from: textView.beginningOfDocument, offset: range.location),
               let end = textView.position(from: start, offset: range.length),
               let target = textView.textRange(from: start, to: end) {
                textView.replace(target, withText: fitting)
                textChanged(notify: true)
            }
        }
        return false
    }

    private func sendTapped() {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, canSend, mode == .enabled else { return }
        onSend?(value)
    }

    func textViewDidChange(_ textView: UITextView) {
        textChanged(notify: true)
    }

    private func textChanged(notify: Bool) {
        placeholder.isHidden = !(textView.text ?? "").isEmpty
        updateSend()
        updateHeight()
        if notify { onTextChange?(textView.text ?? "") }
    }

    func textViewDidBeginEditing(_ textView: UITextView) {
        hasFocus = true
        UIView.animate(withDuration: 0.15) { self.restyleBar() }
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        hasFocus = false
        UIView.animate(withDuration: 0.15) { self.restyleBar() }
    }
}

/// A quiet line above the composer: uploading, an error (design 2.11.4).
final class StatusLine: UIView {
    private let label = UILabel()
    private(set) var text = ""

    func configure(_ text: String, error: Bool, theme: MessengerTheme) {
        self.text = text
        layer.cornerRadius = 10
        backgroundColor = error ? theme.errorBg : theme.bg2
        label.numberOfLines = 0
        label.attributedText = .styled(text, font: MessengerFont.font(12, maxScale: MessengerFont.chromeScale), color: error ? theme.error : theme.ink2, lineHeight: 1.4)
        addSubview(label)
        label.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
        ])
        isAccessibilityElement = true
        accessibilityLabel = text
        accessibilityIdentifier = error ? "deskwoot.composer.error" : "deskwoot.composer.status"
    }
}

/// The emoji picker: 40 common emoji in 8 columns, above the button (design 2.11.3).
final class EmojiPopover: UIView {
    static let emoji = [
        "😀", "😃", "😄", "😁", "😅", "😂", "🤣", "🙂",
        "😉", "😊", "😍", "😘", "🤔", "😐", "😕", "🙁",
        "😢", "😭", "😤", "🥳", "😎", "🤯", "😴", "👍",
        "👎", "👋", "🙏", "👏", "💪", "🎉", "❤️", "🔥",
        "✨", "💯", "✅", "❓", "❗", "👀", "🙌", "🤝",
    ]
    var onPick: ((String) -> Void)?
    private var buttons: [UIButton] = []
    /// The grid scrolls when the space above the field is lower than it
    /// (landscape with the keyboard up).
    private let scroll = UIScrollView()
    /// 44 pt cells: as many columns as the width allows, 8 at most (the
    /// web's grid), 6 at least.
    private let columns: Int
    static let cell: CGFloat = 44

    /// `maxHeight`: the room the popover may take; it is never lower than
    /// one row.
    init(theme: MessengerTheme, maxWidth: CGFloat, maxHeight: CGFloat = .greatestFiniteMagnitude, language: String) {
        columns = max(6, min(8, Int((maxWidth - 16 + 2) / (Self.cell + 2))))
        let width = 16 + CGFloat(columns) * Self.cell + CGFloat(columns - 1) * 2
        super.init(frame: CGRect(x: 0, y: 0, width: width, height: 0))
        backgroundColor = theme.bg
        layer.cornerRadius = 16
        layer.borderWidth = 1
        layer.borderColor = theme.line.resolvedColor(with: traitCollection).cgColor
        theme.applySmallShadow(to: layer, traits: traitCollection)
        accessibilityViewIsModal = false
        accessibilityIdentifier = "deskwoot.emojiPicker"
        scroll.layer.cornerRadius = 16
        scroll.clipsToBounds = true
        scroll.showsHorizontalScrollIndicator = false
        addSubview(scroll)
        for value in Self.emoji {
            let button = UIButton(type: .custom)
            button.setTitle(value, for: .normal)
            button.titleLabel?.font = .systemFont(ofSize: 22)
            button.layer.cornerRadius = 8
            // VoiceOver names the emoji in the visitor's language.
            button.accessibilityLabel = value
            button.accessibilityLanguage = language
            button.addAction(UIAction { [weak self] _ in self?.onPick?(value) }, for: .touchUpInside)
            button.addAction(UIAction { [weak button] _ in button?.backgroundColor = theme.bg2 }, for: .touchDown)
            button.addAction(UIAction { [weak button] _ in button?.backgroundColor = .clear }, for: [.touchUpInside, .touchUpOutside, .touchCancel])
            scroll.addSubview(button)
            buttons.append(button)
        }
        let rows = (Self.emoji.count + columns - 1) / columns
        let full = 16 + CGFloat(rows) * Self.cell + CGFloat(rows - 1) * 2
        frame.size.height = min(full, max(maxHeight, 16 + Self.cell))
        scroll.contentSize = CGSize(width: width, height: full)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Where VoiceOver's focus lands when the panel opens.
    var firstEmoji: UIView? { buttons.first }

    override func layoutSubviews() {
        super.layoutSubviews()
        scroll.frame = bounds
        let side = Self.cell
        for (index, button) in buttons.enumerated() {
            let column = CGFloat(index % columns)
            let row = CGFloat(index / columns)
            button.frame = CGRect(x: 8 + column * (side + 2), y: 8 + row * (side + 2), width: side, height: side)
        }
    }
}
#endif
