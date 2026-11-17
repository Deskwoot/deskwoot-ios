import Foundation
#if canImport(UIKit)
import UIKit
typealias PlatformFont = UIFont
typealias PlatformColor = UIColor
#elseif canImport(AppKit)
import AppKit
typealias PlatformFont = NSFont
typealias PlatformColor = NSColor
#endif

/// How a bubble's markdown looks: fonts already scaled for Dynamic Type,
/// colors already resolved for the bubble (incoming or the visitor's).
struct MarkdownStyle {
    var font: PlatformFont
    var monoFont: PlatformFont
    var textColor: PlatformColor
    var linkColor: PlatformColor
    var mutedColor: PlatformColor
    var codeBackground: PlatformColor
    /// 1.45 of the font size (design 1.3).
    var lineHeightMultiple: CGFloat = 1.45
    /// The gap between paragraphs, lists and quotes (the web has none; design 6.1).
    var blockSpacing: CGFloat = 6
    /// Resolves relative links and decides which images load (design 2.10.4):
    /// only Deskwoot's own files.
    var baseURL: URL?
}

/// A message's markdown as attributed text, plus the images it names that
/// may load (shown under the text, capped to the bubble's width).
struct RenderedMarkdown {
    let text: NSAttributedString
    let images: [URL]
}

enum MarkdownRenderer {
    static func render(_ blocks: [MDBlock], style: MarkdownStyle) -> RenderedMarkdown {
        var context = Context(style: style)
        context.renderBlocks(blocks, indent: 0, quoteDepth: 0)
        // No trailing paragraph break.
        while context.output.string.hasSuffix("\n") {
            context.output.deleteCharacters(in: NSRange(location: context.output.length - 1, length: 1))
        }
        return RenderedMarkdown(text: context.output, images: context.images)
    }

