import XCTest
@testable import Deskwoot

/// End, "question resolved", CSAT, transcript and starting anew (spec 8,
/// C2.11, C2.12).
@MainActor
final class AfterChatTests: XCTestCase {
    private func openThread(config: JSONValue = Fixtures.config()) async -> Harness {
        let h = Harness.returning(config: config)
        h.restoreOpen()
        await h.start()
        h.engine.setVisible(true)
        await settle()
        return h
    }

    func testEndPutsAClassicThreadIntoTheEndState() async throws {
        let h = await openThread()
        XCTAssertTrue(h.thread.canEnd)
        h.http.on(.post, "/api/widget/conversations/c1/end", .ok(["ok": true, "alreadyResolved": false]))
        let ok = await h.engine.endConversation()
        XCTAssertTrue(ok)
        XCTAssertTrue(h.thread.resolved)
        XCTAssertTrue(h.thread.endedLocally)
        XCTAssertTrue(h.thread.inEndState)
        XCTAssertFalse(h.thread.canSend)
        XCTAssertFalse(h.thread.canEnd)
        XCTAssertTrue(h.thread.transcriptOffered)
        let body = try XCTUnwrap(h.http.requests(.post, "/api/widget/conversations/c1/end").first?.jsonBody)
        XCTAssertEqual(body, ["widgetToken": .string(Fixtures.widgetToken), "contactIdentifier": .string(Fixtures.bearer)])

        // A poll requested before the end does not undo it.
        h.engine.apply(PollResult(json: Fixtures.poll([Fixtures.agentRow("m1")], extra: ["resolved": false]), conversationId: "c1")!,
                       requestedAt: h.clock.uptime() - 1)
        XCTAssertTrue(h.thread.resolved)
    }

    func testReturnToTheForegroundKeepsTheEndState() async {
        let h = await openThread()
        h.http.on(.post, "/api/widget/conversations/c1/end", .ok(["ok": true]))
        await h.engine.endConversation()
        h.http.on(.get, "/api/widget/conversations", .ok(["conversationId": nil]))
        await h.engine.setForeground(false)
        XCTAssertNil(h.realtime.live, "nothing runs in the background")
        let polls = h.pollCount
        await h.clock.advance(by: 60)
        XCTAssertEqual(h.pollCount, polls)
        await h.engine.setForeground(true)
        XCTAssertEqual(h.thread.conversationId, "c1", "the end state the visitor reads stays")
        XCTAssertTrue(h.thread.inEndState)
        await waitUntil { h.pollCount > polls }
    }

    func testEndInContinuousChatKeepsTheComposer() async {
        let h = await openThread(config: Fixtures.config(["continuousChat": true]))
        h.http.on(.post, "/api/widget/conversations/c1/end", .ok(["ok": true]))
        let ok = await h.engine.endConversation()
        XCTAssertTrue(ok)
        XCTAssertTrue(h.thread.resolved)
        XCTAssertFalse(h.thread.inEndState)
        XCTAssertTrue(h.thread.canSend)
        XCTAssertEqual(h.thread.segments.first?.status, .resolved, "the closed divider shows")
    }

    func testEndFailureKeepsTheThread() async {
        let h = await openThread()
        h.http.on(.post, "/api/widget/conversations/c1/end", .refused(500))
        let ok = await h.engine.endConversation()
        XCTAssertFalse(ok)
        XCTAssertFalse(h.thread.resolved)
        XCTAssertTrue(h.thread.canEnd)
    }

    func testQuestionResolvedShowsTheChoiceAndEnds() async throws {
        let h = await openThread(config: Fixtures.config(Fixtures.botOn))
        let client = try XCTUnwrap(h.realtime.live)
        client.emit("message:created", ["conversationId": "c1", "message": Fixtures.botReply("b1", at: 1, extra: [
            "fynnEnd": ["resolved": "Frage geklärt", "team": "Lieber mit dem Team schreiben", "teamAway": nil],
        ])])
        XCTAssertEqual(h.thread.fynnEndMessageId, "b1")

        let gate = Gate()
        h.http.on(.post, "/api/widget/conversations/c1/resolved") { _ in
            await gate.wait()
            return .ok(["ok": true, "alreadyResolved": false, "line": ["id": "line1", "createdAt": .string(Fixtures.date(2))]])
        }
        let outcome = h.engine.pressButton(.fynnResolved)
        guard case .queued(let uuid) = outcome else { return XCTFail("the choice shows at once") }
        XCTAssertEqual(h.thread.pending.first?.uuid, uuid)
        XCTAssertEqual(h.thread.pending.first?.questionResolved, true)
        XCTAssertEqual(h.thread.pending.first?.text, "Frage geklärt")
        gate.open()
        await h.engine.waitForDeliveries()
        XCTAssertTrue(h.thread.inEndState)
        XCTAssertEqual(h.thread.pending.first?.lineId, "line1")
        XCTAssertTrue(client.isClosed, "the end state needs no realtime")

        // The poll that follows at once brings the server's line.
        h.http.on(.get, "/api/widget/messages", .ok(Fixtures.poll([
            Fixtures.botReply("b1", at: 1, extra: ["fynnEnd": ["resolved": "Frage geklärt"]]),
            Fixtures.row("line1", "ACTIVITY", content: "Question answered", at: 2,
                         attrs: ["activityKind": "resolved_by_contact", "source": "fynn_resolved"]),
        ], extra: ["resolved": true])))
        h.engine.pollNow()
        await waitUntil { h.thread.pending.isEmpty }
        XCTAssertEqual(h.thread.messages.last?.questionResolved, true, "the server's line takes over")
    }

