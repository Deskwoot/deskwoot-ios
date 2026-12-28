import XCTest
@_spi(Internal) @testable import Deskwoot

/// The public surface: nothing runs before setup, the session and its
/// unread notifications.
@MainActor
final class FacadeTests: XCTestCase {
    private var harness: Harness!

    private var wipes = Recorder()
    private var savedWipe: (@MainActor (String?, @escaping @MainActor @Sendable ([String]) -> Void) -> Void)?

    override func setUp() async throws {
        Deskwoot.resetForTesting()
        let wipes = Recorder()
        self.wipes = wipes
        savedWipe = Deskwoot.wipeStoredVisitors
        Deskwoot.wipeStoredVisitors = { _, _ in wipes.append(1) }
        let h = Harness.returning()
        harness = h
        Deskwoot.makeSession = { _, base in
            ChatSession(baseURL: base, dependencies: h.engine.deps)
        }
    }

    override func tearDown() async throws {
        DeliveredNotifications.shade = nil
        if let savedWipe { Deskwoot.wipeStoredVisitors = savedWipe }
        Deskwoot.resetForTesting()
        Deskwoot.makeSession = { token, base in
            ChatSession.live(widgetToken: token, baseURL: base)
        }
    }

    func testNothingRunsBeforeSetup() async {
        XCTAssertNil(Deskwoot.session)
        Deskwoot.identify(DeskwootUser(identifier: "u", identifierHash: Fixtures.hash))
        Deskwoot.logout()
        XCTAssertEqual(wipes.values, [1], "a logout before setup wipes at once, for every widget token")
        XCTAssertEqual(Deskwoot.unreadCount, 0)
        await settle()
        XCTAssertTrue(harness.http.requests.isEmpty)
    }

    /// Before setup a malformed user leaves the valid one named before it:
    /// setup verifies that one.
    func testAMalformedIdentifyBeforeSetupKeepsTheValidUser() async {
        let verify = "/api/widget/identity/verify"
        harness.http.on(.post, verify, .ok(["contactIdentifier": .string(Fixtures.otherBearer), "name": "Anna", "email": nil]))
        Deskwoot.identify(DeskwootUser(identifier: "u_42", identifierHash: Fixtures.hash))
        Deskwoot.identify(DeskwootUser(identifier: "", identifierHash: Fixtures.hash))
        Deskwoot.setup(widgetToken: Fixtures.widgetToken)
        await waitUntil { Deskwoot.session?.state.identity == .verified(externalId: "u_42") }
        XCTAssertEqual(harness.http.requests(.post, verify).first?.jsonBody?["user"]?["identifier"], "u_42")
    }

    func testSetupStartsTheSessionOnceAndPostsUnreadChanges() async throws {
        let h = harness!
        h.http.on(.get, "/api/widget/conversations") { request in
            request.queryValue("list") == "1"
                ? .ok(["conversations": []])
                : .ok(["conversationId": "c1", "status": "OPEN", "unreadCount": 2])
        }
        h.http.on(.get, "/api/widget/messages", .ok(Fixtures.poll([Fixtures.agentRow("a1", at: 1), Fixtures.agentRow("a2", at: 2)])))
        let posted = Recorder()
        let observer = NotificationCenter.default.addObserver(forName: Deskwoot.unreadCountDidChange, object: nil, queue: nil) { note in
            if let count = note.userInfo?["count"] as? Int { posted.append(count) }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        Deskwoot.setup(widgetToken: Fixtures.widgetToken)
        let first = try XCTUnwrap(Deskwoot.session)
        Deskwoot.setup(widgetToken: " \(Fixtures.widgetToken) ")
        XCTAssertTrue(Deskwoot.session === first, "the same token again does nothing")
        await waitUntil { Deskwoot.unreadCount == 2 }
        await waitUntil { posted.values == [2] }
        XCTAssertEqual(Deskwoot.sdkVersion, "1.0.1")
        XCTAssertEqual(Deskwoot.baseURL.absoluteString, "https://deskwoot.com")

        Deskwoot.logout()
        await waitUntil { posted.values == [2, 0] }
    }

    func testObservationEndsWithItsToken() async {
        let session = ChatSession(baseURL: Deskwoot.baseURL, dependencies: harness.engine.deps)
        var calls = 0
        var token: SessionObservation? = session.observe { _ in calls += 1 }
        XCTAssertEqual(calls, 1, "the current state at once")
        await session.start()
        await settle()
        let afterStart = calls
        XCTAssertGreaterThan(afterStart, 1)
        XCTAssertNotNil(token)
        token = nil
        await session.refresh()
        await settle()
        XCTAssertEqual(calls, afterStart, "released: no more calls")
        session.stop()
    }

    /// Collects the counts the notification carried.
    final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [Int] = []
        func append(_ value: Int) { lock.sync { list.append(value) } }
        var values: [Int] { lock.sync { list } }
    }

