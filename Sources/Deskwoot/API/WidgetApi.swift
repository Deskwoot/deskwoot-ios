import Foundation

/// Typed calls for every widget API endpoint the SDK uses (spec 1.0).
///
/// No call carries a login: `widgetToken` names the inbox and the visitor's
/// bearer (`contactIdentifier`) names the contact. The bearer is a
/// password; it travels only in these requests and is never logged. A GET
/// sends it in the `X-Deskwoot-Contact` header, never in the URL, so URL
/// recording tools of the host app (network loggers, crash reporters,
/// proxies) never store it. POST bodies carry it as
/// they always did.
struct WidgetApi: Sendable {
    /// The header a GET sends the bearer in.
    static let contactHeader = "X-Deskwoot-Contact"

    let http: HttpClient
    let widgetToken: String
    /// On, the bearer of a GET goes in
    /// `contactHeader`; off, back in the `contactIdentifier` query value
    /// (only for a server without the header).
    var bearerInHeader = true

    // MARK: Config and identity

    /// `GET /api/widget/config`; `locale` is the raw page language (spec L2).
    /// Only an answer with the fields every config has (the business's
    /// name, the brand color, the widget language) counts; anything else
    /// is no answer and never replaces a config that works.
    func config(locale: String?, fresh: Bool = false) async -> ApiResult<WidgetConfig> {
        var query = [item("widgetToken", widgetToken)]
        if let locale, !locale.isEmpty { query.append(item("locale", locale)) }
        if fresh { query.append(item("fresh", UUID().uuidString.lowercased())) }
        return await call(.get, "/api/widget/config", query: query).read { WidgetConfig.isComplete($0) ? WidgetConfig(json: $0) : nil }
    }

    /// `POST /api/widget/identity/verify` (spec 1.6, 2.4). An answer
    /// without a bearer is no answer, never a refusal.
    func verify(user: JSONValue) async -> ApiResult<VerifyResult> {
        await call(.post, "/api/widget/identity/verify", body: ["widgetToken": .string(widgetToken), "user": user])
            .read(VerifyResult.init(json:))
    }

    // MARK: Conversations

    /// `GET /api/widget/conversations` (spec 1.2).
    func restore(bearer: String, lastReadAt: Date?) async -> ApiResult<RestoreResult> {
        var query = [item("widgetToken", widgetToken)]
        if let lastReadAt { query.append(item("lastReadAt", ISODate.format(lastReadAt))) }
        return await get("/api/widget/conversations", as: bearer, query: query).read(RestoreResult.init(json:))
    }

    /// `GET /api/widget/conversations?list=1` (spec 1.3).
    func conversationList(bearer: String) async -> ApiResult<ConversationListResult> {
        let query = [item("widgetToken", widgetToken), item("list", "1")]
        return await get("/api/widget/conversations", as: bearer, query: query).read(ConversationListResult.init(json:))
    }

    /// `GET /api/widget/messages` (spec 1.5). `seen`: the visitor has this
    /// thread on screen right now (spec 5.6).
    func poll(bearer: String, conversationId: String, seen: Bool) async -> ApiResult<PollResult> {
        let query = [
            item("widgetToken", widgetToken),
            item("conversationId", conversationId),
            item("seen", seen ? "1" : "0"),
        ]
        return await get("/api/widget/messages", as: bearer, query: query)
            .read { PollResult(json: $0, conversationId: conversationId) }
    }

    /// One try of `POST /api/widget/messages` (spec 1.4). `uuid` is the
    /// `Idempotency-Key` and `client_assigned_uuid` of every try. A 2xx
    /// without the stored message and the bearer is no answer, and retried.
    func sendMessage(body: [String: JSONValue], uuid: String, timeout: TimeInterval) async -> HttpResult {
        var fields = body
        fields["widgetToken"] = .string(widgetToken)
        fields["client_assigned_uuid"] = .string(uuid)
        let request = HttpRequest(
            method: .post,
            target: .api("/api/widget/messages"),
            headers: ["Idempotency-Key": uuid],
            body: .json(.object(fields)),
            timeout: timeout
        )
        let result = await http.send(request)
        if case .success(let response) = result, SendMessageResult(json: response.body) == nil {
            return .networkFailure(.invalidResponse)
        }
        return result
    }

