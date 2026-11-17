#if canImport(UIKit)
import UIKit

/// A label that draws its text exactly the way `measured(width:)` measures
/// it (top aligned, every line), so a hand made layout never loses a last
/// line to a fraction of a point.
class DrawnLabel: UILabel {
    override init(frame: CGRect) {
        super.init(frame: frame)
        numberOfLines = 0
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func drawText(in rect: CGRect) {
        guard let text = attributedText, text.length > 0 else { return }
        text.draw(with: CGRect(x: 0, y: 0, width: bounds.width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
    }
}

/// A label whose links can be tapped: hit testing with TextKit on the same
/// text and width the label draws. VoiceOver reaches every link through a
/// custom action named by the link's text.
final class LinkLabel: DrawnLabel {
    var onLink: ((URL) -> Void)?
    private var links: [(range: NSRange, url: URL)] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = true
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped(_:))))
    }

    override var attributedText: NSAttributedString? {
        didSet {
            links = []
            guard let text = attributedText else {
                accessibilityCustomActions = nil
                return
            }
            text.enumerateAttribute(.link, in: NSRange(location: 0, length: text.length)) { value, range, _ in
                if let url = value as? URL { links.append((range, url)) }
            }
            accessibilityCustomActions = links.isEmpty ? nil : links.map { link in
                let name = (text.string as NSString).substring(with: link.range)
                return UIAccessibilityCustomAction(name: name) { [weak self] _ in
                    self?.onLink?(link.url)
                    return true
                }
            }
        }
    }

    /// Whether a point hits a link (the cell lets those taps through).
    func link(at point: CGPoint) -> URL? {
        guard !links.isEmpty, let text = attributedText else { return nil }
        let storage = NSTextStorage(attributedString: text)
        let manager = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: bounds.width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.maximumNumberOfLines = 0
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        let glyphRange = manager.glyphRange(for: container)
        let used = manager.usedRect(for: container)
        guard used.insetBy(dx: -4, dy: -4).contains(point) else { return nil }
        var fraction: CGFloat = 0
        let glyph = manager.glyphIndex(for: point, in: container, fractionOfDistanceThroughGlyph: &fraction)
        guard NSLocationInRange(glyph, glyphRange) else { return nil }
        let index = manager.characterIndexForGlyph(at: glyph)
        // A tap just past a line's end is no hit.
        let glyphRect = manager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
        guard glyphRect.insetBy(dx: -6, dy: -4).contains(point) else { return nil }
        return links.first { NSLocationInRange(index, $0.range) }?.url
    }

    @objc private func tapped(_ recognizer: UITapGestureRecognizer) {
        if let url = link(at: recognizer.location(in: self)) { onLink?(url) }
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer.view === self, gestureRecognizer is UITapGestureRecognizer {
            return link(at: gestureRecognizer.location(in: self)) != nil
        }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }
}

/// The quote of the message a reply answers (design 2.10.8): a 3 pt
/// stripe, the author and up to 2 lines of the quoted text.
final class QuoteView: PressableControl {
    private let stripe = UIView()
    private let author = UILabel()
    private let text = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = 8
        clipsToBounds = true
        addSubview(stripe)
        addSubview(author)
        addSubview(text)
        text.numberOfLines = 2
        author.numberOfLines = 1
    }

    func configure(_ quote: MessageItem.Quote, visitor: Bool, env: ThreadEnvironment) {
        let theme = env.theme
        backgroundColor = visitor ? theme.onBrand.withAlphaComponent(0.16) : theme.bg
        stripe.backgroundColor = visitor ? theme.onBrand.withAlphaComponent(0.85) : theme.brand
        let ink = visitor ? theme.onBrand : theme.ink
        author.isHidden = quote.author == nil
        author.attributedText = quote.author.map {
            env.text($0, font: env.fonts.quoteAuthor, color: visitor ? theme.onBrand : theme.brandText)
        }
        text.attributedText = env.text(quote.text, font: env.fonts.quoteText, color: ink.withAlphaComponent(0.85), lineHeight: 1.4)
        text.lineBreakMode = .byTruncatingTail
        isEnabled = quote.targetItemId != nil
        accessibilityLabel = [env.strings(.replyingToMessage), quote.author, quote.text].compactMap { $0 }.joined(separator: ", ")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        stripe.frame = CGRect(x: 0, y: 0, width: 3, height: bounds.height)
        let inner = bounds.inset(by: UIEdgeInsets(top: 5, left: 12, bottom: 5, right: 9))
        var y = inner.minY
        if !author.isHidden {
            let height = author.sizeThatFits(CGSize(width: inner.width, height: .greatestFiniteMagnitude)).height
            author.frame = CGRect(x: inner.minX, y: y, width: inner.width, height: ceil(height))
            y = author.frame.maxY
        }
        text.frame = CGRect(x: inner.minX, y: y, width: inner.width, height: inner.maxY - y)
        if effectiveUserInterfaceLayoutDirection == .rightToLeft {
            for view in [stripe, author, text] { view.frame = view.frame.mirrored(in: bounds.width) }
        }
    }

    override func applyPressed(_ pressed: Bool) { alpha = pressed ? 0.7 : 1 }
}

