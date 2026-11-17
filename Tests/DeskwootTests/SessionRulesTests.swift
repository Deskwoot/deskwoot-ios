import XCTest
@_spi(Internal) @testable import Deskwoot

/// Session rules no other test file covers: the app's language, cookieless
/// inboxes, the server asking for an email, timeouts, the list while the
/// thread is off screen, uploads, pre chat answers, discarded messages, the
/// heartbeat and the cost of setup.
@MainActor
final class SessionRulesTests: XCTestCase {
    // MARK: Language override

    func testLanguageOverrideLivesInMemoryOnly() async throws {
        let h = Harness.returning()
        await h.start()
        await h.engine.setLanguage("fr")
        XCTAssertEqual(h.http.requests(.get, "/api/widget/config").last?.queryValue("locale"), "fr")
        XCTAssertEqual(h.state.locale, "fr")
        h.engine.logout()
        XCTAssertEqual(h.engine.languageOverride, "fr", "logout leaves the app's setting alone")
        XCTAssertEqual(h.state.locale, "fr")
    }

    func testLocaleFollowsTheInboxsFixedLanguageFirst() async {
        let h = Harness(config: Fixtures.config(["widgetLocale": "es"]), language: "de-DE")
        await h.start()
        XCTAssertEqual(h.state.locale, "es")
        let auto = Harness(language: "pt-BR")
        await auto.start()
        XCTAssertEqual(auto.state.locale, "pt-BR")
    }

    // MARK: Cookieless inboxes

