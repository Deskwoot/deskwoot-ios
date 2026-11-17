import XCTest
@testable import Deskwoot

/// Sends retry on their own with one id (spec 4.9), and a new visitor sends
/// one message at a time until the bearer is confirmed (spec 2.2).
@MainActor
final class SendRetryTests: XCTestCase {
    func testNetworkErrorRetriesWithTheSameKey() async throws {
        let h = Harness.returning()
        h.http.enqueue(.post, "/api/widget/messages", .offline)
        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer()))
        await h.start()

        let sending = Task { () -> Void in await h.send("Hello") }
        await waitUntil { h.sendCount == 1 }
        XCTAssertEqual(h.thread.pending.first?.state, .sending, "the bubble stays while it retries")
        await h.clock.advance(by: 1)
        await sending.value
        XCTAssertEqual(h.sendCount, 2)
        let tries = h.http.requests(.post, "/api/widget/messages")
        XCTAssertEqual(tries[0].headers["Idempotency-Key"], tries[1].headers["Idempotency-Key"])
        XCTAssertEqual(tries[0].jsonBody?["client_assigned_uuid"], tries[1].jsonBody?["client_assigned_uuid"])
        XCTAssertEqual(h.thread.pending.first?.state, .sent)
    }

    func testServerErrorsRetryAndHonourRetryAfter() async throws {
        let h = Harness.returning()
        h.http.enqueue(.post, "/api/widget/messages", .refused(503, retryAfter: 5), .refused(500))
        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer()))
        await h.start()

        let sending = Task { () -> Void in await h.send("Hello") }
        await waitUntil { h.sendCount == 1 }
        await h.clock.advance(by: 4.9)
        XCTAssertEqual(h.sendCount, 1, "Retry-After is waited for")
        await h.clock.advance(by: 0.1)
        await waitUntil { h.sendCount == 2 }
        // Second pause: 2 s (no Retry-After), jitter 0 in the harness.
        await h.clock.advance(by: 2)
        await sending.value
        XCTAssertEqual(h.sendCount, 3)
        XCTAssertEqual(h.thread.pending.first?.state, .sent)
    }

    func testGivesUpAfterTheBudgetAndRetryKeepsTheId() async throws {
        let h = Harness.returning()
        h.http.on(.post, "/api/widget/messages", .refused(502))
        await h.start()

        let sending = Task { () -> Void in await h.send("Hello") }
        await waitUntil { h.sendCount == 1 }
        // Pauses 1, 2, 4, 8, 15, 15, ... until the next one would pass 120 s.
        for _ in 0..<20 { await h.clock.advance(by: 15) }
        await sending.value
        let pending = try XCTUnwrap(h.thread.pending.first)
        XCTAssertEqual(pending.state, .failed)
        XCTAssertEqual(pending.error, .notSent)
        let tries = h.sendCount
        // Tries at 0, 1, 3, 7, 15, 30, 45, 60, 75, 90, 105 and 120 s; the
        // next pause would pass the 120 s budget.
        XCTAssertEqual(tries, 12)

        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer()))
        await h.retry(pendingUuid: pending.uuid)
        XCTAssertEqual(h.sendCount, tries + 1)
        let last = try XCTUnwrap(h.http.requests(.post, "/api/widget/messages").last)
        XCTAssertEqual(last.headers["Idempotency-Key"], pending.uuid)
        XCTAssertEqual(h.thread.pending.first?.state, .sent)
    }

    func testSendingTheSameTextAgainReusesTheFailedId() async throws {
        let h = Harness.returning()
        h.http.enqueue(.post, "/api/widget/messages", .refused(429))
        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer()))
        await h.start()
        await h.send("Hello")
        let failed = try XCTUnwrap(h.thread.pending.first)
        XCTAssertEqual(failed.error, .rateLimited)
        XCTAssertEqual(h.sendCount, 1, "429 is final")

        await h.send("Hello")
        XCTAssertEqual(h.thread.pending.count, 1, "no second bubble")
        XCTAssertEqual(h.http.requests(.post, "/api/widget/messages").last?.headers["Idempotency-Key"], failed.uuid)
    }

    func testDiscardDropsAFailedMessage() async throws {
        let h = Harness.returning()
        h.http.on(.post, "/api/widget/messages", .refused(400))
        await h.start()
        await h.send("Hello")
        let failed = try XCTUnwrap(h.thread.pending.first)
        h.engine.discard(pendingUuid: failed.uuid)
        XCTAssertTrue(h.thread.pending.isEmpty)
    }

    func testNoSecondSendBeforeTheBearerIsConfirmed() async throws {
        let h = Harness()
        let gate = Gate()
        h.http.enqueue(.post, "/api/widget/messages") { _ in
            await gate.wait()
            return .ok(Fixtures.sendAnswer())
        }
        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer()))
        await h.start()

        let first = Task { () -> Void in await h.send("One") }
        await waitUntil { h.sendCount == 1 }
        let second = Task { () -> Void in await h.send("Two") }
        await waitUntil { h.engine.leadSendWaiters.count == 1 }
        XCTAssertEqual(h.sendCount, 1, "the second waits for the first answer")
        XCTAssertEqual(h.thread.pending.count, 2)

        gate.open()
        await first.value
        await second.value
        XCTAssertEqual(h.sendCount, 2)
        let firstBody = try XCTUnwrap(h.sentBody(0))
        let secondBody = try XCTUnwrap(h.sentBody(1))
        XCTAssertNotEqual(firstBody["contactIdentifier"], .string(Fixtures.bearer), "the first goes as the placeholder")
        XCTAssertEqual(secondBody["contactIdentifier"], .string(Fixtures.bearer), "the second carries the bearer the first brought back")
        XCTAssertEqual(secondBody["conversationId"], "c1", "and goes into the conversation it created")
        let secondTry = try XCTUnwrap(h.http.requests(.post, "/api/widget/messages").last)
        XCTAssertEqual(secondTry.timeout, 30, "a confirmed bearer gets 30 s per try")
    }

    func testRetryPolicyPauses() {
        let policy = SendRetryPolicy()
        XCTAssertEqual(policy.pause(afterTries: 1, retryAfter: nil, random: 0), 1)
        XCTAssertEqual(policy.pause(afterTries: 4, retryAfter: nil, random: 0), 8)
        XCTAssertEqual(policy.pause(afterTries: 9, retryAfter: nil, random: 0), 15)
        XCTAssertEqual(policy.pause(afterTries: 2, retryAfter: nil, random: 1), 1.5, "at most a quarter shorter")
        XCTAssertEqual(policy.pause(afterTries: 1, retryAfter: 90, random: 0), 30, "a long Retry-After is capped")
        XCTAssertTrue(SendRetryPolicy.shouldRetry(.refused(500)))
        XCTAssertTrue(SendRetryPolicy.shouldRetry(.networkFailure(.timeout)))
        XCTAssertFalse(SendRetryPolicy.shouldRetry(.refused(429)))
        XCTAssertFalse(SendRetryPolicy.shouldRetry(.ok()))
    }
}
