import Foundation
@testable import Deskwoot

/// A realtime client the test pushes events through.
@MainActor
final class FakeRealtimeClient: RealtimeClient {
    let tokenProvider: RealtimeTokenProvider
    private(set) var channel: String?
    private(set) var isClosed = false
    private var onMessage: (@MainActor (RealtimeMessage) -> Void)?

    init(tokenProvider: @escaping RealtimeTokenProvider) {
        self.tokenProvider = tokenProvider
    }

    func connect(channel: String, onMessage: @escaping @MainActor (RealtimeMessage) -> Void) {
        self.channel = channel
        self.onMessage = onMessage
    }

    func close() {
        isClosed = true
        onMessage = nil
    }

    func emit(_ name: String, _ data: JSONValue) {
        onMessage?(RealtimeMessage(name: name, data: data, id: nil))
    }
}

/// Hands out fake realtime clients and remembers them.
@MainActor
final class FakeRealtimeFactory {
    private(set) var clients: [FakeRealtimeClient] = []

    var factory: RealtimeClientFactory {
        { [unowned self] provider in
            let client = FakeRealtimeClient(tokenProvider: provider)
            self.clients.append(client)
            return client
        }
    }

    /// The client that is connected now.
    var live: FakeRealtimeClient? {
        clients.last { !$0.isClosed }
    }
}

/// An event stream the test scripts: each open takes the next script; a
/// stream left open can be fed later.
final class FakeEventStreamClient: EventStreamClient, @unchecked Sendable {
    struct Script {
        var status = 200
        var chunks: [String] = []
        /// Keep the stream open after the chunks (feed it with `push`).
        var keepOpen = true
        /// The open itself throws (a refused connection).
        var openFails = false
    }

    struct StreamBroke: Error {}

    private let lock = NSLock()
    private var scripts: [Script] = []
    private var opened: [URL] = []
    private var live: AsyncThrowingStream<String, Error>.Continuation?

    func enqueue(_ script: Script) {
        lock.lock()
        scripts.append(script)
        lock.unlock()
    }

    var openedURLs: [URL] {
        lock.lock()
        defer { lock.unlock() }
        return opened
    }

    func open(url: URL, headers: [String: String]) async throws -> EventStreamResponse {
        let (stream, continuation) = AsyncThrowingStream<String, Error>.makeStream()
        let script: Script = lock.sync {
            opened.append(url)
            live = continuation
            return scripts.isEmpty ? Script() : scripts.removeFirst()
        }
        if script.openFails { throw StreamBroke() }
        for chunk in script.chunks { continuation.yield(chunk) }
        if !script.keepOpen { continuation.finish() }
        return EventStreamResponse(status: script.status, chunks: stream, cancel: { continuation.finish() })
    }

    /// Feeds the stream opened last.
    func push(_ chunk: String) {
        lock.lock()
        let continuation = live
        lock.unlock()
        continuation?.yield(chunk)
    }

    /// Ends the stream opened last with an error of any kind.
    func fail(_ error: Error = StreamBroke()) {
        lock.lock()
        let continuation = live
        lock.unlock()
        continuation?.finish(throwing: error)
    }

    /// Ends the stream opened last (a drop).
    func drop() {
        lock.lock()
        let continuation = live
        lock.unlock()
        continuation?.finish()
    }
}

/// Predictable lower case UUIDs.
final class SequenceIds: IdGenerator, @unchecked Sendable {
    private let lock = NSLock()
    private var next = 0

    func makeUUID() -> String {
        lock.lock()
        next += 1
        let n = next
        lock.unlock()
        return String(format: "00000000-0000-4000-8000-%012d", n)
    }
}

struct FixedLanguage: AppLanguageProvider {
    var tag: String?
    func appLanguage() -> String? { tag }
}
