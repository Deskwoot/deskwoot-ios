import Foundation

/// A refusal of the widget API: an HTTP answer outside 2xx.
///
/// The SDK branches on `status` plus the machine `code`, never on the
/// English `message` (spec A0.7, 14.1.20); `message` is for logs only.
struct ApiError: Error, Sendable, Equatable {
    let status: Int
    /// The stable machine code (`conversation_closed`, `file_too_large`, ...),
    /// when the route sends one.
    let code: String?
    /// The server's English `error` text. Never shown to a visitor.
    let message: String?
    /// Seconds from the `Retry-After` header.
    let retryAfter: TimeInterval?
    /// The pre chat form fields the server still needs (spec 1.4 step 4).
    let missingFields: [String]?
    /// The transcript route asks for an address (spec A1.10 step 7).
    let needsEmail: Bool
    /// The body was the API's JSON envelope (not a proxy's or a firewall's
    /// HTML page): only such an answer can be a refusal of the identity.
    let hasJSONBody: Bool

    init(
        status: Int,
        code: String? = nil,
        message: String? = nil,
        retryAfter: TimeInterval? = nil,
        missingFields: [String]? = nil,
        needsEmail: Bool = false,
        hasJSONBody: Bool = true
    ) {
        self.status = status
        self.code = code
        self.message = message
        self.retryAfter = retryAfter
        self.missingFields = missingFields
        self.needsEmail = needsEmail
        self.hasJSONBody = hasJSONBody
    }

    /// Reads the error envelope `{ error, code?, missingFields?, needsEmail? }`.
    init(status: Int, body: JSONValue?, retryAfter: TimeInterval?) {
        let fields = body?["missingFields"]?.arrayValue?.compactMap(\.stringValue)
        self.init(
            status: status,
            code: body?["code"]?.text,
            message: body?["error"]?.stringValue,
            retryAfter: retryAfter,
            missingFields: fields,
            needsEmail: body?["needsEmail"]?.isTrue ?? false,
            hasJSONBody: body?.objectValue != nil
        )
    }

    /// 403 + `conversation_closed`: the team closed the chat for this
    /// visitor. A 409 with the same code (uploads) only ends one resolved
    /// conversation and is not this (spec C2.13, 14.2.1).
    var isConversationClosed: Bool { status == 403 && code == "conversation_closed" }
}

/// A request that got no HTTP answer at all.
enum NetworkFailure: Error, Sendable, Equatable {
    case offline
    case timeout
    case cancelled
    /// An answer that is not the widget API's: a 2xx without the JSON its
    /// route sends (a captive portal's page), or a redirect. Treated like
    /// no answer: a send retries, nothing is read from it.
    case invalidResponse
    case other
}

/// The typed outcome of one widget API call: the decoded value, a refusal
/// with status and code, or no answer.
enum ApiResult<Value: Sendable>: Sendable {
    case success(Value)
    case failure(ApiError)
    case networkFailure(NetworkFailure)

    var value: Value? {
        if case .success(let value) = self { return value }
        return nil
    }

    var error: ApiError? {
        if case .failure(let error) = self { return error }
        return nil
    }

    /// Reads a success with `read`; a body without what the route promises
    /// (nil) is no answer, `.invalidResponse`.
    func read<Other: Sendable>(_ read: (Value) -> Other?) -> ApiResult<Other> {
        switch self {
        case .success(let value):
            guard let other = read(value) else { return .networkFailure(.invalidResponse) }
            return .success(other)
        case .failure(let error): return .failure(error)
        case .networkFailure(let failure): return .networkFailure(failure)
        }
    }

    func map<Other: Sendable>(_ transform: (Value) -> Other) -> ApiResult<Other> {
        switch self {
        case .success(let value): return .success(transform(value))
        case .failure(let error): return .failure(error)
        case .networkFailure(let failure): return .networkFailure(failure)
        }
    }
}
