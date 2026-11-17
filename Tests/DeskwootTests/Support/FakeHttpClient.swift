import Foundation
@testable import Deskwoot

/// A scripted `HttpClient`: per route a queue of one shot answers, then a
/// standing answer. Every request is recorded.
final class FakeHttpClient: HttpClient, @unchecked Sendable {
    typealias Handler = @Sendable (HttpRequest) async -> HttpResult

    private let lock = NSLock()
    private var queued: [String: [Handler]] = [:]
    private var standing: [String: Handler] = [:]
    private var recorded: [HttpRequest] = []

    func send(_ request: HttpRequest) async -> HttpResult {
        let key = Self.key(request.method, request.path)
        let handler: Handler? = lock.sync {
            recorded.append(request)
            if var list = queued[key], !list.isEmpty {
                let first = list.removeFirst()
                queued[key] = list
                return first
            }
            return standing[key]
        }
        guard let handler else { return .failure(ApiError(status: 404, message: "no route \(key)")) }
        return await handler(request)
    }

    /// The standing answer of a route.
    func on(_ method: HttpRequest.Method, _ path: String, _ handler: @escaping Handler) {
        lock.lock()
        standing[Self.key(method, path)] = handler
        lock.unlock()
    }

    func on(_ method: HttpRequest.Method, _ path: String, _ result: HttpResult) {
        on(method, path) { _ in result }
    }

    /// One shot answers, used before the standing one.
    func enqueue(_ method: HttpRequest.Method, _ path: String, _ results: HttpResult...) {
        for result in results { enqueue(method, path) { _ in result } }
    }

    func enqueue(_ method: HttpRequest.Method, _ path: String, handler: @escaping Handler) {
        lock.lock()
        queued[Self.key(method, path), default: []].append(handler)
        lock.unlock()
    }

    var requests: [HttpRequest] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    func requests(_ method: HttpRequest.Method, _ path: String) -> [HttpRequest] {
        requests.filter { $0.method == method && $0.path == path }
    }

    func count(_ method: HttpRequest.Method, _ path: String) -> Int {
        requests(method, path).count
    }

    private static func key(_ method: HttpRequest.Method, _ path: String) -> String {
        "\(method.rawValue) \(path)"
    }
}

extension HttpResult {
    static func ok(_ body: JSONValue = .object([:]), status: Int = 200) -> HttpResult {
        .success(HttpResponse(status: status, body: body))
    }

    static func refused(
        _ status: Int,
        code: String? = nil,
        retryAfter: TimeInterval? = nil,
        missingFields: [String]? = nil,
        needsEmail: Bool = false,
        jsonBody: Bool = true
    ) -> HttpResult {
        .failure(ApiError(
            status: status, code: code, message: jsonBody ? "refused" : nil, retryAfter: retryAfter,
            missingFields: missingFields, needsEmail: needsEmail, hasJSONBody: jsonBody
        ))
    }

    static let offline = HttpResult.networkFailure(.offline)
}

/// Holds an answer back until the test opens it.
final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let open: Bool = lock.sync {
                if isOpen { return true }
                waiters.append(continuation)
                return false
            }
            if open { continuation.resume() }
        }
    }

    func open() {
        lock.lock()
        isOpen = true
        let list = waiters
        waiters = []
        lock.unlock()
        for waiter in list { waiter.resume() }
    }
}

extension HttpRequest {
    /// The visitor's bearer a GET carries (`X-Deskwoot-Contact`).
    var contactHeader: String? {
        headers[WidgetApi.contactHeader]
    }
}
