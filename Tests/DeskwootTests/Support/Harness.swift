import Foundation
import XCTest
@testable import Deskwoot

/// One engine wired to fakes: scripted HTTP, a hand driven clock, an in
/// memory store and cache, and fake realtime clients.
@MainActor
final class Harness {
    let http = FakeHttpClient()
    let clock = FakeClock()
    let store: InMemoryVisitorStore
    let cache: InMemoryDiskCache
    let realtime = FakeRealtimeFactory()
    let ids = SequenceIds()
    private(set) var engine: ConversationEngine

    init(
        config: JSONValue = Fixtures.config(),
        stored: StoredVisitor = .empty,
        cached: CachedSession? = nil,
        language: String? = "de-DE",
        retryPolicy: SendRetryPolicy = SendRetryPolicy(),
        sharedStore: InMemoryVisitorStore? = nil,
        pushEnvironment: (@Sendable () -> String)? = nil
    ) {
        store = sharedStore ?? InMemoryVisitorStore(stored)
        cache = InMemoryDiskCache(cached)
        engine = ConversationEngine(dependencies: .init(
            widgetToken: Fixtures.widgetToken,
            api: WidgetApi(http: http, widgetToken: Fixtures.widgetToken),
            store: store,
            cache: cache,
            realtime: realtime.factory,
            clock: clock,
            ids: ids,
            language: FixedLanguage(tag: language),
            random: { 0 },
            retryPolicy: retryPolicy
        ))
        if let pushEnvironment {
            var deps = engine.deps
            deps.pushEnvironment = pushEnvironment
            engine = ConversationEngine(dependencies: deps)
        }
        http.on(.get, "/api/widget/config", .ok(config))
        http.on(.get, "/api/widget/conversations") { request in
            request.queryValue("list") == "1" ? .ok(["conversations": []]) : .ok(["conversationId": nil])
        }
        http.on(.get, "/api/widget/messages", .ok(Fixtures.poll([])))
        http.on(.post, "/api/widget/typing", .ok(["ok": true]))
        http.on(.get, "/api/widget/realtime-token", .ok(["keyName": "k.1", "nonce": "n", "mac": "m"]))
    }

    var state: SessionState { engine.state }
    var thread: ThreadState { engine.state.thread ?? ThreadState() }

    func start() async {
        await engine.start()
        await settle()
    }

    /// A visitor the server knows, with a stored anonymous bearer.
    /// `registered`: an earlier launch sent a push registration for the
    /// stored bearer.
    static func returning(config: JSONValue = Fixtures.config(), registered: Bool = false) -> Harness {
        Harness(config: config, stored: StoredVisitor(bearer: Fixtures.bearer, pushSent: registered))
    }

    /// Answers the restore lookup with an open conversation `c1`.
    func restoreOpen(_ id: String = "c1", extra: [String: JSONValue] = [:]) {
        http.on(.get, "/api/widget/conversations") { request in
            if request.queryValue("list") == "1" { return .ok(["conversations": []]) }
            var body: [String: JSONValue] = [
                "conversationId": .string(id), "status": "OPEN", "resolvedAt": nil,
                "unreadCount": 0, "latestAgentMessage": nil,
            ]
            for (key, value) in extra { body[key] = value }
            return .ok(.object(body))
        }
    }

    // MARK: Actions that answer at once, then wait for their deliveries

    @discardableResult
    func send(_ text: String, action: SendAction? = nil, replyTo: MessageQuote? = nil) async -> SendOutcome {
        let outcome = engine.send(text, action: action, replyTo: replyTo)
        await engine.waitForDeliveries()
        return outcome
    }

    func retry(pendingUuid: String) async {
        engine.retry(pendingUuid: pendingUuid)
        await engine.waitForDeliveries()
    }

    @discardableResult
    func submitPreChat(_ values: [String: String]) async -> [String: PreChatGate.FieldError] {
        let errors = engine.submitPreChat(values)
        await engine.waitForDeliveries()
        return errors
    }

    @discardableResult
    func submitEmail(_ email: String) async -> EmailCheck {
        let check = engine.submitEmail(email)
        await engine.waitForDeliveries()
        return check
    }

    @discardableResult
    func pressButton(_ button: ChatButton) async -> SendOutcome {
        let outcome = engine.pressButton(button)
        await engine.waitForDeliveries()
        return outcome
    }

    /// The JSON body of the n-th message POST.
    func sentBody(_ index: Int = 0) -> JSONValue? {
        let sends = http.requests(.post, "/api/widget/messages")
        guard sends.indices.contains(index) else { return nil }
        return sends[index].jsonBody
    }

    var sendCount: Int { http.count(.post, "/api/widget/messages") }
    var pollCount: Int { http.count(.get, "/api/widget/messages") }
}
