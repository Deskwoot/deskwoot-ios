import XCTest
@testable import Deskwoot

/// The poll and how its snapshots merge (spec 4.10, 5.4).
@MainActor
final class PollMergeTests: XCTestCase {
    /// A returning visitor with the open conversation `c1` on screen.
    private func openThread(config: JSONValue = Fixtures.config()) async -> Harness {
        let h = Harness.returning(config: config)
        h.restoreOpen()
        await h.start()
        h.engine.setVisible(true)
        await settle()
        return h
    }

    func testOptimisticRowIsReplacedByItsServerRow() async throws {
        let h = await openThread()
        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer()))
        await h.send("Hello")
        let uuid = try XCTUnwrap(h.thread.pending.first?.uuid)
        XCTAssertEqual(h.thread.pending.first?.state, .sent, "taken, its row has not arrived yet")

        h.http.on(.get, "/api/widget/messages", .ok(Fixtures.poll([Fixtures.visitorRow("m1", uuid: uuid)])))
        h.engine.pollNow()
        await waitUntil { h.thread.pending.isEmpty }
        XCTAssertEqual(h.thread.messages.map(\.id), ["m1"])
        XCTAssertEqual(h.thread.messages.first?.clientAssignedUuid, uuid)
    }

    func testVisibleThreadPollsWithSeenAndEveryFiveSeconds() async {
        let h = await openThread()
        let before = h.pollCount
        XCTAssertEqual(h.http.requests(.get, "/api/widget/messages").last?.queryValue("seen"), "1")
        await h.clock.advance(by: 5)
        XCTAssertEqual(h.pollCount, before + 1)
        h.engine.setVisible(false)
        await settle()
        let hidden = h.pollCount
        await h.clock.advance(by: 29)
        XCTAssertEqual(h.pollCount, hidden, "30 s while the thread is not on screen")
        await h.clock.advance(by: 1)
        XCTAssertEqual(h.pollCount, hidden + 1)
        XCTAssertEqual(h.http.requests(.get, "/api/widget/messages").last?.queryValue("seen"), "0")
    }

    func testBotPlaceholderIsFilledInPlace() async {
        let h = await openThread(config: Fixtures.config(Fixtures.botOn))
        h.http.on(.get, "/api/widget/messages", .ok(Fixtures.poll([
            Fixtures.visitorRow("v1", uuid: "u1", at: 0), Fixtures.botTyping("b1", at: 1, tool: "order"),
        ])))
        h.engine.pollNow()
        await waitUntil { h.thread.botThinking }
        XCTAssertEqual(h.thread.botTool, "order")
        let fast = h.pollCount
        await h.clock.advance(by: 0.8)
        XCTAssertEqual(h.pollCount, fast + 1, "0.8 s while the bot composes")

        h.http.on(.get, "/api/widget/messages", .ok(Fixtures.poll([
            Fixtures.visitorRow("v1", uuid: "u1", at: 0), Fixtures.botReply("b1", at: 1),
        ])))
        await h.clock.advance(by: 0.8)
        await waitUntil { !h.thread.botThinking }
        XCTAssertEqual(h.thread.messages.map(\.id), ["v1", "b1"], "same id, replaced in place")
        XCTAssertEqual(h.thread.messages.last?.content, "Your order ships today.")
        XCTAssertNil(h.thread.botTool)
    }

    func testEmptyAnswerIsIgnored() async {
        let h = await openThread()
        h.http.on(.get, "/api/widget/messages", .ok(Fixtures.poll([Fixtures.agentRow("m1")])))
        h.engine.pollNow()
        await waitUntil { h.thread.messages.count == 1 }
        h.http.on(.get, "/api/widget/messages", .ok(Fixtures.poll([], extra: ["resolved": true])))
        await h.clock.advance(by: 5)
        XCTAssertEqual(h.thread.messages.map(\.id), ["m1"], "never replaced by an empty answer")
        XCTAssertFalse(h.thread.resolved, "and its status is not applied either")
    }

    func testStaleSnapshotNeverDowngradesAndKeepsPushedRows() throws {
        let finished = try XCTUnwrap(Message.parse(Fixtures.botReply("b1", at: 1)))
        let pushed = try XCTUnwrap(Message.parse(Fixtures.agentRow("a1", at: 5)))
        let old = try XCTUnwrap(Message.parse(Fixtures.agentRow("gone", at: 0)))
        let staleTyping = try XCTUnwrap(Message.parse(Fixtures.botTyping("b1", at: 1)))
        let visitor = try XCTUnwrap(Message.parse(Fixtures.visitorRow("v1", uuid: "u", at: 2)))
        let merged = MessageMerge.applySnapshot([staleTyping, visitor], to: [old, finished, pushed])
        XCTAssertEqual(merged.map(\.id), ["b1", "v1", "a1"], "deleted old rows go, pushed newer rows stay")
        XCTAssertFalse(merged[0].isTyping, "the finished reply is kept over its stale typing copy")
    }

    func testSnapshotStatusFlagsQueueAndWaiting() async {
        let h = await openThread()
        h.http.on(.get, "/api/widget/messages", .ok(Fixtures.poll(
            [Fixtures.agentRow("m1")],
            extra: ["resolved": true, "showCsatSurvey": true, "queue": ["position": 2], "waiting": true, "hasAgentReply": true]
        )))
        h.engine.pollNow()
        await waitUntil { h.thread.resolved }
        XCTAssertTrue(h.thread.inEndState)
        XCTAssertTrue(h.thread.csatDue)
        XCTAssertEqual(h.thread.queuePosition, 2)
        XCTAssertTrue(h.thread.waitingForTeam)
        XCTAssertTrue(h.thread.hasAgentReply)
        XCTAssertFalse(h.thread.canSend)
        XCTAssertTrue(h.thread.transcriptOffered)
    }

    func testClosedPollAnswerAndReopening() async {
        let h = await openThread()
        h.http.on(.get, "/api/widget/messages", .ok(Fixtures.poll([], extra: ["closed": true])))
        h.engine.pollNow()
        await waitUntil { h.thread.closed }
        XCTAssertNil(h.realtime.live, "a closed chat gets no realtime")
        h.http.on(.get, "/api/widget/messages", .ok(Fixtures.poll([Fixtures.agentRow("m1")])))
        await h.clock.advance(by: 5)
        await waitUntil { !h.thread.closed }
    }

    func testUnreadCountsRepliesAfterTheReadMarker() async {
        let h = Harness.returning()
        h.restoreOpen()
        h.http.on(.get, "/api/widget/messages", .ok(Fixtures.poll([
            Fixtures.visitorRow("v1", uuid: "u1", at: -100), Fixtures.agentRow("a1", at: -50), Fixtures.agentRow("a2", at: -40),
        ])))
        await h.start()
        await waitUntil { h.thread.messages.count == 3 }
        XCTAssertEqual(h.state.unreadCount, 2, "replies after the visitor's own last message")
        h.engine.setVisible(true)
        XCTAssertEqual(h.state.unreadCount, 0)
        h.engine.setVisible(false)
        XCTAssertEqual(h.state.unreadCount, 0, "read while it was on screen")
        XCTAssertNotNil(h.store.current.lastReadAt)
    }
}
