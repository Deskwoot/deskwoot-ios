import Foundation

/// The one request function every widget API call goes through: JSON in,
/// JSON out, a typed refusal, or no answer. Retries live in the engine,
/// not here. The engine is tested against a scripted fake of this.
protocol HttpClient: Sendable {
    func send(_ request: HttpRequest) async -> HttpResult
}

/// What came back.
enum HttpResult: Sendable {
    /// A 2xx answer; `body` is `.null` when it had none.
    case success(HttpResponse)
    /// Any other status, with the error envelope read.
    case failure(ApiError)
    /// No HTTP answer at all.
    case networkFailure(NetworkFailure)
}

struct HttpResponse: Sendable, Equatable {
    let status: Int
    let body: JSONValue
}

struct HttpRequest: Sendable {
    enum Method: String, Sendable {
        case get = "GET"
        case post = "POST"
    }

    /// Where the request goes.
    enum Target: Sendable, Equatable {
        /// A path on the Deskwoot API base (`/api/widget/...`).
        case api(String)
        /// A full URL (Ably's REST endpoint).
        case absolute(URL)
    }

    enum Body: Sendable {
        case json(JSONValue)
        case multipart(fields: [FormField], file: MultipartFile)
    }

    struct QueryItem: Sendable, Equatable {
        let name: String
        let value: String
    }

    struct FormField: Sendable, Equatable {
        let name: String
        let value: String
    }

    /// The total limit of a JSON call's try.
    static let jsonTimeout: TimeInterval = 15

    /// An upload's limits: a try ends after 30 s without any byte going
    /// out, or after 60 s plus 1 s per 20 KB of the file (a 5 MB file:
    /// about 5 minutes), whichever comes first. A slow uplink that keeps
    /// sending is never cut off by a fixed limit.
    static let uploadIdleTimeout: TimeInterval = 30

    static func uploadTimeout(bytes: Int) -> TimeInterval {
        60 + TimeInterval(max(0, bytes)) / 20_480
    }

    var method: Method
    var target: Target
    var query: [QueryItem] = []
    var headers: [String: String] = [:]
    var body: Body?
    /// The total limit of one try.
    var timeout: TimeInterval = HttpRequest.jsonTimeout
    /// The longest silence of a try (no byte sent or received); nil: the
    /// total limit.
    var idleTimeout: TimeInterval?
    /// An upload's sent share of its body, 0...1, called off the main thread.
    var onProgress: (@Sendable (Double) -> Void)?

    /// The path of an API target, for tests and logs.
    var path: String {
        switch target {
        case .api(let path): return path
        case .absolute(let url): return url.path
        }
    }

    func queryValue(_ name: String) -> String? {
        query.first { $0.name == name }?.value
    }

    /// The JSON body, when there is one.
    var jsonBody: JSONValue? {
        if case .json(let value)? = body { return value }
        return nil
    }
}

/// The file part of a multipart upload.
struct MultipartFile: Sendable {
    let fieldName: String
    let fileName: String
    /// The server checks and stores this type; never leave it empty
    /// (spec A2.4: an empty type is checked as `application/octet-stream`).
    let mimeType: String
    let source: UploadSource
}