    /// Whether a link target may open: web, mail and phone links, or a path
    /// on the API (spec C1.8: anything else becomes plain text).
    static func linkURL(_ raw: String, base: URL?) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("/"), let base { return URL(string: trimmed, relativeTo: base)?.absoluteURL }
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased() else { return nil }
        return ["http", "https", "mailto", "tel"].contains(scheme) ? url : nil
    }

    /// Only Deskwoot's own stored files load as images (`MarkdownRenderer.tsx:16-59`).
    static func ownImageURL(_ raw: String, base: URL?) -> URL? {
        guard let base, let url = linkURL(raw, base: base) else { return nil }
        let sameOrigin = url.scheme == base.scheme && url.host == base.host && url.port == base.port
        return sameOrigin && (url.path.hasPrefix("/api/files/") || url.path.hasPrefix("/api/widget/files/")) ? url : nil
    }

    private struct Context {
        let style: MarkdownStyle
        var output = NSMutableAttributedString()
        var images: [URL] = []

        init(style: MarkdownStyle) { self.style = style }

        mutating func renderBlocks(_ blocks: [MDBlock], indent: CGFloat, quoteDepth: Int) {
            for block in blocks {
                switch block {
                case .paragraph(let inlines):
                    appendParagraph(inlines, font: style.font, indent: indent, firstIndent: indent, quoteDepth: quoteDepth)
                case .heading(let level, let inlines):
                    let factor: CGFloat = level == 1 ? 1.3 : level == 2 ? 1.18 : 1.05
                    let font = Fonts.weighted(style.font, size: style.font.pointSize * factor, bold: true)
                    appendParagraph(inlines, font: font, indent: indent, firstIndent: indent, quoteDepth: quoteDepth)
                case .list(let ordered, let start, let items):
                    let markerWidth = (style.font.pointSize * (ordered ? 1.6 : 1.1)).rounded()
                    for (offset, item) in items.enumerated() {
                        let marker: String
                        if let checked = item.checked {
                            marker = checked ? "\u{2611}" : "\u{2610}"
                        } else {
                            marker = ordered ? "\(start + offset)." : "\u{2022}"
                        }
                        renderListItem(item, marker: marker, indent: indent, markerWidth: markerWidth, quoteDepth: quoteDepth)
                    }
                case .quote(let inner):
                    renderBlocks(inner, indent: indent + (style.font.pointSize * 0.9).rounded(), quoteDepth: quoteDepth + 1)
                case .code(let code):
                    let paragraph = paragraphStyle(indent: indent, firstIndent: indent, font: style.monoFont)
                    let attributes: [NSAttributedString.Key: Any] = [
                        .font: style.monoFont,
                        .foregroundColor: style.textColor,
                        .backgroundColor: style.codeBackground,
                        .paragraphStyle: paragraph,
                    ]
                    output.append(NSAttributedString(string: code.replacingOccurrences(of: "\n", with: "\u{2028}") + "\n", attributes: attributes))
                case .rule:
                    let attributes: [NSAttributedString.Key: Any] = [
                        .font: style.font, .foregroundColor: style.mutedColor,
                        .paragraphStyle: paragraphStyle(indent: indent, firstIndent: indent, font: style.font),
                    ]
                    output.append(NSAttributedString(string: "\u{2015}\u{2015}\u{2015}\n", attributes: attributes))
                case .table(let header, let rows):
                    let bold = Fonts.weighted(style.font, size: style.font.pointSize, bold: true)
                    appendRow(header, font: bold, indent: indent, quoteDepth: quoteDepth)
                    for row in rows { appendRow(row, font: style.font, indent: indent, quoteDepth: quoteDepth) }
                }
            }
        }

        mutating func renderListItem(_ item: MDListItem, marker: String, indent: CGFloat, markerWidth: CGFloat, quoteDepth: Int) {
            let contentIndent = indent + markerWidth
            var first = true
            for block in item.blocks {
                if first, case .paragraph(let inlines) = block {
                    let start = output.length
                    output.append(NSAttributedString(string: marker + "\t", attributes: [.font: style.font, .foregroundColor: style.mutedColor]))
                    appendParagraph(inlines, font: style.font, indent: contentIndent, firstIndent: indent, quoteDepth: quoteDepth, tab: contentIndent)
                    let range = NSRange(location: start, length: output.length - start)
                    output.addAttribute(.paragraphStyle, value: paragraphStyle(indent: contentIndent, firstIndent: indent, font: style.font, tab: contentIndent), range: range)
                } else {
                    if first {
                        output.append(NSAttributedString(string: marker + "\n", attributes: [
                            .font: style.font, .foregroundColor: style.mutedColor,
                            .paragraphStyle: paragraphStyle(indent: contentIndent, firstIndent: indent, font: style.font),
                        ]))
                    }
                    renderBlocks([block], indent: contentIndent, quoteDepth: quoteDepth)
                }
                first = false
            }
            if item.blocks.isEmpty {
                output.append(NSAttributedString(string: marker + "\n", attributes: [.font: style.font, .foregroundColor: style.mutedColor]))
            }
        }

        mutating func appendRow(_ cells: [[MDInline]], font: PlatformFont, indent: CGFloat, quoteDepth: Int) {
            var joined: [MDInline] = []
            for (index, cell) in cells.enumerated() {
                if index > 0 { joined.append(.text("  \u{00B7}  ")) }
                joined.append(contentsOf: cell)
            }
            appendParagraph(joined, font: font, indent: indent, firstIndent: indent, quoteDepth: quoteDepth)
        }

        mutating func appendParagraph(_ inlines: [MDInline], font: PlatformFont, indent: CGFloat, firstIndent: CGFloat, quoteDepth: Int, tab: CGFloat? = nil) {
            let color = quoteDepth > 0 ? style.mutedColor : style.textColor
            let start = output.length
            appendInlines(inlines, font: font, color: color, link: nil, strike: false)
            // A paragraph that held only an image leaves nothing behind.
            if output.length == start { return }
            output.append(NSAttributedString(string: "\n", attributes: [.font: font]))
            let range = NSRange(location: start, length: output.length - start)
            output.addAttribute(.paragraphStyle, value: paragraphStyle(indent: indent, firstIndent: firstIndent, font: font, tab: tab), range: range)
            output.addAttribute(.baselineOffset, value: baselineOffset(font), range: range)
        }

        mutating func appendInlines(_ inlines: [MDInline], font: PlatformFont, color: PlatformColor, link: URL?, strike: Bool) {
            for inline in inlines {
                switch inline {
                case .text(let text):
                    var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: link == nil ? color : style.linkColor]
                    if let link {
                        attributes[.link] = link
                        attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
                    }
                    if strike { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
                    output.append(NSAttributedString(string: text, attributes: attributes))
                case .strong(let inner):
                    appendInlines(inner, font: Fonts.weighted(font, size: font.pointSize, bold: true), color: color, link: link, strike: strike)
                case .emphasis(let inner):
                    appendInlines(inner, font: Fonts.italic(font), color: color, link: link, strike: strike)
                case .strike(let inner):
                    appendInlines(inner, font: font, color: color, link: link, strike: true)
                case .code(let code):
                    let mono = Fonts.sized(style.monoFont, font.pointSize * 0.92)
                    var attributes: [NSAttributedString.Key: Any] = [.font: mono, .foregroundColor: link == nil ? color : style.linkColor, .backgroundColor: style.codeBackground]
                    if let link { attributes[.link] = link }
                    output.append(NSAttributedString(string: code, attributes: attributes))
                case .link(let raw, let inner):
                    if let url = MarkdownRenderer.linkURL(raw, base: style.baseURL) {
                        appendInlines(inner, font: font, color: color, link: url, strike: strike)
                    } else {
                        appendInlines(inner, font: font, color: color, link: link, strike: strike)
                    }
                case .image(let alt, let raw):
                    if link == nil, let own = MarkdownRenderer.ownImageURL(raw, base: style.baseURL) {
                        images.append(own)
                    } else if link == nil, let url = MarkdownRenderer.linkURL(raw, base: style.baseURL) {
                        appendInlines([.text(alt.isEmpty ? raw : alt)], font: font, color: color, link: url, strike: strike)
                    } else {
                        appendInlines([.text(alt)], font: font, color: color, link: link, strike: strike)
                    }
                case .lineBreak:
                    output.append(NSAttributedString(string: "\u{2028}", attributes: [.font: font]))
                }
            }
        }

        func paragraphStyle(indent: CGFloat, firstIndent: CGFloat, font: PlatformFont, tab: CGFloat? = nil) -> NSParagraphStyle {
            let paragraph = NSMutableParagraphStyle()
            let line = (font.pointSize * style.lineHeightMultiple).rounded()
            paragraph.minimumLineHeight = line
            paragraph.maximumLineHeight = line
            paragraph.paragraphSpacing = style.blockSpacing
            paragraph.headIndent = indent
            paragraph.firstLineHeadIndent = firstIndent
            paragraph.alignment = .natural
            paragraph.baseWritingDirection = .natural
            paragraph.lineBreakMode = .byWordWrapping
            if let tab {
                paragraph.tabStops = [NSTextTab(textAlignment: .natural, location: tab)]
                paragraph.defaultTabInterval = tab
            }
            return paragraph
        }

        func baselineOffset(_ font: PlatformFont) -> CGFloat {
            let line = (font.pointSize * style.lineHeightMultiple).rounded()
            return max(0, (line - Fonts.lineHeight(font)) / 4)
        }
    }
}

