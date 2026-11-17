#if canImport(UIKit)
import UIKit

/// The thread's fonts at the current text size (design 1.3).
struct ThreadFonts {
    let body: UIFont
    let mono: UIFont
    let who: UIFont
    let whoStrong: UIFont
    let time: UIFont
    let line: UIFont
    let day: UIFont
    let divider: UIFont
    let quoteAuthor: UIFont
    let quoteText: UIFont
    let cardTitle: UIFont
    let cardMeta: UIFont
    let cardLink: UIFont
    let articleLabel: UIFont
    let articleTitle: UIFont
    let choice: UIFont
    let fixed: UIFont
    let file: UIFont
    let readbackLabel: UIFont
    let small: UIFont
    let smallStrong: UIFont
    let tool: UIFont

    init(traits: UITraitCollection) {
        func f(_ size: CGFloat, _ weight: UIFont.Weight = .regular, _ scale: CGFloat = MessengerFont.contentScale) -> UIFont {
            MessengerFont.font(size, weight, maxScale: scale, traits: traits)
        }
        body = f(14.5)
        mono = MessengerFont.mono(13, traits: traits)
        who = f(12, .regular, MessengerFont.chromeScale)
        whoStrong = f(12, .semibold, MessengerFont.chromeScale)
        time = f(11.5, .regular, MessengerFont.chromeScale)
        line = f(12.5, .regular, MessengerFont.chromeScale)
        day = f(12.5, .semibold, MessengerFont.chromeScale)
        divider = f(12, .regular, MessengerFont.chromeScale)
        quoteAuthor = f(12, .semibold)
        quoteText = f(13)
        cardTitle = f(14, .semibold)
        cardMeta = f(12)
        cardLink = f(13, .semibold)
        articleLabel = f(11.5)
        articleTitle = f(13.5, .semibold)
        choice = f(14.5, .semibold)
        fixed = f(13.5, .semibold)
        file = f(12)
        readbackLabel = f(12)
        small = f(12, .regular, MessengerFont.chromeScale)
        smallStrong = f(12.5, .semibold, MessengerFont.chromeScale)
        tool = f(13, .regular, MessengerFont.chromeScale)
    }
}

/// What the thread's cells share: theme, strings, design values, fonts,
/// the media loader and a cache of rendered message texts.
@MainActor
final class ThreadEnvironment {
    let context: MessengerContext
    private(set) var traits: UITraitCollection
    private(set) var fonts: ThreadFonts
    private var rendered: [String: RenderedMarkdown] = [:]
    /// Bumped when fonts or colors change: every height is measured again.
    private(set) var generation = 0
    /// The brand color the cached texts were drawn with.
    private var brandColor: String

    init(context: MessengerContext, traits: UITraitCollection) {
        self.context = context
        self.traits = traits
        fonts = ThreadFonts(traits: traits)
        brandColor = context.theme.brandColor
    }

    var theme: MessengerTheme { context.theme }
    var strings: Strings { context.strings }
    var style: DesignStyle { context.design.style }
    var media: MediaLoader { context.media }
    var rightToLeft: Bool { strings.isRightToLeft }
    var incomingBubble: UIColor { theme[keyPath: style.incomingBubble] }

    /// Returns true when the text size, the appearance or the brand color
    /// changed (no text keeps an old color).
    @discardableResult
    func update(traits next: UITraitCollection) -> Bool {
        guard next.preferredContentSizeCategory != traits.preferredContentSizeCategory
            || next.userInterfaceStyle != traits.userInterfaceStyle
            || next.layoutDirection != traits.layoutDirection
            || context.theme.brandColor != brandColor
        else { return false }
        traits = next
        brandColor = context.theme.brandColor
        fonts = ThreadFonts(traits: next)
        invalidate()
        return true
    }

    func invalidate() {
        rendered = [:]
        generation += 1
    }

    /// A message's markdown as attributed text, rendered once per text and side.
    func markdown(_ text: String, side: MessageItem.Side) -> RenderedMarkdown {
        let key = (side == .visitor ? "v|" : "i|") + text
        if let hit = rendered[key] { return hit }
        let theme = self.theme
        let visitor = side == .visitor
        let style = MarkdownStyle(
            font: fonts.body,
            monoFont: fonts.mono,
            textColor: visitor ? theme.onBrand : theme.ink,
            linkColor: visitor ? theme.onBrand : theme.brandText,
            mutedColor: visitor ? theme.onBrand.withAlphaComponent(0.85) : theme.ink2,
            codeBackground: visitor ? theme.onBrand.withAlphaComponent(0.16) : theme.line,
            baseURL: context.session.baseURL
        )
        let output = MarkdownRenderer.render(Markdown.parse(text), style: style)
        rendered[key] = output
        return output
    }

    /// A plain text block at the web's line height.
    func text(
        _ value: String, font: UIFont, color: UIColor, lineHeight: CGFloat = 1.45, alignment: NSTextAlignment = .natural,
        kern: CGFloat = 0, lineBreak: NSLineBreakMode = .byWordWrapping
    ) -> NSAttributedString {
        .styled(value, font: font, color: color, lineHeight: lineHeight, kern: kern, alignment: alignment, lineBreak: lineBreak,
                direction: rightToLeft ? .rightToLeft : .natural)
    }

    /// One line's height of a font at a line height.
    func lineBox(_ font: UIFont, _ multiple: CGFloat = 1.45) -> CGFloat {
        ceil(font.pointSize * multiple)
    }

    /// An icon's side next to text: it grows with Dynamic Type as the text does.
    func iconSide(_ base: CGFloat) -> CGFloat {
        ceil(MessengerFont.scaled(base, traits: traits))
    }
}

/// A rectangle with its own radius per corner, for bubbles with a tail
/// corner (design 2.10.1: 18, the tail 6).
func cornerPath(_ rect: CGRect, topLeft: CGFloat, topRight: CGFloat, bottomRight: CGFloat, bottomLeft: CGFloat) -> UIBezierPath {
    let path = UIBezierPath()
    path.move(to: CGPoint(x: rect.minX + topLeft, y: rect.minY))
    path.addLine(to: CGPoint(x: rect.maxX - topRight, y: rect.minY))
    path.addArc(withCenter: CGPoint(x: rect.maxX - topRight, y: rect.minY + topRight), radius: topRight, startAngle: -.pi / 2, endAngle: 0, clockwise: true)
    path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - bottomRight))
    path.addArc(withCenter: CGPoint(x: rect.maxX - bottomRight, y: rect.maxY - bottomRight), radius: bottomRight, startAngle: 0, endAngle: .pi / 2, clockwise: true)
    path.addLine(to: CGPoint(x: rect.minX + bottomLeft, y: rect.maxY))
    path.addArc(withCenter: CGPoint(x: rect.minX + bottomLeft, y: rect.maxY - bottomLeft), radius: bottomLeft, startAngle: .pi / 2, endAngle: .pi, clockwise: true)
    path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + topLeft))
    path.addArc(withCenter: CGPoint(x: rect.minX + topLeft, y: rect.minY + topLeft), radius: topLeft, startAngle: .pi, endAngle: 1.5 * .pi, clockwise: true)
    path.close()
    return path
}

extension CGRect {
    /// The same rectangle mirrored inside a container of `width` (right to left).
    func mirrored(in width: CGFloat) -> CGRect {
        CGRect(x: width - maxX, y: minY, width: self.width, height: height)
    }
}
#endif
