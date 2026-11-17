import XCTest
@testable import Deskwoot

/// Edges of the session the server or the visitor can reach: answers that
/// are not what their route promises, very large or long answers, writes
/// whose answers come after the visitor moved on, and the identity check
/// that gets no answer before it goes through.
@MainActor
final class SessionEdgeTests: XCTestCase {
    private let anna = DeskwootUser(identifier: "u_42", identifierHash: Fixtures.hash)

    // MARK: Answers

    func testAConfigWithoutTheFieldsEveryConfigHasIsNoAnswer() async {
        let h = Harness()
        h.http.on(.get, "/api/widget/config", .ok(["widgetDesign": "empfang", "cookielessEnabled": false]))
        // The start tries the config 4 times, over 12 s.
        let starting = Task { await h.engine.start() }
        await h.clock.advance(by: 20)
        await starting.value
        XCTAssertNil(h.state.config, "an object that is not a config never replaces one")
        XCTAssertEqual(h.state.failure, .noConnection)
        XCTAssertTrue(WidgetConfig.isComplete(Fixtures.config()))
    }

    func testJSONWithTooManyValuesIsRefusedBeforeParsing() {
        let many = "[" + Array(repeating: "0", count: JSONValue.maxValues + 1).joined(separator: ",") + "]"
        XCTAssertNil(JSONValue.parse(Data(many.utf8)), "millions of tiny values never reach the decoder")
        let fine = "[" + Array(repeating: "0", count: 1000).joined(separator: ",") + "]"
        XCTAssertEqual(JSONValue.parse(Data(fine.utf8))?.arrayValue?.count, 1000)
        XCTAssertEqual(JSONValue.shape(of: Data("{\"a\":\"x,y,z\",\"b\":[1,2]}".utf8)).values, 5, "commas in strings do not count")
    }

    func testAnEventWithTooMuchDataEndsTheStream() {
        var parser = SseParser()
        let line = "data: " + String(repeating: "x", count: 1000) + "\n"
        var events: [SseEvent] = []
        for _ in 0..<2000 where !parser.overflowed {
            events += parser.add(line)
        }
        XCTAssertTrue(parser.overflowed, "an event of many short data lines is capped like one long line")
        XCTAssertTrue(events.isEmpty)
        var small = SseParser()
        XCTAssertEqual(small.add("data: a\ndata: b\n\n"), [SseEvent(event: nil, id: nil, data: "a\nb")])
    }

    // MARK: Writes whose answers come after the visitor moved on

    func testAGateRecoveryEndsTheBotHoldOfAMessageQueuedBehind() async {
        let h = Harness(config: Fixtures.config(Fixtures.botOn))
        let answer = Gate()
        h.http.enqueue(.post, "/api/widget/messages") { _ in
            await answer.wait()
            return .refused(400, code: "email_required")
        }
        await h.start()
        _ = h.engine.send("One")
        await settle()
        _ = h.engine.send("Two")
        await settle()
        XCTAssertTrue(h.thread.botThinking, "the hold of the queued message")
        answer.open()
        await h.engine.waitForDeliveries()
        await settle()
        XCTAssertEqual(h.thread.heldMessages, ["One", "Two"])
        XCTAssertFalse(h.thread.botThinking, "no bot answers a message that waits for the email step")
        XCTAssertEqual(h.thread.gate, .emailCollect)
    }

    func testARestoreThatSwitchesTheThreadParksRowsOfTheOtherConversation() async throws {
        let h = Harness.returning()
        h.restoreOpen("c1")
        let answer = Gate()
        h.http.on(.post, "/api/widget/messages") { _ in
            await answer.wait()
            return .ok(Fixtures.sendAnswer(conversationId: "c1"))
        }
        await h.start()
        guard case .queued(let uuid) = h.engine.send("About c1") else { return XCTFail("queued") }
        await settle()
        // Another device started c2; the next restore names it.
        h.restoreOpen("c2")
        await h.engine.refresh()
        XCTAssertEqual(h.thread.conversationId, "c2")
        XCTAssertFalse(h.thread.pending.contains { $0.uuid == uuid }, "c1's row does not show in c2")
        XCTAssertTrue(h.engine.parkedPending.contains { $0.uuid == uuid }, "it waits with c1")
        answer.open()
        await h.engine.waitForDeliveries()
        XCTAssertEqual(h.thread.conversationId, "c2", "its answer never moves the thread")
    }

