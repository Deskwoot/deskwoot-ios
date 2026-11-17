import XCTest
@testable import Deskwoot

/// Verified identity, the dormant stored identity, user switches and logout
/// (spec 2.4, 2.5).
@MainActor
final class IdentityTests: XCTestCase {
    private let anna = DeskwootUser(identifier: "u_42", identifierHash: Fixtures.hash, email: "anna@acme.org", name: "Anna")
    private let ben = DeskwootUser(identifier: "u_7", identifierHash: Fixtures.hash)

    private func verifyAnswers(_ h: Harness, bearer: String = Fixtures.bearer) {
        h.http.on(.post, "/api/widget/identity/verify", .ok(["contactIdentifier": .string(bearer), "name": "Anna", "email": nil]))
    }

    /// Anna's identity on the device, with her cached thread.
    private func storedAnna() -> Harness {
        let cached = CachedSession(
            widgetToken: Fixtures.widgetToken, verifiedExternalId: "u_42", config: Fixtures.config(), conversations: [],
            thread: .init(conversationId: "c1", status: "OPEN", resolved: false, continuesAfterResolve: false,
                          messages: [Fixtures.agentRow("secret")], segments: [])
        )
        return Harness(stored: StoredVisitor(bearer: Fixtures.bearer, verifiedExternalId: "u_42", lastConversationId: "c1"), cached: cached)
    }

    private var restoreLookups: (Harness) -> Int = { h in
        h.http.requests(.get, "/api/widget/conversations").filter { $0.queryValue("list") == nil }.count
    }

    // MARK: Case 1: dormant until the app names its user

    /// A malformed user is ignored before anything else: it takes no ticket,
    /// so an identify of a valid user still being verified goes through.
    func testAMalformedIdentifyNeverStopsAValidOneOnItsWay() async {
        let h = Harness()
        let answer = Gate()
        h.http.on(.post, "/api/widget/identity/verify") { _ in
            await answer.wait()
            return .ok(["contactIdentifier": .string(Fixtures.bearer)])
        }
        await h.start()
        let anna = DeskwootUser(identifier: "u_42", identifierHash: Fixtures.hash)
        let first = Task { await h.engine.identify(anna) }
        await waitUntil { h.http.count(.post, "/api/widget/identity/verify") == 1 }
        let second = Task { await h.engine.identify(DeskwootUser(identifier: "u_42", identifierHash: "")) }
        await settle()
        answer.open()
        await first.value
        await second.value
        await settle()
        XCTAssertEqual(h.state.identity, .verified(externalId: "u_42"), "the valid identify went through")
    }

    func testStoredVerifiedIdentityStaysDormantUntilIdentify() async {
        let h = storedAnna()
        h.restoreOpen()
        await h.start()
        XCTAssertEqual(h.state.identity, .anonymousNew, "a new anonymous visitor in memory")
        XCTAssertNil(h.thread.conversationId, "nothing of the stored user shows")
        XCTAssertTrue(h.thread.messages.isEmpty)
        XCTAssertEqual(restoreLookups(h), 0, "the stored bearer is not used")
        XCTAssertEqual(h.pollCount, 0)
        XCTAssertEqual(h.store.current.bearer, Fixtures.bearer, "and not deleted")
        XCTAssertNotNil(h.cache.snapshot?.thread, "its cache stays as it is")
        await h.clock.advance(by: 60)
        XCTAssertEqual(h.cache.snapshot?.thread?.messages.first?["id"], "secret")
    }

    // MARK: Case 2: the same user

    func testSameUserIsUsedAtOnceAndVerifiedInTheBackground() async throws {
        let h = storedAnna()
        h.restoreOpen()
        h.http.on(.get, "/api/widget/messages", .ok(Fixtures.poll([Fixtures.agentRow("secret"), Fixtures.agentRow("m2", at: 5)])))
        let gate = Gate()
        h.http.on(.post, "/api/widget/identity/verify") { _ in
            await gate.wait()
            return .ok(["contactIdentifier": .string(Fixtures.bearer)])
        }
        await h.start()
        let identifying = Task { await h.engine.identify(self.anna) }
        await waitUntil { h.http.count(.post, "/api/widget/identity/verify") == 1 }
        // Before the server answered: the stored identity works.
        XCTAssertEqual(h.state.identity, .verified(externalId: "u_42"))
        XCTAssertEqual(h.thread.conversationId, "c1")
        XCTAssertTrue(h.thread.messages.contains { $0.id == "secret" }, "the cache painted at once")
        await waitUntil { h.thread.messages.count == 2 }
        XCTAssertEqual(h.http.requests(.get, "/api/widget/messages").last?.contactHeader, Fixtures.bearer)
        XCTAssertTrue(h.engine.isBearerConfirmed)
        XCTAssertTrue(h.thread.canSend)
        gate.open()
        await identifying.value
        XCTAssertEqual(h.state.identity, .verified(externalId: "u_42"))
        XCTAssertEqual(restoreLookups(h), 1)

        await h.engine.identify(anna)
        XCTAssertEqual(h.http.count(.post, "/api/widget/identity/verify"), 1, "verified once per process")
    }

