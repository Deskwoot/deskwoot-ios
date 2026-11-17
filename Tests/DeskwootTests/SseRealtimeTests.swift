import XCTest
@testable import Deskwoot

/// The SSE parser and the Ably client over it (spec 5.2, D1.5).
@MainActor
final class SseRealtimeTests: XCTestCase {
    // MARK: Parser

    func testParsesEventsAcrossChunks() {
        var parser = SseParser()
        XCTAssertEqual(parser.add(": heartbeat\n\nid: 1\nevent: mess"), [])
        XCTAssertEqual(parser.add("age\ndata: {\"a\":\ndata: 1}\n"), [])
        XCTAssertEqual(parser.add("\n"), [SseEvent(event: "message", id: "1", data: "{\"a\":\n1}")])
        XCTAssertEqual(parser.add("data:no space\r\n\r\n"), [SseEvent(event: nil, id: "1", data: "no space")], "the id stays, CRLF ends lines")
        XCTAssertEqual(parser.add("event: error\ndata: x\r"), [])
        XCTAssertEqual(parser.add("\n\n"), [SseEvent(event: "error", id: "1", data: "x")], "a CR and its LF in two chunks")
        XCTAssertEqual(parser.add("retry: 10\nunknown\n\n"), [], "unknown fields and an empty event are skipped")
    }

    func testAblyEnvelopeDecodesJSONData() throws {
        let text = #"{"id":"m1","channel":"[?rewind=2m]widget-conversation:c1","name":"message:created","encoding":"json","data":"{\"conversationId\":\"c1\"}"}"#
        let envelope = try XCTUnwrap(AblyEnvelope.parse(text))
        XCTAssertEqual(envelope.channel, "widget-conversation:c1")
        XCTAssertEqual(envelope.message.name, "message:created")
        XCTAssertEqual(envelope.message.id, "m1")
        XCTAssertEqual(envelope.message.data, ["conversationId": "c1"])
        XCTAssertNil(AblyEnvelope.parse("not json"))
    }

    // MARK: Client

    private struct Rig {
        let http = FakeHttpClient()
        let streams = FakeEventStreamClient()
        let clock = FakeClock()
        let tokenCalls = Counter()
    }

