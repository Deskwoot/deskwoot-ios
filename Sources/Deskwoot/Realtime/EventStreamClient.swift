import Foundation

/// An open `text/event-stream` response.
struct EventStreamResponse: Sendable {
    let status: Int
    /// The body as text, in chunks that end at line ends. For a status
    /// outside 2xx it carries the error body and then ends.
    let chunks: AsyncThrowingStream<String, Error>
    /// Closes the connection; the stream then ends.
    let cancel: @Sendable () -> Void
}

/// Opens long lived GET streams. `URLSessionEventStreamClient` in the app;
/// a scripted fake in tests.
protocol EventStreamClient: Sendable {
    func open(url: URL, headers: [String: String]) async throws -> EventStreamResponse
}

/// The stream sent a line longer than `SseParser.maxLineBytes`.
struct EventStreamLineTooLong: Error {}

/// `EventStreamClient` over `URLSession.bytes(for:)` (iOS 15). Bytes are
/// cut at CR and LF before they are decoded, so a character split across
/// network packets is never broken (0x0A and 0x0D never occur inside
/// UTF-8). A line longer than `SseParser.maxLineBytes` ends the stream with
/// an error instead of growing the buffer.
final class URLSessionEventStreamClient: EventStreamClient {
    private let session: URLSession
    private let userAgent: String

    /// `configuration` nil: the app's own (tests pass a stubbed one).
    init(userAgent: String = UserAgent.value, configuration base: URLSessionConfiguration? = nil) {
        self.userAgent = userAgent
        let configuration = base ?? URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        // Ably sends a heartbeat every 15 s; the client's own idle check
        // drops a silent stream sooner than this.
        configuration.timeoutIntervalForRequest = 90
        configuration.timeoutIntervalForResource = 24 * 60 * 60
        session = URLSession(configuration: configuration)
    }

    deinit {
        session.invalidateAndCancel()
    }

    func open(url: URL, headers: [String: String]) async throws -> EventStreamResponse {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }

        let (bytes, response) = try await session.bytes(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let (stream, continuation) = AsyncThrowingStream<String, Error>.makeStream()
        let reader = Task {
            var line = Data()
            do {
                for try await byte in bytes {
                    line.append(byte)
                    if byte == 0x0A || byte == 0x0D {
                        continuation.yield(String(decoding: line, as: UTF8.self))
                        line.removeAll(keepingCapacity: true)
                    } else if line.count > SseParser.maxLineBytes {
                        bytes.task.cancel()
                        throw EventStreamLineTooLong()
                    }
                }
                if !line.isEmpty { continuation.yield(String(decoding: line, as: UTF8.self)) }
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }
        continuation.onTermination = { _ in reader.cancel() }
        return EventStreamResponse(status: status, chunks: stream, cancel: {
            reader.cancel()
            bytes.task.cancel()
        })
    }
}
