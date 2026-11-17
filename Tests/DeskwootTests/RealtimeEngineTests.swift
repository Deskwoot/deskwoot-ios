import XCTest
@testable import Deskwoot

/// Realtime events and how they merge (spec 5.2, 5.3).
@MainActor
final class RealtimeEngineTests: XCTestCase {
    private func openThread(config: JSONValue = Fixtures.config()) async -> Harness {
        let h = Harness.returning(config: config)
        h.restoreOpen()
        await h.start()
        h.engine.setVisible(true)
        await settle()
        return h
    }

    func testConnectedInTheForegroundWhileAConversationRuns() async throws {
        let h = Harness.returning()
        h.restoreOpen()
        await h.start()
        let client = try XCTUnwrap(h.realtime.live, "connected with the messenger closed too")
        XCTAssertEqual(client.channel, "widget-conversation:c1")
        h.engine.setVisible(true)
        h.engine.setVisible(false)
        XCTAssertTrue(h.realtime.live === client, "the screen does not matter")

        client.emit("message:created", ["conversationId": "c1", "message": Fixtures.agentRow("a1", at: 10)])
        XCTAssertEqual(h.state.unreadCount, 1, "a pushed reply counts at once")

        await h.engine.setForeground(false)
        XCTAssertTrue(client.isClosed, "no stream in the background")
        let polls = h.pollCount
        await h.clock.advance(by: 120)
        XCTAssertEqual(h.pollCount, polls, "no poll in the background")
        await h.engine.setForeground(true)
        let again = try XCTUnwrap(h.realtime.live)
        XCTAssertFalse(again === client)

        h.http.on(.post, "/api/widget/conversations/c1/end", .ok(["ok": true]))
        await h.engine.endConversation()
        XCTAssertNil(h.realtime.live, "not in the end state")
    }

    func testTokenProviderAsksTheTokenRouteEachTime() async throws {
        let h = await openThread()
        let client = try XCTUnwrap(h.realtime.live)
        _ = try await client.tokenProvider()
        _ = try await client.tokenProvider()
        let requests = h.http.requests(.get, "/api/widget/realtime-token")
        XCTAssertEqual(requests.count, 2, "a TokenRequest's nonce is single use")
        XCTAssertEqual(requests.first?.queryValue("conversationId"), "c1")
        XCTAssertEqual(requests.first?.contactHeader, Fixtures.bearer)

        h.http.on(.get, "/api/widget/realtime-token", .refused(404))
        do {
            _ = try await client.tokenProvider()
            XCTFail("a 404 must throw")
        } catch let error as RealtimeAuthError {
            XCTAssertEqual(error.status, 404)
        }
    }

    func testPushedRowsMergeAndDedupe() async throws {
        let h = await openThread()
        let client = try XCTUnwrap(h.realtime.live)
        client.emit("message:created", ["conversationId": "c1", "message": Fixtures.agentRow("a1", at: 1)])
        client.emit("message:created", ["conversationId": "c1", "message": Fixtures.agentRow("a1", at: 1)])
        XCTAssertEqual(h.thread.messages.map(\.id), ["a1"], "the same row twice is one row")

        var withoutConversation = Fixtures.agentRow("a2", content: "Second", at: 2).objectValue ?? [:]
        withoutConversation["conversationId"] = nil
        client.emit("message:created", ["conversationId": "c1", "message": .object(withoutConversation)])
        XCTAssertEqual(h.thread.messages.last?.conversationId, "c1", "filled from the channel")

        client.emit("message:created", ["conversationId": "c1", "message": Fixtures.row("n1", attrs: ["bot_internal": true])])
        var note = Fixtures.agentRow("n2", at: 3).objectValue ?? [:]
        note["private"] = true
        client.emit("message:created", ["conversationId": "c1", "message": .object(note)])
        client.emit("message:created", ["conversationId": "c1", "message": Fixtures.row("n3", "ACTIVITY", content: "Assigned to Mia", attrs: ["activityKind": "assignee_changed"])])
        XCTAssertEqual(h.thread.messages.map(\.id), ["a1", "a2"], "notes, tool traces and internal activity never paint")
    }

