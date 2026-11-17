#if canImport(UIKit)
import UIKit

/// Where every part of a message row goes (design 2.10.1 to 2.10.11),
/// computed once from the row model and the width. The cell's height and
/// its drawing use the same numbers, so measuring and painting never
/// disagree. Frames are left to right; the cell mirrors them for Arabic.
struct MessageLayout {
    struct Readback {
        var intro: CGRect
        var block: CGRect
        var rows: [(label: CGRect, value: CGRect, separatorY: CGFloat?)]
        var ask: CGRect
    }

    var height: CGFloat = 0
    var face: CGRect?
    var who: CGRect?
    var helpCard: CGRect?
    var bubble: CGRect?
    /// Inside the bubble.
    var quote: CGRect?
    var text: CGRect?
    var readback: Readback?
    var attachments: [CGRect] = []
    var extraImages: [CGRect] = []
    var linkCard: CGRect?
    var tracking: CGRect?
    var time: CGRect?
    var failed: CGRect?
    /// A reason too long for one line with the buttons: its own lines above them.
    var failedReasonHeight: CGFloat?
    /// The column that swipes for a reply (bubble and cards).
    var column: CGRect = .zero

    static let faceSide: CGFloat = 28
    static let faceGap: CGFloat = 8
    static let columnGap: CGFloat = 4
    static let maxImageHeight: CGFloat = 320
    static let imageWidth: CGFloat = 260
    static let linkCardWidth: CGFloat = 240
    static let helpCardWidth: CGFloat = 260