/// An image or a file inside a bubble (design 2.10.6), with the upload's
/// progress while it goes out.
final class AttachmentView: PressableControl {
    let imageView = UIImageView()
    private let fileIcon = IconView(.file, stroke: 2)
    /// Grows with the file name beside it.
    private var fileIconSide: CGFloat = 14
    private let nameLabel = UILabel()
    private let progressTrack = CAShapeLayer()
    private let progressRing = CAShapeLayer()
    private let dim = UIView()
    private var loadTask: Task<Void, Never>?
    private(set) var attachment: MessageItem.Attachment?
    var onImageSize: ((String) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = 8
        layer.cornerCurve = .continuous
        clipsToBounds = true
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        addSubview(imageView)
        addSubview(fileIcon)
        addSubview(nameLabel)
        dim.backgroundColor = UIColor.black.withAlphaComponent(0.35)
        dim.isUserInteractionEnabled = false
        addSubview(dim)
        for ring in [progressTrack, progressRing] {
            ring.fillColor = nil
            ring.lineWidth = 3
            ring.lineCap = .round
            dim.layer.addSublayer(ring)
        }
        progressTrack.strokeColor = UIColor.white.withAlphaComponent(0.35).cgColor
        progressRing.strokeColor = UIColor.white.cgColor
        nameLabel.lineBreakMode = .byTruncatingMiddle
    }

    deinit { loadTask?.cancel() }

    func configure(_ attachment: MessageItem.Attachment, visitor: Bool, delivery: MessageItem.Delivery, env: ThreadEnvironment) {
        let theme = env.theme
        if fileIconSide != env.iconSide(14) {
            fileIconSide = env.iconSide(14)
            setNeedsLayout()
        }
        let changed = attachment != self.attachment
        self.attachment = attachment
        imageView.isHidden = !attachment.isImage
        fileIcon.isHidden = attachment.isImage
        nameLabel.isHidden = attachment.isImage
        accessibilityLabel = attachment.isImage ? (attachment.name.isEmpty ? env.strings(.imageLabel) : attachment.name) : attachment.name
        accessibilityTraits = attachment.isImage ? [.image, .button] : .button
        accessibilityIdentifier = attachment.isImage ? "deskwoot.attachment.image" : "deskwoot.attachment.file"
        if attachment.isImage {
            backgroundColor = visitor ? theme.onBrand.withAlphaComponent(0.18) : theme.bg3
            if changed { load(attachment, env: env) }
        } else {
            backgroundColor = visitor ? theme.onBrand.withAlphaComponent(0.18) : UIColor.black.withAlphaComponent(0.05)
            let color = visitor ? theme.onBrand : theme.ink
            fileIcon.tintColor = color
            nameLabel.attributedText = env.text(attachment.name, font: env.fonts.file, color: color, lineBreak: .byTruncatingMiddle)
        }
        if case .uploading(let progress) = delivery {
            dim.isHidden = false
            dim.backgroundColor = attachment.isImage ? UIColor.black.withAlphaComponent(0.35) : .clear
            progressRing.strokeEnd = CGFloat(max(0.03, progress))
            progressTrack.strokeColor = (attachment.isImage ? UIColor.white.withAlphaComponent(0.35) : theme.onBrand.withAlphaComponent(0.3)).cgColor
            progressRing.strokeColor = (attachment.isImage ? UIColor.white : theme.onBrand).cgColor
            accessibilityValue = env.strings(.uploadingFile)
        } else {
            dim.isHidden = true
            accessibilityValue = nil
        }
        setNeedsLayout()
    }

