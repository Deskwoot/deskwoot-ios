import Foundation

/// Ably realtime over its SSE endpoint, without the Ably SDK (a port of the
/// Flutter client's `AblySseTransport`, spec 5.2, D1.5).
///
/// - The token route's answer is a signed TokenRequest (or a ready token);
///   a TokenRequest is traded for a token at
///   `POST https://rest.ably.io/keys/{keyName}/requestToken`. The token is
///   reused until 30 s before it expires.
/// - One stream `GET https://realtime.ably.io/event-stream?v=1.2&channels=
///   <channel>&accessToken=<token>&heartbeats=true[&lastEvent=<id>]`
///   carries the conversation's channel.
/// - A drop reconnects after 1 s, doubling to 15 s. The backoff starts
///   over only after a delivered message or a stream that lived 30 s, so a
///   proxy that accepts the stream and closes it at once never causes a
///   reconnect every second. A stream silent for 45 s (no message, no
///   heartbeat) counts as dropped; so does any error in the stream and a
///   line longer than 1 MiB.
/// - Any 401 drops the cached token. An `error` event clears the resume
///   position. An expired or revoked token (40140 to 40149) is traded
///   again at once. A refused channel (40160) or a 403 stops realtime for
///   this conversation; polling carries on.
/// - Durations (backoff, idle check, token lifetime) run on the monotonic
///   clock.
/// - Message ids are deduplicated over the last 500.
@MainActor
final class AblySseRealtimeClient: RealtimeClient {
    enum State: Equatable {
        case idle, connecting, connected, disconnected, failed, closed
    }

    struct Endpoints: Sendable {
        var realtime = URL(string: "https://realtime.ably.io")!
        var rest = URL(string: "https://rest.ably.io")!
    }

    static let idleTimeout: TimeInterval = 45
    static let maxBackoff: TimeInterval = 15
    static let renewMargin: TimeInterval = 30
    /// A stream that lived this long resets the backoff.
    static let stableUptime: TimeInterval = 30
    private static let seenLimit = 500
    /// Renewals in a row without a message before the client backs off.
    private static let maxRenewals = 3

    private(set) var state: State = .idle
    /// Streams opened so far (for tests and diagnostics).
    private(set) var openCount = 0

    private let tokenProvider: RealtimeTokenProvider
    private let http: HttpClient
    private let streams: EventStreamClient
    private let clock: SessionClock
    private let endpoints: Endpoints

    private var channel: String?
    private var onMessage: (@MainActor (RealtimeMessage) -> Void)?
    private var runTask: Task<Void, Never>?
    private var watchdogTask: Task<Void, Never>?
    private var cancelStream: (@Sendable () -> Void)?
    private var token: String?
    /// When the token runs out, on the monotonic clock.
    private var tokenDeadline: TimeInterval = -.infinity
    private(set) var failures = 0
    private var renewals = 0
    private(set) var lastEventId: String?
    private var lastDataAt: TimeInterval = 0
    private var seenIds: [String] = []
    private var seenSet: Set<String> = []

    init(
        tokenProvider: @escaping RealtimeTokenProvider,
        http: HttpClient,
        streams: EventStreamClient,
        clock: SessionClock,
        endpoints: Endpoints = Endpoints()
    ) {
        self.tokenProvider = tokenProvider
        self.http = http
        self.streams = streams
        self.clock = clock
        self.endpoints = endpoints
    }

    func connect(channel: String, onMessage: @escaping @MainActor (RealtimeMessage) -> Void) {
        guard state == .idle else { return }
        self.channel = channel
        self.onMessage = onMessage
        runTask = Task { [weak self] in await self?.run() }
    }

    func close() {
        state = .closed
        onMessage = nil
        runTask?.cancel()
        runTask = nil
        watchdogTask?.cancel()
        watchdogTask = nil
        cancelStream?()
        cancelStream = nil
    }

    // MARK: - Connection loop