    @MainActor
    static func make(_ item: MessageItem, width: CGFloat, env: ThreadEnvironment) -> MessageLayout {
        var layout = MessageLayout()
        let fonts = env.fonts
        let incoming = item.side == .incoming
        let rowMax = floor(width * (incoming ? 0.88 : 0.80))
        let columnMax = incoming ? rowMax - faceSide - faceGap : rowMax
        let contentMax = max(40, columnMax - 28)
        let columnX: CGFloat = incoming ? faceSide + faceGap : 0
        var y: CGFloat = 0
        var columnWidth: CGFloat = 0

        // The writer line above the group's first bubble.
        if let who = item.who {
            let font = item.whoIsAIAgent ? fonts.whoStrong : fonts.who
            let size = env.text(who, font: font, color: env.theme.ink3).measured(width: columnMax - 2)
            if item.whoIsAIAgent { y += 4 }
            layout.who = CGRect(x: columnX + 2, y: y, width: size.width, height: max(size.height, env.lineBox(font)))
            y = layout.who!.maxY + columnGap
            columnWidth = max(columnWidth, size.width + 2)
        }

        // The help center article a visitor's question comes from, above the bubble.
        if let article = item.helpArticle {
            let cardWidth = min(helpCardWidth, columnMax)
            let height = helpCardHeight(article, width: cardWidth, env: env)
            layout.helpCard = CGRect(x: 0, y: y, width: cardWidth, height: height)
            y += height + columnGap
            columnWidth = max(columnWidth, cardWidth)
        }

        // The bubble.
        if item.hasBubble {
            var contentWidth: CGFloat = 0
            var inner: CGFloat = 0
            var textSize = CGSize.zero
            var extraImageURLs: [URL] = []
            if let text = item.text, item.readback == nil {
                let rendered = env.markdown(text, side: item.side)
                textSize = rendered.text.length > 0 ? rendered.text.measured(width: contentMax) : .zero
                // A point of slack: at exactly the measured width a label may
                // wrap one word earlier than the measurement did.
                if textSize.width > 0 { textSize.width = min(contentMax, textSize.width + 1) }
                extraImageURLs = rendered.images
                contentWidth = max(contentWidth, textSize.width)
            }
            var quoteSize = CGSize.zero
            if let quote = item.quote {
                quoteSize = quoteBox(quote, maxWidth: contentMax, env: env)
                contentWidth = max(contentWidth, quoteSize.width)
            }
            var readbackHeight: CGFloat = 0
            var readback: Readback?
            if let list = item.readback {
                let result = readbackLayout(list, width: contentMax, env: env, side: item.side)
                readback = result.layout
                readbackHeight = result.height
                contentWidth = contentMax
            }
            var attachmentSizes: [CGSize] = []
            for attachment in item.attachments {
                let size = attachmentSize(attachment, maxWidth: contentMax, env: env)
                attachmentSizes.append(size)
                contentWidth = max(contentWidth, size.width)
            }
            var extraSizes: [CGSize] = []
            for url in extraImageURLs {
                let ratio = env.media.aspectRatio(key: url.absoluteString) ?? (4.0 / 3.0)
                let size = imageSize(ratio: ratio, maxWidth: contentMax)
                extraSizes.append(size)
                contentWidth = max(contentWidth, size.width)
            }
            contentWidth = min(contentMax, max(contentWidth, 8))

            if item.quote != nil {
                layout.quote = CGRect(x: 14, y: 10, width: contentWidth, height: quoteSize.height)
                inner = quoteSize.height + 6
            }
            if textSize.height > 0 {
                layout.text = CGRect(x: 14, y: 10 + inner, width: contentWidth, height: textSize.height)
                inner += textSize.height
            }
            if var list = readback {
                list = offset(list, by: CGPoint(x: 14, y: 10 + inner), width: contentWidth)
                layout.readback = list
                inner += readbackHeight
            }
            for size in attachmentSizes {
                if inner > 0 { inner += 6 }
                layout.attachments.append(CGRect(x: 14, y: 10 + inner, width: size.width, height: size.height))
                inner += size.height
            }
            for size in extraSizes {
                if inner > 0 { inner += 6 }
                layout.extraImages.append(CGRect(x: 14, y: 10 + inner, width: size.width, height: size.height))
                inner += size.height
            }
            let bubbleWidth = contentWidth + 28
            let bubbleX = incoming ? columnX : 0
            layout.bubble = CGRect(x: bubbleX, y: y, width: bubbleWidth, height: inner + 20)
            y += inner + 20 + columnGap
            columnWidth = max(columnWidth, bubbleWidth)
        }

        // The link card and the tracking card under an incoming bubble.
        if let card = item.linkCard {
            let cardWidth = min(linkCardWidth, columnMax)
            let height = linkCardHeight(card, width: cardWidth, env: env)
            layout.linkCard = CGRect(x: columnX, y: y, width: cardWidth, height: height)
            y += height + columnGap
            columnWidth = max(columnWidth, cardWidth)
        }
        if let tracking = item.tracking {
            let cardWidth = min(linkCardWidth, columnMax)
            let height = trackingHeight(tracking, width: cardWidth, env: env)
            layout.tracking = CGRect(x: columnX, y: y, width: cardWidth, height: height)
            y += height + columnGap
            columnWidth = max(columnWidth, cardWidth)
        }

        // The visitor's time under the group's last bubble, and "Not sent".
        if item.delivery == .failed {
            let line = max(30, env.lineBox(fonts.smallStrong) + 10)
            let strings = env.strings
            let reason = env.text(item.failureText ?? strings(.notSent), font: fonts.small, color: .label).measured(width: columnMax)
            let retry = item.canRetry ? env.text(strings(.tryAgain), font: fonts.smallStrong, color: .label).measured(width: columnMax).width + 4 + 12 : 0
            let delete = env.text(strings(.discardMessage), font: fonts.smallStrong, color: .label).measured(width: columnMax).width + 4
            let oneLine = reason.height <= env.lineBox(fonts.small) + 2 && reason.width + 10 + retry + delete <= columnMax
            if !oneLine { layout.failedReasonHeight = reason.height }
            let height = oneLine ? line : reason.height + line
            layout.failed = CGRect(x: 0, y: y, width: columnMax, height: height)
            y += height + columnGap
        } else if let time = item.time {
            let size = env.text(time, font: fonts.time, color: env.theme.ink3).measured(width: columnMax)
            layout.time = CGRect(x: 0, y: y, width: size.width, height: max(size.height, env.lineBox(fonts.time)))
            y += layout.time!.height + columnGap
        }
        y -= columnGap
        layout.height = ceil(max(y, faceSide))

        // The face beside the column's bottom.
        if incoming, item.face != nil {
            layout.face = CGRect(x: 0, y: layout.height - faceSide, width: faceSide, height: faceSide)
        }

        // Visitor rows hug the end edge: move the column there.
        if !incoming {
            func toEnd(_ rect: CGRect?, _ itemWidth: CGFloat? = nil) -> CGRect? {
                guard var rect else { return nil }
                rect.origin.x = width - (itemWidth ?? rect.width)
                return rect
            }
            layout.helpCard = toEnd(layout.helpCard)
            layout.bubble = toEnd(layout.bubble)
            layout.time = toEnd(layout.time)
            layout.failed = toEnd(layout.failed)
            layout.column = CGRect(x: width - columnWidth, y: 0, width: columnWidth, height: layout.height)
        } else {
            layout.column = CGRect(x: columnX, y: 0, width: columnWidth, height: layout.height)
        }
        return layout
    }