    func testARatingOfALeftConversationShowsWhenItOpensAgain() async {
        let h = Harness.returning()
        h.http.on(.get, "/api/widget/conversations") { request in
            if request.queryValue("list") == "1" {
                return .ok(["conversations": [
                    ["id": "c1", "status": "RESOLVED", "unread": 0],
                    ["id": "c2", "status": "OPEN", "unread": 0],
                ]])
            }
            return .ok(["conversationId": "c1", "status": "RESOLVED", "continuesAfterResolve": true])
        }
        let answer = Gate()
        h.http.on(.post, "/api/widget/csat") { _ in
            await answer.wait()
            return .ok(["id": "s1"])
        }
        h.http.on(.post, "/api/widget/transcript", .ok(["success": true]))
        await h.start()
        h.engine.openConversation("c1")
        h.http.on(.get, "/api/widget/messages", .ok(Fixtures.poll([Fixtures.agentRow("a1", conversationId: "c1")], extra: ["resolved": true, "showCsatSurvey": true])))
        h.engine.setVisible(true)
        await waitUntil { h.thread.csatDue }
        let rating = Task { await h.engine.submitCsat(rating: 5, comment: nil) }
        await settle()
        h.http.on(.get, "/api/widget/messages", .ok(Fixtures.poll([Fixtures.agentRow("a2", conversationId: "c2")])))
        h.engine.openConversation("c2")
        answer.open()
        let sent = await rating.value
        XCTAssertTrue(sent)
        XCTAssertEqual(h.thread.conversationId, "c2")
        XCTAssertEqual(h.thread.csatState, .idle, "c2 has no rating")
        h.http.on(.get, "/api/widget/messages", .ok(Fixtures.poll([Fixtures.agentRow("a1", conversationId: "c1")], extra: ["resolved": true, "showCsatSurvey": true])))
        h.engine.openConversation("c1")
        XCTAssertEqual(h.thread.csatState, .submitted, "the thanks, not the survey again")
    }

    // MARK: The identity check that gets no answer first