    /// `POST /api/widget/attachments` (spec A1.1). `bytes`: the file's
    /// size, which sets the try's total limit.
    func upload(
        bearer: String, conversationId: String, fileName: String, mimeType: String, source: UploadSource,
        bytes: Int, progress: (@Sendable (Double) -> Void)? = nil
    ) async -> ApiResult<UploadResult> {
        var request = HttpRequest(
            method: .post,
            target: .api("/api/widget/attachments"),
            body: .multipart(
                fields: [
                    .init(name: "widgetToken", value: widgetToken),
                    .init(name: "contactIdentifier", value: bearer),
                    .init(name: "conversationId", value: conversationId),
                ],
                file: MultipartFile(fieldName: "file", fileName: fileName, mimeType: mimeType, source: source)
            ),
            timeout: HttpRequest.uploadTimeout(bytes: bytes)
        )
        request.idleTimeout = HttpRequest.uploadIdleTimeout
        request.onProgress = progress
        return await Self.typed(http.send(request)).read(UploadResult.init(json:))
    }

    /// `POST /api/widget/typing`; fire and forget (spec A1.3).
    @discardableResult
    func typing(bearer: String, conversationId: String, isTyping: Bool) async -> ApiResult<JSONValue> {
        await call(.post, "/api/widget/typing", body: [
            "widgetToken": .string(widgetToken),
            "conversationId": .string(conversationId),
            "contactIdentifier": .string(bearer),
            "isTyping": .bool(isTyping),
        ])
    }

    /// `GET /api/widget/realtime-token`: an Ably TokenRequest for the
    /// conversation's channel, subscribe only (spec 1.7).
    func realtimeToken(bearer: String, conversationId: String) async -> ApiResult<JSONValue> {
        let query = [
            item("widgetToken", widgetToken),
            item("conversationId", conversationId),
        ]
        return await get("/api/widget/realtime-token", as: bearer, query: query)
            .read { $0.kept(if: $0["keyName"]?.text != nil || $0["token"]?.text != nil) }
    }

    // MARK: After the chat

    /// `POST /api/widget/conversations/{id}/end` (spec A1.6).
    func end(bearer: String, conversationId: String) async -> ApiResult<JSONValue> {
        await call(.post, "/api/widget/conversations/\(pathPart(conversationId))/end", body: [
            "widgetToken": .string(widgetToken),
            "contactIdentifier": .string(bearer),
        ]).read { $0.kept(if: $0["ok"]?.isTrue == true) }
    }

    /// `POST /api/widget/conversations/{id}/resolved` (spec A1.7).
    func resolved(bearer: String, conversationId: String) async -> ApiResult<ResolvedResult> {
        await call(.post, "/api/widget/conversations/\(pathPart(conversationId))/resolved", body: [
            "widgetToken": .string(widgetToken),
            "contactIdentifier": .string(bearer),
        ]).read(ResolvedResult.init(json:))
    }

    /// `POST /api/widget/csat`; no widget token on this route (spec A1.9).
    func csat(bearer: String, conversationId: String, rating: Int, feedback: String) async -> ApiResult<JSONValue> {
        await call(.post, "/api/widget/csat", body: [
            "conversationId": .string(conversationId),
            "contactIdentifier": .string(bearer),
            "rating": .number(Double(rating)),
            "feedback": .string(feedback),
        ]).read { $0.kept(if: $0["id"]?.text != nil) }
    }

    /// `POST /api/widget/transcript` (spec A1.10).
    func transcript(bearer: String, conversationId: String, email: String?) async -> ApiResult<JSONValue> {
        var body: [String: JSONValue] = [
            "widgetToken": .string(widgetToken),
            "conversationId": .string(conversationId),
            "contactIdentifier": .string(bearer),
        ]
        if let email { body["email"] = .string(email) }
        return await call(.post, "/api/widget/transcript", body: body)
            .read { $0.kept(if: $0["success"]?.isTrue == true) }
    }