    private func load(_ attachment: MessageItem.Attachment, env: ThreadEnvironment) {
        loadTask?.cancel()
        imageView.image = nil
        let media = env.media
        let pixels = ceil(MessageLayout.imageWidth * UIScreen.main.scale)
        if let hit = media.cachedImage(key: attachment.id, maxPixel: pixels) {
            imageView.image = hit
            return
        }
        // The visitor's own photo: its local preview until the stored copy is in.
        if let upload = attachment.uploadId {
            imageView.image = media.cachedImage(key: "up:" + upload, maxPixel: pixels)
        }
        guard let url = attachment.url else { return }
        let key = attachment.id
        let knewRatio = media.aspectRatio(key: key) != nil
        loadTask = Task { @MainActor [weak self] in
            let image = await media.image(key: key, link: url, maxPixel: pixels)
            guard let self, !Task.isCancelled, self.attachment?.id == key else { return }
            if let image { self.imageView.image = image }
            if !knewRatio && image != nil { self.onImageSize?(key) }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        imageView.frame = bounds
        dim.frame = bounds
        let iconSide = fileIconSide
        fileIcon.frame = CGRect(x: 8, y: (bounds.height - iconSide) / 2, width: iconSide, height: iconSide)
        nameLabel.frame = CGRect(x: 8 + iconSide + 6, y: 0, width: max(0, bounds.width - iconSide - 22), height: bounds.height)
        if effectiveUserInterfaceLayoutDirection == .rightToLeft {
            fileIcon.frame = fileIcon.frame.mirrored(in: bounds.width)
            nameLabel.frame = nameLabel.frame.mirrored(in: bounds.width)
            nameLabel.textAlignment = .right
        }
        let isImage = attachment?.isImage ?? false
        let side: CGFloat = isImage ? 36 : 14
        let center = isImage ? CGPoint(x: bounds.midX, y: bounds.midY) : CGPoint(x: bounds.width - 8 - side / 2, y: bounds.midY)
        let path = UIBezierPath(arcCenter: center, radius: side / 2, startAngle: -.pi / 2, endAngle: 1.5 * .pi, clockwise: true).cgPath
        progressTrack.path = path
        progressRing.path = path
        progressTrack.lineWidth = isImage ? 3 : 2
        progressRing.lineWidth = isImage ? 3 : 2
    }

    override func applyPressed(_ pressed: Bool) { alpha = pressed ? 0.8 : 1 }
}

/// The card of a link that stands alone on a reply's last line (design 2.10.5).
final class LinkCardView: PressableControl {
    private let title = UILabel()
    private let host = UILabel()
    private let icon = IconView(.external, stroke: 1.8)
    private var env: ThreadEnvironment?
    private var card: MessageText.LinkCard?

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = 12
        layer.cornerCurve = .continuous
        title.numberOfLines = 2
        host.numberOfLines = 1
        for view in [title, host, icon] { addSubview(view) }
        accessibilityTraits = .link
        accessibilityIdentifier = "deskwoot.linkCard"
    }

