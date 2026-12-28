import XCTest
@testable import Deskwoot
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// From a row's content to the bubble's text: HTML to text, link cards,
/// previews, the markdown parser and the attributed text (design 2.10.4).
final class MarkdownTests: XCTestCase {
    // MARK: bubbleText

    func testTeamHTMLBecomesText() {
        XCTAssertEqual(MessageText.bubbleText("<p>My name is KHAN.</p><p>Thank you</p>"), "My name is KHAN.\n\nThank you")
        XCTAssertEqual(MessageText.bubbleText("Line 1<br/>Line 2"), "Line 1\nLine 2")
        XCTAssertEqual(MessageText.bubbleText("<ul><li>One</li><li>Two</li></ul>"), "- One\n- Two")
        XCTAssertEqual(MessageText.bubbleText("<a href=\"https://x.io/a b\">Docs [v2]</a>"), "[Docs \\[v2\\]](https://x.io/a%20b)")
        XCTAssertEqual(MessageText.bubbleText("<a href=\"javascript:alert(1)\">bad</a>"), "bad")
        XCTAssertEqual(MessageText.bubbleText("Tom &amp; Jerry <b>&lt;3</b>"), "Tom & Jerry <3")
        XCTAssertEqual(MessageText.bubbleText("<script>alert(1)</script>ok"), "ok")
        XCTAssertEqual(MessageText.bubbleText("plain **markdown**"), "plain **markdown**")
    }

    // MARK: Link cards

    func testNamedAndBareLinkCards() {
        let named = MessageText.splitLinkCard("Here you go:\n[Plans and prices](https://deskwoot.com/pricing)")
        XCTAssertEqual(named.text, "Here you go:")
        XCTAssertEqual(named.card, .init(title: "Plans and prices", host: "deskwoot.com", url: "https://deskwoot.com/pricing"))

        let bare = MessageText.splitLinkCard("https://www.deskwoot.com/help/.")
        XCTAssertEqual(bare.text, "")
        XCTAssertEqual(bare.card?.title, "deskwoot.com/help")
        XCTAssertEqual(bare.card?.host, "deskwoot.com")

        // A link in a sentence stays a link; http and hosts without a dot make no card.
        XCTAssertNil(MessageText.splitLinkCard("See https://deskwoot.com for more").card)
        XCTAssertNil(MessageText.splitLinkCard("http://deskwoot.com").card)
        XCTAssertNil(MessageText.splitLinkCard("https://localhost/a").card)

        // The last such line wins, wherever it stands.
        let last = MessageText.splitLinkCard("https://a.com\nmiddle\nhttps://b.com\nAnything else?")
        XCTAssertEqual(last.card?.host, "b.com")
        XCTAssertEqual(last.text, "https://a.com\nmiddle\nAnything else?")
    }

    // MARK: Previews

    func testPreviewStripsMarksAndCuts() {
        let strings = Strings(locale: "en")
        let row = Message.parse(Fixtures.row("1", content: "**Order** received: [link](https://x.io) `123`\n\n> quoted"))!
        XCTAssertEqual(MessageText.preview(row, strings: strings), "Order received: link 123 quoted")
        let long = Message.parse(Fixtures.row("2", content: .string(String(repeating: "a", count: 120))))!
        XCTAssertEqual(MessageText.preview(long, strings: strings).count, 80)
        let file = Message.parse(Fixtures.row("3", content: .null, attachments: [["fileUrl": "/f", "fileName": "invoice.pdf"]]))!
        XCTAssertEqual(MessageText.preview(file, strings: strings), "File: invoice.pdf")
        let nameless = Message.parse(Fixtures.row("4", content: .null, attachments: [["fileUrl": "/f"]]))!
        XCTAssertEqual(MessageText.preview(nameless, strings: strings), "Sent a file")
    }

    func testQuoteTextIsCutAt200() {
        let text = String(repeating: "x", count: 250)
        let quoted = MessageText.quoted(text)
        XCTAssertEqual(quoted.count, 200)
        XCTAssertTrue(quoted.hasSuffix("…"))
    }

    // MARK: Parser

    func testParagraphsKeepLineBreaks() {
        let blocks = Markdown.parse("Line 1\nLine 2\n\nNext paragraph")
        XCTAssertEqual(blocks, [
            .paragraph([.text("Line 1"), .lineBreak, .text("Line 2")]),
            .paragraph([.text("Next paragraph")]),
        ])
    }