    final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func next() -> Int { lock.sync { count += 1; return count } }
        var value: Int { lock.sync { count } }
    }

    private func makeClient(_ rig: Rig, tokenAnswer: @escaping @Sendable (Int) throws -> JSONValue = { _ in
        ["keyName": "app.key", "ttl": 3_600_000, "capability": "{}", "timestamp": 1, "nonce": "n", "mac": "m"]
    }) -> AblySseRealtimeClient {
        let calls = rig.tokenCalls
        rig.http.on(.post, "/keys/app.key/requestToken", .ok(["token": "tok-1", "expires": 4_102_444_800_000]))
        return AblySseRealtimeClient(
            tokenProvider: { try tokenAnswer(calls.next()) },
            http: rig.http,
            streams: rig.streams,
            clock: rig.clock
        )
    }

    private func frame(_ id: String, _ name: String, _ data: String) -> String {
        let escaped = data.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "id: \(id)\ndata: {\"id\":\"\(id)\",\"channel\":\"widget-conversation:c1\",\"name\":\"\(name)\",\"encoding\":\"json\",\"data\":\"\(escaped)\"}\n\n"
    }

    func testTradesTheTokenRequestAndOpensTheStream() async throws {
        let rig = Rig()
        let client = makeClient(rig)
        var received: [RealtimeMessage] = []
        client.connect(channel: "widget-conversation:c1") { received.append($0) }
        await waitUntil { rig.streams.openedURLs.count == 1 }

        let exchange = try XCTUnwrap(rig.http.requests.first)
        guard case .absolute(let restURL) = exchange.target else { return XCTFail("REST call expected") }
        XCTAssertEqual(restURL.absoluteString, "https://rest.ably.io/keys/app.key/requestToken")
        XCTAssertEqual(exchange.headers["X-Ably-Version"], "2")
        XCTAssertEqual(exchange.jsonBody?["nonce"], "n")

        let url = try XCTUnwrap(rig.streams.openedURLs.first)
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(components.host, "realtime.ably.io")
        XCTAssertEqual(components.path, "/event-stream")
        let query = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(query["v"], "1.2")
        XCTAssertEqual(query["channels"], "widget-conversation:c1")
        XCTAssertEqual(query["accessToken"], "tok-1")
        XCTAssertEqual(query["heartbeats"], "true")
        XCTAssertEqual(client.state, .connected)

        rig.streams.push(frame("e1", "typing:start", #"{"conversationId":"c1","userId":"agent"}"#))
        rig.streams.push(frame("e1", "typing:start", #"{"conversationId":"c1","userId":"agent"}"#))
        rig.streams.push(":heartbeat\n\n")
        rig.streams.push(frame("e2", "typing:stop", #"{"conversationId":"c1","userId":"agent"}"#))
        await waitUntil { received.count == 2 }
        await settle()
        XCTAssertEqual(received.map(\.name), ["typing:start", "typing:stop"], "a message id is delivered once")
        XCTAssertEqual(received.first?.data?["userId"], "agent")
        client.close()
        XCTAssertEqual(client.state, .closed)
    }

    func testReconnectsWithBackoffAndResumesFromTheLastEvent() async throws {
        let rig = Rig()
        let client = makeClient(rig)
        client.connect(channel: "widget-conversation:c1") { _ in }
        await waitUntil { rig.streams.openedURLs.count == 1 }
        rig.streams.push(frame("e7", "x", "{}"))
        await settle()
        // Two failed opens in a row: 1 s, then 2 s.
        rig.streams.enqueue(.init(status: 500, chunks: [], keepOpen: false))
        rig.streams.drop()
        await waitUntil { client.state == .disconnected }
        await rig.clock.advance(by: 0.9)
        XCTAssertEqual(rig.streams.openedURLs.count, 1)
        await rig.clock.advance(by: 0.1)
        await waitUntil { rig.streams.openedURLs.count == 2 }
        await rig.clock.advance(by: 1.9)
        XCTAssertEqual(rig.streams.openedURLs.count, 2)
        await rig.clock.advance(by: 0.1)
        await waitUntil { rig.streams.openedURLs.count == 3 }
        let resumed = try XCTUnwrap(rig.streams.openedURLs.last?.absoluteString)
        XCTAssertTrue(resumed.contains("lastEvent=e7"))
        await waitUntil { client.state == .connected }
        XCTAssertEqual(rig.tokenCalls.value, 1, "the token is reused until it nears expiry")
        client.close()
    }

    func testExpiredTokenIsTradedAgainAtOnce() async {
        let rig = Rig()
        let client = makeClient(rig)
        client.connect(channel: "widget-conversation:c1") { _ in }
        await waitUntil { rig.streams.openedURLs.count == 1 }
        rig.streams.push("event: error\ndata: {\"code\":40142,\"statusCode\":401}\n\n")
        await waitUntil { rig.streams.openedURLs.count == 2 }
        XCTAssertEqual(rig.tokenCalls.value, 2, "a fresh token request for the new token")
        client.close()
    }

    func testRefusedChannelStopsRealtime() async {
        let rig = Rig()
        let client = makeClient(rig)
        rig.streams.enqueue(.init(status: 401, chunks: [#"{"error":{"code":40160,"statusCode":401}}"#], keepOpen: false))
        client.connect(channel: "widget-conversation:c1") { _ in }
        await waitUntil { client.state == .failed }
        await rig.clock.advance(by: 30)
        XCTAssertEqual(rig.streams.openedURLs.count, 1, "no reconnect for a refused channel")
    }

    func testTokenRouteNotFoundStopsRealtime() async {
        let rig = Rig()
        let client = makeClient(rig) { _ in throw RealtimeAuthError(status: 404) }
        client.connect(channel: "widget-conversation:c1") { _ in }
        await waitUntil { client.state == .failed }
        XCTAssertEqual(rig.streams.openedURLs.count, 0)
    }

    func testTokenRouteRateLimitRetries() async {
        let rig = Rig()
        let client = makeClient(rig) { call in
            if call == 1 { throw RealtimeAuthError(status: 429) }
            return ["token": "ready", "expires": 4_102_444_800_000]
        }
        client.connect(channel: "widget-conversation:c1") { _ in }
        await waitUntil { client.state == .disconnected }
        await rig.clock.advance(by: 1)
        await waitUntil { rig.streams.openedURLs.count == 1 }
        XCTAssertTrue(rig.streams.openedURLs[0].absoluteString.contains("accessToken=ready"), "a ready token is used as it is")
        XCTAssertTrue(rig.http.requests.isEmpty, "no REST exchange for a ready token")
        client.close()
    }

    func testSilentStreamCountsAsDropped() async {
        let rig = Rig()
        let client = makeClient(rig)
        client.connect(channel: "widget-conversation:c1") { _ in }
        await waitUntil { client.state == .connected }
        await rig.clock.advance(by: 30)
        rig.streams.push(":heartbeat\n\n")
        await rig.clock.advance(by: 30)
        XCTAssertEqual(client.state, .connected, "the heartbeat kept it alive")
        await rig.clock.advance(by: 15)
        await waitUntil { client.state == .disconnected }
        await rig.clock.advance(by: 1)
        await waitUntil { rig.streams.openedURLs.count == 2 }
        client.close()
        await rig.clock.advance(by: 60)
        XCTAssertEqual(rig.clock.sleeperCount, 0, "close stops every timer")
    }

    // MARK: Line ends, backoff and tokens

    func testLoneCREndsALine() {
        var parser = SseParser()
        XCTAssertEqual(parser.add("data: x\r\r"), [SseEvent(event: nil, id: nil, data: "x")], "a lone CR ends a line")
        XCTAssertEqual(parser.add("data: a\rdata: b\r\r"), [SseEvent(event: nil, id: nil, data: "a\nb")])
        XCTAssertEqual(parser.add("data: c\r"), [])
        XCTAssertEqual(parser.add("\n\r\n"), [SseEvent(event: nil, id: nil, data: "c")], "CR, then its LF in the next chunk, is one line end")
    }

    func testEventWithoutDataIsNotDispatched() {
        var parser = SseParser()
        XCTAssertEqual(parser.add("event: ping\n\n"), [])
        XCTAssertEqual(parser.add("id: 9\nevent: message\n\n"), [])
        XCTAssertEqual(parser.add("data:\n\n"), [SseEvent(event: nil, id: "9", data: "")], "an empty data line is data")
    }

    func testLineLongerThanTheCapStopsTheParser() {
        var parser = SseParser()
        let half = String(repeating: "a", count: SseParser.maxLineBytes / 2)
        XCTAssertEqual(parser.add("data: " + half), [])
        XCTAssertFalse(parser.overflowed)
        XCTAssertEqual(parser.add(half), [])
        XCTAssertTrue(parser.overflowed, "the buffer never grows past 1 MiB")
        XCTAssertEqual(parser.add("\n\ndata: y\n\n"), [])
    }

    func testAcceptedStreamThatEndsAtOnceBacksOff() async {
        // A proxy that accepts the
        // stream and closes it at once.
        let rig = Rig()
        for _ in 0..<40 { rig.streams.enqueue(.init(status: 200, chunks: [], keepOpen: false)) }
        let client = makeClient(rig)
        client.connect(channel: "widget-conversation:c1") { _ in }
        await waitUntil { rig.streams.openedURLs.count == 1 && client.state == .disconnected }
        await rig.clock.advance(by: 1)
        await waitUntil { rig.streams.openedURLs.count == 2 }
        await rig.clock.advance(by: 1.9)
        XCTAssertEqual(rig.streams.openedURLs.count, 2, "the second wait is 2 s, not 1 s")
        await rig.clock.advance(by: 0.1)
        await waitUntil { rig.streams.openedURLs.count == 3 }
        await rig.clock.advance(by: 3.9)
        XCTAssertEqual(rig.streams.openedURLs.count, 3, "then 4 s")
        for _ in 0..<56 { await rig.clock.advance(by: 1) }
        XCTAssertLessThanOrEqual(rig.streams.openedURLs.count, 8, "about 7 opens in a minute, not 61")
        client.close()
    }

    func testAStreamThatLived30SecondsResetsTheBackoff() async {
        let rig = Rig()
        for _ in 0..<3 { rig.streams.enqueue(.init(status: 200, chunks: [], keepOpen: false)) }
        let client = makeClient(rig)
        client.connect(channel: "widget-conversation:c1") { _ in }
        await waitUntil { rig.streams.openedURLs.count == 1 && client.state == .disconnected }
        await rig.clock.advance(by: 1)
        await rig.clock.advance(by: 2)
        await rig.clock.advance(by: 4)
        await waitUntil { rig.streams.openedURLs.count == 4 && client.state == .connected }
        XCTAssertEqual(client.failures, 3)
        for _ in 0..<3 {
            await rig.clock.advance(by: 10)
            rig.streams.push(":heartbeat\n\n")
        }
        rig.streams.drop()
        await waitUntil { client.state == .disconnected }
        await rig.clock.advance(by: 1)
        await waitUntil { rig.streams.openedURLs.count == 5 }
        client.close()
    }

    func testADeliveredMessageResetsTheBackoff() async {
        let rig = Rig()
        for _ in 0..<2 { rig.streams.enqueue(.init(status: 200, chunks: [], keepOpen: false)) }
        let client = makeClient(rig)
        var received = 0
        client.connect(channel: "widget-conversation:c1") { _ in received += 1 }
        await waitUntil { client.state == .disconnected }
        await rig.clock.advance(by: 1)
        await rig.clock.advance(by: 2)
        await waitUntil { rig.streams.openedURLs.count == 3 && client.state == .connected }
        rig.streams.push(frame("e1", "message:created", "{}"))
        await waitUntil { received == 1 }
        XCTAssertEqual(client.failures, 0)
        client.close()
    }

    func testAny401DropsTheCachedToken() async {
        let rig = Rig()
        rig.streams.enqueue(.init(status: 401, chunks: [#"{"error":{"code":40100,"statusCode":401}}"#], keepOpen: false))
        let client = makeClient(rig)
        client.connect(channel: "widget-conversation:c1") { _ in }
        await waitUntil { client.state == .disconnected }
        await rig.clock.advance(by: 1)
        await waitUntil { rig.streams.openedURLs.count == 2 }
        XCTAssertEqual(rig.tokenCalls.value, 2, "a new token, not the cached one")
        client.close()
    }

    func testErrorEventClearsTheResumePosition() async throws {
        let rig = Rig()
        let client = makeClient(rig)
        client.connect(channel: "widget-conversation:c1") { _ in }
        await waitUntil { client.state == .connected }
        rig.streams.push(frame("e7", "message:created", "{}"))
        await waitUntil { client.lastEventId == "e7" }
        rig.streams.push("id: e8\nevent: error\ndata: {\"code\":50000,\"statusCode\":500}\n\n")
        await waitUntil { client.state == .disconnected }
        XCTAssertNil(client.lastEventId)
        await rig.clock.advance(by: 1)
        await waitUntil { rig.streams.openedURLs.count == 2 }
        let reopened = try XCTUnwrap(rig.streams.openedURLs.last?.absoluteString)
        XCTAssertFalse(reopened.contains("lastEvent="), "no resume into the same error")
        client.close()
    }

    func testAnyStreamErrorIsADropNeverTheEnd() async {
        let rig = Rig()
        rig.streams.enqueue(.init(openFails: true))
        let client = makeClient(rig)
        client.connect(channel: "widget-conversation:c1") { _ in }
        await waitUntil { client.state == .disconnected }
        await rig.clock.advance(by: 1)
        await waitUntil { client.state == .connected }
        rig.streams.fail(CocoaError(.fileReadCorruptFile))
        await waitUntil { client.state == .disconnected }
        await rig.clock.advance(by: 2)
        await waitUntil { rig.streams.openedURLs.count == 3 && client.state == .connected }
        client.close()
    }

    func testOverlongLineDropsTheStream() async {
        let rig = Rig()
        let client = makeClient(rig)
        client.connect(channel: "widget-conversation:c1") { _ in }
        await waitUntil { client.state == .connected }
        rig.streams.push("data: " + String(repeating: "x", count: SseParser.maxLineBytes))
        await waitUntil { client.state == .disconnected }
        await rig.clock.advance(by: 1)
        await waitUntil { rig.streams.openedURLs.count == 2 }
        client.close()
    }

    func testTokenLifetimeComesFromTheServersTimes() {
        let wall = Date(timeIntervalSince1970: 1_800_000_000)
        let skewed = wall.addingTimeInterval(7_200)
        let details: JSONValue = ["token": "t", "issued": 1_000_000_000_000, "expires": 1_000_003_600_000]
        XCTAssertEqual(AblySseRealtimeClient.lifetime(details, wallNow: skewed), 3_600, "a device clock 2 h ahead changes nothing")
        XCTAssertEqual(AblySseRealtimeClient.lifetime(["expires": 1_800_000_600_000], wallNow: wall), 600)
        XCTAssertEqual(AblySseRealtimeClient.lifetime(["expires": 4_102_444_800_000], wallNow: wall), 86_400, "capped at a day")
        XCTAssertEqual(AblySseRealtimeClient.lifetime(["token": "t"], wallNow: wall), 600)
    }

    func testTokenIsRenewedOnTheMonotonicClockWhateverTheWallClockDoes() async {
        let rig = Rig()
        rig.http.on(.post, "/keys/app.key/requestToken", .ok(["token": "tok", "issued": 1_000_000_000_000, "expires": 1_000_000_600_000]))
        let calls = rig.tokenCalls
        let client = AblySseRealtimeClient(
            tokenProvider: { _ = calls.next(); return ["keyName": "app.key", "nonce": "n", "mac": "m"] },
            http: rig.http, streams: rig.streams, clock: rig.clock
        )
        rig.streams.enqueue(.init(status: 200, chunks: [], keepOpen: false))
        client.connect(channel: "widget-conversation:c1") { _ in }
        await waitUntil { client.state == .disconnected }
        rig.clock.setWallClockSkew(86_400)
        await rig.clock.advance(by: 1)
        await waitUntil { rig.streams.openedURLs.count == 2 }
        XCTAssertEqual(rig.tokenCalls.value, 1, "a wall clock jump does not expire a 10 minute token")
        // The silent stream is dropped every 45 s and reopened; the token
        // stays until 30 s before its 10 minutes on the monotonic clock.
        await rig.clock.advance(by: 500)
        XCTAssertGreaterThan(rig.streams.openedURLs.count, 2)
        XCTAssertEqual(rig.tokenCalls.value, 1)
        await rig.clock.advance(by: 100)
        XCTAssertEqual(rig.tokenCalls.value, 2, "renewed once its lifetime ran out")
        client.close()
    }

    // MARK: The real stream client over a stubbed URLSession

    func testURLSessionStreamClientCutsAtEveryLineEnd() async throws {
        StubURLProtocol.answer { _, _ in
            StubURLProtocol.Answer(status: 200, headers: ["Content-Type": "text/event-stream"], chunks: [
                Data(": hb\r\rid: 1\rdata: {\"a\":".utf8),
                Data("1}\r\rdata: caf".utf8) + Data([0xC3]),
                Data([0xA9, 0x0D, 0x0A, 0x0D, 0x0A]),
            ])
        }
        let client = URLSessionEventStreamClient(userAgent: "Test/1", configuration: StubURLProtocol.configuration())
        let response = try await client.open(url: URL(string: "https://realtime.example/event-stream?x=1")!, headers: ["X-A": "b"])
        XCTAssertEqual(response.status, 200)
        var parser = SseParser()
        var events: [SseEvent] = []
        for try await chunk in response.chunks { events += parser.add(chunk) }
        XCTAssertEqual(events.first, SseEvent(event: nil, id: "1", data: "{\"a\":1}"))
        XCTAssertEqual(events.last?.data, "caf\u{E9}", "a character split across packets stays whole")
        XCTAssertEqual(events.count, 2)
        let request = try XCTUnwrap(StubURLProtocol.requests.first?.0)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "text/event-stream")
        XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), "Test/1")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-A"), "b")
    }

    func testURLSessionStreamClientEndsAnOverlongLineWithAnError() async throws {
        StubURLProtocol.answer { _, _ in
            StubURLProtocol.Answer(status: 200, chunks: [Data(repeating: 0x61, count: SseParser.maxLineBytes + 10)])
        }
        let client = URLSessionEventStreamClient(configuration: StubURLProtocol.configuration())
        let response = try await client.open(url: URL(string: "https://realtime.example/event-stream")!, headers: [:])
        do {
            for try await _ in response.chunks {}
            XCTFail("the stream must fail")
        } catch {
            XCTAssertTrue(error is EventStreamLineTooLong)
        }
    }

    func testURLSessionStreamClientHandsOverAnErrorBody() async throws {
        StubURLProtocol.answer { _, _ in
            StubURLProtocol.Answer(status: 401, chunks: [Data(#"{"error":{"code":40160}}"#.utf8)])
        }
        let client = URLSessionEventStreamClient(configuration: StubURLProtocol.configuration())
        let response = try await client.open(url: URL(string: "https://realtime.example/event-stream")!, headers: [:])
        XCTAssertEqual(response.status, 401)
        var body = ""
        for try await chunk in response.chunks { body += chunk }
        XCTAssertEqual(JSONValue.parse(Data(body.utf8))?["error"]?["code"], 40160)
    }
}