    func testARowThatFailedWhileTheVerifyGotNoAnswerStaysWhenItGoesThrough() async throws {
        let h = Harness.returning()
        h.restoreOpen()
        let gate = Gate()
        h.http.on(.post, "/api/widget/identity/verify") { _ in
            await gate.wait()
            return .refused(503)
        }
        await h.start()
        let identifying = Task { await h.engine.identify(self.anna) }
        await waitUntil { h.http.count(.post, "/api/widget/identity/verify") == 1 }
        guard case .queued(let uuid) = h.engine.send("Where is my order?") else { return XCTFail("taken") }
        gate.open()
        await identifying.value
        await h.engine.waitForDeliveries()
        XCTAssertEqual(h.thread.pending.first { $0.uuid == uuid }?.state, .failed)
        // The next refresh verifies the same user.
        h.http.on(.post, "/api/widget/identity/verify", .ok(["contactIdentifier": .string(Fixtures.otherBearer), "name": "Anna", "email": nil]))
        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer(bearer: Fixtures.otherBearer)))
        await h.engine.refresh()
        XCTAssertEqual(h.state.identity, .verified(externalId: "u_42"))
        let row = try XCTUnwrap(h.thread.pending.first { $0.uuid == uuid }, "the visitor's text is still there")
        XCTAssertEqual(row.state, .failed)
        h.engine.retry(pendingUuid: uuid)
        await h.engine.waitForDeliveries()
        XCTAssertEqual(h.sentBody()?["content"], "Where is my order?")
        XCTAssertEqual(h.sentBody()?["contactIdentifier"], .string(Fixtures.otherBearer), "as the verified user")
    }

    func testARowOfAnotherUsersCheckNeverShowsForTheNextUser() async throws {
        let h = Harness.returning()
        h.restoreOpen()
        let gate = Gate()
        h.http.on(.post, "/api/widget/identity/verify") { _ in
            await gate.wait()
            return .refused(503)
        }
        await h.start()
        let identifying = Task { await h.engine.identify(self.anna) }
        await waitUntil { h.http.count(.post, "/api/widget/identity/verify") == 1 }
        guard case .queued(let uuid) = h.engine.send("Anna's question") else { return XCTFail("taken") }
        gate.open()
        await identifying.value
        await h.engine.waitForDeliveries()
        // Another user signs in instead.
        h.http.on(.post, "/api/widget/identity/verify", .ok(["contactIdentifier": .string(Fixtures.otherBearer), "name": "Ben", "email": nil]))
        await h.engine.identify(DeskwootUser(identifier: "u_7", identifierHash: Fixtures.hash))
        XCTAssertEqual(h.state.identity, .verified(externalId: "u_7"))
        XCTAssertFalse(h.thread.pending.contains { $0.uuid == uuid }, "Anna's text is not Ben's")
    }

    func testATapWhileTheStepGoesOnHoldDoesNotWaitForever() async {
        // A gate recovery makes a new visitor; a tap meanwhile is decided at once.
        let h = Harness(config: Fixtures.config())
        h.http.on(.post, "/api/widget/messages", .refused(400, code: "email_required"))
        await h.start()
        await h.send("Hello")
        XCTAssertEqual(h.thread.gate, .emailCollect)
        h.engine.requestOpen("c9")
        await settle()
        XCTAssertNil(h.state.pendingOpen, "a new visitor has nothing to load")
    }

    func testAnotherEntryDropsAWaitingTap() async {
        let h = Harness(stored: StoredVisitor(bearer: Fixtures.bearer, verifiedExternalId: "u_42"))
        await h.start()
        h.engine.requestOpen("c2")
        XCTAssertEqual(h.state.pendingOpen, "c2", "a dormant user the app never names")
        h.engine.cancelOpen()
        XCTAssertNil(h.state.pendingOpen)
    }

    func testARestoreDroppedAsStaleWhileAConversationShowsIsNoFailure() async {
        let h = Harness.returning()
        h.restoreOpen("c1")
        await h.start()
        let answer = Gate()
        h.http.on(.get, "/api/widget/conversations") { request in
            if request.queryValue("list") == "1" { return .ok(["conversations": []]) }
            await answer.wait()
            return .ok(["conversationId": "c1", "status": "OPEN"])
        }
        let refreshing = Task { await h.engine.refresh() }
        await waitUntil { h.http.count(.get, "/api/widget/conversations") >= 3 }
        // The visitor opens another conversation while the lookup runs.
        h.engine.openConversation("c7")
        answer.open()
        await refreshing.value
        XCTAssertEqual(h.thread.conversationId, "c7")
        XCTAssertFalse(h.engine.restorePending, "a stale answer is not a failed lookup")
    }

    /// "New conversation" on an empty thread still marks it new: a restore
    /// on its way drops its answer, a refresh does not ask again, and the
    /// first message asks for a new conversation. The visitor is never
    /// pulled back into the open one.
    func testANewConversationOnAnEmptyThreadIsNeverPulledBackByALateRestore() async throws {
        let h = Harness.returning()
        let answer = Gate()
        h.http.on(.get, "/api/widget/conversations") { request in
            if request.queryValue("list") == "1" { return .ok(["conversations": []]) }
            await answer.wait()
            return .ok(["conversationId": "c1", "status": "OPEN"])
        }
        func restores() -> Int {
            h.http.requests(.get, "/api/widget/conversations").filter { $0.queryValue("list") == nil }.count
        }
        let starting = Task { await h.start() }
        await waitUntil { restores() == 1 }
        XCTAssertNil(h.thread.conversationId)
        h.engine.startNewConversation()
        XCTAssertTrue(h.engine.forceNew)
        answer.open()
        await starting.value
        XCTAssertNil(h.thread.conversationId, "the answer came after the visitor asked for a new one")
        await h.engine.refresh()
        XCTAssertEqual(restores(), 1, "no restore while the new conversation is asked for")
        XCTAssertNil(h.thread.conversationId)

        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer(conversationId: "c2")))
        await h.send("Hello")
        XCTAssertEqual(h.sentBody()?["forceNewConversation"], true)
        XCTAssertEqual(h.thread.conversationId, "c2")
        XCTAssertFalse(h.engine.forceNew)
    }

    /// A refresh asked within 1 s of a running one is answered by it (one
    /// config fetch); one asked later runs once more after it, and its
    /// caller waits for that one.
    func testARefreshWithinASecondOfARunningOneIsAnsweredByIt() async {
        let h = Harness.returning()
        h.restoreOpen()
        await h.start()
        func fetches() -> Int { h.http.count(.get, "/api/widget/config") }
        let before = fetches()
        let first = Gate()
        h.http.on(.get, "/api/widget/config") { _ in
            await first.wait()
            return .ok(Fixtures.config())
        }
        let running = Task { await h.engine.refresh() }
        await waitUntil { fetches() == before + 1 }
        let joined = Task { await h.engine.refresh() }
        await settle()
        first.open()
        await running.value
        await joined.value
        XCTAssertEqual(fetches(), before + 1, "one fetch for both")

        let second = Gate()
        h.http.on(.get, "/api/widget/config") { _ in
            await second.wait()
            return .ok(Fixtures.config())
        }
        let slow = Task { await h.engine.refresh() }
        await waitUntil { fetches() == before + 2 }
        await h.clock.advance(by: 2)
        let late = Task { await h.engine.refresh() }
        await settle()
        XCTAssertEqual(fetches(), before + 2, "no second fetch while one runs")
        second.open()
        await late.value
        XCTAssertEqual(fetches(), before + 3, "a late call runs once more after the running one")
        await slow.value
        await h.engine.refresh()
        XCTAssertEqual(fetches(), before + 4, "nothing runs: a new refresh fetches")
    }
}