    func testCookielessStoresNothingDeletesEarlierDataAndReadsNoList() async throws {
        let cached = CachedSession(
            widgetToken: Fixtures.widgetToken, verifiedExternalId: nil, config: Fixtures.config(), conversations: [],
            thread: .init(conversationId: "c9", status: "OPEN", resolved: false, continuesAfterResolve: false,
                          messages: [Fixtures.agentRow("old", conversationId: "c9")], segments: [])
        )
        let h = Harness(
            config: Fixtures.config(["cookielessEnabled": true]),
            stored: StoredVisitor(bearer: Fixtures.otherBearer, lastConversationId: "c9"),
            cached: cached
        )
        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer()))
        await h.start()
        XCTAssertEqual(h.store.current, .empty, "earlier data is deleted")
        XCTAssertNil(h.cache.snapshot)
        XCTAssertEqual(h.state.identity, .anonymousNew, "a stored visitor is not taken up")
        XCTAssertNil(h.thread.conversationId)

        await h.send("Hello")
        XCTAssertEqual(h.state.identity, .anonymousKnown, "the bearer lives in memory")
        XCTAssertEqual(h.thread.conversationId, "c1")
        h.engine.setVisible(true)
        h.engine.setVisible(false)
        await h.clock.advance(by: 60)
        XCTAssertEqual(h.store.current, .empty, "nothing written")
        XCTAssertEqual(h.store.saveCount, 0)
        XCTAssertNil(h.cache.snapshot)
        XCTAssertEqual(h.cache.saveCount, 0)
        XCTAssertTrue(h.http.requests(.get, "/api/widget/conversations").filter { $0.queryValue("list") == "1" }.isEmpty,
                      "the list is not read")
    }

    func testCookielessDeletesADormantIdentityToo() async {
        let h = Harness(
            config: Fixtures.config(["cookielessEnabled": true]),
            stored: StoredVisitor(bearer: Fixtures.bearer, verifiedExternalId: "u_42")
        )
        await h.start()
        XCTAssertEqual(h.store.current, .empty)
        XCTAssertNil(h.engine.dormant)
    }

    // MARK: Email required

    func testEmailRequiredHoldsTheMessageAndShowsTheEmailStep() async throws {
        let h = Harness()
        h.http.enqueue(.post, "/api/widget/messages", .refused(400, code: "email_required"))
        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer()))
        await h.start()
        XCTAssertEqual(h.thread.gate, .none, "the config asks for nothing")
        await h.send("Where is my order?")
        XCTAssertEqual(h.thread.heldMessages, ["Where is my order?"])
        XCTAssertEqual(h.thread.gate, .emailCollect)
        XCTAssertTrue(h.thread.pending.isEmpty, "a held message is no pending send")

        _ = await h.submitEmail("anna@acme.org")
        XCTAssertEqual(h.sendCount, 2)
        XCTAssertEqual(h.sentBody(1)?["email"], "anna@acme.org")
        XCTAssertEqual(h.sentBody(1)?["content"], "Where is my order?")
        XCTAssertTrue(h.thread.heldMessages.isEmpty)
        XCTAssertEqual(h.thread.gate, .none)
    }

    func testEmailRequiredWithoutACodeIsRejected() async {
        let h = Harness()
        h.http.on(.post, "/api/widget/messages", .refused(400))
        await h.start()
        await h.send("Hello")
        XCTAssertEqual(h.thread.pending.first?.error, .rejected)
        XCTAssertTrue(h.thread.heldMessages.isEmpty)
    }

    // MARK: Timeouts

    func testTimeouts() async throws {
        let h = Harness.returning()
        h.restoreOpen()
        await h.start()
        XCTAssertEqual(h.http.requests(.get, "/api/widget/config").first?.timeout, 15)
        XCTAssertEqual(h.http.requests(.get, "/api/widget/conversations").first?.timeout, 15)
    }

    // MARK: Polling and the list while the thread is not on screen

    func testListIsReadEveryThirtySecondsWhileTheThreadIsNotOnScreen() async {
        let h = Harness.returning()
        h.restoreOpen()
        await h.start()
        let lists = { h.http.requests(.get, "/api/widget/conversations").filter { $0.queryValue("list") == "1" }.count }
        let first = lists()
        await h.clock.advance(by: 30)
        XCTAssertEqual(lists(), first + 1)
        h.engine.setVisible(true)
        await h.clock.advance(by: 60)
        XCTAssertEqual(lists(), first + 1, "not while the thread is on screen")
        h.engine.setVisible(false)
        await h.engine.setForeground(false)
        let background = lists()
        await h.clock.advance(by: 120)
        XCTAssertEqual(lists(), background, "nothing in the background")
    }

    // MARK: Uploads

    func testUploadTypeIsCheckedBeforeAnyRequest() async {
        let h = Harness.returning()
        h.restoreOpen()
        await h.start()
        let error = await h.engine.upload(.data(Data([1, 2])), fileName: "clip.mp4", mimeType: "video/mp4")
        XCTAssertEqual(error, .fileTypeNotAllowed)
        XCTAssertEqual(h.http.count(.post, "/api/widget/attachments"), 0)

        let open = Harness.returning(config: Fixtures.config(["allowedFileTypes": []]))
        open.restoreOpen()
        open.http.on(.post, "/api/widget/attachments", .ok(["messageId": "m", "conversationId": "c1"]))
        await open.start()
        let accepted = await open.engine.upload(.data(Data([1])), fileName: "clip.mp4", mimeType: "video/mp4")
        XCTAssertNil(accepted, "an empty list takes every type")
    }

    // MARK: Pre chat answers

    func testPreChatAnswersAreTrimmed() async throws {
        let fields: JSONValue = ["fields": [["name": "name", "required": true], ["name": "company"], ["name": "email", "type": "email"]]]
        let h = Harness(config: Fixtures.config(["preChatFormEnabled": true, "preChatFormFields": fields]))
        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer()))
        await h.start()
        await h.send("Hi")
        _ = await h.submitPreChat(["name": "  Anna ", "company": " Acme\n", "email": " anna@acme.org "])
        let body = try XCTUnwrap(h.sentBody())
        XCTAssertEqual(body["name"], "Anna")
        XCTAssertEqual(body["email"], "anna@acme.org")
        XCTAssertEqual(body["preChatFormValues"], ["company": "Acme"])
    }

    // MARK: A discarded message never goes out again

    func testDiscardedUuidIsNeverSentAgain() async throws {
        let h = Harness.returning()
        h.http.enqueue(.post, "/api/widget/messages", .refused(429))
        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer()))
        await h.start()
        await h.send("Hello")
        let failed = try XCTUnwrap(h.thread.pending.first?.uuid)
        h.engine.discard(pendingUuid: failed)
        await h.retry(pendingUuid: failed)
        XCTAssertEqual(h.sendCount, 1, "a retry of a discarded message does nothing")
        await h.send("Hello")
        XCTAssertEqual(h.sendCount, 2)
        XCTAssertNotEqual(h.http.requests(.post, "/api/widget/messages").last?.headers["Idempotency-Key"], failed)
    }

    // MARK: Heartbeat

    func testHeartbeatOnceAfterTheFirstConfig() async throws {
        let h = Harness(config: Fixtures.config(["cookielessEnabled": true]))
        h.http.on(.post, "/api/widget/heartbeat", .ok(.null, status: 204))
        await h.start()
        await h.engine.refresh()
        await waitUntil { h.http.count(.post, "/api/widget/heartbeat") == 1 }
        await settle()
        XCTAssertEqual(h.http.count(.post, "/api/widget/heartbeat"), 1, "once per process")
        let body = try XCTUnwrap(h.http.requests(.post, "/api/widget/heartbeat").first?.jsonBody)
        XCTAssertEqual(body, [
            "widgetToken": .string(Fixtures.widgetToken),
            "status": "loaded",
            "app": ["platform": "ios", "id": .string(h.engine.deps.appId), "sdk": "1.0.0", "debug": .bool(h.engine.deps.debugBuild)],
        ])
    }

    func testHeartbeatSaysWhetherTheAppIsADebugBuild() async throws {
        // The server drops a debug build's heartbeat.
        #if DEBUG
        XCTAssertTrue(ConversationEngine.Dependencies.isDebugBuild, "the test build is a debug build")
        #endif
        for debug in [true, false] {
            let h = Harness()
            h.http.on(.post, "/api/widget/heartbeat", .ok(.null, status: 204))
            var deps = h.engine.deps
            deps.debugBuild = debug
            let engine = ConversationEngine(dependencies: deps)
            await engine.start()
            await waitUntil { h.http.count(.post, "/api/widget/heartbeat") == 1 }
            let body = try XCTUnwrap(h.http.requests(.post, "/api/widget/heartbeat").first?.jsonBody)
            XCTAssertEqual(body["app"]?["debug"], .bool(debug))
            engine.stop()
        }
    }

    func testHeartbeatFailureIsIgnored() async {
        let h = Harness()
        h.http.on(.post, "/api/widget/heartbeat", .refused(500))
        await h.start()
        XCTAssertEqual(h.state.phase, .ready)
    }

    // MARK: No start cost, developer log

    func testSetupDoesNoDiskOrNetworkWorkOnTheCallingThread() async {
        Deskwoot.resetForTesting()
        let h = Harness.returning()
        Deskwoot.makeSession = { _, base in ChatSession(baseURL: base, dependencies: h.engine.deps) }
        defer {
            Deskwoot.resetForTesting()
            Deskwoot.makeSession = { token, base in ChatSession.live(widgetToken: token, baseURL: base) }
        }
        Deskwoot.setup(widgetToken: Fixtures.widgetToken)
        XCTAssertTrue(h.http.requests.isEmpty, "no request inside setup")
        XCTAssertEqual(h.store.loadCount, 0, "no store read inside setup")
        await waitUntil { Deskwoot.session?.state.phase == .ready }
        XCTAssertEqual(h.store.loadCount, 1)
    }

    func testLogLevelSwitchAndRedaction() {
        XCTAssertEqual(Deskwoot.logLevel, .none, "off by default")
        Deskwoot.logLevel = .errors
        XCTAssertEqual(Log.level, .errors)
        Deskwoot.logLevel = .debug
        XCTAssertEqual(Deskwoot.logLevel, .debug)
        Deskwoot.logLevel = .none
        let line = Log.redacted("hash \(Fixtures.hash) bearer \(Fixtures.bearer)")
        XCTAssertFalse(line.contains(Fixtures.hash))
        XCTAssertFalse(line.contains(Fixtures.bearer))
    }
}
