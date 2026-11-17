import XCTest
@testable import Deskwoot

/// The article's allow list holds against tags split around a removed one:
/// taking a tag out never joins its neighbours into a new tag.
final class ArticleSanitizerTests: XCTestCase {
    /// The name of every tag in `html`, opening or closing.
    private func tagNames(_ html: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: "<\\s*/?\\s*([a-zA-Z][a-zA-Z0-9]*)") else { return [] }
        let text = html as NSString
        return regex.matches(in: html, range: NSRange(location: 0, length: text.length)).map {
            text.substring(with: $0.range(at: 1)).lowercased()
        }
    }

    func testSplitTagsNeverBecomeTagsOutsideTheList() {
        let cases = [
            "<<x>script>alert(1)</script>",
            "<<x>script>alert(1)<<x>/script>",
            "<scr<b>ipt>alert(1)</scr<b>ipt>",
            "<scr<x>ipt>alert(1)</scr<x>ipt>",
            "<<x>iframe src=\"https://evil.example\">",
            "<<span>iframe src=\"https://evil.example\">",
            "<<x>a href=\"myapp://pay\">tap</a>",
            "<<x>img src=x onerror=alert(1)>",
            "<<x>meta http-equiv=\"refresh\" content=\"0;url=https://evil.example\">",
            "<<x>form action=\"https://evil.example\"><<x>input type=password name=p>",
            "<<x>style>body{display:none}<<x>/style>",
            "<if<script></script>rame src=\"https://evil.example\">",
            "<<!-- -->script>alert(1)</script>",
        ]
        for html in cases {
            let clean = ArticleSanitizer.clean(html)
            for name in tagNames(clean) {
                XCTAssertTrue(ArticleSanitizer.allowedTags.contains(name), "<\(name)> left in \(clean) from \(html)")
            }
            XCTAssertFalse(clean.contains("<script"), clean)
            XCTAssertFalse(clean.contains("<a href=\"myapp"), clean)
        }
    }

    func testAStrayAngleBracketIsWrittenAsText() {
        XCTAssertEqual(ArticleSanitizer.clean("<<x>script>"), "&lt;script>")
        XCTAssertEqual(ArticleSanitizer.clean("1 < 2 and <b>bold</b>"), "1 &lt; 2 and <b>bold</b>")
        XCTAssertEqual(ArticleSanitizer.clean("<p>a</p><x>b</x>"), "<p>a</p>b", "a tag outside the list keeps its text")
    }

    func testAllowedTagsAroundAStrayOneStayIntact() {
        let clean = ArticleSanitizer.clean("<p>Before<<b>i>after</p><img src=\"https://cdn.example/a.png\" alt=\"A\" onerror=\"x()\">")
        XCTAssertEqual(clean, "<p>Before&lt;<b>i>after</p><img src=\"https://cdn.example/a.png\" alt=\"A\">")
    }
}
