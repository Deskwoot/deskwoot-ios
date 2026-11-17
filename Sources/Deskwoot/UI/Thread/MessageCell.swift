#if canImport(UIKit)
import UIKit

/// What the thread's cells ask of the thread.
@MainActor
protocol ThreadCellDelegate: AnyObject {
    func open(_ url: URL)
    func openAttachment(_ attachment: MessageItem.Attachment, from view: UIView)
    func openImage(link: String, key: String, name: String, from view: UIView)
    func retry(_ uuid: String)
    func discard(_ uuid: String)
    func reply(to item: MessageItem)
    func jump(to itemId: String)
    /// An image learned its size: the row's height changes.
    func mediaSizeChanged(key: String)
    func press(_ button: ChatButton)
}

/// A message row (design 2.10.1): who line, face, bubble with quote, text,
/// readback and attachments, link and tracking cards, the visitor's time,
/// "Not sent" with its actions. Laid out by hand from `MessageLayout`.
final class MessageCell: UICollectionViewCell {
    /// "Try again" and "Delete" keep their 44 pt target past the cell's edge.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        super.point(inside: point, with: event) || smallTarget(at: point, with: event) != nil
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        smallTarget(at: point, with: event) ?? super.hitTest(point, with: event)
    }

    private func smallTarget(at point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !failed.isHidden, isUserInteractionEnabled else { return nil }
        return [retryButton, discardButton].first { !$0.isHidden && $0.point(inside: convert(point, to: $0), with: event) }
    }

    static let reuseId = "message"
    weak var delegate: ThreadCellDelegate?
    private(set) var item: MessageItem?
    private var layoutInfo: MessageLayout?
    private weak var env: ThreadEnvironment?

    private let swipe = HitView()
    private let who = DrawnLabel()
    private let face = FaceView()
    let bubble = UIView()
    private let bubbleShape = CAShapeLayer()
    private let quote = QuoteView()
    private let text = LinkLabel()
    private let readback = ReadbackView()
    private var attachmentViews: [AttachmentView] = []
    private var extraImages: [AttachmentView] = []
    private let helpCard = HelpArticleCardView()
    private let linkCard = LinkCardView()
    private let tracking = TrackingCardView()
    private let time = DrawnLabel()
    private let failed = HitView()
    private let failedLabel = UILabel()
    private let retryButton = TargetButton(type: .custom)
    private let discardButton = TargetButton(type: .custom)
    private let arrow = UIView()
    private let arrowIcon = IconView(.reply, stroke: 2)
    private var fadeTask: Task<Void, Never>?
    private var pan: UIPanGestureRecognizer?
    private let panGate = SwipeGate()
    private var replied = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.addSubview(arrow)
        arrow.addSubview(arrowIcon)
        arrow.layer.cornerRadius = 14
        arrow.alpha = 0
        contentView.addSubview(swipe)
        bubble.layer.insertSublayer(bubbleShape, at: 0)
        for view in [who, face, helpCard, bubble, linkCard, tracking, time, failed] { swipe.addSubview(view) }
        for view in [quote, text, readback] { bubble.addSubview(view) }
        failed.addSubview(failedLabel)
        failed.addSubview(retryButton)
        failed.addSubview(discardButton)
        retryButton.accessibilityIdentifier = "deskwoot.message.retry"
        discardButton.accessibilityIdentifier = "deskwoot.message.discard"
        retryButton.addAction(UIAction { [weak self] _ in
            guard let uuid = self?.item?.pendingUuid else { return }
            Haptics.tap()
            self?.delegate?.retry(uuid)
        }, for: .touchUpInside)
        discardButton.addAction(UIAction { [weak self] _ in
            guard let uuid = self?.item?.pendingUuid else { return }
            self?.delegate?.discard(uuid)
        }, for: .touchUpInside)
        text.onLink = { [weak self] url in self?.delegate?.open(url) }
        quote.onTap = { [weak self] in
            if let target = self?.item?.quote?.targetItemId { self?.delegate?.jump(to: target) }
        }
        linkCard.onTap = { [weak self] in
            if let link = self?.item?.linkCard, let url = URL(string: link.url) { self?.delegate?.open(url) }
        }
        tracking.onTap = { [weak self] in
            if let card = self?.item?.tracking, let url = URL(string: card.url) { self?.delegate?.open(url) }
        }
        helpCard.onTap = { [weak self] in
            if let article = self?.item?.helpArticle, let url = URL(string: article.url) { self?.delegate?.open(url) }
        }
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
        panGate.shouldBegin = { [weak self] pan in self?.swipeMayBegin(pan) ?? false }
        pan.delegate = panGate
        contentView.addGestureRecognizer(pan)
        self.pan = pan
        isAccessibilityElement = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func prepareForReuse() {
        super.prepareForReuse()
        fadeTask?.cancel()
        swipe.transform = .identity
        arrow.alpha = 0
        swipe.alpha = 1
    }

    func configure(_ item: MessageItem, layout: MessageLayout, env: ThreadEnvironment) {
        self.item = item
        layoutInfo = layout
        self.env = env
        let theme = env.theme
        let visitor = item.side == .visitor
        let strings = env.strings

        who.isHidden = item.who == nil
        if let line = item.who {
            who.attributedText = env.text(line, font: item.whoIsAIAgent ? env.fonts.whoStrong : env.fonts.who, color: theme.ink3)
        }
        face.isHidden = item.face == nil
        if let value = item.face { face.configure(value, theme: theme, media: env.media) }

        helpCard.isHidden = item.helpArticle == nil
        if let article = item.helpArticle { helpCard.configure(article, env: env) }

        bubble.isHidden = !item.hasBubble
        bubbleShape.fillColor = (visitor ? theme.fill : env.incomingBubble).resolvedColor(with: traitCollection).cgColor
        applyEdge(visitor: visitor, theme: theme)
        quote.isHidden = item.quote == nil
        if let value = item.quote { quote.configure(value, visitor: visitor, env: env) }
        if let value = item.text, item.readback == nil {
            text.isHidden = false
            text.attributedText = env.markdown(value, side: item.side).text
        } else {
            text.isHidden = true
            text.attributedText = nil
        }
        readback.isHidden = item.readback == nil
        if let list = item.readback, let frames = layout.readback {
            let origin = CGPoint(x: frames.intro.minX, y: frames.intro.minY)
            readback.configure(list, layout: frames, visitor: visitor, env: env, origin: origin)
        }
        sync(&attachmentViews, count: item.attachments.count)
        for (view, attachment) in zip(attachmentViews, item.attachments) {
            view.configure(attachment, visitor: visitor, delivery: item.delivery, env: env)
            view.onTap = { [weak self, weak view] in
                guard let self, let view else { return }
                self.delegate?.openAttachment(attachment, from: view)
            }
            view.onImageSize = { [weak self] key in self?.delegate?.mediaSizeChanged(key: key) }
        }
        let images = item.text.map { env.markdown($0, side: item.side).images } ?? []
        sync(&extraImages, count: images.count)
        for (view, url) in zip(extraImages, images) {
            let attachment = MessageItem.Attachment(id: url.absoluteString, url: url.absoluteString, name: "", isImage: true, uploadId: nil)
            view.configure(attachment, visitor: visitor, delivery: .stored, env: env)
            view.onTap = { [weak self, weak view] in
                guard let self, let view else { return }
                self.delegate?.openImage(link: url.absoluteString, key: url.absoluteString, name: "", from: view)
            }
            view.onImageSize = { [weak self] key in self?.delegate?.mediaSizeChanged(key: key) }
        }

        linkCard.isHidden = item.linkCard == nil
        if let card = item.linkCard { linkCard.configure(card, env: env) }
        tracking.isHidden = item.tracking == nil
        if let card = item.tracking { tracking.configure(card, env: env) }

        time.isHidden = item.time == nil || item.delivery == .failed
        if let value = item.time { time.attributedText = env.text(value, font: env.fonts.time, color: theme.ink3) }

        failed.isHidden = item.delivery != .failed
        if item.delivery == .failed {
            // The reason in the visitor's language; Try again only where it can work.
            failedLabel.numberOfLines = 0
            failedLabel.attributedText = env.text(item.failureText ?? strings(.notSent), font: env.fonts.small, color: theme.error, alignment: env.rightToLeft ? .left : .right)
            retryButton.isHidden = !item.canRetry
            retryButton.setAttributedTitle(env.text(strings(.tryAgain), font: env.fonts.smallStrong, color: theme.brandText), for: .normal)
            discardButton.setAttributedTitle(env.text(strings(.discardMessage), font: env.fonts.smallStrong, color: theme.ink2), for: .normal)
        }

        arrow.backgroundColor = theme.bg2
        arrowIcon.tintColor = theme.ink2
        pan?.isEnabled = item.canReply
        applyDelivery(item.delivery)
        applyAccessibility(item, env: env)
        setNeedsLayout()
    }

    private func sync(_ views: inout [AttachmentView], count: Int) {
        while views.count < count {
            let view = AttachmentView()
            bubble.addSubview(view)
            views.append(view)
        }
        for (index, view) in views.enumerated() { view.isHidden = index >= count }
    }

    /// Pale only once a send has taken 1.5 s (design 2.10.7).
    private func applyDelivery(_ delivery: MessageItem.Delivery) {
        fadeTask?.cancel()
        switch delivery {
        case .sending(let since):
            let wait = 1.5 - Date().timeIntervalSince(since)
            if wait <= 0 {
                swipe.alpha = 0.6
            } else {
                swipe.alpha = 1
                fadeTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                    guard let self, !Task.isCancelled else { return }
                    UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.3) { self.swipe.alpha = 0.6 }
                }
            }
        case .failed:
            swipe.alpha = 1
            bubble.alpha = 0.6
            return
        default:
            swipe.alpha = 1
        }
        bubble.alpha = 1
    }

    private func applyAccessibility(_ item: MessageItem, env: ThreadEnvironment) {
        let strings = env.strings
        var parts = [item.side == .visitor ? strings(.you) : item.authorName]
        if let quote = item.quote { parts.append(strings(.replyingToMessage) + ": " + quote.text) }
        if !item.plainText.isEmpty { parts.append(item.plainText) }
        if let card = item.linkCard, !item.plainText.contains(card.title) { parts.append(card.title) }
        if let tracking = item.tracking { parts.append([tracking.title, tracking.meta, tracking.expected].compactMap { $0 }.joined(separator: ", ")) }
        if let time = item.time { parts.append(time) }
        accessibilityLabel = parts.joined(separator: ", ")
        switch item.delivery {
        case .sending: accessibilityValue = strings(.sendingMessage)
        case .failed: accessibilityValue = item.failureText ?? strings(.notSent)
        case .uploading: accessibilityValue = strings(.uploadingFile)
        default: accessibilityValue = nil
        }
        accessibilityIdentifier = item.side == .visitor ? "deskwoot.message.visitor" : "deskwoot.message.incoming"
        var actions: [UIAccessibilityCustomAction] = []
        if item.delivery == .failed, let uuid = item.pendingUuid {
            if item.canRetry {
                actions.append(UIAccessibilityCustomAction(name: strings(.tryAgain)) { [weak self] _ in self?.delegate?.retry(uuid); return true })
            }
            actions.append(UIAccessibilityCustomAction(name: strings(.discardMessage)) { [weak self] _ in self?.delegate?.discard(uuid); return true })
        }
        if item.canReply {
            actions.append(UIAccessibilityCustomAction(name: strings(.reply)) { [weak self] _ in
                guard let item = self?.item else { return false }
                self?.delegate?.reply(to: item)
                return true
            })
        }
        actions.append(contentsOf: text.accessibilityCustomActions ?? [])
        for (view, attachment) in zip(attachmentViews, item.attachments) {
            actions.append(UIAccessibilityCustomAction(name: attachment.name.isEmpty ? strings(.imageLabel) : attachment.name) { [weak self, weak view] _ in
                guard let view else { return false }
                self?.delegate?.openAttachment(attachment, from: view)
                return true
            })
        }
        if let card = item.linkCard, let url = URL(string: card.url) {
            actions.append(UIAccessibilityCustomAction(name: card.title) { [weak self] _ in self?.delegate?.open(url); return true })
        }
        if let card = item.tracking, let url = URL(string: card.url) {
            actions.append(UIAccessibilityCustomAction(name: strings(.trackingLink)) { [weak self] _ in self?.delegate?.open(url); return true })
        }
        if let article = item.helpArticle, let url = URL(string: article.url) {
            actions.append(UIAccessibilityCustomAction(name: article.title) { [weak self] _ in self?.delegate?.open(url); return true })
        }
        accessibilityCustomActions = actions
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let layout = layoutInfo, let item else { return }
        swipe.frame = contentView.bounds
        let width = contentView.bounds.width
        let rtl = env?.rightToLeft ?? false
        func place(_ view: UIView, _ rect: CGRect?) {
            guard let rect else { return }
            view.frame = rtl ? rect.mirrored(in: width) : rect
        }
        place(who, layout.who)
        place(face, layout.face)
        place(helpCard, layout.helpCard)
        place(bubble, layout.bubble)
        place(linkCard, layout.linkCard)
        place(tracking, layout.tracking)
        place(time, layout.time)
        place(failed, layout.failed)
        if let rect = layout.bubble {
            let visitor = item.side == .visitor
            // The tail corner: bottom start for incoming, bottom end for the visitor's.
            let tailStart = item.tail && (visitor == rtl)
            let tailEnd = item.tail && (visitor != rtl)
            bubbleShape.path = cornerPath(
                CGRect(origin: .zero, size: rect.size), topLeft: 18, topRight: 18,
                bottomRight: tailEnd ? 6 : 18, bottomLeft: tailStart ? 6 : 18
            ).cgPath
            let inner = rect.width
            func placeInBubble(_ view: UIView, _ frame: CGRect?) {
                guard let frame else { return }
                view.frame = rtl ? frame.mirrored(in: inner) : frame
            }
            placeInBubble(quote, layout.quote)
            placeInBubble(text, layout.text)
            if let frames = layout.readback {
                let top = frames.intro.minY
                placeInBubble(readback, CGRect(x: frames.intro.minX, y: top, width: frames.intro.width, height: frames.ask.maxY - top))
            }
            for (view, frame) in zip(attachmentViews, layout.attachments) { placeInBubble(view, frame) }
            for (view, frame) in zip(extraImages, layout.extraImages) { placeInBubble(view, frame) }
        }
        // "Not sent · Try again · Delete", at the end edge.
        if !failed.isHidden {
            let reasonHeight = layout.failedReasonHeight ?? 0
            let height = failed.bounds.height - reasonHeight
            let delete = discardButton.sizeThatFits(.zero)
            let retry = retryButton.isHidden ? .zero : retryButton.sizeThatFits(.zero)
            var x = failed.bounds.width
            discardButton.frame = CGRect(x: x - delete.width - 4, y: reasonHeight, width: delete.width + 4, height: height)
            x = discardButton.frame.minX - 12
            retryButton.frame = CGRect(x: x - retry.width - 4, y: reasonHeight, width: retry.width + 4, height: height)
            if !retryButton.isHidden { x = retryButton.frame.minX - 10 } else { x = discardButton.frame.minX - 10 }
            if layout.failedReasonHeight != nil {
                // A long reason: its own lines at the end edge, the buttons under it.
                failedLabel.frame = CGRect(x: 0, y: 0, width: failed.bounds.width, height: reasonHeight)
            } else {
                let label = failedLabel.sizeThatFits(.zero)
                failedLabel.frame = CGRect(x: x - label.width, y: 0, width: label.width, height: height)
            }
            if rtl {
                for view in [discardButton, retryButton, failedLabel] { view.frame = view.frame.mirrored(in: failed.bounds.width) }
            }
        }
        let arrowSide: CGFloat = 28
        let column = rtl ? layout.column.mirrored(in: width) : layout.column
        let arrowX = rtl ? column.maxX + 6 : column.minX - arrowSide - 6
        arrow.frame = CGRect(x: arrowX, y: (layout.bubble.map { $0.midY } ?? contentView.bounds.midY) - arrowSide / 2, width: arrowSide, height: arrowSide)
        arrowIcon.frame = CGRect(x: 6, y: 6, width: 16, height: 16)
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if let item, let env {
            bubbleShape.fillColor = (item.side == .visitor ? env.theme.fill : env.incomingBubble).resolvedColor(with: traitCollection).cgColor
            applyEdge(visitor: item.side == .visitor, theme: env.theme)
        }
    }

    /// A visitor bubble whose brand fill has no contrast against the panel
    /// gets a 1 pt edge.
    private func applyEdge(visitor: Bool, theme: MessengerTheme) {
        let edge = visitor ? theme.fillEdge.resolvedColor(with: traitCollection) : .clear
        bubbleShape.strokeColor = edge.cgColor
        bubbleShape.lineWidth = edge.cgColor.alpha > 0 ? 1 : 0
    }

    // MARK: - Swipe to reply (design 2.10.8)

    private func swipeMayBegin(_ pan: UIPanGestureRecognizer) -> Bool {
        let velocity = pan.velocity(in: contentView)
        let towardEnd = (env?.rightToLeft ?? false) ? velocity.x < 0 : velocity.x > 0
        return abs(velocity.x) > abs(velocity.y) * 1.5 && towardEnd
    }

    @objc private func panned(_ pan: UIPanGestureRecognizer) {
        let rtl = env?.rightToLeft ?? false
        var distance = pan.translation(in: contentView).x * (rtl ? -1 : 1)
        switch pan.state {
        case .began:
            replied = false
        case .changed:
            distance = max(0, distance - 10)
            if distance > 56 { distance = 56 + min(16, (distance - 56) * 0.35) }
            swipe.transform = CGAffineTransform(translationX: rtl ? -distance : distance, y: 0)
            let progress = min(1, distance / 56)
            arrow.alpha = progress
            arrow.transform = CGAffineTransform(scaleX: 0.6 + 0.4 * progress, y: 0.6 + 0.4 * progress)
            if distance >= 56 && !replied {
                replied = true
                Haptics.tap()
            } else if distance < 56 {
                replied = false
            }
        default:
            let trigger = replied
            UIView.animate(withDuration: 0.24, delay: 0, usingSpringWithDamping: 1, initialSpringVelocity: 0) {
                self.swipe.transform = .identity
                self.arrow.alpha = 0
                self.arrow.transform = .identity
            }
            if trigger, let item { delegate?.reply(to: item) }
            replied = false
        }
    }

    /// The bubble a context menu lifts.
    var previewView: UIView { bubble.isHidden ? (linkCard.isHidden ? contentView : linkCard) : bubble }

    // MARK: - Height

    static func height(for item: MessageItem, width: CGFloat, env: ThreadEnvironment) -> (CGFloat, MessageLayout) {
        let layout = MessageLayout.make(item, width: width, env: env)
        return (layout.height, layout)
    }
}

/// Lets a swipe begin only toward the reading end and mostly sideways, so
/// vertical scrolling stays a scroll.
final class SwipeGate: NSObject, UIGestureRecognizerDelegate {
    var shouldBegin: ((UIPanGestureRecognizer) -> Bool)?

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
        return shouldBegin?(pan) ?? false
    }
}
#endif