    func testUserAgentNeverReadsAsACrawler() {
        let agent = UserAgent.make(version: "1.0.0", appId: "com.acme.chatbot(preview)")
        XCTAssertTrue(agent.hasPrefix("DeskwootSDK/1.0.0 ("))
        XCTAssertFalse(agent.lowercased().contains("bot"))
        XCTAssertFalse(agent.lowercased().contains("preview"))
        XCTAssertTrue(UserAgent.make(version: "1", appId: "com.acme.cubot").contains("cubot"), "the server's own exception")
    }

    func testLogRedactsSecrets() {
        let line = Log.redacted("send as \(Fixtures.bearer) to /x?accessToken=abc&v=1 id 6f1c2e0a-3b7d-4c55-9e0f-0b2a7d1e9c44")
        XCTAssertFalse(line.contains(Fixtures.bearer))
        XCTAssertFalse(line.contains("abc"))
        XCTAssertFalse(line.contains("6f1c2e0a"))
    }

    // MARK: Push (push contract)

    private func push(_ conversationId: String = "c1", widgetToken: String = Fixtures.widgetToken, visitor: String? = VisitorKey.of(Fixtures.bearer)) -> [AnyHashable: Any] {
        var object: [String: Any] = ["conversationId": conversationId, "widgetToken": widgetToken, "messageId": "m9"]
        if let visitor { object["visitor"] = visitor }
        return [
            "aps": ["alert": ["title": "Priya", "body": "Yes, we ship to Austria."], "sound": "default", "thread-id": conversationId],
            "deskwoot": object,
        ]
    }

    func testATokenGivenBeforeSetupIsUsedBySetup() async {
        let h = harness!
        h.restoreOpen()
        h.http.on(.post, "/api/widget/push/devices", .ok(["ok": true]))
        Deskwoot.setPushToken(Data([0xAB, 0x01] + Array(repeating: 0, count: 30)))
        XCTAssertTrue(h.http.requests.isEmpty, "nothing before setup")
        Deskwoot.setup(widgetToken: Fixtures.widgetToken)
        await waitUntil { h.http.count(.post, "/api/widget/push/devices") == 1 }
        XCTAssertEqual(h.http.requests(.post, "/api/widget/push/devices").first?.jsonBody?["token"], .string("ab01" + String(repeating: "00", count: 30)))
    }

    func testOnlyThisInboxsPushesAreDeskwoots() async {
        // Without setup (a notification service extension) only the shape counts.
        XCTAssertTrue(Deskwoot.isDeskwootNotification(push()), "the deskwoot object before setup")
        XCTAssertFalse(Deskwoot.isDeskwootNotification(["aps": ["alert": "Your order shipped"]]), "the app's own push before setup")
        harness.restoreOpen()
        Deskwoot.setup(widgetToken: Fixtures.widgetToken)
        await waitUntil { Deskwoot.session?.state.phase == .ready }
        XCTAssertTrue(Deskwoot.isDeskwootNotification(push()))
        XCTAssertFalse(Deskwoot.isDeskwootNotification(push(widgetToken: "mkt_widget_other")), "another widget token is ignored")
        XCTAssertFalse(Deskwoot.isDeskwootNotification(["aps": ["alert": "Your order shipped"]]), "the app's own push")
        XCTAssertNil(Deskwoot.presentationOptions(userInfo: push(widgetToken: "mkt_widget_other")))
        XCTAssertNil(Deskwoot.presentationOptions(userInfo: ["aps": ["alert": "Your order shipped"]]))
    }

