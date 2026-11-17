import XCTest
@testable import Deskwoot

/// The restore lookup on every start (spec 1.2, 3.2).
@MainActor
final class RestoreTests: XCTestCase {
    func testOpenConversationIsRestoredAndPolled() async throws {
        let h = Harness.returning()
        h.restoreOpen("c1", extra: ["unreadCount": 2])
        h.http.on(.get, "/api/widget/messages", .ok(Fixtures.poll([Fixtures.agentRow("m1")])))
        await h.start()
        XCTAssertEqual(h.thread.conversationId, "c1")
        XCTAssertEqual(h.thread.status, .open)
        XCTAssertFalse(h.thread.resolved)
        let restore = try XCTUnwrap(h.http.requests(.get, "/api/widget/conversations").first)
        XCTAssertEqual(restore.contactHeader, Fixtures.bearer)
        await waitUntil { h.pollCount >= 1 }
        let poll = try XCTUnwrap(h.http.requests(.get, "/api/widget/messages").first)
        XCTAssertEqual(poll.queryValue("seen"), "0", "not on screen: seen=0")
        XCTAssertEqual(h.thread.messages.map(\.id), ["m1"])
        XCTAssertEqual(h.store.current.lastConversationId, "c1")
    }

    func testResolvedConversationOfANormalInboxShowsNoThread() async {
        let h = Harness.returning()
        h.restoreOpen("c1", extra: ["status": "RESOLVED"])
        await h.start()
        XCTAssertNil(h.thread.conversationId)
        XCTAssertEqual(h.pollCount, 0)
    }

    func testResolvedConversationOfAContinuousInboxIsRestoredResolved() async {
        let h = Harness.returning(config: Fixtures.config(["continuousChat": true]))
        h.restoreOpen("c1", extra: ["status": "RESOLVED"])
        await h.start()
        XCTAssertEqual(h.thread.conversationId, "c1")
        XCTAssertTrue(h.thread.resolved)
        XCTAssertFalse(h.thread.inEndState, "continuous chat never ends")
        XCTAssertTrue(h.thread.canSend)
    }

    func testResolvedConversationThatContinuesKeepsTheComposer() async {
        let h = Harness.returning()
        h.restoreOpen("c1", extra: ["status": "RESOLVED", "continuesAfterResolve": true])
        await h.start()
        XCTAssertEqual(h.thread.conversationId, "c1")
        XCTAssertTrue(h.thread.resolved)
        XCTAssertTrue(h.thread.continuesAfterResolve)
        XCTAssertFalse(h.thread.inEndState)
    }

    func testNoConversationWithAKnownEmail() async {
        let h = Harness.returning(config: Fixtures.config(["emailCollectEnabled": true]))
        h.http.on(.get, "/api/widget/conversations", .ok(["conversationId": nil, "emailKnown": true]))
        await h.start()
        XCTAssertNil(h.thread.conversationId)
        XCTAssertTrue(h.thread.emailKnown)
        XCTAssertEqual(h.thread.gate, .none, "the email step is skipped")
    }

    func testClosedForThisVisitor() async {
        let h = Harness.returning()
        h.http.on(.get, "/api/widget/conversations", .ok(["conversationId": nil, "closed": true]))
        await h.start()
        XCTAssertTrue(h.thread.closed)
        XCTAssertFalse(h.thread.canSend)
    }

    func testRateLimitKeepsTheCachedThread() async {
        let cached = CachedSession(
            widgetToken: Fixtures.widgetToken,
            verifiedExternalId: nil,
            config: Fixtures.config(),
            conversations: [],
            thread: .init(conversationId: "c9", status: "OPEN", resolved: false, continuesAfterResolve: false,
                          messages: [Fixtures.agentRow("old", conversationId: "c9")], segments: [])
        )
        let h = Harness(stored: StoredVisitor(bearer: Fixtures.bearer), cached: cached)
        h.http.on(.get, "/api/widget/conversations", .refused(429, retryAfter: 10))
        h.http.on(.get, "/api/widget/config", .offline)
        await h.start()
        XCTAssertEqual(h.state.phase, .ready, "the cached config carries the chat")
        XCTAssertEqual(h.thread.conversationId, "c9", "a 429 is never read as no conversation")
        XCTAssertEqual(h.thread.messages.map(\.id), ["old"])
    }

    func testCacheOfAnotherIdentityIsNotPainted() async {
        let cached = CachedSession(
            widgetToken: Fixtures.widgetToken,
            verifiedExternalId: "someone-else",
            config: Fixtures.config(),
            conversations: [],
            thread: .init(conversationId: "c9", status: "OPEN", resolved: false, continuesAfterResolve: false,
                          messages: [Fixtures.agentRow("old", conversationId: "c9")], segments: [])
        )
        let h = Harness(stored: StoredVisitor(bearer: Fixtures.bearer), cached: cached)
        await h.start()
        XCTAssertNil(h.thread.conversationId)
        XCTAssertTrue(h.thread.messages.isEmpty)
    }

    func testConfigFailureWithoutCacheFailsAfterTheWebsTries() async {
        let h = Harness()
        h.http.on(.get, "/api/widget/config", .offline)
        let starting = Task { await h.engine.start() }
        await h.clock.advance(by: 1)
        await h.clock.advance(by: 3)
        await h.clock.advance(by: 8)
        await starting.value
        XCTAssertEqual(h.http.count(.get, "/api/widget/config"), 4)
        XCTAssertEqual(h.state.phase, .failed)
        let configRequest = h.http.requests(.get, "/api/widget/config").first
        XCTAssertEqual(configRequest?.queryValue("locale"), "de-DE", "the raw app language")
    }

    func testListOfConversationsCountsUnreadAcrossConversations() async {
        let h = Harness.returning()
        h.http.on(.get, "/api/widget/conversations") { request in
            if request.queryValue("list") == "1" {
                return .ok(["conversations": [
                    ["id": "c1", "status": "OPEN", "lastActivityAt": .string(Fixtures.date(10)), "unread": 0, "lastMessage": nil],
                    ["id": "c2", "status": "OPEN", "lastActivityAt": .string(Fixtures.date(5)), "unread": 2.7, "lastMessage": nil],
                ]])
            }
            return .ok(["conversationId": "c1", "status": "OPEN", "unreadCount": 1])
        }
        await h.start()
        XCTAssertEqual(h.state.conversations.map(\.id), ["c1", "c2"])
        XCTAssertEqual(h.state.unreadCount, 2, "c1 has no replies after the read marker; c2 has 2")
        h.http.on(.get, "/api/widget/messages", .ok(Fixtures.poll([Fixtures.agentRow("m1", at: 20)])))
        h.engine.pollNow()
        await waitUntil { h.state.unreadCount == 3 }
        h.engine.setVisible(true)
        XCTAssertEqual(h.state.unreadCount, 2, "the thread on screen counts nothing")
    }
}