    func testSameUserRefusedResetsAndDeletes() async {
        let h = storedAnna()
        h.http.on(.post, "/api/widget/identity/verify", .refused(401))
        await h.start()
        await h.engine.identify(anna)
        XCTAssertEqual(h.state.identity, .anonymousNew, "a secret rotation: the stored identity is not trusted")
        XCTAssertNil(h.thread.conversationId)
        XCTAssertEqual(h.store.current, .empty)
        XCTAssertNil(h.cache.snapshot)
    }

    func testSameUserWithoutAnAnswerKeepsWorkingAndTriesAgain() async {
        for answer: HttpResult in [.refused(503), .refused(429), .refused(408), .offline] {
            let h = storedAnna()
            h.restoreOpen()
            h.http.on(.post, "/api/widget/identity/verify", answer)
            await h.start()
            await h.engine.identify(anna)
            XCTAssertEqual(h.state.phase, .ready)
            XCTAssertEqual(h.state.identity, .verified(externalId: "u_42"))
            XCTAssertEqual(h.thread.conversationId, "c1")
            XCTAssertEqual(h.store.current.bearer, Fixtures.bearer)

            verifyAnswers(h)
            await h.engine.refresh()
            XCTAssertEqual(h.http.count(.post, "/api/widget/identity/verify"), 2, "the next refresh verifies again")
            await h.engine.refresh()
            XCTAssertEqual(h.http.count(.post, "/api/widget/identity/verify"), 2, "and then not again")
        }
    }

    // MARK: Case 3: another user, or logout

    func testAnotherUserDeletesTheStoredDataFirst() async throws {
        let h = storedAnna()
        await h.start()
        let gate = Gate()
        h.http.on(.post, "/api/widget/identity/verify") { _ in
            await gate.wait()
            return .ok(["contactIdentifier": .string(Fixtures.otherBearer)])
        }
        let switching = Task { await h.engine.identify(self.ben) }
        await waitUntil { h.http.count(.post, "/api/widget/identity/verify") == 1 }
        XCTAssertEqual(h.state.identity, .anonymousNew)
        XCTAssertNil(h.thread.conversationId)
        XCTAssertEqual(h.store.current, .empty, "Anna's data went before Ben's verify")
        XCTAssertNil(h.cache.snapshot)

        gate.open()
        await switching.value
        XCTAssertEqual(h.state.identity, .verified(externalId: "u_7"))
        XCTAssertEqual(h.store.current.bearer, Fixtures.otherBearer)
        XCTAssertEqual(h.http.requests(.get, "/api/widget/conversations").last?.contactHeader, Fixtures.otherBearer)
    }

    func testSwitchFromAnActiveUserToAnother() async {
        let h = Harness()
        verifyAnswers(h)
        h.restoreOpen()
        await h.start()
        await h.engine.identify(anna)
        XCTAssertEqual(h.thread.conversationId, "c1")
        verifyAnswers(h, bearer: Fixtures.otherBearer)
        h.http.on(.get, "/api/widget/conversations", .ok(["conversationId": nil]))
        await h.engine.identify(ben)
        XCTAssertEqual(h.state.identity, .verified(externalId: "u_7"))
        XCTAssertNil(h.thread.conversationId)
        XCTAssertEqual(h.store.current.verifiedExternalId, "u_7")
    }