    func testQuestionResolvedAfterAPersonAnswered() async throws {
        let h = await openThread(config: Fixtures.config(Fixtures.botOn))
        let client = try XCTUnwrap(h.realtime.live)
        client.emit("message:created", ["conversationId": "c1", "message": Fixtures.botReply("b1", at: 1, extra: ["fynnEnd": ["resolved": "Done"]])])
        h.http.on(.post, "/api/widget/conversations/c1/resolved", .refused(409, code: "not_fynn_last"))
        let before = h.pollCount
        let result = await h.engine.markResolved()
        XCTAssertEqual(result, .notFynnLast)
        XCTAssertTrue(h.thread.pending.isEmpty)
        XCTAssertFalse(h.thread.resolved)
        await waitUntil { h.pollCount > before }
    }

    func testTeamButtonSendsTheLabelWithTheAction() async throws {
        let h = await openThread(config: Fixtures.config(Fixtures.botOn))
        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer()))
        _ = await h.pressButton(.fynnTeam(label: "Talk to the team"))
        let body = try XCTUnwrap(h.sentBody())
        XCTAssertEqual(body["content"], "Talk to the team")
        XCTAssertEqual(body["fynnAction"], "team")
    }

    func testCsatAfterTheResolve() async throws {
        let h = await openThread()
        h.http.on(.get, "/api/widget/messages", .ok(Fixtures.poll([Fixtures.agentRow("m1")], extra: ["resolved": true, "showCsatSurvey": true])))
        h.engine.pollNow()
        await waitUntil { h.thread.csatDue }
        let invalid = await h.engine.submitCsat(rating: 6, comment: nil)
        XCTAssertFalse(invalid)

        h.http.enqueue(.post, "/api/widget/csat", .refused(500))
        let failed = await h.engine.submitCsat(rating: 4, comment: " ok ")
        XCTAssertFalse(failed)
        XCTAssertEqual(h.thread.csatState, .failed)

        h.http.on(.post, "/api/widget/csat", .ok(["id": "s1", "rating": 4]))
        let ok = await h.engine.submitCsat(rating: 4, comment: " great ")
        XCTAssertTrue(ok)
        XCTAssertTrue(h.thread.csatSubmitted)
        let body = try XCTUnwrap(h.http.requests(.post, "/api/widget/csat").last?.jsonBody)
        XCTAssertEqual(body, ["conversationId": "c1", "contactIdentifier": .string(Fixtures.bearer), "rating": 4, "feedback": "great"])
        XCTAssertNil(body["widgetToken"], "the CSAT route takes no widget token")

        h.http.on(.get, "/api/widget/messages", .ok(Fixtures.poll([Fixtures.agentRow("m1")], extra: ["resolved": true, "showCsatSurvey": false])))
        await h.clock.advance(by: 5)
        XCTAssertTrue(h.thread.csatDue, "the thanks stay after submitting")
    }

    func testTranscriptAsksForAnAddressWhenNeeded() async throws {
        let h = await openThread()
        h.http.enqueue(.post, "/api/widget/transcript", .refused(400, needsEmail: true))
        await h.engine.requestTranscript(email: nil)
        XCTAssertEqual(h.thread.transcriptState, .needsEmail)
        XCTAssertNil(h.http.requests(.post, "/api/widget/transcript").first?.jsonBody?["email"])

        h.http.on(.post, "/api/widget/transcript", .ok(["success": true]))
        await h.engine.requestTranscript(email: " anna@acme.org ")
        XCTAssertEqual(h.thread.transcriptState, .sent)
        XCTAssertEqual(h.http.requests(.post, "/api/widget/transcript").last?.jsonBody?["email"], "anna@acme.org")

        h.http.on(.post, "/api/widget/transcript", .refused(502))
        await h.engine.requestTranscript(email: nil)
        XCTAssertEqual(h.thread.transcriptState, .failed)
    }

    func testStartNewConversationForcesANewOne() async throws {
        let h = await openThread()
        h.http.on(.post, "/api/widget/conversations/c1/end", .ok(["ok": true]))
        await h.engine.endConversation()
        h.engine.startNewConversation()
        XCTAssertNil(h.thread.conversationId)
        XCTAssertFalse(h.thread.inEndState)
        XCTAssertTrue(h.thread.canSend)
        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer(conversationId: "c2")))
        await h.send("New question")
        let body = try XCTUnwrap(h.sentBody())
        XCTAssertEqual(body["forceNewConversation"], true)
        XCTAssertEqual(body["conversationId"], .null)
        XCTAssertEqual(h.thread.conversationId, "c2")
    }

    func testReopenedSendClearsTheResolvedState() async throws {
        let h = await openThread(config: Fixtures.config(["continuousChat": true]))
        h.http.on(.get, "/api/widget/messages", .ok(Fixtures.poll([Fixtures.agentRow("m1")], extra: ["resolved": true])))
        h.engine.pollNow()
        await waitUntil { h.thread.resolved }
        h.http.on(.get, "/api/widget/messages", .ok(Fixtures.poll([Fixtures.agentRow("m1")], extra: ["resolved": false])))
        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer(reopened: true)))
        await h.send("One more thing")
        XCTAssertFalse(h.thread.resolved)
        XCTAssertEqual(h.thread.status, .open)
    }

    func testOpeningAnotherConversationFromTheList() async {
        let h = await openThread()
        h.engine.openConversation("c7")
        XCTAssertEqual(h.thread.conversationId, "c7")
        XCTAssertTrue(h.thread.messages.isEmpty)
        await waitUntil { h.http.requests(.get, "/api/widget/messages").last?.queryValue("conversationId") == "c7" }
        XCTAssertEqual(h.realtime.live?.channel, "widget-conversation:c7")
    }
}