    /// A notification service extension runs off the main thread and never
    /// calls setup: the check is callable from any thread and reads only the
    /// payload's shape.
    func testThePayloadCheckRunsOffTheMainThread() async {
        let answers = await Task.detached { checkPayloadsOffTheMainThread() }.value
        XCTAssertFalse(answers.onMain, "the call ran off the main thread")
        XCTAssertTrue(answers.ours)
        XCTAssertFalse(answers.other)
    }

    func testNoBannerWhileThatConversationIsOnScreen() async throws {
        harness.restoreOpen()
        Deskwoot.setup(widgetToken: Fixtures.widgetToken)
        await waitUntil { Deskwoot.session?.state.thread?.conversationId == "c1" }
        let session = try XCTUnwrap(Deskwoot.session)
        XCTAssertEqual(Deskwoot.presentationOptions(userInfo: push())?.contains(.banner), true, "the thread is not on screen")
        session.setVisible(threadOnScreen: true)
        XCTAssertEqual(Deskwoot.presentationOptions(userInfo: push()), [], "no banner for the conversation on screen")
        XCTAssertEqual(Deskwoot.presentationOptions(userInfo: push("c2"))?.contains(.banner), true, "another conversation still gets its banner")
    }

    // MARK: Whose a push is and the shade

    /// A push for a visitor this device forgot (another key, or none) shows
    /// nothing in front, and the forgotten visitor's pending removal goes
    /// at once.
    func testAPushForAForgottenVisitorShowsNothingAndSendsItsRemoval() async {
        let remove = "/api/widget/push/devices/remove"
        let h = harness!
        h.restoreOpen()
        h.http.on(.post, "/api/widget/push/devices", .ok(["ok": true]))
        h.http.on(.post, remove, .offline)
        h.store.recordRemoval("bearer_of_ben")
        Deskwoot.setPushToken(Data(repeating: 0xAB, count: 32))
        Deskwoot.setup(widgetToken: Fixtures.widgetToken)
        await waitUntil { Deskwoot.session?.state.phase == .ready }
        await waitUntil { h.http.count(.post, remove) >= 1 }
        await settle()
        let tries = h.http.count(.post, remove)
        XCTAssertEqual(Deskwoot.presentationOptions(userInfo: push())?.contains(.banner), true, "this visitor's reply")
        XCTAssertEqual(Deskwoot.presentationOptions(userInfo: push(visitor: nil)), [], "no key: a visitor this device forgot")
        XCTAssertTrue(Deskwoot.isDeskwootNotification(push(visitor: nil)), "still Deskwoot's, not the app's")
        h.http.on(.post, remove, .ok(["ok": true]))
        XCTAssertEqual(Deskwoot.presentationOptions(userInfo: push(visitor: VisitorKey.of("bearer_of_ben"))), [])
        await waitUntil { h.http.count(.post, remove) == tries + 1 }
        XCTAssertEqual(h.http.requests(.post, remove).last?.jsonBody?["contactIdentifier"], "bearer_of_ben")
        await waitUntil { h.store.removalList.isEmpty }
    }

    /// With the app's push token known before `setup`, the removal records
    /// of every widget token go out at setup, each with its own token.
    func testSetupSendsTheRemovalRecordsOfEveryWidgetToken() async {
        let remove = "/api/widget/push/devices/remove"
        let store = InMemoryVisitorStore(otherTokens: ["wt_earlier": ["wb_earlier"]])
        let h = Harness(sharedStore: store)
        h.http.on(.post, remove, .ok(["ok": true]))
        Deskwoot.makeSession = { _, base in ChatSession(baseURL: base, dependencies: h.engine.deps) }
        Deskwoot.setPushToken(Data(repeating: 0xAB, count: 32))
        Deskwoot.setup(widgetToken: Fixtures.widgetToken)
        await waitUntil { h.http.count(.post, remove) == 1 }
        XCTAssertEqual(h.http.requests(.post, remove).first?.jsonBody?["widgetToken"], "wt_earlier")
        XCTAssertEqual(h.http.requests(.post, remove).first?.jsonBody?["contactIdentifier"], "wb_earlier")
        await waitUntil { store.otherTokens.isEmpty }
    }