    func testInlineStyles() {
        XCTAssertEqual(Markdown.parseInlines("**bold** and *it* and ~~gone~~ and `code`"), [
            .strong([.text("bold")]), .text(" and "), .emphasis([.text("it")]), .text(" and "),
            .strike([.text("gone")]), .text(" and "), .code("code"),
        ])
        XCTAssertEqual(Markdown.parseInlines("snake_case_name stays"), [.text("snake_case_name stays")])
        XCTAssertEqual(Markdown.parseInlines("2 * 3 * 4"), [.text("2 * 3 * 4")])
        XCTAssertEqual(Markdown.parseInlines("\\*not em\\*"), [.text("*not em*")])
        XCTAssertEqual(Markdown.parseInlines("__strong__"), [.strong([.text("strong")])])
    }

    func testBoldAndItalicAtOnceLeaveNoMarksBehind() {
        XCTAssertEqual(Markdown.parseInlines("***Important:*** please restart"), [.emphasis([.strong([.text("Important:")])]), .text(" please restart")])
        XCTAssertEqual(Markdown.parseInlines("___both___"), [.emphasis([.strong([.text("both")])])])
        XCTAssertEqual(Markdown.parseInlines("**Note: *read this***"), [.strong([.text("Note: "), .emphasis([.text("read this")])])])
        XCTAssertEqual(Markdown.parseInlines("*a **b***"), [.emphasis([.text("a "), .strong([.text("b")])])])
        XCTAssertEqual(Markdown.parseInlines("*a **b** c*"), [.emphasis([.text("a "), .strong([.text("b")]), .text(" c")])])
        // Marks that nothing closes stay text, as before.
        XCTAssertEqual(Markdown.parseInlines("***open").plainText, "***open")
        XCTAssertEqual(Markdown.parseInlines("2 * 3 ** 4").plainText, "2 * 3 ** 4")
        XCTAssertEqual(Markdown.parseInlines("~~gone~~~"), [.strike([.text("gone")]), .text("~")])
    }

    func testEmailAddressesCanBeTapped() {
        XCTAssertEqual(Markdown.parseInlines("Write to kim@shop.example.com, please."), [.text("Write to "), .link(url: "mailto:kim@shop.example.com", [.text("kim@shop.example.com")]), .text(", please.")])
        XCTAssertEqual(Markdown.parseInlines("help@example.com"), [.link(url: "mailto:help@example.com", [.text("help@example.com")])])
        for text in ["a@b", "@kim", "kim@", "x@y.z-", "a@b..c"] { XCTAssertEqual(Markdown.parseInlines(text), [.text(text)]) }
        XCTAssertEqual(Markdown.parseInlines("\\$5").plainText, "$5")
    }

    func testLinksAndAutolinks() {
        XCTAssertEqual(Markdown.parseInlines("[Docs](https://x.io/a_(b)) now"), [.link(url: "https://x.io/a_(b)", [.text("Docs")]), .text(" now")])
        XCTAssertEqual(Markdown.parseInlines("see https://deskwoot.com/pricing."), [
            .text("see "), .link(url: "https://deskwoot.com/pricing", [.text("https://deskwoot.com/pricing")]), .text("."),
        ])
        XCTAssertEqual(Markdown.parseInlines("(www.deskwoot.com)"), [
            .text("("), .link(url: "http://www.deskwoot.com", [.text("www.deskwoot.com")]), .text(")"),
        ])
        XCTAssertEqual(Markdown.parseInlines("<mailto:a@b.co>"), [.link(url: "mailto:a@b.co", [.text("a@b.co")])])
        XCTAssertEqual(Markdown.parseInlines("![chart](/api/widget/files/1)"), [.image(alt: "chart", url: "/api/widget/files/1")])
    }