    func testPushedRowReplacesThePendingSend() async throws {
        let h = await openThread()
        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer()))
        await h.send("Hello")
        let uuid = try XCTUnwrap(h.thread.pending.first?.uuid)
        let client = try XCTUnwrap(h.realtime.live)
        client.emit("message:created", ["conversationId": "c1", "message": Fixtures.visitorRow("v1", uuid: uuid, at: 1)])
        XCTAssertTrue(h.thread.pending.isEmpty)
        XCTAssertEqual(h.thread.messages.map(\.id), ["v1"])
    }

    func testOmittedContentPollsInsteadOfPainting() async throws {
        let h = await openThread()
        let client = try XCTUnwrap(h.realtime.live)
        let before = h.pollCount
        var row = Fixtures.agentRow("big", at: 1).objectValue ?? [:]
        row["content"] = nil
        row["contentOmitted"] = true
        client.emit("message:created", ["conversationId": "c1", "message": .object(row)])
        XCTAssertTrue(h.thread.messages.isEmpty)
        await waitUntil { h.pollCount > before }
    }

    func testAgentTypingStartsStopsAndExpires() async throws {
        let h = await openThread()
        let client = try XCTUnwrap(h.realtime.live)
        client.emit("typing:start", ["conversationId": "c1", "userId": "bot"])
        XCTAssertFalse(h.thread.agentTyping, "the bot's typing shows through its placeholder")
        client.emit("typing:start", ["conversationId": "other", "userId": "agent"])
        XCTAssertFalse(h.thread.agentTyping, "another conversation's event is ignored")
        client.emit("typing:start", ["conversationId": "c1", "userId": "agent"])
        XCTAssertTrue(h.thread.agentTyping)
        client.emit("typing:stop", ["conversationId": "c1", "userId": "agent"])
        XCTAssertFalse(h.thread.agentTyping)
        client.emit("typing:start", ["conversationId": "c1", "userId": "agent"])
        await h.clock.advance(by: 6)
        XCTAssertFalse(h.thread.agentTyping, "at most 6 s without a stop")
        client.emit("typing:start", ["conversationId": "c1", "userId": "agent"])
        client.emit("message:created", ["conversationId": "c1", "message": Fixtures.agentRow("a1", at: 1)])
        XCTAssertFalse(h.thread.agentTyping, "a reply ends it")
    }

    func testPushedQueuePlaceWinsOverPollsForSixSeconds() async throws {
        let h = await openThread()
        let client = try XCTUnwrap(h.realtime.live)
        h.http.on(.get, "/api/widget/messages", .ok(Fixtures.poll([Fixtures.agentRow("m1")], extra: ["queue": ["position": 5]])))
        client.emit("queue:position", ["conversationId": "c1", "position": 1])
        XCTAssertEqual(h.thread.queuePosition, 1)
        await h.clock.advance(by: 5)
        XCTAssertEqual(h.thread.queuePosition, 1, "the push wins for 6 s")
        await h.clock.advance(by: 5)
        await waitUntil { h.thread.queuePosition == 5 }
        client.emit("queue:position", ["conversationId": "c1", "position": nil])
        XCTAssertNil(h.thread.queuePosition)
    }

    func testHandoverWaitEndsWithATeamReply() async throws {
        let h = await openThread()
        let client = try XCTUnwrap(h.realtime.live)
        client.emit("handover:waiting", ["conversationId": "c1", "waiting": true])
        XCTAssertTrue(h.thread.waitingForTeam)
        client.emit("message:created", ["conversationId": "c1", "message": Fixtures.agentRow("a1", at: 1)])
        XCTAssertFalse(h.thread.waitingForTeam)
    }

    /// A pushed reply that ended the wait wins over polls for 6 s: a poll
    /// asked after it that still says "waiting" (the server behind) does not
    /// bring the wait line back; a new pushed wait is the server's word.
    func testAPushedWaitEndWinsOverPollsForSixSeconds() async throws {
        let h = await openThread()
        let client = try XCTUnwrap(h.realtime.live)
        let behind = Fixtures.poll([Fixtures.agentRow("a1", at: 1)], extra: ["waiting": true])
        let waiting = try XCTUnwrap(PollResult(json: behind, conversationId: "c1"))
        // The poll loop's own answers say "waiting" too.
        h.http.on(.get, "/api/widget/messages", .ok(behind))
        client.emit("handover:waiting", ["conversationId": "c1", "waiting": true])
        client.emit("message:created", ["conversationId": "c1", "message": Fixtures.agentRow("a1", at: 1)])
        XCTAssertFalse(h.thread.waitingForTeam)
        h.engine.apply(waiting, requestedAt: h.clock.uptime() - 1)
        XCTAssertFalse(h.thread.waitingForTeam, "a poll asked before the reply")
        await h.clock.advance(by: 2)
        h.engine.apply(waiting, requestedAt: h.clock.uptime())
        XCTAssertFalse(h.thread.waitingForTeam, "a poll asked after the reply, within 6 s")
        await h.clock.advance(by: 5)
        h.engine.apply(waiting, requestedAt: h.clock.uptime())
        XCTAssertTrue(h.thread.waitingForTeam, "after 6 s the poll is the server's word again")

        client.emit("message:created", ["conversationId": "c1", "message": Fixtures.agentRow("a2", at: 2)])
        XCTAssertFalse(h.thread.waitingForTeam)
        client.emit("handover:waiting", ["conversationId": "c1", "waiting": true])
        XCTAssertTrue(h.thread.waitingForTeam)
        h.engine.apply(waiting, requestedAt: h.clock.uptime())
        XCTAssertTrue(h.thread.waitingForTeam, "a new wait ends the hold of the earlier reply")
    }

    func testConversationClosedEvent() async throws {
        let h = await openThread()
        let client = try XCTUnwrap(h.realtime.live)
        client.emit("conversation:closed", ["conversationId": "c1"])
        XCTAssertTrue(h.thread.closed)
        XCTAssertTrue(client.isClosed, "a closed chat drops realtime")
    }

    func testResyncPollsAtOnce() async throws {
        let h = await openThread()
        let client = try XCTUnwrap(h.realtime.live)
        let before = h.pollCount
        client.emit("realtime:resync", ["reason": "missed"])
        await waitUntil { h.pollCount > before }
    }

    /// Push contract: a reply that arrives by realtime while the thread is on
    /// screen is marked read at once (a poll with seen=1), so the server
    /// sends no push for it 12 s later.
    func testAReplyOnScreenPollsAtOnceWithSeen() async throws {
        let h = await openThread()
        let client = try XCTUnwrap(h.realtime.live)
        await settle()
        let before = h.pollCount
        client.emit("message:created", ["conversationId": "c1", "message": Fixtures.agentRow("a1", at: 10)])
        await waitUntil { h.pollCount > before }
        XCTAssertEqual(h.http.requests(.get, "/api/widget/messages").last?.queryValue("seen"), "1")

        let afterTeam = h.pollCount
        client.emit("message:created", ["conversationId": "c1", "message": Fixtures.botReply("b1", at: 11)])
        await waitUntil { h.pollCount > afterTeam }
        XCTAssertEqual(h.http.requests(.get, "/api/widget/messages").last?.queryValue("seen"), "1", "the AI agent's reply too")
    }

    func testNoExtraPollForAReplyOffScreenOrTheVisitorsOwnRow() async throws {
        let h = await openThread()
        let client = try XCTUnwrap(h.realtime.live)
        await settle()
        let before = h.pollCount
        client.emit("message:created", ["conversationId": "c1", "message": Fixtures.visitorRow("v9", uuid: "u9", at: 10)])
        await settle()
        XCTAssertEqual(h.pollCount, before, "the visitor's own row gets no push, so no poll")

        h.engine.setVisible(false)
        await settle()
        let hidden = h.pollCount
        client.emit("message:created", ["conversationId": "c1", "message": Fixtures.agentRow("a2", at: 12)])
        await settle()
        XCTAssertEqual(h.pollCount, hidden, "off screen the reply stays unread and the push may come")
    }
}