    /// Every end of a visitor removes this inbox's delivered notifications,
    /// and a conversation on screen removes its own. A logout also ends the
    /// visitors stored for the app's other inboxes, and their delivered
    /// notifications go with them; those of an inbox with no visitor stored
    /// are not touched.
    func testDeliveredNotificationsFollowTheVisitorAndTheReading() async throws {
        let shade = FakeShade([
            DeliveredPush(id: "n1", push: try XCTUnwrap(PushPayload(userInfo: push("c1")))),
            DeliveredPush(id: "n2", push: try XCTUnwrap(PushPayload(userInfo: push("c2")))),
            DeliveredPush(id: "n3", push: try XCTUnwrap(PushPayload(userInfo: push("c1", widgetToken: "mkt_widget_other")))),
            DeliveredPush(id: "n4", push: try XCTUnwrap(PushPayload(userInfo: push("c1", widgetToken: "mkt_widget_unknown")))),
        ])
        DeliveredNotifications.shade = shade
        // The other inbox has a visitor stored on this device.
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dw-facade-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let secrets = StoreTests.FakeSecrets()
        KeychainVisitorStore(widgetToken: "mkt_widget_other", secrets: secrets, directory: directory).save(StoredVisitor(bearer: "wb_other"))
        Deskwoot.wipeStoredVisitors = { except, wiped in
            KeychainVisitorStore.wipeEveryToken(secrets: secrets, directory: directory, cacheDirectory: directory, except: except) { tokens in
                Task { @MainActor in wiped(tokens) }
            }
        }
        harness.restoreOpen()
        Deskwoot.setup(widgetToken: Fixtures.widgetToken)
        await waitUntil { Deskwoot.session?.state.thread?.conversationId == "c1" }
        let session = try XCTUnwrap(Deskwoot.session)
        XCTAssertEqual(shade.removed, [], "nothing while no conversation is on screen")
        session.setVisible(threadOnScreen: true)
        await waitUntil { shade.removed == ["n1"] }
        Deskwoot.logout()
        await waitUntil { shade.removed.sorted() == ["n1", "n2", "n3"] }
        XCTAssertEqual(shade.remaining, ["n4"], "an inbox without a stored visitor keeps its notification")
    }
}

/// Delivered notifications in memory.
private final class FakeShade: NotificationShade, @unchecked Sendable {
    private let lock = NSLock()
    private var delivered: [DeliveredPush]
    private var removedIds: [String] = []

    init(_ delivered: [DeliveredPush]) {
        self.delivered = delivered
    }

    var removed: [String] { lock.sync { removedIds } }
    var remaining: [String] { lock.sync { delivered.map(\.id) } }

    func deliveredPushes(_ completion: @escaping @Sendable ([DeliveredPush]) -> Void) {
        let list = lock.sync { delivered }
        DispatchQueue.global().async { completion(list) }
    }

    func remove(ids: [String]) {
        lock.sync {
            removedIds += ids
            delivered.removeAll { ids.contains($0.id) }
        }
    }
}

/// What a notification service extension does: a synchronous check on its
/// own thread, with no setup.
private func checkPayloadsOffTheMainThread() -> (onMain: Bool, ours: Bool, other: Bool) {
    let ours: [AnyHashable: Any] = ["aps": ["alert": "Hi"], "deskwoot": ["conversationId": "c1", "widgetToken": "wt_x", "messageId": "m9"]]
    let other: [AnyHashable: Any] = ["aps": ["alert": "Your order shipped"]]
    return (Thread.isMainThread, Deskwoot.isDeskwootNotification(ours), Deskwoot.isDeskwootNotification(other))
}
