import XCTest
@testable import Deskwoot

/// Against a real server, only when the environment names one:
/// `DESKWOOT_TEST_BASE_URL` (for example https://deskwoot.com) and
/// `DESKWOOT_TEST_WIDGET_TOKEN` (an inbox made for tests). Config, a first
/// message, poll until its row is back, and a restore from a fresh session
/// that shares the store.
@MainActor
final class LiveSmokeTests: XCTestCase {
    private func environment() throws -> (URL, String) {
        let env = ProcessInfo.processInfo.environment
        guard let base = env["DESKWOOT_TEST_BASE_URL"].flatMap(URL.init(string:)),
              let token = env["DESKWOOT_TEST_WIDGET_TOKEN"], !token.isEmpty
        else { throw XCTSkip("DESKWOOT_TEST_BASE_URL and DESKWOOT_TEST_WIDGET_TOKEN are not set") }
        return (base, token)
    }

    private func engine(base: URL, token: String, store: InMemoryVisitorStore) -> ConversationEngine {
        ConversationEngine(dependencies: .init(
            widgetToken: token,
            api: WidgetApi(http: URLSessionHttpClient(baseURL: base), widgetToken: token),
            store: store,
            cache: InMemoryDiskCache(),
            realtime: nil,
            clock: SystemSessionClock(),
            ids: RandomIdGenerator(),
            language: FixedLanguage(tag: "en"),
            random: { Double.random(in: 0..<1) }
        ))
    }

    func testFirstMessagePollAndRestore() async throws {
        let (base, token) = try environment()
        let store = InMemoryVisitorStore()
        let first = engine(base: base, token: token, store: store)
        await first.start()
        XCTAssertEqual(first.state.phase, .ready, "config loaded")

        let text = "SDK smoke test \(UUID().uuidString.prefix(8))"
        first.send(text)
        switch first.state.thread?.gate {
        case .emailCollect?:
            first.submitEmail("sdk-smoke-\(UUID().uuidString.prefix(8).lowercased())@deskwoot.dev")
        case .preChatForm(let fields)?:
            var answers: [String: String] = [:]
            for field in fields where field.required {
                answers[field.name] = field.isEmail ? "sdk-smoke@deskwoot.dev" : (field.options.first ?? "SDK smoke")
            }
            first.submitPreChat(answers)
        default:
            break
        }
        await first.waitForDeliveries()
        let conversationId = try XCTUnwrap(first.state.thread?.conversationId, "the first send created a conversation")
        XCTAssertNotNil(store.current.bearer)

        let deadline = Date().addingTimeInterval(30)
        while !(first.state.thread?.messages.contains { $0.content == text } ?? false) {
            if Date() > deadline { return XCTFail("the row did not come back") }
            first.pollNow()
            try await Task.sleep(nanoseconds: 1_000_000_000)
        }
        first.stop()

        let second = engine(base: base, token: token, store: store)
        await second.start()
        XCTAssertEqual(second.state.thread?.conversationId, conversationId, "restored with the same store")
        second.stop()
    }
}