    func configure(_ card: MessageText.LinkCard, env: ThreadEnvironment) {
        self.env = env
        self.card = card
        let theme = env.theme
        backgroundColor = theme.incomingBubble
        env.theme.applySmallShadow(to: layer, traits: traitCollection)
        title.attributedText = env.text(card.title, font: env.fonts.cardTitle, color: theme.ink, lineHeight: 1.4)
        title.lineBreakMode = .byTruncatingTail
        host.attributedText = env.text(card.host, font: env.fonts.cardMeta, color: theme.ink2)
        host.isHidden = card.host == card.title
        icon.tintColor = theme.brandText
        accessibilityLabel = card.host == card.title ? card.title : "\(card.title), \(card.host)"
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let env else { return }
        let inner = bounds.inset(by: UIEdgeInsets(top: 10, left: 13, bottom: 10, right: 12))
        let side = env.iconSide(16)
        let textWidth = inner.width - side - 8
        let titleHeight = min(title.attributedText?.measured(width: textWidth).height ?? 0, env.lineBox(env.fonts.cardTitle, 1.4) * 2)
        title.frame = CGRect(x: inner.minX, y: inner.minY, width: textWidth, height: titleHeight)
        host.frame = CGRect(x: inner.minX, y: title.frame.maxY, width: textWidth, height: env.lineBox(env.fonts.cardMeta))
        icon.frame = CGRect(x: inner.maxX - side, y: inner.minY + 2, width: side, height: side)
        if effectiveUserInterfaceLayoutDirection == .rightToLeft {
            for view in [title, host, icon] { view.frame = view.frame.mirrored(in: bounds.width) }
        }
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: 12).cgPath
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if let env, let card { configure(card, env: env) }
    }

    override func applyPressed(_ pressed: Bool) {
        guard let env, let card else { return }
        title.attributedText = env.text(card.title, font: env.fonts.cardTitle, color: pressed ? env.theme.brandText : env.theme.ink, lineHeight: 1.4)
    }
}

/// The bot's parcel tracking card (design 2.10.11).
final class TrackingCardView: PressableControl {
    private let labels = (0..<4).map { _ in DrawnLabel() }
    private var env: ThreadEnvironment?

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = 12
        layer.cornerCurve = .continuous
        for label in labels {
            label.numberOfLines = 0
            addSubview(label)
        }
        accessibilityIdentifier = "deskwoot.trackingCard"
        accessibilityTraits = .link
    }

    private var card: MessageItem.Tracking?

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if let env, let card { configure(card, env: env) }
    }

    func configure(_ card: MessageItem.Tracking, env: ThreadEnvironment) {
        self.env = env
        self.card = card
        let theme = env.theme
        backgroundColor = theme.incomingBubble
        theme.applySmallShadow(to: layer, traits: traitCollection)
        labels[0].attributedText = env.text(card.title, font: env.fonts.cardTitle, color: theme.ink, lineHeight: 1.4)
        labels[1].attributedText = card.meta.map { env.text($0, font: env.fonts.cardMeta, color: theme.ink2) }
        labels[2].attributedText = card.expected.map { env.text($0, font: env.fonts.cardMeta, color: theme.ink2) }
        labels[3].attributedText = env.text(env.strings(.trackingLink), font: env.fonts.cardLink, color: theme.brandText)
        accessibilityLabel = [card.title, card.meta, card.expected, env.strings(.trackingLink)].compactMap { $0 }.joined(separator: ", ")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let inner = bounds.inset(by: UIEdgeInsets(top: 10, left: 13, bottom: 11, right: 13))
        var y = inner.minY
        for (index, label) in labels.enumerated() {
            guard let text = label.attributedText, text.length > 0 else {
                label.frame = .zero
                continue
            }
            if index == 1 { y += 2 }
            if index == 3 { y += 8 }
            let height = text.measured(width: inner.width).height
            label.frame = CGRect(x: inner.minX, y: y, width: inner.width, height: height)
            y += height
        }
        if effectiveUserInterfaceLayoutDirection == .rightToLeft {
            for label in labels { label.frame = label.frame.mirrored(in: bounds.width) }
        }
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: 12).cgPath
    }

    override func applyPressed(_ pressed: Bool) { alpha = pressed ? 0.75 : 1 }
}