    /// `POST /api/widget/heartbeat` for an app: the chat runs
    /// in this app. Fire and forget; it names no visitor. `debug`: a debug
    /// build, which the server drops.
    @discardableResult
    func heartbeat(platform: String, appId: String, sdkVersion: String, debug: Bool) async -> ApiResult<JSONValue> {
        await call(.post, "/api/widget/heartbeat", body: [
            "widgetToken": .string(widgetToken),
            "status": "loaded",
            "app": ["platform": .string(platform), "id": .string(appId), "sdk": .string(sdkVersion), "debug": .bool(debug)],
        ])
    }

    // MARK: Push devices

    /// `POST /api/widget/push/devices` (push contract): this phone takes the
    /// visitor's replies as pushes. 200 also for an unknown widget or bearer
    /// (nothing is stored then).
    func registerPushDevice(bearer: String, token: String, appId: String, environment: String, locale: String?) async -> ApiResult<JSONValue> {
        var body: [String: JSONValue] = [
            "widgetToken": .string(widgetToken),
            "contactIdentifier": .string(bearer),
            "platform": "ios",
            "token": .string(token),
            "appId": .string(appId),
            "environment": .string(environment),
        ]
        if let locale, !locale.isEmpty { body["locale"] = .string(locale) }
        return await call(.post, "/api/widget/push/devices", body: body)
    }

    /// `POST /api/widget/push/devices/remove`: before a logout forgets the
    /// bearer, the phone stops taking that visitor's pushes. Always 200.
    func removePushDevice(bearer: String, token: String) async -> ApiResult<JSONValue> {
        await call(.post, "/api/widget/push/devices/remove", body: [
            "widgetToken": .string(widgetToken),
            "contactIdentifier": .string(bearer),
            "token": .string(token),
        ])
    }

    // MARK: Help center

    /// `GET /api/widget/articles` in one of its 4 modes (spec H4).
    func articles(locale: String?, portalSlug: String?, extra: [HttpRequest.QueryItem]) async -> ApiResult<JSONValue> {
        var query = [item("widgetToken", widgetToken)]
        if let locale, !locale.isEmpty { query.append(item("locale", locale)) }
        if let portalSlug, !portalSlug.isEmpty { query.append(item("portalSlug", portalSlug)) }
        return await call(.get, "/api/widget/articles", query: query + extra)
            .read { $0.asObject }
    }

    /// `POST /api/widget/articles/feedback`: 204 on success (spec H9).
    func articleFeedback(slug: String, helpful: Bool, bearer: String?) async -> ApiResult<JSONValue> {
        var body: [String: JSONValue] = [
            "widgetToken": .string(widgetToken),
            "articleSlug": .string(slug),
            "value": .string(helpful ? "HELPFUL" : "NOT_HELPFUL"),
        ]
        if let bearer { body["contactIdentifier"] = .string(bearer) }
        return await call(.post, "/api/widget/articles/feedback", body: body)
    }

    // MARK: Plumbing

    /// A GET on behalf of the visitor: the bearer goes in the header.
    private func get(_ path: String, as bearer: String, query: [HttpRequest.QueryItem]) async -> ApiResult<JSONValue> {
        if bearerInHeader {
            return await call(.get, path, query: query, headers: [Self.contactHeader: bearer])
        }
        return await call(.get, path, query: query + [item("contactIdentifier", bearer)])
    }

    private func call(
        _ method: HttpRequest.Method,
        _ path: String,
        query: [HttpRequest.QueryItem] = [],
        headers: [String: String] = [:],
        body: [String: JSONValue]? = nil
    ) async -> ApiResult<JSONValue> {
        let request = HttpRequest(
            method: method,
            target: .api(path),
            query: query,
            headers: headers,
            body: body.map { .json(.object($0)) }
        )
        return await Self.typed(http.send(request))
    }

    static func typed(_ result: HttpResult) -> ApiResult<JSONValue> {
        switch result {
        case .success(let response): return .success(response.body)
        case .failure(let error): return .failure(error)
        case .networkFailure(let failure): return .networkFailure(failure)
        }
    }

    private func item(_ name: String, _ value: String) -> HttpRequest.QueryItem {
        .init(name: name, value: value)
    }

    /// A conversation id as one path segment.
    private func pathPart(_ id: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return id.addingPercentEncoding(withAllowedCharacters: allowed) ?? id
    }
}
