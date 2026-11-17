import XCTest
@testable import Deskwoot

/// The visitor's typing signal (spec A1.3, 5.5).
@MainActor
final class TypingTests: XCTestCase {
    private func openThread() async -> Harness {
        let h = Harness.returning()
        h.restoreOpen()
        await h.start()
        h.engine.setVisible(true)
        await settle()
        return h
    }

    private func signals(_ h: Harness) -> [(String, Bool)] {
        h.http.requests(.post, "/api/widget/typing").compactMap { request in
            guard let id = request.jsonBody?["conversationId"]?.stringValue,
                  let typing = request.jsonBody?["isTyping"]?.boolValue else { return nil }
            return (id, typing)
        }
    }

    func testStartAtMostEveryThreeSecondsStopFourSecondsAfterTheLastKey() async {
        let h = await openThread()
        h.engine.setTyping(true)
        await h.clock.advance(by: 1)
        h.engine.setTyping(true)
        await h.clock.advance(by: 1)
        h.engine.setTyping(true)
        await settle()
        XCTAssertEqual(signals(h).map(\.1), [true], "one start within 3 s")
        await h.clock.advance(by: 1.5)
        h.engine.setTyping(true)
        await settle()
        XCTAssertEqual(signals(h).map(\.1), [true, true], "the next start after 3 s")
        await h.clock.advance(by: 3.9)
        XCTAssertEqual(signals(h).count, 2)
        await h.clock.advance(by: 0.1)
        await waitUntil { self.signals(h).count == 3 }
        XCTAssertEqual(signals(h).last?.1, false)
        let body = h.http.requests(.post, "/api/widget/typing").first?.jsonBody
        XCTAssertEqual(body?["contactIdentifier"], .string(Fixtures.bearer))
        XCTAssertEqual(body?["widgetToken"], .string(Fixtures.widgetToken))
    }

    func testNothingBeforeTheFirstMessage() async {
        let h = Harness()
        await h.start()
        h.engine.setTyping(true)
        await settle()
        XCTAssertTrue(signals(h).isEmpty)
    }

    func testSwitchingConversationStopsThePreviousOne() async {
        var signals: [(String, Bool)] = []
        let clock = FakeClock()
        let throttle = TypingThrottle(clock: clock) { id, typing in signals.append((id, typing)) }
        throttle.keyTyped(in: "c1")
        throttle.keyTyped(in: "c2")
        XCTAssertEqual(signals.map(\.0), ["c1", "c1", "c2"])
        XCTAssertEqual(signals.map(\.1), [true, false, true])
        throttle.cancel()
    }

    func testSentMessageResetsTheThrottle() async {
        var signals: [Bool] = []
        let clock = FakeClock()
        let throttle = TypingThrottle(clock: clock) { _, typing in signals.append(typing) }
        throttle.keyTyped(in: "c1")
        throttle.keyTyped(in: "c1")
        XCTAssertEqual(signals, [true])
        throttle.messageSent()
        throttle.keyTyped(in: "c1")
        XCTAssertEqual(signals, [true, true], "the next key signals at once")
        throttle.stop()
        XCTAssertEqual(signals, [true, true, false])
        throttle.cancel()
    }
}