    private enum Outcome {
        /// Reconnect after the backoff.
        case dropped
        /// Reconnect at once (a renewed token).
        case reopen
        /// Realtime is over for this conversation.
        case stop
    }

    private func run() async {
        while !Task.isCancelled, state != .closed {
            state = .connecting
            switch await openOnce() {
            case .stop:
                if state != .closed { state = .failed }
                return
            case .reopen:
                renewals += 1
                if renewals <= Self.maxRenewals { continue }
                renewals = 0
                fallthrough
            case .dropped:
                guard state != .closed else { return }
                state = .disconnected
                failures += 1
                let wait = min(pow(2, Double(failures - 1)), Self.maxBackoff)
                do { try await clock.sleep(seconds: wait) } catch { return }
            }
        }
    }

    private func openOnce() async -> Outcome {
        guard let channel else { return .stop }
        let accessToken: String
        do {
            accessToken = try await ensureToken()
        } catch let error as RealtimeAuthError {
            // The token route refused for good (unknown bearer, blocked, a
            // chat continued by email: 404). Offline, 408, 429 and 5xx retry.
            if (400..<500).contains(error.status) && error.status != 408 && error.status != 429 { return .stop }
            return .dropped
        } catch {
            return .dropped
        }
        guard !Task.isCancelled, state != .closed else { return .stop }

        var query = [
            ("v", "1.2"),
            ("channels", channel),
            ("accessToken", accessToken),
            ("heartbeats", "true"),
        ]
        if let lastEventId { query.append(("lastEvent", lastEventId)) }
        let url = endpoints.realtime.appendingPathComponent("event-stream")
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return .stop }
        components.percentEncodedQuery = query
            .map { "\($0.0)=\(URLSessionHttpClient.encode($0.1))" }
            .joined(separator: "&")
        guard let streamURL = components.url else { return .stop }

        let response: EventStreamResponse
        do {
            openCount += 1
            response = try await streams.open(url: streamURL, headers: [:])
        } catch {
            return Task.isCancelled || state == .closed ? .stop : .dropped
        }
        guard !Task.isCancelled, state != .closed else {
            response.cancel()
            return .stop
        }
        guard (200..<300).contains(response.status) else {
            let body = await Self.collect(response.chunks)
            response.cancel()
            let error = JSONValue.parse(Data(body.utf8))?["error"]
            return handleError(code: error?["code"]?.intValue, status: response.status)
        }

        // An accepted stream alone does not reset the backoff (shared
        // decision 13): a delivered message or 30 s of life does.
        state = .connected
        let connectedAt = clock.uptime()
        cancelStream = response.cancel
        lastDataAt = connectedAt
        startWatchdog(cancel: response.cancel)
        defer {
            watchdogTask?.cancel()
            watchdogTask = nil
            response.cancel()
            cancelStream = nil
            if clock.uptime() - connectedAt >= Self.stableUptime { failures = 0 }
        }