    func testBlocks() {
        let source = """
        # Title
        ## Sub

        - one
        - two
          - nested
        1. first
        2. second

        - [x] done
        - [ ] open

        > quoted
        > more

        ```
        let x = 1
        ```

        ---

        | A | B |
        |---|---|
        | 1 | 2 |
        """
        let blocks = Markdown.parse(source)
        XCTAssertEqual(blocks[0], .heading(level: 1, [.text("Title")]))
        XCTAssertEqual(blocks[1], .heading(level: 2, [.text("Sub")]))
        guard case .list(false, _, let bullets) = blocks[2] else { return XCTFail("\(blocks[2])") }
        XCTAssertEqual(bullets.count, 2)
        XCTAssertEqual(bullets[1].blocks.count, 2, "the nested list sits in the second item")
        guard case .list(true, 1, let numbers) = blocks[3] else { return XCTFail("\(blocks[3])") }
        XCTAssertEqual(numbers.count, 2)
        guard case .list(false, _, let tasks) = blocks[4] else { return XCTFail("\(blocks[4])") }
        XCTAssertEqual(tasks.map(\.checked), [true, false])
        XCTAssertEqual(blocks[5], .quote([.paragraph([.text("quoted"), .lineBreak, .text("more")])]))
        XCTAssertEqual(blocks[6], .code("let x = 1"))
        XCTAssertEqual(blocks[7], .rule)
        XCTAssertEqual(blocks[8], .table(header: [[.text("A")], [.text("B")]], rows: [[[.text("1")], [.text("2")]]]))
    }

    func testAnOrderedListOnlyInterruptsAParagraphFromOne() {
        let blocks = Markdown.parse("In 2024 we had\n5. a number\n1. a list")
        XCTAssertEqual(blocks.count, 2)
        guard case .paragraph = blocks[0], case .list(true, 1, _) = blocks[1] else { return XCTFail("\(blocks)") }
    }

    // MARK: Renderer

    private func style() -> MarkdownStyle {
        MarkdownStyle(
            font: PlatformFont.systemFont(ofSize: 14.5),
            monoFont: PlatformFont.monospacedSystemFont(ofSize: 13, weight: .regular),
            textColor: .black, linkColor: .blue, mutedColor: .gray, codeBackground: .lightGray,
            baseURL: URL(string: "https://deskwoot.com")
        )
    }

    func testRendererStylesAndLinks() {
        let rendered = MarkdownRenderer.render(Markdown.parse("Hi **you**\nsee [docs](https://x.io)"), style: style())
        let text = rendered.text
        XCTAssertEqual(text.string, "Hi you\u{2028}see docs")
        let bold = text.attribute(.font, at: 3, effectiveRange: nil) as? PlatformFont
        XCTAssertGreaterThan(bold?.pointSize ?? 0, 0)
        XCTAssertNotEqual(bold?.fontName, (text.attribute(.font, at: 0, effectiveRange: nil) as? PlatformFont)?.fontName)
        let link = text.attribute(.link, at: text.length - 1, effectiveRange: nil) as? URL
        XCTAssertEqual(link?.absoluteString, "https://x.io")
        let paragraph = text.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
        XCTAssertEqual(paragraph?.minimumLineHeight, (14.5 * 1.45).rounded())
    }

    func testUnsafeLinksBecomeText() {
        let rendered = MarkdownRenderer.render(Markdown.parse("[x](javascript:alert(1))"), style: style())
        XCTAssertNil(rendered.text.attribute(.link, at: 0, effectiveRange: nil))
    }

    func testOnlyOwnImagesLoad() {
        let own = MarkdownRenderer.render(Markdown.parse("Look ![chart](/api/widget/files/9?sig=1)"), style: style())
        XCTAssertEqual(own.images.map(\.absoluteString), ["https://deskwoot.com/api/widget/files/9?sig=1"])
        XCTAssertEqual(own.text.string, "Look ")
        let foreign = MarkdownRenderer.render(Markdown.parse("![tracker](https://evil.example/p.png)"), style: style())
        XCTAssertTrue(foreign.images.isEmpty)
        XCTAssertEqual(foreign.text.string, "tracker")
        XCTAssertNotNil(foreign.text.attribute(.link, at: 0, effectiveRange: nil))
    }

    func testListsIndentWithTheirMarkers() {
        let rendered = MarkdownRenderer.render(Markdown.parse("1. one\n2. two"), style: style())
        XCTAssertEqual(rendered.text.string, "1.\tone\n2.\ttwo")
        let paragraph = rendered.text.attribute(.paragraphStyle, at: 4, effectiveRange: nil) as? NSParagraphStyle
        XCTAssertGreaterThan(paragraph?.headIndent ?? 0, 0)
    }
}