    /// The in app card takes no reply for news that came with the load of
    /// a visitor's conversations: the session says when that load is done
    /// (start, identify, logout), and every switch of the visitor says it
    /// is not yet. Found when the card showed Anna's old reply right after
    /// her identify.
    func testTheSessionSaysWhenTheVisitorsConversationsArrived() async {
        let h = Harness()
        verifyAnswers(h)
        XCTAssertFalse(h.state.visitorLoaded, "not before the start")
        await h.start()
        XCTAssertTrue(h.state.visitorLoaded, "a new visitor has nothing to load")
        let gate = Gate()
        h.http.on(.get, "/api/widget/conversations") { request in
            if request.queryValue("list") == "1" {
                await gate.wait()
                return .ok(["conversations": [["id": "c1", "status": "OPEN", "unread": 1,
                                               "lastMessage": Fixtures.agentRow("old", content: "Your box ships today", at: 5)]]])
            }
            return .ok(["conversationId": "c1", "status": "OPEN", "resolvedAt": nil, "unreadCount": 1, "latestAgentMessage": nil])
        }
        let identifying = Task { await h.engine.identify(self.anna) }
        await waitUntil { h.state.identity == .verified(externalId: "u_42") }
        XCTAssertFalse(h.state.visitorLoaded, "Anna's conversations are still on their way")
        gate.open()
        await identifying.value
        await settle()
        XCTAssertTrue(h.state.visitorLoaded)
        XCTAssertEqual(h.state.conversations.first?.lastMessage?.id, "old", "and they came with it")
        h.engine.logout()
        await settle()
        XCTAssertTrue(h.state.visitorLoaded, "a logout leaves a new visitor with nothing to load")
        XCTAssertTrue(h.state.conversations.isEmpty)
    }

    func testLogoutDeletesADormantIdentity() async {
        let h = storedAnna()
        await h.start()
        h.engine.logout()
        await settle()
        XCTAssertEqual(h.store.current, .empty)
        XCTAssertNil(h.cache.snapshot)
        await h.engine.identify(anna)
        XCTAssertEqual(h.http.count(.post, "/api/widget/identity/verify"), 1)
        XCTAssertNil(h.engine.dormant)
    }

    // MARK: Case 4: no stored identity for the user

    func testNewUserAdoptsTheBearerAndRestores() async throws {
        let h = Harness()
        verifyAnswers(h)
        h.restoreOpen()
        await h.start()
        await h.engine.identify(anna)
        XCTAssertEqual(h.state.identity, .verified(externalId: "u_42"))
        XCTAssertEqual(h.store.current.bearer, Fixtures.bearer)
        XCTAssertEqual(h.store.current.verifiedExternalId, "u_42")
        XCTAssertEqual(h.thread.conversationId, "c1")
        XCTAssertEqual(h.thread.gate, .none, "a verified user skips the steps")
        let body = try XCTUnwrap(h.http.requests(.post, "/api/widget/identity/verify").first?.jsonBody)
        XCTAssertEqual(body["widgetToken"], .string(Fixtures.widgetToken))
        XCTAssertEqual(body["user"]?["identifier"], "u_42")
        XCTAssertEqual(body["user"]?["identifierHash"], .string(Fixtures.hash))
        XCTAssertEqual(body["user"]?["email"], "anna@acme.org")
        XCTAssertTrue(h.engine.isBearerConfirmed, "a verified bearer needs no one at a time sends")
    }

