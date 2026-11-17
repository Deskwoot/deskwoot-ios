import XCTest
@testable import Deskwoot

/// The bot's typing hold after a send (spec 4.8).
@MainActor
final class BotHoldTests: XCTestCase {
    private func botThread() async -> Harness {
        let h = Harness.returning(config: Fixtures.config(Fixtures.botOn))
        h.restoreOpen()
        await h.start()
        h.engine.setVisible(true)
        await settle()
        return h
    }

    func testNoBotReplyReleasesTheHoldAtOnce() async {
        let h = await botThread()
        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer(botWillReply: false)))
        await h.send("Hello")
        XCTAssertFalse(h.thread.botThinking)
        XCTAssertTrue(h.thread.canSend)
    }

    func testTurnEndedReleasesTheHold() async throws {
        let h = await botThread()
        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer(botWillReply: true)))
        await h.send("Hello")
        XCTAssertTrue(h.thread.botThinking)
        XCTAssertFalse(h.thread.canSend, "the composer waits while the bot types")
        let client = try XCTUnwrap(h.realtime.live)
        client.emit("bot.turn_ended", ["conversationId": "c1", "replied": true])
        XCTAssertTrue(h.thread.botThinking, "only replied: false ends it")
        client.emit("bot.turn_ended", ["conversationId": "c1", "replied": false])
        XCTAssertFalse(h.thread.botThinking)

        // A poll requested before the turn ended cannot raise the dots again.
        h.engine.apply(
            PollResult(json: Fixtures.poll([Fixtures.botTyping("t1", at: 1)]), conversationId: "c1")!,
            requestedAt: h.clock.uptime() - 1
        )
        XCTAssertFalse(h.thread.botThinking)
    }

    func testHoldEndsAfterItsTimeLimit() async {
        let h = await botThread()
        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer(botWillReply: true)))
        await h.send("Hello")
        XCTAssertTrue(h.thread.botThinking)
        await h.clock.advance(by: 34)
        XCTAssertTrue(h.thread.botThinking)
        await h.clock.advance(by: 1)
        await waitUntil { !h.thread.botThinking }
    }

    func testReplyAfterTheSendEndsTheHoldButThanksDoNot() async throws {
        let h = await botThread()
        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer(botWillReply: true)))
        await h.send("Hello")
        let client = try XCTUnwrap(h.realtime.live)
        let later = (h.clock.now().timeIntervalSince1970 - 1_800_000_000) + 1
        client.emit("message:created", ["conversationId": "c1", "message": Fixtures.botReply("k1", content: "Thanks!", at: later, extra: ["replay_follows": true])])
        XCTAssertTrue(h.thread.botThinking, "Fynn's thanks: the answer still follows")
        client.emit("message:created", ["conversationId": "c1", "message": Fixtures.botTyping("t1", at: later + 1)])
        XCTAssertTrue(h.thread.botThinking)
        client.emit("message:created", ["conversationId": "c1", "message": Fixtures.botReply("t1", at: later + 1)])
        XCTAssertFalse(h.thread.botThinking)
        XCTAssertEqual(h.thread.messages.filter { $0.id == "t1" }.count, 1)
    }

    func testOldReplyPushedAgainKeepsTheHold() async throws {
        let h = Harness.returning(config: Fixtures.config(Fixtures.botOn))
        h.restoreOpen()
        h.http.on(.get, "/api/widget/messages", .ok(Fixtures.poll([
            Fixtures.visitorRow("v0", uuid: "earlier", at: -61), Fixtures.botReply("old", at: -60),
        ])))
        await h.start()
        h.engine.setVisible(true)
        await settle()
        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer(botWillReply: true)))
        await h.send("Hello")
        let client = try XCTUnwrap(h.realtime.live)
        // Ably's rewind on a reconnect pushes the earlier turn again.
        client.emit("message:created", ["conversationId": "c1", "message": Fixtures.botReply("old", at: -60)])
        XCTAssertTrue(h.thread.botThinking, "a re-push of an earlier turn is not the reply")
    }

    func testHandoffLineEndsTheTurnAndTheFixedButtons() async throws {
        let h = await botThread()
        let client = try XCTUnwrap(h.realtime.live)
        client.emit("message:created", ["conversationId": "c1", "message": Fixtures.botReply("b1", at: 1, extra: [
            "fynnEnd": ["resolved": "Frage geklärt", "team": "Team"], "buttons": [["label": "Yes"], ["label": "No"]],
        ])])
        XCTAssertEqual(h.thread.fynnEndMessageId, "b1")
        XCTAssertEqual(h.thread.choicesMessageId, "b1")
        client.emit("message:created", ["conversationId": "c1", "message": Fixtures.row("h1", "ACTIVITY", at: 2, attrs: ["activityKind": "bot_handoff", "handoff": "queued"])])
        XCTAssertNil(h.thread.fynnEndMessageId)
        XCTAssertEqual(h.thread.choicesMessageId, "b1", "choice buttons skip system lines")
        client.emit("message:created", ["conversationId": "c1", "message": Fixtures.agentRow("a1", at: 3)])
        XCTAssertNil(h.thread.choicesMessageId, "a team reply removes them")
    }
}