    // MARK: - Parts

    @MainActor
    static func quoteBox(_ quote: MessageItem.Quote, maxWidth: CGFloat, env: ThreadEnvironment) -> CGSize {
        let inner = maxWidth - 12 - 9
        var width: CGFloat = 0
        var height: CGFloat = 10
        if let author = quote.author {
            let size = env.text(author, font: env.fonts.quoteAuthor, color: env.theme.ink).measured(width: inner)
            width = max(width, size.width)
            height += env.lineBox(env.fonts.quoteAuthor)
        }
        let textFont = env.fonts.quoteText
        let size = env.text(quote.text, font: textFont, color: env.theme.ink, lineHeight: 1.4).measured(width: inner)
        width = max(width, size.width)
        height += min(size.height, env.lineBox(textFont, 1.4) * 2)
        return CGSize(width: min(maxWidth, ceil(width) + 12 + 9), height: ceil(height))
    }

    @MainActor
    static func attachmentSize(_ attachment: MessageItem.Attachment, maxWidth: CGFloat, env: ThreadEnvironment) -> CGSize {
        if attachment.isImage {
            let ratio = env.media.aspectRatio(key: attachment.id)
                ?? attachment.uploadId.flatMap { env.media.aspectRatio(key: "up:" + $0) } ?? (4.0 / 3.0)
            return imageSize(ratio: ratio, maxWidth: maxWidth)
        }
        let name = env.text(attachment.name, font: env.fonts.file, color: env.theme.ink).measured(width: maxWidth)
        let height = max(14, env.lineBox(env.fonts.file)) + 16
        return CGSize(width: min(maxWidth, name.width + 8 + 14 + 6 + 8), height: height)
    }

    /// Images fill up to 260 wide, keep their ratio and stop at 320 high.
    static func imageSize(ratio: CGFloat, maxWidth: CGFloat) -> CGSize {
        let safeRatio = max(0.2, min(5, ratio))
        var width = min(maxWidth, imageWidth)
        var height = width / safeRatio
        if height > maxImageHeight {
            height = maxImageHeight
            width = max(80, height * safeRatio)
        }
        return CGSize(width: floor(width), height: floor(max(60, height)))
    }

    @MainActor
    static func linkCardHeight(_ card: MessageText.LinkCard, width: CGFloat, env: ThreadEnvironment) -> CGFloat {
        let inner = width - 13 - 12 - env.iconSide(16) - 8
        let title = env.text(card.title, font: env.fonts.cardTitle, color: env.theme.ink, lineHeight: 1.4).measured(width: inner)
        var height = 10 + min(title.height, env.lineBox(env.fonts.cardTitle, 1.4) * 2) + 10
        if card.host != card.title { height += env.lineBox(env.fonts.cardMeta) }
        return ceil(height)
    }

