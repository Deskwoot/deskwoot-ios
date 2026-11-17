import XCTest
@testable import Deskwoot

/// The help center client (spec 11).
@MainActor
final class HelpCenterTests: XCTestCase {
    private func client(_ http: FakeHttpClient, bearer: String? = Fixtures.bearer) -> HelpCenterClient {
        HelpCenterClient(api: WidgetApi(http: http, widgetToken: Fixtures.widgetToken)) {
            HelpCenterClient.Context(
                locale: "zh-TW",
                portalSlug: "acme",
                bearer: bearer,
                featuredArticles: [HelpArticleSummary(id: "a1", title: "Refunds", slug: "refunds", description: nil)],
                featuredArticlesLocale: "en"
            )
        }
    }

    func testCollectionsAreLoadedOncePerLanguage() async throws {
        let http = FakeHttpClient()
        http.on(.get, "/api/widget/articles", .ok(["portalName": "Acme", "locale": "zh-TW", "categories": [
            ["id": "c1", "slug": "billing", "name": "Billing", "description": " ", "articleCount": 3],
            ["id": "c2", "slug": "empty", "name": "Empty", "articleCount": 0],
        ]]))
        let help = client(http)
        let loaded = await help.collections()
        let first = try XCTUnwrap(loaded.value)
        _ = await help.collections()
        XCTAssertEqual(first.map(\.id), ["c1"], "collections without articles are dropped")
        XCTAssertNil(first.first?.description)
        XCTAssertEqual(http.count(.get, "/api/widget/articles"), 1)
        let request = try XCTUnwrap(http.requests.first)
        XCTAssertEqual(request.queryValue("locale"), "zh-TW", "the raw tag: Traditional Chinese articles need it")
        XCTAssertEqual(request.queryValue("portalSlug"), "acme")
    }

    func testSearchTrimsAndCutsTheQuery() async throws {
        let http = FakeHttpClient()
        http.on(.get, "/api/widget/articles", .ok(["articles": [["id": "a1", "title": "Refunds", "slug": "refunds", "description": "How"]]]))
        let help = client(http)
        let empty = await help.search("   ")
        let none = try XCTUnwrap(empty.value)
        XCTAssertTrue(none.isEmpty)
        XCTAssertEqual(http.count(.get, "/api/widget/articles"), 0)
        let found = await help.search("  " + String(repeating: "x", count: 250))
        let hits = try XCTUnwrap(found.value)
        XCTAssertEqual(hits.map(\.slug), ["refunds"])
        XCTAssertEqual(http.requests.first?.queryValue("search")?.count, 200)
    }

    func testArticleAndItsPublicLink() async throws {
        let http = FakeHttpClient()
        http.on(.get, "/api/widget/articles", .ok(["article": [
            "id": "a1", "title": "Refunds", "slug": "refunds", "locale": "de", "content": "<p>Hi</p>",
            "views": 12, "createdAt": "2026-01-01T00:00:00.000Z", "category": ["id": "c1", "name": "Billing", "slug": "billing"],
        ]]))
        let help = client(http)
        let result = await help.article(slug: "refunds")
        let article = try XCTUnwrap(result.value ?? nil)
        XCTAssertEqual(article.views, 12)
        XCTAssertEqual(article.category?.name, "Billing")
        XCTAssertEqual(article.publicURL(helpCenterBaseUrl: "https://help.acme.com/")?.absoluteString, "https://help.acme.com/refunds?locale=de")
        XCTAssertNil(article.publicURL(helpCenterBaseUrl: nil))
        XCTAssertEqual(http.requests.first?.queryValue("articleSlug"), "refunds")
    }

    func testVotesCarryTheBearerAndAreSentOncePerChoice() async throws {
        let http = FakeHttpClient()
        http.on(.post, "/api/widget/articles/feedback", .ok(.null, status: 204))
        let help = client(http)
        let first = await help.vote(slug: "refunds", helpful: true)
        let again = await help.vote(slug: "refunds", helpful: true)
        let flip = await help.vote(slug: "refunds", helpful: false)
        XCTAssertTrue(first && again && flip)
        let votes = http.requests(.post, "/api/widget/articles/feedback")
        XCTAssertEqual(votes.count, 2, "the same vote again sends nothing")
        XCTAssertEqual(votes.first?.jsonBody?["contactIdentifier"], .string(Fixtures.bearer))
        XCTAssertEqual(votes.last?.jsonBody?["value"], "NOT_HELPFUL")

        http.on(.post, "/api/widget/articles/feedback", .refused(429))
        let refused = await help.vote(slug: "refunds", helpful: true)
        XCTAssertFalse(refused)
        XCTAssertEqual(help.votes["refunds"], false, "a refused vote goes back")
    }

    func testSuggestedArticlesComeFromTheConfig() {
        let help = client(FakeHttpClient())
        XCTAssertEqual(help.suggestedArticles.map(\.slug), ["refunds"])
    }
}
