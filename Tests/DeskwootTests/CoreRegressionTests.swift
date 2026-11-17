import XCTest
@_spi(Internal) @testable import Deskwoot

/// Scenarios at the edges of the core, each asserting the right outcome: a
/// logout against an identify on its way, answers that are not what their
/// route promises, writes whose answers come late, stale answers, the
/// identity's refusal rules, call order before setup, time, deadlines,
/// secrets and the store's files.
@MainActor
final class CoreRegressionTests: XCTestCase {
    private let anna = DeskwootUser(identifier: "u_42", identifierHash: Fixtures.hash)

    /// The facade's wipe of every stored widget token, as the app has it.
    private static let diskWipe = Deskwoot.wipeStoredVisitors

    override func setUp() async throws {
        // No test here touches the Keychain and files of the machine; the
        // app's wipe is kept first, for the tear down.
        _ = Self.diskWipe
        Deskwoot.wipeStoredVisitors = { _, _ in }
    }

    override func tearDown() async throws {
        Deskwoot.resetForTesting()
        Deskwoot.makeSession = { token, base in ChatSession.live(widgetToken: token, baseURL: base) }
        Deskwoot.wipeStoredVisitors = Self.diskWipe
    }

    /// The harness's store and cache stand for the disk a logout before
    /// setup wipes at once.
    private func wipesTheDisk(of h: Harness) {
        Deskwoot.wipeStoredVisitors = { except, _ in
            guard except != Fixtures.widgetToken else { return }
            h.store.clear()
            h.cache.clear()
        }
    }

    // MARK: A logout is never overtaken by an earlier identify

    func testFacadeLogoutRightAfterIdentifyWins() async {
        Deskwoot.resetForTesting()
        let h = Harness()
        h.http.on(.post, "/api/widget/identity/verify", .ok(["contactIdentifier": .string(Fixtures.bearer)]))
        Deskwoot.makeSession = { _, base in ChatSession(baseURL: base, dependencies: h.engine.deps) }
        Deskwoot.setup(widgetToken: Fixtures.widgetToken)
        await waitUntil { Deskwoot.session?.state.phase == .ready }
        Deskwoot.identify(anna)
        Deskwoot.logout()
        await settle()
        XCTAssertEqual(Deskwoot.session?.state.identity, .anonymousNew)
        XCTAssertEqual(h.http.count(.post, "/api/widget/identity/verify"), 0, "the identify stopped before its verify")
        XCTAssertEqual(h.store.current, .empty)
    }

    func testLogoutWhileIdentifyReadsTheDiskWins() async {
        let h = Harness()
        h.http.on(.post, "/api/widget/identity/verify", .ok(["contactIdentifier": .string(Fixtures.bearer)]))
        let ticket = h.engine.issueIdentityCommand()
        let identifying = Task { await h.engine.identify(self.anna, ticket: ticket) }
        await Task.yield()
        h.engine.logout()
        await identifying.value
        XCTAssertEqual(h.state.identity, .anonymousNew)
        XCTAssertNil(h.store.current.bearer)
    }

    func testLogoutDuringTheFirstVerifyWins() async {
        let h = Harness()
        let gate = Gate()
        h.http.on(.post, "/api/widget/identity/verify") { _ in
            await gate.wait()
            return .ok(["contactIdentifier": .string(Fixtures.bearer)])
        }
        await h.start()
        let identifying = Task { await h.engine.identify(self.anna) }
        await waitUntil { h.http.count(.post, "/api/widget/identity/verify") == 1 }
        h.engine.logout()
        XCTAssertNil(h.engine.verifyTask, "logout cancels the first verify")
        gate.open()
        await identifying.value
        XCTAssertEqual(h.state.identity, .anonymousNew)
        XCTAssertNil(h.store.current.bearer)
    }

    func testLogoutCancelsAnUploadInFlight() async {
        let h = Harness.returning()
        h.restoreOpen()
        let gate = Gate()
        h.http.on(.post, "/api/widget/attachments") { _ in
            await gate.wait()
            return .ok(["messageId": "f1", "conversationId": "c1"])
        }
        await h.start()
        let uploading = Task { await h.engine.upload(.data(Data([1])), fileName: "a.png", mimeType: "image/png") }
        await waitUntil { h.http.count(.post, "/api/widget/attachments") == 1 }
        h.engine.logout()
        XCTAssertTrue(h.engine.uploadTasks.isEmpty)
        gate.open()
        let result = await uploading.value
        XCTAssertEqual(result, .failed)
        XCTAssertTrue(h.thread.uploads.isEmpty)
        XCTAssertNil(h.thread.conversationId)
    }

    // MARK: A 2xx without the route's JSON is no answer

    func testGarbageSendAnswerIsRetriedNotSent() async throws {
        let fields: JSONValue = ["fields": [["name": "email", "type": "email", "required": true]]]
        let h = Harness(config: Fixtures.config(["preChatFormEnabled": true, "preChatFormFields": fields]))
        h.http.on(.post, "/api/widget/messages", .ok(.null))
        await h.start()
        let sending = Task { () -> Void in await h.send("Hello") }
        await waitUntil { !h.thread.heldMessages.isEmpty }
        let answering = Task { () -> Void in await h.submitPreChat(["email": "anna@acme.org"]) }
        await waitUntil { h.sendCount == 1 }
        XCTAssertEqual(h.thread.pending.first?.state, .sending, "not shown as sent")
        await h.clock.advance(by: 1)
        XCTAssertEqual(h.sendCount, 2, "retried like no answer")
        for _ in 0..<10 { await h.clock.advance(by: 15) }
        _ = await sending.value
        _ = await answering.value
        XCTAssertEqual(h.thread.pending.first?.state, .failed)
        XCTAssertEqual(h.thread.pending.first?.error, .notSent)
        XCTAssertFalse(h.engine.contactExists)
        XCTAssertNotNil(h.engine.collectedValues, "the gate's answers are kept for the next try")
        XCTAssertNil(h.store.current.bearer)
    }

    func testGarbageVerifyAnswerKeepsTheStoredUser() async {
        let h = Harness(stored: StoredVisitor(bearer: Fixtures.bearer, verifiedExternalId: "u_42", lastConversationId: "c1"))
        h.restoreOpen()
        h.http.on(.post, "/api/widget/identity/verify", .ok(.null))
        await h.start()
        await h.engine.identify(anna)
        XCTAssertEqual(h.state.identity, .verified(externalId: "u_42"), "a portal page is no refusal")
        XCTAssertEqual(h.store.current.bearer, Fixtures.bearer)
        XCTAssertNotNil(h.engine.reverifyUser, "verified again later")
    }

    func testGarbageConfigKeepsTheRealOne() async {
        let h = Harness()
        await h.start()
        h.http.on(.get, "/api/widget/config", .ok(.null))
        await h.engine.refresh()
        XCTAssertEqual(h.state.config?.businessName, "Acme")
        XCTAssertEqual(h.state.config?.featureFilePicker, true)
    }

    func testGarbageRestoreKeepsTheCachedThread() async {
        let cached = CachedSession(
            widgetToken: Fixtures.widgetToken, verifiedExternalId: nil, config: Fixtures.config(), conversations: [],
            thread: .init(conversationId: "c1", status: "OPEN", resolved: false, continuesAfterResolve: false,
                          messages: [Fixtures.agentRow("a1")], segments: [])
        )
        let h = Harness(stored: StoredVisitor(bearer: Fixtures.bearer, lastConversationId: "c1"), cached: cached)
        h.http.on(.get, "/api/widget/conversations") { request in
            request.queryValue("list") == "1" ? .ok(["conversations": []]) : .ok(["unexpected": true])
        }
        await h.start()
        XCTAssertEqual(h.thread.conversationId, "c1", "never read as no conversation")
        XCTAssertEqual(h.store.current.lastConversationId, "c1")
    }

    func testGarbageWriteAnswersAreNotDone() async {
        let h = Harness.returning()
        h.restoreOpen()
        h.http.on(.post, "/api/widget/attachments", .ok(["error": "portal"]))
        h.http.on(.post, "/api/widget/conversations/c1/end", .ok(["portal": true]))
        await h.start()
        let upload = await h.engine.upload(.data(Data([1])), fileName: "a.png", mimeType: "image/png")
        XCTAssertEqual(upload, .failed)
        let ended = await h.engine.endConversation()
        XCTAssertFalse(ended)
        XCTAssertFalse(h.thread.resolved)
    }