/// Font variants on both platforms.
enum Fonts {
    static func weighted(_ font: PlatformFont, size: CGFloat, bold: Bool) -> PlatformFont {
        #if canImport(UIKit)
        let base = UIFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular)
        if font.fontDescriptor.symbolicTraits.contains(.traitItalic) { return italic(base) }
        return base
        #else
        let base = NSFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular)
        if font.fontDescriptor.symbolicTraits.contains(.italic) { return italic(base) }
        return base
        #endif
    }

    static func italic(_ font: PlatformFont) -> PlatformFont {
        #if canImport(UIKit)
        var traits = font.fontDescriptor.symbolicTraits
        traits.insert(.traitItalic)
        guard let descriptor = font.fontDescriptor.withSymbolicTraits(traits) else { return font }
        return UIFont(descriptor: descriptor, size: font.pointSize)
        #else
        let descriptor = font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(.italic))
        return NSFont(descriptor: descriptor, size: font.pointSize) ?? font
        #endif
    }

    static func sized(_ font: PlatformFont, _ size: CGFloat) -> PlatformFont {
        #if canImport(UIKit)
        return font.withSize(size)
        #else
        return NSFont(descriptor: font.fontDescriptor, size: size) ?? font
        #endif
    }

    static func lineHeight(_ font: PlatformFont) -> CGFloat {
        #if canImport(UIKit)
        return font.lineHeight
        #else
        return font.ascender - font.descender + font.leading
        #endif
    }
}
