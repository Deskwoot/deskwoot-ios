import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import Deskwoot

/// The messenger's logic at its edges, on the Mac: the visitor's wipe,
/// duplicate row ids, the cost of a rebuild, photo scaling, plural counts,
/// the article's allow list and links, brand edges, send failures and a new
/// conversation the visitor asked for. The screens' side is in
/// `MessengerRegressionUITests` (simulator).
@MainActor
final class MessengerRegressionTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC")!
    private let base = Date(timeIntervalSince1970: 1_800_000_000)

    private func build(_ rows: [JSONValue], config: [String: JSONValue] = Fixtures.botOn, change: (inout ThreadState) -> Void = { _ in }) -> [ThreadItem] {
        let widget = WidgetConfig(json: Fixtures.config(["greeting": .null].merging(config) { $1 }))
        var thread = ThreadState()
        thread.conversationId = "c1"
        thread.messages = MessageMerge.sorted(rows.compactMap { Message.parse($0) })
        thread.canSend = true
        change(&thread)
        let strings = Strings(locale: "en")
        return ThreadRowBuilder.build(.init(
            thread: thread, config: widget, strings: strings,
            formatting: DateFormatting(strings: strings, timeZone: utc), now: base.addingTimeInterval(600)
        ))
    }

    // MARK: The visitor's wipe is visible to the UI

    func testEveryWipeOfTheVisitorMovesTheGeneration() async {
        let h = Harness.returning()
        h.restoreOpen()
        h.http.on(.post, "/api/widget/identity/verify", .ok(["contactIdentifier": .string(Fixtures.otherBearer), "name": "Anna", "email": nil]))
        await h.start()
        XCTAssertEqual(h.state.visitorGeneration, 0)
        let anna = DeskwootUser(identifier: "u_42", identifierHash: Fixtures.hash)
        await h.engine.identify(anna)
        XCTAssertEqual(h.state.visitorGeneration, 0, "an anonymous visitor who identifies is not wiped")
        await h.engine.identify(anna)
        XCTAssertEqual(h.state.visitorGeneration, 0, "the same user again is no change")
        h.http.on(.post, "/api/widget/identity/verify", .ok(["contactIdentifier": .string("wb_" + String(repeating: "c", count: 43)), "name": "Ben", "email": nil]))
        await h.engine.identify(DeskwootUser(identifier: "u_7", identifierHash: Fixtures.hash))
        XCTAssertEqual(h.state.visitorGeneration, 1, "another user: the first one's data goes")
        h.engine.logout()
        XCTAssertEqual(h.state.visitorGeneration, 2, "a logout")
    }

    // MARK: Duplicate ids never reach the list

    func testTwoResolveLinesAfterOneAnswerGetTwoIds() {
        let answer = Fixtures.botReply("f1", content: "Done", at: 0, extra: ["fynnEnd": ["resolved": "That answered my question", "team": nil, "teamAway": nil]])
        let first = Fixtures.row("r1", "ACTIVITY", content: "", at: 1, attrs: ["activityKind": "resolved_by_contact", "source": "fynn_resolved"])
        let second = Fixtures.row("r2", "ACTIVITY", content: "", at: 2, attrs: ["activityKind": "resolved_by_contact", "source": "fynn_resolved"])
        let items = build([answer, first, second])
        let ids = items.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count, "every id once: \(ids)")
        XCTAssertTrue(ids.contains("qr:f1"), "the first line keeps the id")
        XCTAssertTrue(ids.contains("m:r2"), "the later one falls back to its own")
    }

    func testTwoStoredRowsWithOneClientUuidGetTwoIds() {
        let items = build([
            Fixtures.visitorRow("v1", uuid: "same", content: "Hello", at: 0),
            Fixtures.visitorRow("v2", uuid: "same", content: "Hello again", at: 5),
        ], config: [:])
        let ids = items.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count, "every id once: \(ids)")
        XCTAssertTrue(ids.contains("u:same"))
        XCTAssertTrue(ids.contains("m:v2"))
    }

    // MARK: A session driven rebuild stays cheap

    func testARebuildOfTwoHundredMessagesReusesTheirText() {
        var rows: [JSONValue] = []
        for index in 0..<200 {
            rows.append(index % 2 == 0
                ? Fixtures.agentRow("a\(index)", content: "<p>Reply \(index) with <b>bold</b> &amp; a <a href=\"https://x.io/\(index)\">link</a></p><ul><li>one</li><li>two</li></ul>", at: TimeInterval(index * 70))
                : Fixtures.visitorRow("v\(index)", uuid: "u\(index)", content: "Question \(index) with **bold** words", at: TimeInterval(index * 70)))
        }
        let first = Date()
        let once = build(rows, config: [:])
        let cold = Date().timeIntervalSince(first)
        // A new reply arrives: the rows are built again; no message is parsed twice.
        let missesBefore = DerivedText.shared.misses
        let start = Date()
        let again = build(rows, config: [:])
        let warm = Date().timeIntervalSince(start)
        XCTAssertEqual(again, once)
        XCTAssertEqual(DerivedText.shared.misses, missesBefore, "every text came from the cache")
        print("[thread rebuild] 200 messages: first \(String(format: "%.1f", cold * 1000)) ms, again \(String(format: "%.1f", warm * 1000)) ms")
    }

    // MARK: Photos go out at most 2560 px, as JPEG

    private func image(width: Int, height: Int) -> Data {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let out = NSMutableData()
        let destination = CGImageDestinationCreateWithData(out as CFMutableData, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        return out as Data
    }

    private func size(of jpeg: Data) -> (Int, Int, String?) {
        let source = CGImageSourceCreateWithData(jpeg as CFData, nil)!
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        return (properties[kCGImagePropertyPixelWidth] as? Int ?? 0, properties[kCGImagePropertyPixelHeight] as? Int ?? 0, CGImageSourceGetType(source) as String?)
    }

    func testALargePhotoIsScaledTo2560AndEncodedAsJPEG() throws {
        let jpeg = try XCTUnwrap(PhotoScaler.jpeg(from: image(width: 4032, height: 3024)))
        let (width, height, type) = size(of: jpeg)
        XCTAssertEqual(width, 2560)
        XCTAssertEqual(height, 1920)
        XCTAssertEqual(type, UTType.jpeg.identifier)
    }

    func testASmallPhotoKeepsItsSize() throws {
        let jpeg = try XCTUnwrap(PhotoScaler.jpeg(from: image(width: 800, height: 1200)))
        let (width, height, type) = size(of: jpeg)
        XCTAssertEqual(width, 800)
        XCTAssertEqual(height, 1200)
        XCTAssertEqual(type, UTType.jpeg.identifier)
        XCTAssertNil(PhotoScaler.jpeg(from: Data("not an image".utf8)))
    }

    func testScaledSizesAndNames() {
        XCTAssertEqual(PhotoScaler.scaled(CGSize(width: 6000, height: 8000)), CGSize(width: 1920, height: 2560))
        XCTAssertEqual(PhotoScaler.scaled(CGSize(width: 100, height: 50)), CGSize(width: 100, height: 50))
        XCTAssertEqual(PhotoScaler.fileName("IMG_0042.HEIC"), "IMG_0042.jpg")
        XCTAssertEqual(PhotoScaler.fileName(nil), "photo.jpg")
        XCTAssertEqual(PhotoScaler.fileName("  "), "photo.jpg")
    }

    // MARK: The launcher's count speaks every language's plural

    func testTheUnreadCountWordsExistInEveryLanguage() {
        for language in ["en", "de", "es", "fr", "pt-BR", "ar", "hi", "it", "ja", "zh-Hans"] {
            let strings = Strings(locale: language)
            XCTAssertFalse(strings(.unreadCountOne).isEmpty, language)
            XCTAssertTrue(strings(.unreadCountOther, "3").contains("3"), language)
            XCTAssertNotEqual(strings(.unreadCountOther, "3"), "unreadCountOther", language)
        }
        XCTAssertEqual(Strings(locale: "en")(.unreadCountOther, "3"), "3 new messages")
        XCTAssertEqual(Strings(locale: "de").unreadCount(1), "1 neue Nachricht")
    }

    // MARK: The article's allow list and its links

    func testTheArticleKeepsOnlyTheWebsAllowList() {
        let html = """
        <p class="lead" style="color:red" onclick="steal()">Hello <span>there</span></p>        <script>alert(1)</script><iframe src="https://x.io"></iframe><style>p{}</style>        <a href="javascript:alert(1)">bad</a><a href="myapp://pay?amount=100">deep</a>        <a href="https://shop.example/orders" target="_blank" rel="noopener">ok</a><a href="mailto:help@acme.org">mail</a>        <img src="https://cdn.example/a.png" alt="A" onerror="x()"><img src="data:image/svg+xml;base64,AAA"><img src="data:image/png;base64,AAA">        <table><tr><td>1</td></tr></table><form><input value="x"></form><!-- note --><h5>Small</h5>
        """
        let clean = ArticleSanitizer.clean(html)
        XCTAssertTrue(clean.contains("<p class=\"lead\">Hello there</p>"), clean)
        for gone in ["script", "alert", "iframe", "<style", "onclick", "onerror", "style=", "javascript", "myapp://", "<form", "<input", "note", "svg", "<span", "<h5"] {
            XCTAssertFalse(clean.contains(gone), "\(gone) in \(clean)")
        }
        XCTAssertTrue(clean.contains("<a>bad</a>"), "a link without a safe address keeps its text")
        XCTAssertTrue(clean.contains("<a href=\"https://shop.example/orders\" target=\"_blank\" rel=\"noopener\">ok</a>"))
        XCTAssertTrue(clean.contains("<a href=\"mailto:help@acme.org\">mail</a>"))
        XCTAssertTrue(clean.contains("<img src=\"https://cdn.example/a.png\" alt=\"A\">"))
        XCTAssertTrue(clean.contains("<img src=\"data:image/png;base64,AAA\">"))
        XCTAssertTrue(clean.contains("<table><tr><td>1</td></tr></table>"))
        XCTAssertTrue(clean.contains("Small"), "a tag outside the list keeps its text")
    }

    func testLinksInAnArticleAreRoutedByScheme() {
        let base = "https://help.acme.com/hc"
        XCTAssertEqual(ArticleLinks.route(URL(string: "https://help.acme.com/hc/returns")!, helpCenterBaseUrl: base), .article(slug: "returns"))
        XCTAssertEqual(ArticleLinks.route(URL(string: "https://help.acme.com/hc/returns?locale=de")!, helpCenterBaseUrl: base), .article(slug: "returns"))
        XCTAssertEqual(ArticleLinks.route(URL(string: "https://help.acme.com/other/page")!, helpCenterBaseUrl: base), .web)
        XCTAssertEqual(ArticleLinks.route(URL(string: "https://shop.example/x")!, helpCenterBaseUrl: base), .web)
        XCTAssertEqual(ArticleLinks.route(URL(string: "mailto:help@acme.org")!, helpCenterBaseUrl: base), .system)
        XCTAssertEqual(ArticleLinks.route(URL(string: "tel:+491234")!, helpCenterBaseUrl: base), .system)
        XCTAssertEqual(ArticleLinks.route(URL(string: "myapp://pay?amount=100")!, helpCenterBaseUrl: base), .ignore, "no deep link of the host app")
        XCTAssertEqual(ArticleLinks.route(URL(string: "sms:+491234")!, helpCenterBaseUrl: base), .ignore)
        XCTAssertEqual(ArticleLinks.route(URL(string: "https://help.acme.com/hc/returns")!, helpCenterBaseUrl: nil), .web)
    }

    // MARK: Which brands need an edge

    func testBrandsWithoutContrastNeedAnEdge() {
        let light = { (brand: String) in Palette.needsEdge(fill: Palette.brandPalette(brand, isDark: false).fill, panel: "#ffffff") }
        let dark = { (brand: String) in Palette.needsEdge(fill: Palette.brandPalette(brand, isDark: true).fill, panel: "#14141f") }
        XCTAssertTrue(light("#ffffff"), "white on white")
        XCTAssertTrue(light("#ffe600"), "yellow on white")
        XCTAssertTrue(dark("#000000"), "black in dark")
        XCTAssertFalse(light("#2563eb"))
        XCTAssertFalse(dark("#2563eb"))
    }

    // MARK: Links by scheme and the words of a failed send

    func testEveryLinkOfTheMessengerFollowsTheSameSchemeRule() {
        XCTAssertEqual(ArticleLinks.route(URL(string: "https://acme.org")!, helpCenterBaseUrl: nil), .web)
        XCTAssertEqual(ArticleLinks.route(URL(string: "http://acme.org")!, helpCenterBaseUrl: nil), .web)
        XCTAssertEqual(ArticleLinks.route(URL(string: "mailto:a@acme.org")!, helpCenterBaseUrl: nil), .system)
        XCTAssertEqual(ArticleLinks.route(URL(string: "tel:+4930123")!, helpCenterBaseUrl: nil), .system)
        for blocked in ["file:///etc/passwd", "javascript:alert(1)", "myapp://pay", "data:text/html,hi", "ftp://acme.org", "sms:123"] {
            XCTAssertEqual(ArticleLinks.route(URL(string: blocked)!, helpCenterBaseUrl: nil), .ignore, blocked)
        }
    }

    func testAFailedSendCarriesItsReasonAndWhetherARetryCanWork() {
        func row(_ error: SendFailure?, locale: String = "en") -> MessageItem? {
            let items = build([], config: [:]) { thread in
                thread.pending = [PendingSend(uuid: "p1", text: "Hello", state: .failed, error: error, createdAt: self.base, replyTo: nil, fynnAction: nil, questionResolved: false, lineId: nil, conversationId: "c1")]
            }
            return items.compactMap { if case .message(let m) = $0.content { return m } else { return nil } }.first
        }
        let en = Strings(locale: "en")
        XCTAssertEqual(row(.notSent)?.failureText, en(.notSent))
        XCTAssertEqual(row(.notSent)?.canRetry, true)
        XCTAssertEqual(row(.rateLimited)?.failureText, en(.sendRateLimited))
        XCTAssertEqual(row(.rateLimited)?.canRetry, true, "a rate limit passes")
        XCTAssertEqual(row(.messageTooLong)?.failureText, en(.messageTooLong))
        XCTAssertEqual(row(.messageTooLong)?.canRetry, false)
        XCTAssertEqual(row(.newConversationLimit)?.failureText, en(.sendNewConversationLimit))
        XCTAssertEqual(row(.newConversationLimit)?.canRetry, false)
        XCTAssertEqual(row(.monthlyConversationLimit)?.failureText, en(.sendMonthlyLimit))
        XCTAssertEqual(row(.monthlyConversationLimit)?.canRetry, false)
        XCTAssertEqual(row(.conversationResolved)?.failureText, en(.sendConversationResolved))
        XCTAssertEqual(row(.conversationResolved)?.canRetry, false)
        XCTAssertEqual(row(nil)?.failureText, en(.notSent))
        for language in ["en", "de", "es", "fr", "pt-BR", "ar", "hi", "it", "ja", "zh-Hans"] {
            let strings = Strings(locale: language)
            for key in [L.sendRateLimited, .sendNewConversationLimit, .sendMonthlyLimit, .sendConversationResolved] {
                XCTAssertNotEqual(strings(key), key.rawValue, "\(language) \(key)")
            }
            XCTAssertEqual(strings(.cardMeta, "Mia", "2m"), language == "en" ? "Mia • 2m" : strings(.cardMeta, "Mia", "2m"))
        }
    }

    // MARK: A new conversation the visitor asked for stays new

    /// A refresh (the messenger appears, the app comes back) never puts the
    /// open conversation back over a new one the visitor asked for.
    func testARefreshKeepsTheNewConversationTheVisitorAskedFor() async {
        let fields: JSONValue = ["fields": [["name": "topic", "type": "text", "required": true]]]
        let h = Harness.returning(config: Fixtures.config(["preChatFormEnabled": true, "preChatFormFields": fields]))
        h.restoreOpen()
        h.http.on(.get, "/api/widget/messages", .ok(Fixtures.poll([Fixtures.visitorRow("v1", uuid: "u1", content: "First", at: 0)])))
        await h.start()
        XCTAssertEqual(h.thread.conversationId, "c1")
        h.engine.startNewConversation()
        guard case .preChatForm(let asked) = h.thread.gate else { return XCTFail("the form at once: \(h.thread.gate)") }
        XCTAssertEqual(asked.map(\.name), ["topic"])
        await h.engine.refresh()
        XCTAssertNil(h.thread.conversationId, "still the new conversation")
        guard case .preChatForm = h.thread.gate else { return XCTFail("the form stays: \(h.thread.gate)") }
    }
}
