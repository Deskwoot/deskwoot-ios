import Foundation

/// `HttpClient` over `URLSession`.
///
/// The widget API needs no cookie, no `Origin` and no `Authorization`
/// (spec 0.0, A0.4): the visitor is the bearer in the query or body. So
/// the session keeps no cookies and no response cache, and nothing but
/// `Content-Type`, `User-Agent` and the call's own headers goes out.
///
/// A 2xx counts only when its body is a JSON object (a 204 needs none): a
/// captive portal answers 200 with an HTML page, which must never read as
/// "sent" or "no conversation". Redirects are refused (the widget API never
/// redirects, and a redirect turns a POST into a GET); a 3xx is no answer.
///
/// Each try has a total deadline of the request's `timeout`:
/// `URLRequest.timeoutInterval` alone is an idle timeout that every
/// trickled byte resets. A body over `maxBodyBytes` is cut off and is no
/// answer, so a hostile answer never fills the memory.
final class URLSessionHttpClient: HttpClient {
    /// Far above anything the widget API sends (a poll of 300 rows is a few
    /// hundred KiB).
    static let maxBodyBytes = 16 << 20

    private let baseURL: URL
    private let session: URLSession
    private let userAgent: String

    init(baseURL: URL, userAgent: String = UserAgent.value, configuration: URLSessionConfiguration = .ephemeral) {
        self.baseURL = baseURL
        self.userAgent = userAgent
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: configuration, delegate: RedirectRefuser(), delegateQueue: nil)
    }

    deinit {
        session.finishTasksAndInvalidate()
    }

    func send(_ request: HttpRequest) async -> HttpResult {
        let urlRequest: URLRequest
        do {
            urlRequest = try await build(request)
        } catch {
            Log.debug("request could not be built: \(request.method.rawValue) \(request.path)")
            return .networkFailure(.other)
        }
        do {
            let session = self.session
            let progress = request.onProgress
            let answer = try await Self.withDeadline(seconds: request.timeout) {
                try await Self.load(urlRequest, session: session, progress: progress)
            }
            return Self.result(status: answer.status, data: answer.body, retryAfterHeader: answer.retryAfter, path: request.path, method: request.method)
        } catch is DeadlineExceeded {
            Log.debug("\(request.method.rawValue) \(request.path) got no whole answer within \(Int(request.timeout)) s")
            return .networkFailure(.timeout)
        } catch is BodyTooLarge {
            Log.debug("\(request.method.rawValue) \(request.path) answered more than \(Self.maxBodyBytes) bytes; refused")
            return .networkFailure(.invalidResponse)
        } catch {
            return .networkFailure(Self.failure(of: error))
        }
    }

    struct DeadlineExceeded: Error {}
    struct BodyTooLarge: Error {}

    private struct RawAnswer: Sendable {
        let status: Int
        let retryAfter: String?
        let body: Data
    }

    /// One try: the status and the body, at most `maxBodyBytes`. An upload
    /// reports how much of its body went out.
    private static func load(_ request: URLRequest, session: URLSession, progress: (@Sendable (Double) -> Void)?) async throws -> RawAnswer {
        let (bytes, response) = try await session.bytes(for: request, delegate: progress.map(UploadProgressDelegate.init))
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if http.expectedContentLength > maxBodyBytes {
            bytes.task.cancel()
            throw BodyTooLarge()
        }
        var body = Data()
        if http.expectedContentLength > 0 { body.reserveCapacity(Int(http.expectedContentLength)) }
        for try await byte in bytes {
            body.append(byte)
            if body.count > maxBodyBytes {
                bytes.task.cancel()
                throw BodyTooLarge()
            }
        }
        return RawAnswer(status: http.statusCode, retryAfter: http.value(forHTTPHeaderField: "Retry-After"), body: body)
    }

    /// Runs `work` and gives up after `seconds` in all, cancelling it.
    static func withDeadline<T: Sendable>(
        seconds: TimeInterval,
        _ work: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await work() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(max(seconds, 0) * 1_000_000_000))
                throw DeadlineExceeded()
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw DeadlineExceeded() }
            return first
        }
    }

    /// From a status and body to the typed result.
    static func result(status: Int, data: Data, retryAfterHeader: String?, path: String, method: HttpRequest.Method) -> HttpResult {
        let body = JSONValue.parse(data)
        switch status {
        case 204:
            return .success(HttpResponse(status: status, body: .null))
        case 200..<300:
            guard let body, body.objectValue != nil else {
                Log.debug("\(method.rawValue) \(path) answered \(status) without a JSON object")
                return .networkFailure(.invalidResponse)
            }
            return .success(HttpResponse(status: status, body: body))
        case 300..<400:
            Log.debug("\(method.rawValue) \(path) answered a redirect (\(status)); refused")
            return .networkFailure(.invalidResponse)
        default:
            let retryAfter = retryAfterHeader.flatMap { TimeInterval($0.trimmingCharacters(in: .whitespaces)) }
            Log.debug("\(method.rawValue) \(path) answered \(status)")
            return .failure(ApiError(status: status, body: body, retryAfter: retryAfter))
        }
    }

    private func build(_ request: HttpRequest) async throws -> URLRequest {
        let url: URL
        switch request.target {
        case .api(let path):
            guard let resolved = URL(string: path, relativeTo: baseURL)?.absoluteURL else { throw URLError(.badURL) }
            url = resolved
        case .absolute(let absolute):
            url = absolute
        }
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: true) else { throw URLError(.badURL) }
        if !request.query.isEmpty {
            components.percentEncodedQuery = request.query
                .map { "\(Self.encode($0.name))=\(Self.encode($0.value))" }
                .joined(separator: "&")
        }
        guard let finalURL = components.url else { throw URLError(.badURL) }

        var urlRequest = URLRequest(url: finalURL, timeoutInterval: request.idleTimeout ?? request.timeout)
        urlRequest.httpMethod = request.method.rawValue
        urlRequest.httpShouldHandleCookies = false
        urlRequest.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        switch request.body {
        case .json(let value)?:
            urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
            urlRequest.httpBody = value.encoded()
        case .multipart(let fields, let file)?:
            let boundary = "deskwoot-\(UUID().uuidString.lowercased())"
            urlRequest.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            urlRequest.httpBody = try await MultipartBody.build(fields: fields, file: file, boundary: boundary)
        case nil:
            break
        }
        for (name, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: name)
        }
        return urlRequest
    }

    /// Query values are percent encoded with only the unreserved characters
    /// left as they are, so a `+` in a search reaches the server as a plus.
    static func encode(_ text: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
    }

    static func failure(of error: Error) -> NetworkFailure {
        if error is CancellationError { return .cancelled }
        guard let urlError = error as? URLError else { return .other }
        switch urlError.code {
        case .timedOut:
            return .timeout
        case .cancelled:
            return .cancelled
        case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost,
             .dnsLookupFailed, .internationalRoamingOff, .dataNotAllowed:
            return .offline
        default:
            return .other
        }
    }
}