    func testHttpClientReadsOnlyJSONObjectsAsSuccess() async throws {
        let base = try XCTUnwrap(URL(string: "https://stub.deskwoot.test"))
        let client = URLSessionHttpClient(baseURL: base, userAgent: "test", configuration: StubURLProtocol.configuration())
        func answer(_ status: Int, _ body: String, headers: [String: String] = [:]) async -> HttpResult {
            StubURLProtocol.answer { _, _ in .init(status: status, headers: headers, chunks: [Data(body.utf8)]) }
            return await client.send(HttpRequest(method: .get, target: .api("/api/widget/config")))
        }
        guard case .success(let ok) = await answer(200, #"{"a":1}"#) else { return XCTFail("a JSON object is success") }
        XCTAssertEqual(ok.body, ["a": 1])
        guard case .networkFailure(.invalidResponse) = await answer(200, "<html>portal</html>") else { return XCTFail("HTML") }
        guard case .networkFailure(.invalidResponse) = await answer(200, "[1,2]") else { return XCTFail("not an object") }
        guard case .networkFailure(.invalidResponse) = await answer(302, "", headers: ["Location": "https://portal"]) else { return XCTFail("redirect") }
        guard case .success(let empty) = await answer(204, "") else { return XCTFail("204 needs no body") }
        XCTAssertEqual(empty.body, .null)
        guard case .failure(let error) = await answer(429, #"{"error":"slow down","code":"rate_limited"}"#, headers: ["Retry-After": "7"]) else {
            return XCTFail("a refusal")
        }
        XCTAssertEqual(error, ApiError(status: 429, code: "rate_limited", message: "slow down", retryAfter: 7))
        guard case .failure(let html) = await answer(502, "<html>bad gateway</html>") else { return XCTFail("a 5xx page") }
        XCTAssertEqual(html.status, 502)
    }

    func testRedirectsAreRefused() async throws {
        let refuser = RedirectRefuser()
        let url = try XCTUnwrap(URL(string: "https://stub.deskwoot.test/api/widget/messages"))
        let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil, headerFields: ["Location": "https://portal"]))
        let task = URLSession.shared.dataTask(with: url)
        let followed = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            refuser.urlSession(URLSession.shared, task: task, willPerformHTTPRedirection: response, newRequest: URLRequest(url: url)) { next in
                continuation.resume(returning: next != nil)
            }
        }
        XCTAssertFalse(followed)
    }

    // MARK: Deep nesting never reaches the recursive decoder

    func testDeepNestingIsRefusedWithoutCrashing() async {
        for depth in [10, 64, 65, 400, 100_000] {
            let text = String(repeating: "[", count: depth) + String(repeating: "]", count: depth)
            let data = Data(text.utf8)
            let done = expectation(description: "depth \(depth)")
            let box = ParseBox()
            let thread = Thread {
                box.parsed = JSONValue.parse(data) != nil
                done.fulfill()
            }
            thread.stackSize = 512 * 1024
            thread.start()
            await fulfillment(of: [done], timeout: 10)
            XCTAssertEqual(box.parsed, depth <= JSONValue.maxDepth, "depth \(depth)")
        }
        XCTAssertEqual(JSONValue.nestingDepth(of: Data(#"{"a":"[[[[{{{{\"]]]","b":[{"c":[]}]}"#.utf8)), 4, "brackets in strings do not count")
    }

    final class ParseBox: @unchecked Sendable { var parsed = false }

    // MARK: An empty poll answer changes nothing

    func testEmptyPollAnswerChangesNothing() async throws {
        let h = Harness.returning()
        h.restoreOpen()
        h.http.on(.get, "/api/widget/messages", .ok(Fixtures.poll(
            [Fixtures.agentRow("m1")],
            extra: ["queue": ["position": 2], "waiting": true, "hasAgentReply": true]
        )))
        await h.start()
        await waitUntil { h.thread.queuePosition == 2 }
        let empty = try XCTUnwrap(PollResult(json: ["messages": [], "queue": nil, "waiting": false, "hasAgentReply": false], conversationId: "c1"))
        h.engine.apply(empty, requestedAt: h.clock.uptime() + 60)
        XCTAssertEqual(h.thread.queuePosition, 2, "the queue place stays")
        XCTAssertTrue(h.thread.waitingForTeam)
        XCTAssertTrue(h.thread.hasAgentReply)
        XCTAssertEqual(h.thread.messages.map(\.id), ["m1"])

        let client = try XCTUnwrap(h.realtime.live)
        client.emit("conversation:closed", ["conversationId": "c1"])
        XCTAssertTrue(h.thread.closed)
        h.engine.apply(empty, requestedAt: h.clock.uptime() + 120)
        XCTAssertTrue(h.thread.closed, "an empty answer does not lift the close")
        XCTAssertNil(PollResult(json: .null, conversationId: "c1"), "a garbage answer is no answer")
    }

    // MARK: An unreadable marker never deletes the bearer

    func testUnreadableMarkerKeepsTheBearer() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dw-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let secrets = StoreTests.FakeSecrets()
        let store = KeychainVisitorStore(widgetToken: "wt", secrets: secrets, directory: directory)
        store.save(StoredVisitor(bearer: Fixtures.bearer))
        _ = await store.load()
        let marker = directory.appendingPathComponent(KeychainVisitorStore.fileName(widgetToken: "wt"))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: marker.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: marker.path) }

        let locked = await KeychainVisitorStore(widgetToken: "wt", secrets: secrets, directory: directory).load()
        XCTAssertNil(locked, "unavailable, not empty")
        XCTAssertEqual(secrets["wt"], Fixtures.bearer, "the bearer stays")

        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: marker.path)
        let unlocked = await KeychainVisitorStore(widgetToken: "wt", secrets: secrets, directory: directory).load()
        XCTAssertEqual(unlocked?.bearer, Fixtures.bearer)
    }

    func testEngineWritesNothingWhileTheStoreIsUnreadableAndReadsAgainLater() async {
        let h = Harness.returning()
        h.restoreOpen()
        h.store.unavailable = true
        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer(bearer: Fixtures.otherBearer)))
        await h.start()
        XCTAssertEqual(h.state.identity, .anonymousNew, "a new visitor in memory meanwhile")
        XCTAssertEqual(h.store.saveCount, 0)
        XCTAssertNil(h.cache.snapshot)

        h.store.unavailable = false
        await h.engine.refresh()
        XCTAssertEqual(h.state.identity, .anonymousKnown, "the stored visitor once the store reads")
        XCTAssertEqual(h.thread.conversationId, "c1")
        XCTAssertEqual(h.store.current.bearer, Fixtures.bearer)
    }

    func testMarkerAndCacheAreWrittenReadableAfterTheFirstUnlock() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dw-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = KeychainVisitorStore(widgetToken: "wt", secrets: StoreTests.FakeSecrets(), directory: directory)
        store.save(StoredVisitor(bearer: Fixtures.bearer))
        _ = await store.load()
        let marker = directory.appendingPathComponent(KeychainVisitorStore.fileName(widgetToken: "wt"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path), "the marker is written")
        // What the write asked the file system for (a device keeps it, a
        // simulator and a Mac do not).
        XCTAssertEqual(DurableWrites.shared.protection(of: marker), .completeFileProtectionUntilFirstUserAuthentication)
        let cache = FileDiskCache(widgetToken: "wt", directory: directory)
        cache.save(CachedSession(widgetToken: "wt", verifiedExternalId: nil, config: Fixtures.config(), conversations: [], thread: nil))
        _ = await cache.load()
        let cacheFile = try XCTUnwrap(try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).first { $0.lastPathComponent.hasPrefix("cache-") })
        XCTAssertEqual(DurableWrites.shared.protection(of: cacheFile), .completeFileProtectionUntilFirstUserAuthentication)
    }

    // MARK: After "Start a new conversation" only the first send forces one

    func testTwoQuickSendsAfterStartNewMakeOneConversation() async throws {
        let h = Harness.returning()
        h.restoreOpen()
        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer()))
        h.http.on(.post, "/api/widget/conversations/c1/end", .ok(["ok": true]))
        await h.start()
        await h.send("confirm the bearer")
        await h.engine.endConversation()
        h.engine.startNewConversation()
        let gate = Gate()
        h.http.enqueue(.post, "/api/widget/messages") { _ in
            await gate.wait()
            return .ok(Fixtures.sendAnswer(conversationId: "c2"))
        }
        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer(conversationId: "c2")))
        let first = Task { () -> Void in await h.send("Hi") }
        await waitUntil { h.sendCount == 2 }
        let second = Task { () -> Void in await h.send("I have a question") }
        await waitUntil { h.engine.leadSendWaiters.count == 1 }
        XCTAssertEqual(h.sendCount, 2, "the second waits while there is no conversation")
        gate.open()
        await first.value
        await second.value
        XCTAssertEqual(h.sentBody(1)?["forceNewConversation"], true)
        XCTAssertEqual(h.sentBody(2)?["forceNewConversation"], false)
        XCTAssertEqual(h.sentBody(2)?["conversationId"], "c2", "it goes into the new conversation")
    }

    func testAFailedForcingSendLetsTheNextOneForce() async throws {
        let h = Harness.returning()
        h.restoreOpen()
        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer()))
        h.http.on(.post, "/api/widget/conversations/c1/end", .ok(["ok": true]))
        await h.start()
        await h.send("confirm the bearer")
        await h.engine.endConversation()
        h.engine.startNewConversation()
        h.http.enqueue(.post, "/api/widget/messages", .refused(400))
        await h.send("Hi")
        XCTAssertEqual(h.thread.pending.last?.state, .failed)
        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer(conversationId: "c2")))
        await h.send("Hello again")
        XCTAssertEqual(h.sentBody(2)?["forceNewConversation"], true, "the intent stays until a send created the conversation")
        XCTAssertEqual(h.thread.conversationId, "c2")
    }

    // MARK: A gate recovery strands nothing and asks for the email again

    func testQueuedMessageJoinsTheHeldTextAfterEmailRequired() async throws {
        let h = Harness()
        let gate = Gate()
        h.http.enqueue(.post, "/api/widget/messages") { _ in
            await gate.wait()
            return .refused(400, code: "email_required")
        }
        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer()))
        await h.start()
        let one = Task { () -> Void in await h.send("One") }
        await waitUntil { h.sendCount == 1 }
        let two = Task { () -> Void in await h.send("Two") }
        await waitUntil { h.engine.leadSendWaiters.count == 1 }
        gate.open()
        await one.value
        await two.value
        XCTAssertEqual(h.thread.gate, .emailCollect)
        XCTAssertEqual(h.thread.heldMessages, ["One", "Two"], "nothing stays in sending")
        XCTAssertTrue(h.thread.pending.isEmpty)
        XCTAssertEqual(h.sendCount, 1)

        _ = await h.submitEmail("anna@acme.org")
        XCTAssertEqual(h.sendCount, 3, "both go out, in the order written")
        XCTAssertEqual(h.sentBody(1)?["content"], "One")
        XCTAssertEqual(h.sentBody(1)?["email"], "anna@acme.org")
        XCTAssertEqual(h.sentBody(2)?["content"], "Two")
        XCTAssertEqual(h.sentBody(2)?["conversationId"], "c1", "into the conversation the first created")
    }

    func testGateRecoveryAsksForTheEmailAgain() async throws {
        let fields: JSONValue = ["fields": [["name": "email", "type": "email", "required": true], ["name": "topic", "required": true]]]
        let h = Harness.returning(config: Fixtures.config(["preChatFormEnabled": true, "preChatFormFields": fields]))
        h.http.on(.get, "/api/widget/conversations", .ok(["conversationId": nil, "emailKnown": true]))
        h.http.enqueue(.post, "/api/widget/messages", .refused(400, missingFields: ["email", "topic"]))
        await h.start()
        guard case .preChatForm(let asked) = h.thread.gate else { return XCTFail("form expected") }
        XCTAssertEqual(asked.map(\.name), ["topic"], "the server knew an email")
        _ = await h.submitPreChat(["topic": "Billing"])
        await h.send("Hello")
        guard case .preChatForm(let again) = h.thread.gate else { return XCTFail("form expected again") }
        XCTAssertEqual(again.map(\.name), ["email", "topic"], "a new visitor: the email is asked again")
        XCTAssertFalse(h.thread.emailKnown)
    }

    func testEarlyReturnFailsTheRowInsteadOfLeavingItSending() async throws {
        let h = Harness()
        let gate = Gate()
        h.http.enqueue(.post, "/api/widget/messages") { _ in
            await gate.wait()
            return .ok(Fixtures.sendAnswer())
        }
        await h.start()
        let one = Task { () -> Void in await h.send("One") }
        await waitUntil { h.sendCount == 1 }
        let two = Task { () -> Void in await h.send("Two") }
        await waitUntil { h.engine.leadSendWaiters.count == 1 }
        // Another identity epoch while "Two" waits (a gate recovery elsewhere,
        // an identity change): its row must not stay "sending".
        h.engine.identityEpoch += 1
        gate.open()
        await one.value
        await two.value
        let row = try XCTUnwrap(h.thread.pending.first { $0.text == "Two" })
        XCTAssertEqual(row.state, .failed)
        h.engine.discard(pendingUuid: row.uuid)
        XCTAssertNil(h.thread.pending.first { $0.text == "Two" }, "and can be discarded")
    }

    // MARK: Answers to writes in flight stay with their conversation

    /// A returning visitor on c1 whose list also has c2.
    private func twoConversations(config: JSONValue = Fixtures.config()) async -> Harness {
        let h = Harness.returning(config: config)
        h.http.on(.get, "/api/widget/conversations") { request in
            request.queryValue("list") == "1"
                ? .ok(["conversations": [["id": "c2", "status": "OPEN", "lastActivityAt": .string(Fixtures.date(1)), "unread": 0]]])
                : .ok(["conversationId": "c1", "status": "OPEN"])
        }
        await h.start()
        return h
    }

    func testEndAnswerOfALeftConversationDoesNotEndTheOpenOne() async {
        let h = await twoConversations()
        let gate = Gate()
        h.http.on(.post, "/api/widget/conversations/c1/end") { _ in
            await gate.wait()
            return .ok(["ok": true])
        }
        let ending = Task { await h.engine.endConversation() }
        await waitUntil { h.http.count(.post, "/api/widget/conversations/c1/end") == 1 }
        h.engine.openConversation("c2")
        gate.open()
        let ended = await ending.value
        XCTAssertTrue(ended, "c1 was ended on the server")
        XCTAssertEqual(h.thread.conversationId, "c2")
        XCTAssertFalse(h.thread.endedLocally)
        XCTAssertFalse(h.thread.inEndState)
        XCTAssertTrue(h.thread.canSend)
    }

    func testUploadAnswerDoesNotPullTheThreadBack() async {
        let h = await twoConversations()
        let gate = Gate()
        h.http.on(.post, "/api/widget/attachments") { _ in
            await gate.wait()
            return .ok(["messageId": "f1", "conversationId": "c9", "reopened": false, "newConversation": true])
        }
        let uploading = Task { await h.engine.upload(.data(Data([1, 2, 3])), fileName: "a.png", mimeType: "image/png") }
        await waitUntil { h.http.count(.post, "/api/widget/attachments") == 1 }
        h.engine.openConversation("c2")
        gate.open()
        _ = await uploading.value
        XCTAssertEqual(h.thread.conversationId, "c2")
    }

    func testSendAnswerDoesNotPullTheThreadBack() async {
        let h = await twoConversations()
        let gate = Gate()
        h.http.on(.post, "/api/widget/messages") { _ in
            await gate.wait()
            return .ok(Fixtures.sendAnswer(conversationId: "c9"))
        }
        let sending = Task { () -> Void in await h.send("Hello from c1") }
        await waitUntil { h.sendCount == 1 }
        h.engine.openConversation("c2")
        XCTAssertTrue(h.thread.pending.isEmpty, "c1's message does not show in c2")
        gate.open()
        _ = await sending.value
        XCTAssertEqual(h.thread.conversationId, "c2")
        XCTAssertTrue(h.thread.pending.isEmpty)
    }

    func testSentMessageOfALeftConversationDoesNotShowInTheNextOne() async {
        let h = Harness.returning()
        h.restoreOpen()
        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer()))
        await h.start()
        await h.send("Hello from c1")
        XCTAssertEqual(h.thread.pending.first?.state, .sent)
        h.engine.openConversation("c2")
        h.http.on(.get, "/api/widget/messages", .ok(Fixtures.poll([Fixtures.agentRow("x1", conversationId: "c2")])))
        await h.clock.advance(by: 30)
        XCTAssertEqual(h.thread.conversationId, "c2")
        XCTAssertTrue(h.thread.pending.isEmpty)
    }

    func testQuestionResolvedAnswerOfALeftConversation() async throws {
        let h = await twoConversations(config: Fixtures.config(Fixtures.botOn))
        let client = try XCTUnwrap(h.realtime.live)
        client.emit("message:created", ["conversationId": "c1", "message": Fixtures.botReply("b1", at: 1, extra: ["fynnEnd": ["resolved": "Done"]])])
        let gate = Gate()
        h.http.on(.post, "/api/widget/conversations/c1/resolved") { _ in
            await gate.wait()
            return .ok(["ok": true, "alreadyResolved": false, "line": ["id": "l1", "createdAt": .string(Fixtures.date(2))]])
        }
        let resolving = Task { await h.engine.markResolved() }
        await waitUntil { h.http.count(.post, "/api/widget/conversations/c1/resolved") == 1 }
        h.engine.openConversation("c2")
        gate.open()
        let result = await resolving.value
        XCTAssertEqual(result, .resolved)
        XCTAssertFalse(h.thread.endedLocally)
        XCTAssertFalse(h.thread.resolved)
        XCTAssertTrue(h.thread.pending.isEmpty)
    }

    // MARK: send answers at once and never drops text

    func testSendAnswersAtOnceWhileTheDeliveryRuns() async throws {
        let h = Harness.returning()
        h.restoreOpen()
        let gate = Gate()
        h.http.on(.post, "/api/widget/messages") { _ in
            await gate.wait()
            return .ok(Fixtures.sendAnswer())
        }
        await h.start()
        let outcome = h.engine.send("Hello")
        guard case .queued(let uuid) = outcome else { return XCTFail("queued expected") }
        XCTAssertEqual(h.thread.pending.first?.uuid, uuid)
        XCTAssertEqual(h.thread.pending.first?.state, .sending)
        await waitUntil { h.sendCount == 1 }
        gate.open()
        await h.engine.waitForDeliveries()
        XCTAssertEqual(h.thread.pending.first?.state, .sent)
    }

    func testRefusalsSayWhy() async {
        let early = Harness()
        XCTAssertEqual(early.engine.send("Hello"), .refused(.notReady), "no session yet")
        let h = Harness.returning()
        h.restoreOpen()
        await h.start()
        XCTAssertEqual(h.engine.send("   "), .refused(.empty))
        XCTAssertEqual(h.engine.send(String(repeating: "x", count: 20_001)), .refused(.tooLong))
        if case .queued = h.engine.send(String(repeating: "x", count: 20_000)) {} else { XCTFail("20,000 is allowed") }
        h.engine.markClosed()
        h.engine.commit()
        XCTAssertEqual(h.engine.send("Hello"), .refused(.closed))
    }

    func testTextWrittenWhileTheVerifyGetsNoAnswerIsKept() async throws {
        let h = Harness.returning()
        h.restoreOpen()
        let gate = Gate()
        h.http.on(.post, "/api/widget/identity/verify") { _ in
            await gate.wait()
            return .refused(503)
        }
        await h.start()
        let identifying = Task { await h.engine.identify(self.anna) }
        await waitUntil { h.http.count(.post, "/api/widget/identity/verify") == 1 }
        let outcome = h.engine.send("Where is my order?")
        guard case .queued(let uuid) = outcome else { return XCTFail("the text is taken") }
        gate.open()
        await identifying.value
        await h.engine.waitForDeliveries()
        XCTAssertEqual(h.state.phase, .failed)
        let row = try XCTUnwrap(h.thread.pending.first { $0.uuid == uuid })
        XCTAssertEqual(row.state, .failed, "kept as a failed row, never dropped")
        XCTAssertEqual(row.text, "Where is my order?")
        XCTAssertEqual(h.sendCount, 0)
        XCTAssertEqual(h.engine.send("Another"), .refused(.notReady), "while the identity check failed")
    }

    func testTextWrittenDuringTheVerifyGoesOutAsTheVerifiedUser() async throws {
        // The anonymous visitor's thread goes when the verified user takes
        // over; the text written meanwhile does not.
        let h = Harness.returning()
        h.restoreOpen()
        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer(conversationId: "c7", bearer: Fixtures.otherBearer)))
        let gate = Gate()
        h.http.on(.post, "/api/widget/identity/verify") { _ in
            await gate.wait()
            return .ok(["contactIdentifier": .string(Fixtures.otherBearer)])
        }
        await h.start()
        XCTAssertEqual(h.thread.conversationId, "c1", "the anonymous visitor's conversation")
        let identifying = Task { await h.engine.identify(self.anna) }
        await waitUntil { h.http.count(.post, "/api/widget/identity/verify") == 1 }
        guard case .queued(let uuid) = h.engine.send("Hello, it is Anna") else { return XCTFail("queued expected") }
        gate.open()
        await identifying.value
        await h.engine.waitForDeliveries()
        XCTAssertEqual(h.sendCount, 1)
        XCTAssertEqual(h.sentBody()?["contactIdentifier"], .string(Fixtures.otherBearer), "as the verified user")
        XCTAssertEqual(h.sentBody()?["conversationId"], .null, "not into the anonymous visitor's conversation")
        XCTAssertEqual(h.thread.pending.first { $0.uuid == uuid }?.state, .sent)
    }

    func testTextWrittenDuringARefusedVerifyWaitsForTheGate() async throws {
        let h = Harness(config: Fixtures.config(["emailCollectEnabled": true]))
        let gate = Gate()
        h.http.on(.post, "/api/widget/identity/verify") { _ in
            await gate.wait()
            return .refused(401)
        }
        await h.start()
        let identifying = Task { await h.engine.identify(self.anna) }
        await waitUntil { h.http.count(.post, "/api/widget/identity/verify") == 1 }
        if case .queued = h.engine.send("Hello") {} else { XCTFail("taken while the check runs") }
        gate.open()
        await identifying.value
        await h.engine.waitForDeliveries()
        XCTAssertEqual(h.thread.heldMessages, ["Hello"], "the anonymous visitor's email step takes it")
        XCTAssertTrue(h.thread.pending.isEmpty)
        XCTAssertEqual(h.sendCount, 0)
    }

    // MARK: Held messages are a list, sent in order

    func testHeldMessagesGoOutInOrderIntoOneConversation() async throws {
        let h = Harness(config: Fixtures.config(["emailCollectEnabled": true]))
        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer()))
        await h.start()
        XCTAssertEqual(h.engine.send("First question"), .held)
        XCTAssertEqual(h.engine.send("Second question"), .held)
        XCTAssertEqual(h.thread.heldMessages, ["First question", "Second question"])
        XCTAssertEqual(h.engine.submitEmail("anna@acme.org"), .valid, "answers at once")
        await h.engine.waitForDeliveries()
        XCTAssertEqual(h.sendCount, 2)
        XCTAssertEqual(h.sentBody(0)?["content"], "First question")
        XCTAssertEqual(h.sentBody(1)?["content"], "Second question")
        XCTAssertEqual(h.sentBody(1)?["conversationId"], "c1")
        XCTAssertTrue(h.thread.heldMessages.isEmpty)
    }

    func testPreChatRequiredCodeWithoutFieldsShowsTheForm() async throws {
        let fields: JSONValue = ["fields": [["name": "name", "required": true]]]
        let h = Harness.returning(config: Fixtures.config(["preChatFormEnabled": true, "preChatFormFields": fields]))
        h.http.on(.get, "/api/widget/conversations", .ok(["conversationId": nil]))
        h.http.enqueue(.post, "/api/widget/messages", .refused(400, code: "pre_chat_required"))
        await h.start()
        _ = await h.submitPreChat(["name": "Anna"])
        await h.send("Hello")
        XCTAssertEqual(h.thread.heldMessages, ["Hello"])
        guard case .preChatForm = h.thread.gate else { return XCTFail("the form shows again") }
    }

    // MARK: A delivery goes where its message was written

    func testQueuedMessageGoesToTheConversationItWasWrittenIn() async throws {
        let h = Harness.returning()
        h.http.on(.get, "/api/widget/conversations") { request in
            request.queryValue("list") == "1"
                ? .ok(["conversations": [["id": "c2", "status": "OPEN", "lastActivityAt": .string(Fixtures.date(1)), "unread": 0]]])
                : .ok(["conversationId": "c1", "status": "OPEN"])
        }
        let gate = Gate()
        h.http.enqueue(.post, "/api/widget/messages") { _ in
            await gate.wait()
            return .ok(Fixtures.sendAnswer())
        }
        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer()))
        await h.start()
        h.engine.send("One")
        await waitUntil { h.sendCount == 1 }
        h.engine.send("Two")
        await waitUntil { h.engine.leadSendWaiters.count == 1 }
        h.engine.openConversation("c2")
        gate.open()
        await h.engine.waitForDeliveries()
        XCTAssertEqual(h.sentBody(1)?["content"], "Two")
        XCTAssertEqual(h.sentBody(1)?["conversationId"], "c1", "written in c1, not the c2 now on screen")
        XCTAssertEqual(h.thread.conversationId, "c2")
    }

    // MARK: Idempotency ids

    func testFailedIdIsReusedOnlyForAnImmediateResend() async throws {
        let h = Harness.returning()
        h.restoreOpen()
        h.http.enqueue(.post, "/api/widget/messages", .refused(429))
        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer()))
        await h.start()
        await h.send("ok")
        let failed = try XCTUnwrap(h.thread.pending.first { $0.text == "ok" && $0.state == .failed })
        guard case .queued(let again) = h.engine.send("ok") else { return XCTFail("queued expected") }
        XCTAssertEqual(again, failed.uuid, "an immediate resend keeps the id")
        await h.engine.waitForDeliveries()

        h.http.enqueue(.post, "/api/widget/messages", .refused(429))
        await h.send("thanks")
        let failedThanks = try XCTUnwrap(h.thread.pending.first { $0.text == "thanks" && $0.state == .failed })
        await h.send("something else")
        guard case .queued(let later) = h.engine.send("thanks") else { return XCTFail("queued expected") }
        XCTAssertNotEqual(later, failedThanks.uuid, "a later successful send ends the reuse")
        await h.engine.waitForDeliveries()

        h.http.enqueue(.post, "/api/widget/messages", .refused(429))
        await h.send("bye")
        let failedBye = try XCTUnwrap(h.thread.pending.first { $0.text == "bye" && $0.state == .failed })
        h.engine.openConversation("c2")
        h.engine.openConversation("c1")
        guard case .queued(let afterSwitch) = h.engine.send("bye") else { return XCTFail("queued expected") }
        XCTAssertNotEqual(afterSwitch, failedBye.uuid, "a conversation switch ends the reuse")
        await h.engine.waitForDeliveries()
    }

    func testFailedIdIsForgottenWhenItsRowArrives() async throws {
        let h = Harness.returning()
        h.restoreOpen()
        h.http.enqueue(.post, "/api/widget/messages", .refused(429))
        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer()))
        await h.start()
        await h.send("ok")
        let failed = try XCTUnwrap(h.thread.pending.first)
        // The server had stored it after all: the poll brings its row.
        h.http.on(.get, "/api/widget/messages", .ok(Fixtures.poll([Fixtures.visitorRow("m1", uuid: failed.uuid, content: "ok")])))
        h.engine.pollNow()
        await waitUntil { h.thread.pending.isEmpty }
        guard case .queued(let uuid) = h.engine.send("ok") else { return XCTFail("queued expected") }
        XCTAssertNotEqual(uuid, failed.uuid, "a new message, never swallowed by the server's dedupe")
        await h.engine.waitForDeliveries()
    }

    // MARK: Stale restore and poll answers are dropped

    func testStaleRestoreDoesNotClearAThreadASendCreated() async throws {
        // A returning visitor without an open conversation: the refresh
        // looks it up again while the visitor's first send creates one.
        // (A new conversation the visitor asked for is never looked up
        // again at all: `testARefreshKeepsTheNewConversationTheVisitorAskedFor`.)
        let h = Harness.returning()
        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer(conversationId: "c2")))
        await h.start()
        XCTAssertNil(h.thread.conversationId)
        let gate = Gate()
        h.http.on(.get, "/api/widget/conversations") { request in
            if request.queryValue("list") == "1" { return .ok(["conversations": []]) }
            await gate.wait()
            return .ok(["conversationId": nil])
        }
        let refreshing = Task { await h.engine.refresh() }
        await waitUntil { h.http.requests(.get, "/api/widget/conversations").filter { $0.queryValue("list") == nil }.count == 2 }
        await h.send("Hello")
        XCTAssertEqual(h.thread.conversationId, "c2")
        gate.open()
        await refreshing.value
        XCTAssertEqual(h.thread.conversationId, "c2", "the stale 'no conversation' is dropped")
        XCTAssertEqual(h.thread.pending.first?.text, "Hello")
    }

    func testStalePollAnswerIsDroppedAfterTheThreadCameOnScreen() async throws {
        let h = Harness.returning()
        h.restoreOpen()
        await h.start()
        let gate = Gate()
        h.http.on(.get, "/api/widget/messages") { _ in
            await gate.wait()
            return .ok(Fixtures.poll([Fixtures.agentRow("old")], extra: ["resolved": true]))
        }
        h.engine.pollNow()
        await waitUntil { h.engine.polling }
        let epoch = h.engine.conversationEpoch
        h.engine.setVisible(true)
        XCTAssertGreaterThan(h.engine.conversationEpoch, epoch)
        h.http.on(.get, "/api/widget/messages", .ok(Fixtures.poll([Fixtures.agentRow("new")])))
        gate.open()
        await waitUntil { h.thread.messages.map(\.id) == ["new"] }
        XCTAssertFalse(h.thread.resolved, "the answer asked before the switch is not applied")
    }

    func testRestoreDroppedAsStaleIsAskedAgainWhileTheThreadIsEmpty() async {
        let h = Harness.returning()
        let gate = Gate()
        h.http.enqueue(.get, "/api/widget/conversations") { _ in
            await gate.wait()
            return .ok(["conversationId": "c1", "status": "OPEN"])
        }
        h.restoreOpen("c1")
        let starting = Task { await h.engine.start() }
        await waitUntil { h.http.count(.get, "/api/widget/conversations") == 1 }
        h.engine.setVisible(true)
        gate.open()
        await starting.value
        XCTAssertEqual(h.thread.conversationId, "c1", "a returning visitor who opened the chat quickly still gets the thread")
    }

    // MARK: A second survey after a reopen

    func testSecondSurveyAfterAReopenCanBeSent() async {
        let h = Harness.returning(config: Fixtures.config(["continuousChat": true]))
        h.restoreOpen()
        h.http.on(.get, "/api/widget/messages", .ok(Fixtures.poll([Fixtures.agentRow("a1")], extra: ["resolved": true, "showCsatSurvey": true])))
        h.http.on(.post, "/api/widget/csat", .ok(["id": "s1"]))
        await h.start()
        h.engine.setVisible(true)
        await waitUntil { h.thread.csatDue }
        let first = await h.engine.submitCsat(rating: 5, comment: nil)
        XCTAssertTrue(first)
        h.http.on(.get, "/api/widget/messages", .ok(Fixtures.poll([Fixtures.agentRow("a1"), Fixtures.agentRow("a2", at: 9)])))
        await h.clock.advance(by: 5)
        await waitUntil { !h.thread.resolved }
        XCTAssertEqual(h.thread.csatState, .idle, "reset once the conversation is no longer resolved")
        h.http.on(.get, "/api/widget/messages", .ok(Fixtures.poll([Fixtures.agentRow("a1"), Fixtures.agentRow("a2", at: 9)], extra: ["resolved": true, "showCsatSurvey": true])))
        await h.clock.advance(by: 5)
        await waitUntil { h.thread.csatDue }
        let second = await h.engine.submitCsat(rating: 4, comment: nil)
        XCTAssertTrue(second)
        XCTAssertEqual(h.http.count(.post, "/api/widget/csat"), 2)
    }

    // MARK: Refresh restores off screen and after a failure

    func testRefreshRestoresWhileTheThreadIsOffScreen() async {
        let h = Harness.returning()
        h.restoreOpen("c1")
        await h.start()
        let lookups = { h.http.requests(.get, "/api/widget/conversations").filter { $0.queryValue("list") == nil }.count }
        XCTAssertEqual(lookups(), 1)
        h.restoreOpen("c5")
        await h.engine.refresh()
        XCTAssertEqual(lookups(), 2, "off screen: the restore runs")
        XCTAssertEqual(h.thread.conversationId, "c5")
        h.engine.setVisible(true)
        await h.engine.refresh()
        XCTAssertEqual(lookups(), 2, "on screen: the thread stays")
    }

    func testFailedRestoreIsTriedAgainOnTheNextRefresh() async {
        let h = Harness.returning()
        h.http.on(.get, "/api/widget/conversations") { request in
            request.queryValue("list") == "1" ? .ok(["conversations": []]) : .refused(429)
        }
        await h.start()
        h.engine.setVisible(true)
        h.restoreOpen("c1")
        await h.engine.refresh()
        XCTAssertEqual(h.thread.conversationId, "c1", "tried again although the thread is on screen")
    }

    // MARK: Only a JSON 400, 401 or 404 refuses an identity

    func testOnlyAJSONRefusalDropsTheStoredUser() async {
        let keeps: [(HttpResult, String)] = [
            (.refused(403, jsonBody: false), "a firewall's challenge page"),
            (.refused(403), "403 is not a refusal"),
            (.refused(405), "405"),
            (.refused(413), "413"),
            (.refused(451), "451"),
            (.refused(401, jsonBody: false), "a proxy's 401 page"),
            (.refused(503), "503"),
        ]
        for (answer, why) in keeps {
            let h = Harness(stored: StoredVisitor(bearer: Fixtures.bearer, verifiedExternalId: "u_42", lastConversationId: "c1"))
            h.restoreOpen()
            h.http.on(.post, "/api/widget/identity/verify", answer)
            await h.start()
            await h.engine.identify(anna)
            XCTAssertEqual(h.state.identity, .verified(externalId: "u_42"), why)
            XCTAssertEqual(h.store.current.bearer, Fixtures.bearer, why)
            XCTAssertNotNil(h.engine.reverifyUser, "\(why): tried again later")
            h.engine.stop()
        }
        for status in [400, 401, 404] {
            let h = Harness(stored: StoredVisitor(bearer: Fixtures.bearer, verifiedExternalId: "u_42", lastConversationId: "c1"))
            h.restoreOpen()
            h.http.on(.post, "/api/widget/identity/verify", .refused(status))
            await h.start()
            await h.engine.identify(anna)
            XCTAssertEqual(h.state.identity, .anonymousNew, "\(status) with the API's body refuses")
            XCTAssertNil(h.store.current.bearer)
            h.engine.stop()
        }
    }

    func testHttpClientMarksAnHTMLErrorPageAsNoJSONBody() {
        let page = Data("<html>Checking your browser</html>".utf8)
        guard case .failure(let html) = URLSessionHttpClient.result(status: 403, data: page, retryAfterHeader: nil, path: "/v", method: .post) else {
            return XCTFail("a failure expected")
        }
        XCTAssertFalse(html.hasJSONBody)
        let envelope = Data(#"{"error":"Invalid identity","code":"invalid_identity"}"#.utf8)
        guard case .failure(let json) = URLSessionHttpClient.result(status: 401, data: envelope, retryAfterHeader: nil, path: "/v", method: .post) else {
            return XCTFail("a failure expected")
        }
        XCTAssertTrue(json.hasJSONBody)
    }

    // MARK: Call order, also before setup

    func testLogoutBeforeSetupWipesTheStoredUserAtSetup() async {
        Deskwoot.resetForTesting()
        let h = Harness(
            stored: StoredVisitor(bearer: Fixtures.bearer, verifiedExternalId: "u_42", lastConversationId: "c1"),
            cached: CachedSession(
                widgetToken: Fixtures.widgetToken, verifiedExternalId: "u_42", config: Fixtures.config(), conversations: [], thread: nil
            )
        )
        Deskwoot.makeSession = { _, base in ChatSession(baseURL: base, dependencies: h.engine.deps) }
        wipesTheDisk(of: h)
        Deskwoot.logout()
        XCTAssertEqual(h.store.current, .empty, "at once, before setup")
        Deskwoot.setup(widgetToken: Fixtures.widgetToken)
        await waitUntil { Deskwoot.session?.state.phase == .ready }
        XCTAssertEqual(h.store.current, .empty, "the signed out user's bearer is gone")
        XCTAssertNil(h.cache.snapshot?.verifiedExternalId, "nothing of the signed out user is cached")
        XCTAssertNil(h.cache.snapshot?.thread)
        XCTAssertNil(Deskwoot.session?.engine.dormant)
        XCTAssertEqual(Deskwoot.session?.state.identity, .anonymousNew)
    }

    func testCallsBeforeSetupRunInCallOrder() async {
        Deskwoot.resetForTesting()
        let h = Harness(stored: StoredVisitor(bearer: Fixtures.bearer, verifiedExternalId: "u_42", lastConversationId: "c1"))
        h.restoreOpen()
        h.http.on(.post, "/api/widget/identity/verify", .ok(["contactIdentifier": .string(Fixtures.otherBearer)]))
        Deskwoot.makeSession = { _, base in ChatSession(baseURL: base, dependencies: h.engine.deps) }
        wipesTheDisk(of: h)
        Deskwoot.identify(anna)
        Deskwoot.logout()
        Deskwoot.setup(widgetToken: Fixtures.widgetToken)
        await waitUntil { Deskwoot.session?.state.phase == .ready }
        await settle()
        XCTAssertEqual(Deskwoot.session?.state.identity, .anonymousNew, "identify then logout: signed out")
        XCTAssertEqual(h.http.count(.post, "/api/widget/identity/verify"), 0)
        XCTAssertEqual(h.store.current, .empty)

        Deskwoot.resetForTesting()
        let second = Harness(stored: StoredVisitor(bearer: Fixtures.bearer, verifiedExternalId: "u_42", lastConversationId: "c1"))
        second.restoreOpen()
        second.http.on(.post, "/api/widget/identity/verify", .ok(["contactIdentifier": .string(Fixtures.otherBearer)]))
        Deskwoot.makeSession = { _, base in ChatSession(baseURL: base, dependencies: second.engine.deps) }
        wipesTheDisk(of: second)
        Deskwoot.logout()
        Deskwoot.identify(anna)
        Deskwoot.setup(widgetToken: Fixtures.widgetToken)
        await waitUntil { Deskwoot.session?.state.identity.isVerified == true }
        XCTAssertEqual(second.http.count(.post, "/api/widget/identity/verify"), 1, "logout then identify: verified afresh")
        XCTAssertEqual(second.store.current.bearer, Fixtures.otherBearer, "the old stored bearer was wiped first")
    }

    func testTheSameIdentifyWhileItIsVerifiedIsIgnored() async {
        let h = Harness()
        let gate = Gate()
        h.http.on(.post, "/api/widget/identity/verify") { _ in
            await gate.wait()
            return .ok(["contactIdentifier": .string(Fixtures.bearer)])
        }
        let session = ChatSession(baseURL: URL(string: "https://example.test")!, dependencies: h.engine.deps)
        await session.engine.start()
        await settle()
        let first = session.identifyLater(anna)
        XCTAssertNotNil(first)
        await waitUntil { h.http.count(.post, "/api/widget/identity/verify") == 1 }
        XCTAssertNil(session.identifyLater(anna), "an app calling identify in every onResume")
        XCTAssertNil(session.identifyLater(anna))
        gate.open()
        await first?.value
        await settle()
        XCTAssertEqual(h.http.count(.post, "/api/widget/identity/verify"), 1, "verified once")
        XCTAssertEqual(session.state.identity, .verified(externalId: "u_42"))
        XCTAssertNil(session.identifyLater(anna), "the active user again changes nothing")
        XCTAssertEqual(h.http.count(.post, "/api/widget/identity/verify"), 1)
    }

    func testTheSameIdentifyAfterAnotherCommandCountsAgain() async {
        let h = Harness()
        let gate = Gate()
        let bert = DeskwootUser(identifier: "u_7", identifierHash: Fixtures.hash)
        h.http.on(.post, "/api/widget/identity/verify") { _ in
            await gate.wait()
            return .ok(["contactIdentifier": .string(Fixtures.bearer)])
        }
        let session = ChatSession(baseURL: URL(string: "https://example.test")!, dependencies: h.engine.deps)
        await session.engine.start()
        await settle()
        _ = session.identifyLater(anna)
        await waitUntil { h.http.count(.post, "/api/widget/identity/verify") == 1 }
        let toBert = session.identifyLater(bert)
        let backToAnna = session.identifyLater(anna)
        XCTAssertNotNil(toBert)
        XCTAssertNotNil(backToAnna, "the app's last word is Anna, not Bert")
        gate.open()
        await toBert?.value
        await backToAnna?.value
        await settle()
        XCTAssertEqual(session.state.identity, .verified(externalId: "u_42"))
    }

    // MARK: Why the session failed

    /// A widget the server refuses (switched off, the workspace suspended,
    /// the inbox deleted) fails the session also when an earlier launch
    /// cached its config: nothing goes out. A config that arrives again
    /// brings the chat back.
    func testARefusedWidgetFailsTheSessionAlsoWithACachedConfig() async {
        let cached = CachedSession(widgetToken: Fixtures.widgetToken, verifiedExternalId: nil, config: Fixtures.config(), conversations: [], thread: nil)
        let h = Harness(cached: cached)
        h.http.on(.get, "/api/widget/config", .refused(404))
        await h.start()
        XCTAssertEqual(h.state.phase, .failed)
        XCTAssertEqual(h.state.failure, .unknownWidget)
        XCTAssertEqual(h.engine.send("Hello?"), .refused(.notReady), "nothing goes out")
        XCTAssertEqual(h.sendCount, 0)
        h.http.on(.get, "/api/widget/config", .ok(Fixtures.config()))
        await h.engine.refresh()
        XCTAssertEqual(h.state.phase, .ready)
        XCTAssertNil(h.state.failure)
    }

    func testFailureNamesWhyTheSessionFailed() async {
        let unknown = Harness()
        unknown.http.on(.get, "/api/widget/config", .refused(404))
        await unknown.start()
        XCTAssertEqual(unknown.state.phase, .failed)
        XCTAssertEqual(unknown.state.failure, .unknownWidget)

        let offline = Harness()
        offline.http.on(.get, "/api/widget/config", .offline)
        let starting = Task { await offline.start() }
        for _ in 0..<12 { await offline.clock.advance(by: 30) }
        await starting.value
        XCTAssertEqual(offline.state.phase, .failed)
        XCTAssertEqual(offline.state.failure, .noConnection)

        let broken = Harness()
        broken.http.on(.get, "/api/widget/config", .refused(500))
        let breaking = Task { await broken.start() }
        for _ in 0..<12 { await broken.clock.advance(by: 30) }
        await breaking.value
        XCTAssertEqual(broken.state.failure, .server)

        let blocked = Harness()
        blocked.http.on(.post, "/api/widget/identity/verify", .refused(503))
        await blocked.start()
        await blocked.engine.identify(anna)
        XCTAssertEqual(blocked.state.phase, .failed)
        XCTAssertEqual(blocked.state.failure, .identityCheck)

        blocked.http.on(.post, "/api/widget/identity/verify", .ok(["contactIdentifier": .string(Fixtures.bearer)]))
        await blocked.engine.refresh()
        await settle()
        XCTAssertEqual(blocked.state.phase, .ready)
        XCTAssertNil(blocked.state.failure, "nil unless the phase is failed")
    }

    // MARK: Time and the bot hold

    func testDeviceClockAheadDoesNotKeepTheHoldOnAPushedReply() async {
        let h = Harness.returning(config: Fixtures.config(Fixtures.botOn))
        h.restoreOpen()
        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer(botWillReply: true)))
        h.clock.setWallClockSkew(120)
        await h.start()
        await h.send("Hi")
        XCTAssertTrue(h.thread.botThinking)
        h.realtime.live?.emit("message:created", ["conversationId": "c1", "message": Fixtures.botReply("r1", at: 1)])
        XCTAssertFalse(h.thread.botThinking, "the server's reply follows the send, whatever the device clock says")
    }

    func testReplyAfterTheOwnRowEndsTheHoldAnEarlierTurnDoesNot() async {
        let h = Harness.returning(config: Fixtures.config(Fixtures.botOn))
        h.restoreOpen()
        h.http.on(.get, "/api/widget/messages", .ok(Fixtures.poll([
            Fixtures.visitorRow("v0", uuid: "earlier", at: -61), Fixtures.botReply("old", at: -60),
        ])))
        h.clock.setWallClockSkew(-600)
        await h.start()
        h.engine.setVisible(true)
        await settle()
        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer(botWillReply: true)))
        let outcome = await h.send("Hi")
        guard case .queued(let uuid) = outcome else { return XCTFail("queued expected") }
        let client = h.realtime.live
        client?.emit("message:created", ["conversationId": "c1", "message": Fixtures.visitorRow("v1", uuid: uuid, content: "Hi", at: 5)])
        client?.emit("message:created", ["conversationId": "c1", "message": Fixtures.botReply("old", at: -60)])
        XCTAssertTrue(h.thread.botThinking, "the earlier turn sorts before the own row")
        client?.emit("message:created", ["conversationId": "c1", "message": Fixtures.botReply("r1", at: 6)])
        XCTAssertFalse(h.thread.botThinking, "the device clock 10 minutes behind changes nothing")
    }

    func testReadMarkerIsTheNewestSeenRowNotTheDeviceTime() async {
        let h = Harness.returning()
        h.restoreOpen()
        h.http.on(.get, "/api/widget/messages", .ok(Fixtures.poll([Fixtures.agentRow("a1", at: 10)])))
        h.clock.setWallClockSkew(7_200)
        await h.start()
        h.engine.setVisible(true)
        await settle()
        XCTAssertEqual(h.store.current.lastReadAt.map(ISODate.format), Fixtures.date(10), "the server's createdAt of the newest row")
        h.engine.setVisible(false)
        h.http.on(.get, "/api/widget/messages", .ok(Fixtures.poll([Fixtures.agentRow("a1", at: 10), Fixtures.agentRow("a2", at: 20)])))
        h.engine.pollNow()
        await settle()
        XCTAssertEqual(h.state.unreadCount, 1, "a device clock 2 hours ahead hides no reply")
        await h.engine.refresh()
        let restore = h.http.requests(.get, "/api/widget/conversations").last { $0.queryValue("list") == nil }
        XCTAssertEqual(restore?.queryValue("lastReadAt"), Fixtures.date(10), "the restore's count uses server time too")
    }

    func testReadMarkerNeverMovesBack() async {
        let h = Harness.returning()
        h.restoreOpen()
        h.http.on(.get, "/api/widget/messages", .ok(Fixtures.poll([Fixtures.agentRow("a1", at: 50)])))
        await h.start()
        h.engine.setVisible(true)
        await settle()
        h.http.on(.get, "/api/widget/messages", .ok(Fixtures.poll([Fixtures.agentRow("o1", at: 5, conversationId: "c2")], extra: ["conversationId": "c2"])))
        h.engine.openConversation("c2")
        await settle()
        XCTAssertEqual(h.store.current.lastReadAt.map(ISODate.format), Fixtures.date(50), "an older conversation read later keeps the newer mark")
    }

    func testSendBudgetRunsOnTheMonotonicClock() async {
        let h = Harness.returning()
        h.restoreOpen()
        h.http.on(.post, "/api/widget/messages", .refused(503))
        await h.start()
        guard case .queued(let uuid) = h.engine.send("Hello") else { return XCTFail("queued expected") }
        await waitUntil { h.sendCount == 1 }
        h.clock.setWallClockSkew(-3_600)
        for _ in 0..<14 { await h.clock.advance(by: 10) }
        await h.engine.waitForDeliveries()
        XCTAssertEqual(h.thread.pending.first { $0.uuid == uuid }?.state, .failed, "the 2 minute budget ends although the wall clock went back an hour")
    }

    func testCloseGuardRunsOnTheMonotonicClock() async throws {
        let h = Harness.returning()
        h.restoreOpen()
        h.http.on(.get, "/api/widget/messages", .ok(Fixtures.poll([Fixtures.agentRow("a1", at: 1)])))
        await h.start()
        h.engine.setVisible(true)
        await settle()
        let client = try XCTUnwrap(h.realtime.live)
        client.emit("conversation:closed", ["conversationId": "c1"])
        XCTAssertTrue(h.thread.closed)
        h.clock.setWallClockSkew(-3_600)
        await h.clock.advance(by: 1)
        h.engine.pollNow()
        await settle()
        XCTAssertFalse(h.thread.closed, "a poll asked after the close counts, whatever the wall clock did")
    }

    func testAnEarlierMessagesAnswerDoesNotEndTheHoldOfALaterOne() async {
        let h = Harness.returning(config: Fixtures.config(Fixtures.botOn))
        h.restoreOpen()
        let gate = Gate()
        h.http.on(.post, "/api/widget/messages") { request in
            if request.jsonBody?["content"] == "First" {
                await gate.wait()
                return .ok(Fixtures.sendAnswer(botWillReply: false))
            }
            return .ok(Fixtures.sendAnswer(botWillReply: request.jsonBody?["content"] == "Second"))
        }
        await h.start()
        // A first send confirms the bearer; then sends run side by side.
        await h.send("Hello")
        h.engine.send("First")
        await waitUntil { h.sendCount == 2 }
        h.engine.send("Second")
        await waitUntil { h.sendCount == 3 }
        await settle()
        gate.open()
        await h.engine.waitForDeliveries()
        XCTAssertTrue(h.thread.botThinking, "the hold belongs to the second message, which a bot answers")
    }

    func testPushedBotPlaceholderPollsAtOnce() async throws {
        let h = Harness.returning(config: Fixtures.config(Fixtures.botOn))
        h.restoreOpen()
        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer(botWillReply: true)))
        await h.start()
        h.engine.setVisible(true)
        await settle()
        await h.send("Hi")
        await settle()
        let before = h.pollCount
        let client = try XCTUnwrap(h.realtime.live)
        client.emit("message:created", ["conversationId": "c1", "message": Fixtures.botTyping("t1", at: 2, tool: "order_lookup")])
        await settle()
        XCTAssertEqual(h.pollCount, before + 1, "the tool line and the 0.8 s cadence start now, not after 5 s")
    }

    // MARK: The first foreground value is the app's real state

    func testSetupDuringABackgroundLaunchNeitherPollsNorStreams() async {
        Deskwoot.resetForTesting()
        let h = Harness.returning()
        h.restoreOpen()
        Deskwoot.makeSession = { _, base in ChatSession(baseURL: base, dependencies: h.engine.deps) }
        Deskwoot.appIsInFront = { false }
        Deskwoot.setup(widgetToken: Fixtures.widgetToken)
        await waitUntil { Deskwoot.session?.state.phase == .ready }
        await settle()
        let session = Deskwoot.session
        XCTAssertEqual(session?.engine.foreground, false)
        XCTAssertEqual(session?.state.thread?.conversationId, "c1")
        XCTAssertEqual(h.pollCount, 0, "no poll in the background")
        XCTAssertTrue(h.realtime.clients.isEmpty, "no stream in the background")
        await session?.setForeground(true)
        await settle()
        XCTAssertGreaterThan(h.pollCount, 0, "the first real foreground is not a no-op")
        XCTAssertNotNil(h.realtime.live)
    }

    func testSetupInFrontStartsAtOnce() async {
        Deskwoot.resetForTesting()
        let h = Harness.returning()
        h.restoreOpen()
        Deskwoot.makeSession = { _, base in ChatSession(baseURL: base, dependencies: h.engine.deps) }
        Deskwoot.appIsInFront = { true }
        Deskwoot.setup(widgetToken: Fixtures.widgetToken)
        await waitUntil { Deskwoot.session?.state.phase == .ready }
        await waitUntil { h.pollCount > 0 }
        XCTAssertNotNil(h.realtime.live)
    }

    // MARK: A total deadline per try; no huge bodies

    func testTricklingAnswerHitsTheTotalDeadline() async throws {
        let base = try XCTUnwrap(URL(string: "https://stub.deskwoot.test"))
        let client = URLSessionHttpClient(baseURL: base, userAgent: "test", configuration: StubURLProtocol.configuration())
        // One byte every 0.15 s: an idle timeout of 0.5 s never fires.
        StubURLProtocol.answer { _, _ in
            .init(status: 200, chunks: Array(repeating: Data(" ".utf8), count: 20) + [Data("{}".utf8)], chunkDelay: 0.15)
        }
        let started = Date()
        let result = await client.send(HttpRequest(method: .post, target: .api("/api/widget/messages"), body: .json(["a": 1]), timeout: 0.5))
        let took = Date().timeIntervalSince(started)
        guard case .networkFailure(.timeout) = result else { return XCTFail("a timeout expected, got \(result)") }
        XCTAssertLessThan(took, 2, "the whole try ends at its deadline, not when the trickle ends (3 s)")
    }

    func testHangingAnswerHitsTheDeadline() async throws {
        let base = try XCTUnwrap(URL(string: "https://stub.deskwoot.test"))
        let client = URLSessionHttpClient(baseURL: base, userAgent: "test", configuration: StubURLProtocol.configuration())
        StubURLProtocol.answer { _, _ in .init(hang: true) }
        let result = await client.send(HttpRequest(method: .get, target: .api("/api/widget/config"), timeout: 0.3))
        guard case .networkFailure(.timeout) = result else { return XCTFail("a timeout expected, got \(result)") }
    }

    func testDeadlineIsTotalNotIdle() async {
        do {
            _ = try await URLSessionHttpClient.withDeadline(seconds: 0.2) { () -> Int in
                for _ in 0..<50 { try await Task.sleep(nanoseconds: 50_000_000) }
                return 1
            }
            XCTFail("the work must be cut off")
        } catch {
            XCTAssertTrue(error is URLSessionHttpClient.DeadlineExceeded)
        }
        let quick = try? await URLSessionHttpClient.withDeadline(seconds: 5) { 7 }
        XCTAssertEqual(quick, 7)
    }

    func testHugeBodyIsRefusedBeforeParsing() async throws {
        let base = try XCTUnwrap(URL(string: "https://stub.deskwoot.test"))
        let client = URLSessionHttpClient(baseURL: base, userAgent: "test", configuration: StubURLProtocol.configuration())
        let chunk = Data(repeating: 0x20, count: 1 << 20)
        StubURLProtocol.answer { _, _ in .init(status: 200, chunks: Array(repeating: chunk, count: 17) + [Data("{}".utf8)]) }
        let result = await client.send(HttpRequest(method: .get, target: .api("/api/widget/messages")))
        guard case .networkFailure(.invalidResponse) = result else { return XCTFail("refused, got \(result)") }
        XCTAssertNil(JSONValue.parse(Data(repeating: 0x20, count: JSONValue.maxBytes) + Data("{}".utf8)))
        XCTAssertNotNil(JSONValue.parse(Data("{\"a\":[1,2,3]}".utf8)))
    }

    // MARK: The bearer of a GET travels in a header

    func testGetsCarryTheBearerInTheHeaderNeverInTheURL() async {
        let http = FakeHttpClient()
        http.on(.get, "/api/widget/conversations", .ok(["conversationId": nil]))
        http.on(.get, "/api/widget/messages", .ok(Fixtures.poll([])))
        http.on(.get, "/api/widget/realtime-token", .ok(["keyName": "k.1"]))
        http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer()))
        let api = WidgetApi(http: http, widgetToken: Fixtures.widgetToken)
        XCTAssertTrue(api.bearerInHeader, "the switch is on")
        _ = await api.restore(bearer: Fixtures.bearer, lastReadAt: Date(timeIntervalSince1970: 1_800_000_000))
        _ = await api.conversationList(bearer: Fixtures.bearer)
        _ = await api.poll(bearer: Fixtures.bearer, conversationId: "c1", seen: true)
        _ = await api.realtimeToken(bearer: Fixtures.bearer, conversationId: "c1")
        let gets = http.requests.filter { $0.method == .get }
        XCTAssertEqual(gets.count, 4)
        for request in gets {
            XCTAssertEqual(request.headers["X-Deskwoot-Contact"], Fixtures.bearer, request.path)
            XCTAssertNil(request.queryValue("contactIdentifier"), request.path)
            XCTAssertFalse(request.query.contains { $0.value == Fixtures.bearer }, request.path)
            XCTAssertEqual(request.queryValue("widgetToken"), Fixtures.widgetToken)
        }
        _ = await api.sendMessage(body: ["contactIdentifier": .string(Fixtures.bearer), "content": "Hi"], uuid: "u1", timeout: 15)
        let post = http.requests.last { $0.method == .post }
        XCTAssertEqual(post?.jsonBody?["contactIdentifier"], .string(Fixtures.bearer), "POST bodies stay as they are")
        XCTAssertNil(post?.headers["X-Deskwoot-Contact"])
    }

    func testTheSwitchOffPutsTheBearerBackInTheQuery() async {
        let http = FakeHttpClient()
        http.on(.get, "/api/widget/messages", .ok(Fixtures.poll([])))
        let api = WidgetApi(http: http, widgetToken: Fixtures.widgetToken, bearerInHeader: false)
        _ = await api.poll(bearer: Fixtures.bearer, conversationId: "c1", seen: false)
        XCTAssertEqual(http.requests.first?.queryValue("contactIdentifier"), Fixtures.bearer)
        XCTAssertNil(http.requests.first?.headers["X-Deskwoot-Contact"])
    }

    func testTheHeaderReachesTheWireAndTheURLHoldsNoBearer() async throws {
        let base = try XCTUnwrap(URL(string: "https://stub.deskwoot.test"))
        let client = URLSessionHttpClient(baseURL: base, userAgent: "test", configuration: StubURLProtocol.configuration())
        StubURLProtocol.answer { _, _ in .init(status: 200, chunks: [Data(#"{"messages":[],"conversationId":"c1"}"#.utf8)]) }
        let api = WidgetApi(http: client, widgetToken: Fixtures.widgetToken)
        _ = await api.poll(bearer: Fixtures.bearer, conversationId: "c1", seen: true)
        let wire = try XCTUnwrap(StubURLProtocol.requests.first?.0)
        XCTAssertEqual(wire.value(forHTTPHeaderField: "X-Deskwoot-Contact"), Fixtures.bearer)
        let url = try XCTUnwrap(wire.url?.absoluteString)
        XCTAssertFalse(url.contains(Fixtures.bearer), "the bearer is not in the URL")
        XCTAssertFalse(url.contains("contactIdentifier"))
    }

    // MARK: Secrets never print; durable writes

    private func everyPrint<T>(_ value: T) -> String {
        var dumped = ""
        dump(value, to: &dumped)
        return [String(describing: value), String(reflecting: value), dumped, "\(value)"].joined(separator: "\n")
    }

    func testTypesWithSecretsNeverPrintThem() throws {
        let signature = String(repeating: "ab", count: 32)
        let attributesSignature = String(repeating: "cd", count: 32)
        let user = DeskwootUser(
            identifier: "u_42", identifierHash: signature, email: "anna@acme.org",
            attributes: ["plan": "pro"], attributesHash: attributesSignature, attributesIssuedAt: 1
        )
        let userText = everyPrint(user)
        XCTAssertFalse(userText.contains(signature))
        XCTAssertFalse(userText.contains(attributesSignature))
        XCTAssertTrue(userText.contains("u_42"), "what is no secret still helps")

        let secrets: [(String, Any)] = [
            ("StoredVisitor", StoredVisitor(bearer: Fixtures.bearer, verifiedExternalId: "u_42")),
            ("SendMessageResult", try XCTUnwrap(SendMessageResult(json: Fixtures.sendAnswer()))),
            ("VerifyResult", try XCTUnwrap(VerifyResult(json: ["contactIdentifier": .string(Fixtures.bearer)]))),
            ("HelpCenterClient.Context", HelpCenterClient.Context(locale: "de", portalSlug: nil, bearer: Fixtures.bearer, featuredArticles: [], featuredArticlesLocale: nil)),
            ("HttpRequest", HttpRequest(
                method: .get, target: .api("/api/widget/messages"),
                query: [.init(name: "contactIdentifier", value: Fixtures.bearer)],
                headers: [WidgetApi.contactHeader: Fixtures.bearer],
                body: .json(["contactIdentifier": .string(Fixtures.bearer)])
            )),
        ]
        for (name, value) in secrets {
            let text = everyPrint(value)
            XCTAssertFalse(text.contains(Fixtures.bearer), "\(name) printed the bearer")
            XCTAssertTrue(text.contains("<redacted>"), name)
        }
    }

    func testDurableWriteLeavesNoTemporaryFile() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("visitor-77.json")
        try DurableFile.write(Data("one".utf8), to: file, protection: .completeFileProtectionUntilFirstUserAuthentication)
        try DurableFile.write(Data("two".utf8), to: file, protection: .completeFileProtectionUntilFirstUserAuthentication)
        XCTAssertEqual(try String(contentsOf: file), "two")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["visitor-77.json"])

        // A failed rename (the target is a folder) removes its temporary file.
        let blocked = directory.appendingPathComponent("blocked.json", isDirectory: true)
        try FileManager.default.createDirectory(at: blocked.appendingPathComponent("inner"), withIntermediateDirectories: true)
        XCTAssertThrowsError(try DurableFile.write(Data("x".utf8), to: blocked, protection: .completeFileProtectionUntilFirstUserAuthentication))
        let left = try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.contains(".tmp-") }
        XCTAssertEqual(left, [])
    }

    func testClearAndLoadRemoveTemporaryFilesACrashLeft() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let marker = directory.appendingPathComponent(KeychainVisitorStore.fileName(widgetToken: "wt"))
        let leftover = directory.appendingPathComponent(DurableFile.temporaryPrefix(of: marker) + "crash")
        try Data("{}".utf8).write(to: leftover)
        let store = KeychainVisitorStore(widgetToken: "wt", secrets: MemorySecrets(), directory: directory)
        _ = await store.load()
        XCTAssertFalse(FileManager.default.fileExists(atPath: leftover.path), "load sweeps it")
        try Data("{}".utf8).write(to: leftover)
        store.clear()
        _ = await store.load()
        XCTAssertFalse(FileManager.default.fileExists(atPath: leftover.path), "logout sweeps it")

        let cacheDirectory = directory.appendingPathComponent("cache", isDirectory: true)
        try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        let cache = FileDiskCache(widgetToken: "wt", directory: cacheDirectory)
        cache.save(CachedSession(widgetToken: "wt", verifiedExternalId: nil, config: Fixtures.config(), conversations: [], thread: nil))
        _ = await cache.load()
        let cacheFiles = try FileManager.default.contentsOfDirectory(atPath: cacheDirectory.path)
        XCTAssertEqual(cacheFiles.count, 1)
        let cacheLeftover = cacheDirectory.appendingPathComponent("." + cacheFiles[0] + ".tmp-crash")
        try Data("{}".utf8).write(to: cacheLeftover)
        cache.clear()
        _ = await cache.load()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: cacheDirectory.path), [])
    }

    // MARK: A released observation is removed at once

    func testReleasedObservationIsRemovedWithoutWaitingForAChange() async {
        let h = Harness()
        let session = ChatSession(baseURL: URL(string: "https://example.test")!, dependencies: h.engine.deps)
        final class Screen { var seen = 0 }
        weak var released: Screen?
        var token: SessionObservation?
        do {
            let screen = Screen()
            released = screen
            token = session.observe { _ in screen.seen += 1 }
        }
        XCTAssertEqual(session.observerCount, 1)
        XCTAssertNotNil(released)
        token = nil
        _ = token
        await waitUntil { session.observerCount == 0 }
        XCTAssertNil(released, "the handler and what it captured are gone")

        let kept = session.observe { _ in }
        XCTAssertEqual(session.observerCount, 1)
        kept.cancel()
        XCTAssertEqual(session.observerCount, 0, "cancel removes it at once")
    }

    // MARK: Smaller points

    private func openUploadThread(_ config: JSONValue = Fixtures.config(["allowedFileTypes": []])) async -> Harness {
        let h = Harness.returning(config: config)
        h.restoreOpen()
        h.http.on(.post, "/api/widget/attachments", .ok(["messageId": "f1", "conversationId": "c1"]))
        await h.start()
        return h
    }

    func testUnreadableFileIsAFailureNotTooLarge() async throws {
        let h = await openUploadThread()
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("gone-\(UUID().uuidString).pdf")
        let error = await h.engine.upload(.fileURL(missing), fileName: "gone.pdf", mimeType: "application/pdf")
        XCTAssertEqual(error, .failed)
        XCTAssertEqual(h.thread.uploads.first?.error, .failed)
        XCTAssertEqual(h.http.count(.post, "/api/widget/attachments"), 0)
    }

    func testUploadNameGetsTheExtensionOfItsType() {
        let cases: [(String, String, String?)] = [
            ("report", "application/vnd.openxmlformats-officedocument.wordprocessingml.document", "report.docx"),
            ("export", "text/csv", "export.csv"),
            ("archive", "application/zip", "archive.zip"),
            ("voice memo", "audio/mpeg", "voice memo.mp3"),
            ("IMG_0001.HEIC", "image/jpeg", "IMG_0001.jpg"),
            ("notes.TXT", "application/octet-stream", "notes.TXT"),
            ("photo.png", "image/jpeg", "photo.png"),
            ("", "application/pdf", "file.pdf"),
            (".profile", "text/plain", ".profile.txt"),
            ("mail", "message/rfc822; charset=utf-8", "mail.eml"),
            ("setup", "application/x-msdownload", nil),
            ("data.bin", "application/octet-stream", nil),
            ("IMG_0002.heic", "image/heic", nil),
        ]
        for (picked, type, expected) in cases {
            XCTAssertEqual(UploadNaming.name(for: picked, mimeType: type), expected, "\(picked) \(type)")
        }
        for ext in UploadNaming.allowedExtensions where !["jpeg"].contains(ext) {
            XCTAssertTrue(UploadNaming.extensionByMimeType.values.contains(ext), "a type for .\(ext)")
        }
    }

    func testUploadGoesOutWithTheNamedExtension() async throws {
        let h = await openUploadThread()
        let error = await h.engine.upload(.data(Data("a,b".utf8)), fileName: "export", mimeType: "text/csv")
        XCTAssertNil(error)
        let request = try XCTUnwrap(h.http.requests(.post, "/api/widget/attachments").first)
        guard case .multipart(_, let file)? = request.body else { return XCTFail("multipart expected") }
        XCTAssertEqual(file.fileName, "export.csv")

        let refused = await h.engine.upload(.data(Data("MZ".utf8)), fileName: "tool", mimeType: "application/x-msdownload")
        XCTAssertEqual(refused, .fileTypeNotAllowed, "refused before the bytes go out")
        XCTAssertEqual(h.http.count(.post, "/api/widget/attachments"), 1)
    }

    func testMainThreadCheck() async {
        XCTAssertTrue(MainThread.check("test"))
        let offMain = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            Thread.detachNewThread { continuation.resume(returning: MainThread.check("test")) }
        }
        XCTAssertFalse(offMain)
    }

    func testFacadeCallOffTheMainThreadRunsOnTheMainThread() async {
        Deskwoot.resetForTesting()
        let h = Harness()
        Deskwoot.makeSession = { _, base in
            XCTAssertTrue(Thread.isMainThread)
            return ChatSession(baseURL: base, dependencies: h.engine.deps)
        }
        let token = Fixtures.widgetToken
        Thread.detachNewThread {
            // A caller built without strict concurrency checks.
            unsafeBitCast(Deskwoot.setup as @MainActor (String) -> Void, to: ((String) -> Void).self)(token)
        }
        await waitUntil { Deskwoot.session != nil }
        await waitUntil { Deskwoot.session?.state.phase == .ready }
    }

    func testAnonymousActionsLeaveADormantUserAlone() async {
        // startNewConversation and a gate recovery must not touch
        // the stored verified user while the app has not named it yet.
        let dormant = StoredVisitor(bearer: Fixtures.bearer, verifiedExternalId: "u_42", lastConversationId: "c1")
        let h = Harness(config: Fixtures.config(["emailCollectEnabled": true]), stored: dormant)
        h.http.enqueue(.post, "/api/widget/messages", .refused(400, code: "email_required"))
        await h.start()
        XCTAssertNotNil(h.engine.dormant)
        h.engine.startNewConversation()
        h.engine.setVisible(true)
        h.engine.markRead(force: true)
        XCTAssertEqual(h.engine.send("Hello"), .held)
        _ = await h.submitEmail("anna@acme.org")
        XCTAssertEqual(h.store.current, dormant, "the stored verified user is untouched")
        XCTAssertEqual(h.engine.dormant, dormant)
    }
}

/// A secret storage in memory.
private final class MemorySecrets: SecretStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String] = [:]
    func read(account: String) -> String? { lock.sync { values[account] } }
    func write(_ value: String, account: String) { lock.sync { values[account] = value } }
    func delete(account: String) { lock.sync { values[account] = nil } }
}