    @MainActor
    static func trackingHeight(_ card: MessageItem.Tracking, width: CGFloat, env: ThreadEnvironment) -> CGFloat {
        let inner = width - 26
        let fonts = env.fonts
        var height: CGFloat = 10
        height += env.text(card.title, font: fonts.cardTitle, color: env.theme.ink, lineHeight: 1.4).measured(width: inner).height
        if let meta = card.meta { height += 2 + env.text(meta, font: fonts.cardMeta, color: env.theme.ink2).measured(width: inner).height }
        if let expected = card.expected { height += env.text(expected, font: fonts.cardMeta, color: env.theme.ink2).measured(width: inner).height }
        height += 8 + env.text(env.strings(.trackingLink), font: fonts.cardLink, color: env.theme.brandText).measured(width: inner).height
        return ceil(height + 11)
    }

    @MainActor
    static func helpCardHeight(_ article: HelpArticleRef, width: CGFloat, env: ThreadEnvironment) -> CGFloat {
        let inner = width - 20 - 32 - 10
        let fonts = env.fonts
        let label = env.lineBox(fonts.articleLabel, 1.3)
        let title = env.text(article.title, font: fonts.articleTitle, color: env.theme.ink, lineHeight: 1.35).measured(width: inner).height
        return ceil(max(32, label + min(title, env.lineBox(fonts.articleTitle, 1.35) * 2)) + 16)
    }

    @MainActor
    static func readbackLayout(_ list: ReadbackList, width: CGFloat, env: ThreadEnvironment, side: MessageItem.Side) -> (layout: Readback, height: CGFloat) {
        let fonts = env.fonts
        let color = env.theme.ink
        var y: CGFloat = 0
        let intro = env.text(list.intro, font: fonts.body, color: color).measured(width: width)
        let introRect = CGRect(x: 0, y: 0, width: width, height: intro.height)
        y = intro.height + 8
        let blockTop = y
        var rows: [(CGRect, CGRect, CGFloat?)] = []
        var inner: CGFloat = 2
        for (index, row) in list.rows.enumerated() {
            inner += 7
            var labelRect = CGRect.zero
            if !row.label.isEmpty {
                let size = env.text(row.label, font: fonts.readbackLabel, color: color, lineHeight: 1.35).measured(width: width - 24)
                labelRect = CGRect(x: 12, y: inner, width: width - 24, height: size.height)
                inner += size.height
            }
            let value = env.text(row.value, font: fonts.body, color: color).measured(width: width - 24)
            let valueRect = CGRect(x: 12, y: inner, width: width - 24, height: value.height)
            inner += value.height + 7
            rows.append((labelRect, valueRect, index < list.rows.count - 1 ? inner : nil))
        }
        inner += 2
        let block = CGRect(x: 0, y: blockTop, width: width, height: inner)
        y = block.maxY + 10
        let ask = env.text(list.ask, font: fonts.body, color: color).measured(width: width)
        let askRect = CGRect(x: 0, y: y, width: width, height: ask.height)
        y += ask.height
        let layout = Readback(intro: introRect, block: block, rows: rows.map { (label: $0.0, value: $0.1, separatorY: $0.2) }, ask: askRect)
        return (layout, ceil(y))
    }

    static func offset(_ list: Readback, by point: CGPoint, width: CGFloat) -> Readback {
        func move(_ rect: CGRect) -> CGRect { rect.offsetBy(dx: point.x, dy: point.y) }
        return Readback(
            intro: move(list.intro), block: move(list.block),
            rows: list.rows.map { (label: $0.label, value: $0.value, separatorY: $0.separatorY) },
            ask: move(list.ask)
        )
    }
}
#endif