/// Reports how much of a request's body went out (an upload's progress).
/// Redirects still go to the session's `RedirectRefuser`.
private final class UploadProgressDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let report: @Sendable (Double) -> Void

    init(_ report: @escaping @Sendable (Double) -> Void) {
        self.report = report
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        guard totalBytesExpectedToSend > 0 else { return }
        report(min(1, Double(totalBytesSent) / Double(totalBytesExpectedToSend)))
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

/// Refuses every redirect: the 3xx itself comes back and reads as no answer.
final class RedirectRefuser: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

/// The multipart body of an upload (spec A2.2).
enum MultipartBody {
    static func build(fields: [HttpRequest.FormField], file: MultipartFile, boundary: String) async throws -> Data {
        let bytes: Data
        switch file.source {
        case .data(let data):
            bytes = data
        case .fileURL(let url):
            bytes = try await Task.detached(priority: .userInitiated) {
                try Data(contentsOf: url, options: .mappedIfSafe)
            }.value
        }
        var body = Data()
        func line(_ text: String) { body.append(Data((text + "\r\n").utf8)) }
        for field in fields {
            line("--\(boundary)")
            line("Content-Disposition: form-data; name=\"\(quoted(field.name))\"")
            line("")
            line(field.value)
        }
        line("--\(boundary)")
        line("Content-Disposition: form-data; name=\"\(quoted(file.fieldName))\"; filename=\"\(quoted(file.fileName))\"")
        line("Content-Type: \(file.mimeType)")
        line("")
        body.append(bytes)
        line("")
        line("--\(boundary)--")
        return body
    }

    /// A header parameter value: quotes and line breaks would end it early.
    private static func quoted(_ text: String) -> String {
        text.replacingOccurrences(of: "\"", with: "%22")
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
    }
}