        var parser = SseParser()
        do {
            for try await chunk in response.chunks {
                lastDataAt = clock.uptime()
                for event in parser.add(chunk) {
                    if event.event == "error" {
                        // Resuming after an error could replay into the same error.
                        lastEventId = nil
                        let error = JSONValue.parse(Data(event.data.utf8))
                        return handleError(code: error?["code"]?.intValue, status: error?["statusCode"]?.intValue ?? 0)
                    }
                    if let id = event.id, !id.isEmpty { lastEventId = id }
                    if let name = event.event, name != "message" { continue }
                    deliver(event.data, channel: channel)
                    if state == .closed { return .stop }
                }
                if parser.overflowed {
                    Log.debug("realtime stream sent a line over 1 MiB; reconnecting")
                    break
                }
            }
        } catch {
            // Any error in the stream is a drop, never the end of realtime,
            // and never an error the UI shows.
        }
        return Task.isCancelled || state == .closed ? .stop : .dropped
    }

    private func handleError(code: Int?, status: Int) -> Outcome {
        // Any 401: the cached token is not used again.
        if status == 401 { token = nil }
        if let code, (40140..<40150).contains(code) {
            // The token ran out or was revoked: trade it again.
            token = nil
            return .reopen
        }
        if code == 40160 || (status == 401 && code == nil) {
            // The token does not grant this channel.
            return .stop
        }
        if status == 403 { return .stop }
        return .dropped
    }

    private func deliver(_ data: String, channel: String) {
        guard let envelope = AblyEnvelope.parse(data), envelope.channel == channel else { return }
        if let id = envelope.message.id {
            guard seenSet.insert(id).inserted else { return }
            seenIds.append(id)
            if seenIds.count > Self.seenLimit { seenSet.remove(seenIds.removeFirst()) }
        }
        renewals = 0
        failures = 0
        onMessage?(envelope.message)
    }

    /// Drops a stream that has been silent for `idleTimeout`.
    private func startWatchdog(cancel: @escaping @Sendable () -> Void) {
        watchdogTask?.cancel()
        watchdogTask = Task { [weak self, clock] in
            while !Task.isCancelled {
                let wait: TimeInterval
                do {
                    guard let self else { return }
                    wait = Self.idleTimeout - (clock.uptime() - self.lastDataAt)
                }
                if wait <= 0 {
                    cancel()
                    return
                }
                do { try await clock.sleep(seconds: wait) } catch { return }
            }
        }
    }

    // MARK: - Token

    private func ensureToken() async throws -> String {
        let askedAt = clock.uptime()
        if let token, askedAt < tokenDeadline - Self.renewMargin { return token }
        let request = try await tokenProvider()
        if let ready = request["token"]?.text {
            token = ready
            tokenDeadline = askedAt + Self.lifetime(request, wallNow: clock.now())
            return ready
        }
        guard let keyName = request["keyName"]?.text else { throw RealtimeAuthError(status: 500) }
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let encodedKey = keyName.addingPercentEncoding(withAllowedCharacters: allowed) ?? keyName
        guard let url = URL(string: "keys/\(encodedKey)/requestToken", relativeTo: endpoints.rest)?.absoluteURL else {
            throw RealtimeAuthError(status: 500)
        }
        let result = await http.send(HttpRequest(
            method: .post,
            target: .absolute(url),
            headers: ["Accept": "application/json", "X-Ably-Version": "2"],
            body: .json(request)
        ))
        switch result {
        case .success(let response):
            guard let fresh = response.body["token"]?.text else { throw RealtimeAuthError(status: 500) }
            token = fresh
            tokenDeadline = askedAt + Self.lifetime(response.body, wallNow: clock.now())
            return fresh
        case .failure(let error):
            throw RealtimeAuthError(status: error.status)
        case .networkFailure:
            throw RealtimeAuthError(status: 0)
        }
    }

    /// How long a token lives, in seconds. Ably's `issued` and `expires`
    /// are the server's epoch milliseconds, so their difference is exact
    /// whatever the device clock says; with `expires` alone the device
    /// clock is the best guess, capped at a day; without either, 10 minutes.
    static func lifetime(_ details: JSONValue, wallNow: Date) -> TimeInterval {
        guard let expires = details["expires"]?.doubleValue, expires > 0 else { return 600 }
        if let issued = details["issued"]?.doubleValue, issued > 0 {
            return max(0, (expires - issued) / 1000)
        }
        return min(max(0, expires / 1000 - wallNow.timeIntervalSince1970), 86_400)
    }

    /// Reads an error body, at most 64 KiB.
    private static func collect(_ chunks: AsyncThrowingStream<String, Error>) async -> String {
        var text = ""
        do {
            for try await chunk in chunks {
                text += chunk
                if text.utf8.count > 65_536 { break }
            }
        } catch {}
        return text
    }
}