    func testSendsAndRestoresWaitForTheFirstVerification() async throws {
        let h = Harness.returning()
        h.restoreOpen()
        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer(bearer: Fixtures.otherBearer)))
        let gate = Gate()
        h.http.on(.post, "/api/widget/identity/verify") { _ in
            await gate.wait()
            return .ok(["contactIdentifier": .string(Fixtures.otherBearer)])
        }
        // identify arrives right after setup, while the boot runs.
        let starting = Task { await h.engine.start() }
        let identifying = Task { await h.engine.identify(self.ben) }
        await waitUntil { h.http.count(.post, "/api/widget/identity/verify") == 1 }
        let sending = Task { () -> Void in await h.send("Hello") }
        await settle()
        XCTAssertEqual(h.sendCount, 0, "the send waits for the verification")
        XCTAssertEqual(restoreLookups(h), 0, "and so does the restore")

        gate.open()
        await starting.value
        await identifying.value
        await sending.value
        XCTAssertEqual(h.sendCount, 1)
        XCTAssertEqual(h.sentBody()?["contactIdentifier"], .string(Fixtures.otherBearer), "it went out as the verified user")
        XCTAssertEqual(h.http.requests(.get, "/api/widget/conversations").filter { $0.queryValue("list") == nil }
            .map { $0.contactHeader }, [Fixtures.otherBearer], "no restore for the anonymous bearer")
    }

    func testRefusedVerificationStaysAnonymous() async {
        let h = Harness.returning()
        h.restoreOpen()
        h.http.on(.post, "/api/widget/identity/verify", .refused(401))
        await h.start()
        await h.engine.identify(anna)
        XCTAssertEqual(h.state.identity, .anonymousKnown)
        XCTAssertEqual(h.state.phase, .ready)
        XCTAssertEqual(h.store.current.bearer, Fixtures.bearer, "the anonymous visitor goes on")
        XCTAssertEqual(h.thread.conversationId, "c1")
        XCTAssertTrue(h.thread.canSend)
    }

    func testNoAnswerDoesNotGoAnonymous() async {
        let h = Harness()
        h.http.on(.post, "/api/widget/identity/verify", .offline)
        await h.start()
        await h.engine.identify(anna)
        XCTAssertEqual(h.state.phase, .failed)
        XCTAssertFalse(h.thread.canSend, "no message may start a second, anonymous contact")
        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer()))
        await h.send("Hello")
        XCTAssertEqual(h.sendCount, 0)

        verifyAnswers(h)
        await h.engine.refresh()
        XCTAssertEqual(h.state.phase, .ready)
        XCTAssertEqual(h.state.identity, .verified(externalId: "u_42"))
        XCTAssertTrue(h.thread.canSend)
    }

    func testMalformedUserIsIgnored() async {
        let h = Harness()
        await h.start()
        await h.engine.identify(DeskwootUser(identifier: " ", identifierHash: Fixtures.hash))
        await h.engine.identify(DeskwootUser(identifier: "u", identifierHash: "nothex"))
        XCTAssertEqual(h.http.count(.post, "/api/widget/identity/verify"), 0)
    }

    // MARK: Case 5: an anonymous send while a dormant identity is stored

    func testAnonymousSendDeletesTheDormantData() async {
        let h = storedAnna()
        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer(bearer: Fixtures.otherBearer)))
        await h.start()
        await h.send("Hello")
        XCTAssertNil(h.engine.dormant)
        XCTAssertEqual(h.store.current.bearer, Fixtures.otherBearer)
        XCTAssertNil(h.store.current.verifiedExternalId)
        XCTAssertNotEqual(h.cache.snapshot?.verifiedExternalId, "u_42", "the dormant cache is gone")
        XCTAssertEqual(h.state.identity, .anonymousKnown)
    }

    // MARK: Logout and old answers

    func testLogoutWipesEverything() async throws {
        let h = Harness()
        verifyAnswers(h)
        h.restoreOpen()
        h.http.on(.get, "/api/widget/messages", .ok(Fixtures.poll([Fixtures.agentRow("m1")])))
        await h.start()
        await h.engine.identify(anna)
        await waitUntil { !h.thread.messages.isEmpty }
        let client = try XCTUnwrap(h.realtime.live)
        XCTAssertNotNil(h.cache.snapshot)

        h.engine.logout()
        XCTAssertEqual(h.state.identity, .anonymousNew)
        XCTAssertNil(h.thread.conversationId)
        XCTAssertTrue(h.thread.messages.isEmpty)
        XCTAssertEqual(h.state.unreadCount, 0)
        XCTAssertEqual(h.store.current, .empty)
        XCTAssertNil(h.cache.snapshot)
        XCTAssertTrue(client.isClosed)
        XCTAssertNil(h.realtime.live)

        let polls = h.pollCount
        await h.clock.advance(by: 60)
        XCTAssertEqual(h.pollCount, polls, "no poll after logout")
        XCTAssertEqual(h.clock.sleeperCount, 0, "no timer left")
    }

    func testAnswerOfASendForTheOldIdentityIsNotAdopted() async {
        let h = Harness()
        let gate = Gate()
        h.http.on(.post, "/api/widget/messages") { _ in
            await gate.wait()
            return .ok(Fixtures.sendAnswer())
        }
        await h.start()
        let sending = Task { () -> Void in await h.send("Hello") }
        await waitUntil { h.sendCount == 1 }
        h.engine.logout()
        gate.open()
        await sending.value
        XCTAssertNil(h.store.current.bearer)
        XCTAssertNil(h.thread.conversationId)
        XCTAssertEqual(h.state.identity, .anonymousNew)
    }
}
