import Foundation

/// A `URLProtocol` that answers from a handler, so the real `URLSession`
/// clients run without a network. Each answer is a status, headers and a
/// list of body chunks (sent one by one), or no answer at all.
final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    struct Answer: Sendable {
        var status = 200
        var headers: [String: String] = [:]
        var chunks: [Data] = []
        /// Never answer (for deadline tests).
        var hang = false
        /// A pause before each chunk: a trickling connection.
        var chunkDelay: TimeInterval = 0
        /// A pause before the head of the answer: a slow server.
        var headDelay: TimeInterval = 0
    }

    typealias Handler = @Sendable (URLRequest, Data?) -> Answer

    private final class Registry: @unchecked Sendable {
        let lock = NSLock()
        var handler: Handler = { _, _ in Answer(status: 404) }
        var recorded: [(URLRequest, Data?)] = []
    }

    private static let registry = Registry()

    static func answer(_ handler: @escaping Handler) {
        registry.lock.sync {
            registry.handler = handler
            registry.recorded = []
        }
    }

    static var requests: [(URLRequest, Data?)] {
        registry.lock.sync { registry.recorded }
    }

    /// A session configuration that routes everything through this stub.
    static func configuration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        return configuration
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let body = request.httpBody ?? request.httpBodyStream.map(Self.read)
        let request = self.request
        let handler = Self.registry.lock.sync { () -> Handler in
            Self.registry.recorded.append((request, body))
            return Self.registry.handler
        }
        let answer = handler(request, body)
        guard !answer.hang, let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: answer.status, httpVersion: "HTTP/1.1", headerFields: answer.headers)
        else { return }
        guard answer.chunkDelay > 0 || answer.headDelay > 0 else {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            for chunk in answer.chunks { client?.urlProtocol(self, didLoad: chunk) }
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        // The client is called on the thread that started the loading.
        let thread = LoadingThread(thread: Thread.current)
        DispatchQueue.global().async { [self] in
            Thread.sleep(forTimeInterval: answer.headDelay)
            guard !stopped else { return }
            perform(#selector(respond(_:)), on: thread.thread, with: response, waitUntilDone: false)
            for chunk in answer.chunks {
                Thread.sleep(forTimeInterval: answer.chunkDelay)
                guard !stopped else { return }
                perform(#selector(deliver(_:)), on: thread.thread, with: chunk, waitUntilDone: false)
            }
            guard !stopped else { return }
            perform(#selector(finish), on: thread.thread, with: nil, waitUntilDone: false)
        }
    }

    private struct LoadingThread: @unchecked Sendable {
        let thread: Thread
    }

    private let stopLock = NSLock()
    private var stoppedFlag = false
    private var stopped: Bool { stopLock.sync { stoppedFlag } }

    @objc private func respond(_ response: HTTPURLResponse) {
        guard !stopped else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    }

    @objc private func deliver(_ chunk: Data) {
        guard !stopped else { return }
        client?.urlProtocol(self, didLoad: chunk)
    }

    @objc private func finish() {
        guard !stopped else { return }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {
        stopLock.sync { stoppedFlag = true }
    }

    private static func read(_ stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }
}