/// The help center article a visitor's question comes from (design 2.10.11).
final class HelpArticleCardView: PressableControl {
    private let tile = UIView()
    private let icon = IconView(.doc, stroke: 1.8)
    private let label = UILabel()
    private let title = UILabel()
    private var env: ThreadEnvironment?

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = 12
        layer.cornerCurve = .continuous
        layer.borderWidth = 1
        tile.layer.cornerRadius = 8
        tile.addSubview(icon)
        title.numberOfLines = 2
        for view in [tile, label, title] { addSubview(view) }
        accessibilityTraits = .link
        accessibilityIdentifier = "deskwoot.helpArticleCard"
    }

    private var article: HelpArticleRef?

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if let env, let article { configure(article, env: env) }
    }

    func configure(_ article: HelpArticleRef, env: ThreadEnvironment) {
        self.env = env
        self.article = article
        let theme = env.theme
        backgroundColor = theme.bg
        layer.borderColor = theme.line.resolvedColor(with: traitCollection).cgColor
        theme.applySmallShadow(to: layer, traits: traitCollection)
        tile.backgroundColor = theme.brandSoft12
        icon.tintColor = theme.brandText
        label.attributedText = env.text(env.strings(.helpCenterArticle), font: env.fonts.articleLabel, color: theme.ink2, lineHeight: 1.3)
        title.attributedText = env.text(article.title, font: env.fonts.articleTitle, color: theme.ink, lineHeight: 1.35)
        title.lineBreakMode = .byTruncatingTail
        accessibilityLabel = "\(env.strings(.helpCenterArticle)), \(article.title)"
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let env else { return }
        let inner = bounds.inset(by: UIEdgeInsets(top: 8, left: 10, bottom: 8, right: 10))
        tile.frame = CGRect(x: inner.minX, y: inner.minY, width: 32, height: 32)
        icon.frame = CGRect(x: 8, y: 8, width: 16, height: 16)
        let x = tile.frame.maxX + 10
        let width = inner.maxX - x
        label.frame = CGRect(x: x, y: inner.minY, width: width, height: env.lineBox(env.fonts.articleLabel, 1.3))
        title.frame = CGRect(x: x, y: label.frame.maxY, width: width, height: inner.maxY - label.frame.maxY)
        if effectiveUserInterfaceLayoutDirection == .rightToLeft {
            for view in [tile, label, title] { view.frame = view.frame.mirrored(in: bounds.width) }
        }
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: 12).cgPath
    }

    override func applyPressed(_ pressed: Bool) { alpha = pressed ? 0.75 : 1 }
}

/// A Fynn readback: the intro, a tinted block of label and value rows, the ask (design 2.10.11).
final class ReadbackView: UIView {
    private let intro = DrawnLabel()
    private let block = UIView()
    private let ask = DrawnLabel()
    private var rowLabels: [UILabel] = []
    private var separators: [UIView] = []

    func configure(_ list: ReadbackList, layout: MessageLayout.Readback, visitor: Bool, env: ThreadEnvironment, origin: CGPoint) {
        let theme = env.theme
        let color = visitor ? theme.onBrand : theme.ink
        let muted = visitor ? theme.onBrand.withAlphaComponent(0.8) : theme.ink2
        for view in subviews { view.removeFromSuperview() }
        rowLabels = []
        separators = []
        for view in [intro, block, ask] { addSubview(view) }
        intro.numberOfLines = 0
        ask.numberOfLines = 0
        intro.attributedText = env.text(list.intro, font: env.fonts.body, color: color)
        ask.attributedText = env.text(list.ask, font: env.fonts.body, color: color)
        intro.frame = layout.intro.offsetBy(dx: -origin.x, dy: -origin.y)
        ask.frame = layout.ask.offsetBy(dx: -origin.x, dy: -origin.y)
        block.frame = layout.block.offsetBy(dx: -origin.x, dy: -origin.y)
        block.backgroundColor = color.withAlphaComponent(0.06)
        block.layer.cornerRadius = 12
        for (row, frames) in zip(list.rows, layout.rows) {
            if !row.label.isEmpty {
                let label = DrawnLabel()
                label.numberOfLines = 0
                label.attributedText = env.text(row.label, font: env.fonts.readbackLabel, color: muted, lineHeight: 1.35)
                label.frame = frames.label
                block.addSubview(label)
                rowLabels.append(label)
            }
            let value = DrawnLabel()
            value.attributedText = env.text(row.value, font: env.fonts.body, color: color)
            value.frame = frames.value
            block.addSubview(value)
            rowLabels.append(value)
            if let separatorY = frames.separatorY {
                let line = UIView(frame: CGRect(x: 12, y: separatorY, width: block.bounds.width - 24, height: 1))
                line.backgroundColor = color.withAlphaComponent(0.12)
                block.addSubview(line)
                separators.append(line)
            }
        }
        isAccessibilityElement = false
    }
}
#endif
