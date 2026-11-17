import XCTest
@testable import Deskwoot

/// A new visitor's first message: the placeholder, the bearer the server
/// mints, and the steps before the chat (spec 2.2, 7.1, C4).
@MainActor
final class FirstMessageTests: XCTestCase {
    func testPlaceholderBecomesTheStoredBearer() async throws {
        let h = Harness()
        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer()))
        await h.start()
        XCTAssertEqual(h.state.phase, .ready)
        XCTAssertEqual(h.state.identity, .anonymousNew)
        XCTAssertEqual(h.http.count(.get, "/api/widget/conversations"), 0, "no restore for a placeholder")

        await h.send("  Hello there  ")
        let body = try XCTUnwrap(h.sentBody())
        let placeholder = try XCTUnwrap(body["contactIdentifier"]?.stringValue)
        XCTAssertEqual(placeholder, placeholder.lowercased())
        XCTAssertNotNil(UUID(uuidString: placeholder))
        XCTAssertEqual(body["content"], "Hello there")
        XCTAssertEqual(body["conversationId"], .null)
        XCTAssertEqual(body["forceNewConversation"], false)
        XCTAssertEqual(body["widgetLocale"], "de-DE")
        XCTAssertEqual(body["widgetToken"], .string(Fixtures.widgetToken))
        let request = try XCTUnwrap(h.http.requests(.post, "/api/widget/messages").first)
        XCTAssertEqual(request.headers["Idempotency-Key"], body["client_assigned_uuid"]?.stringValue)
        XCTAssertEqual(request.timeout, 120, "a new visitor's first try gets the whole budget")

        XCTAssertEqual(h.store.current.bearer, Fixtures.bearer)
        XCTAssertEqual(h.state.identity, .anonymousKnown)
        XCTAssertEqual(h.thread.conversationId, "c1")
        XCTAssertEqual(h.thread.pending.first?.state, .sent)
        await settle()
        XCTAssertGreaterThan(h.pollCount, 0, "a stored send polls at once")
        XCTAssertEqual(h.http.requests(.get, "/api/widget/messages").last?.contactHeader, Fixtures.bearer)
    }

    func testEmailGateHoldsTheMessageUntilAnAddressIsGiven() async throws {
        let h = Harness(config: Fixtures.config(["emailCollectEnabled": true]))
        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer(emailKnown: true)))
        await h.start()
        XCTAssertEqual(h.thread.gate, .emailCollect)

        await h.send("Where is my order?")
        XCTAssertEqual(h.sendCount, 0)
        XCTAssertEqual(h.thread.heldMessages, ["Where is my order?"])

        let invalid = await h.submitEmail("nope")
        XCTAssertEqual(invalid, .invalid)
        let blocked = await h.submitEmail("anna@test.com")
        XCTAssertEqual(blocked, .blocked)
        XCTAssertEqual(h.sendCount, 0)

        let valid = await h.submitEmail(" anna@acme.org ")
        XCTAssertEqual(valid, .valid)
        let body = try XCTUnwrap(h.sentBody())
        XCTAssertEqual(body["email"], "anna@acme.org")
        XCTAssertEqual(body["content"], "Where is my order?")
        XCTAssertTrue(h.thread.heldMessages.isEmpty)
        XCTAssertTrue(h.thread.emailKnown)
        XCTAssertEqual(h.thread.gate, .none, "a known contact in a running thread skips the step")
    }

    func testPreChatFormSplitsTheAnswers() async throws {
        let fields: JSONValue = ["fields": [
            ["name": "name", "type": "text", "required": true],
            ["name": "email", "type": "email", "required": true],
            ["name": "company", "type": "text", "required": false],
        ]]
        let h = Harness(config: Fixtures.config(["preChatFormEnabled": true, "preChatFormFields": fields, "emailCollectEnabled": true]))
        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer()))
        await h.start()
        guard case .preChatForm(let asked) = h.thread.gate else { return XCTFail("expected the form") }
        XCTAssertEqual(asked.map(\.name), ["name", "email", "company"])

        await h.send("Hi")
        let errors = await h.submitPreChat(["name": " ", "email": "x@"])
        XCTAssertEqual(errors, ["name": .required, "email": .invalidEmail])
        XCTAssertEqual(h.sendCount, 0)

        let ok = await h.submitPreChat(["name": "Anna", "email": "anna@acme.org", "company": "Acme"])
        XCTAssertEqual(ok, [:])
        let body = try XCTUnwrap(h.sentBody())
        XCTAssertEqual(body["name"], "Anna")
        XCTAssertEqual(body["email"], "anna@acme.org")
        XCTAssertEqual(body["preChatFormValues"], ["company": "Acme"])
        XCTAssertEqual(body["content"], "Hi")
    }

    func testFormLeavesOutEmailWhenTheServerKnowsOne() async {
        let fields: JSONValue = ["fields": [["name": "email", "type": "email", "required": true], ["name": "topic", "required": true]]]
        let h = Harness.returning(config: Fixtures.config(["preChatFormEnabled": true, "preChatFormFields": fields]))
        h.http.on(.get, "/api/widget/conversations", .ok(["conversationId": nil, "emailKnown": true]))
        await h.start()
        guard case .preChatForm(let asked) = h.thread.gate else { return XCTFail("expected the form") }
        XCTAssertEqual(asked.map(\.name), ["topic"])
    }

    /// A form switched on without fields counts as no form: the email step
    /// shows when the inbox asks for an email, as on the web.
    func testAFormWithoutFieldsLeavesTheEmailStep() async {
        let h = Harness(config: Fixtures.config(["preChatFormEnabled": true, "preChatFormFields": ["fields": []], "emailCollectEnabled": true]))
        await h.start()
        XCTAssertEqual(h.thread.gate, .emailCollect)
        let none = Harness(config: Fixtures.config(["preChatFormEnabled": true, "preChatFormFields": ["fields": []], "emailCollectEnabled": false]))
        await none.start()
        XCTAssertEqual(none.thread.gate, ThreadGate.none)
    }

    func testBotCollectsTheFieldsInTheThread() async throws {
        var overrides = Fixtures.botOn
        overrides["letBotCollectPreChatFields"] = true
        overrides["emailCollectEnabled"] = true
        overrides["preChatFormEnabled"] = true
        overrides["preChatFormFields"] = ["fields": [["name": "email", "type": "email", "required": true]]]
        let h = Harness(config: Fixtures.config(overrides))
        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer(botWillReply: true)))
        await h.start()
        XCTAssertEqual(h.thread.gate, .none)
        await h.send("Hello")
        XCTAssertEqual(h.sendCount, 1)
        XCTAssertNil(try XCTUnwrap(h.sentBody())["email"])
        XCTAssertTrue(h.thread.botThinking, "the bot answers: its typing indicator holds")
    }

    func testMissingFieldsRecoveryStartsOverAsANewVisitor() async throws {
        let fields: JSONValue = ["fields": [["name": "email", "type": "email", "required": true]]]
        let h = Harness(
            config: Fixtures.config(["preChatFormEnabled": true, "preChatFormFields": fields]),
            stored: StoredVisitor(bearer: Fixtures.otherBearer)
        )
        h.http.enqueue(.post, "/api/widget/messages", .refused(400, missingFields: ["email"]))
        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer()))
        await h.start()
        XCTAssertEqual(h.state.identity, .anonymousKnown)
        XCTAssertEqual(h.thread.gate, .preChatForm(fields: WidgetConfig(json: Fixtures.config(["preChatFormEnabled": true, "preChatFormFields": fields])).preChatFields),
                       "a stored bearer on an empty thread is not trusted to skip the form")
        _ = await h.submitPreChat(["email": "anna@acme.org"])
        XCTAssertEqual(h.sendCount, 0, "nothing was held yet")
        await h.send("Hello")
        XCTAssertEqual(h.sendCount, 1)

        // The stored bearer named a deleted contact: the server asks again.
        XCTAssertEqual(h.state.identity, .anonymousNew)
        XCTAssertNil(h.store.current.bearer)
        XCTAssertEqual(h.thread.heldMessages, ["Hello"])
        XCTAssertEqual(h.thread.missingFields, ["email"])
        XCTAssertTrue(h.thread.pending.isEmpty)
        guard case .preChatForm = h.thread.gate else { return XCTFail("the form shows again") }

        _ = await h.submitPreChat(["email": "anna@acme.org"])
        XCTAssertEqual(h.sendCount, 2)
        let second = try XCTUnwrap(h.sentBody(1))
        XCTAssertNotEqual(second["contactIdentifier"], .string(Fixtures.otherBearer), "a fresh placeholder goes out")
        XCTAssertEqual(second["email"], "anna@acme.org")
        XCTAssertEqual(h.store.current.bearer, Fixtures.bearer)
    }

    /// The server wants the form, but the config this device loaded has none
    /// (the owner switched it on after the load): the config is asked once
    /// past every cache and the form shows. One fresh fetch per refusal: a
    /// config that knows the form is not asked again, and one that still has
    /// none leaves the message refused.
    func testAFormRefusalWithAConfigWithoutAFormAsksTheConfigAfresh() async throws {
        let fields: JSONValue = ["fields": [["name": "email", "type": "email", "required": true]]]
        let h = Harness(stored: StoredVisitor(bearer: Fixtures.otherBearer))
        h.http.on(.post, "/api/widget/messages", .refused(400, code: "pre_chat_required"))
        await h.start()
        XCTAssertEqual(h.thread.gate, .none)
        XCTAssertEqual(h.http.count(.get, "/api/widget/config"), 1)
        h.http.on(.get, "/api/widget/config", .ok(Fixtures.config(["preChatFormEnabled": true, "preChatFormFields": fields])))

        await h.send("Hello")
        XCTAssertEqual(h.http.count(.get, "/api/widget/config"), 2)
        let fresh = try XCTUnwrap(h.http.requests(.get, "/api/widget/config").last?.queryValue("fresh"))
        XCTAssertFalse(fresh.isEmpty)
        XCTAssertNil(h.http.requests(.get, "/api/widget/config").first?.queryValue("fresh"), "only the refusal asks past the cache")
        XCTAssertEqual(h.thread.heldMessages, ["Hello"])
        XCTAssertTrue(h.thread.pending.isEmpty)
        guard case .preChatForm = h.thread.gate else { return XCTFail("the form shows") }

        // The config in hand knows the form now: the next refusal asks nothing.
        _ = await h.submitPreChat(["email": "anna@acme.org"])
        XCTAssertEqual(h.sendCount, 2)
        XCTAssertEqual(h.http.count(.get, "/api/widget/config"), 2)
        guard case .preChatForm = h.thread.gate else { return XCTFail("the form shows again") }

        // A fresh config without a form either: one fetch, then refused.
        let other = Harness(stored: StoredVisitor(bearer: Fixtures.otherBearer))
        other.http.on(.post, "/api/widget/messages", .refused(400, code: "pre_chat_required"))
        await other.start()
        await other.send("Hello")
        XCTAssertEqual(other.http.count(.get, "/api/widget/config"), 2)
        XCTAssertEqual(other.sendCount, 1)
        XCTAssertEqual(other.thread.gate, .none)
        XCTAssertEqual(other.thread.pending.map(\.state), [.failed])
        XCTAssertEqual(other.thread.pending.first?.error, .rejected)
    }

    /// A message written from a help center article carries it as
    /// `context`, in the shape the help center's chat sends, on every try;
    /// its pending row shows the article. Other messages carry none.
    func testAMessageFromAnArticleCarriesItsContextOnEveryTry() async throws {
        let h = Harness.returning()
        h.restoreOpen()
        h.http.enqueue(.post, "/api/widget/messages", .refused(429))
        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer()))
        await h.start()
        let article = HelpArticleRef(url: "https://help.acme.com/hc/returns", title: "Returns")
        _ = h.engine.send("Can I send it back?", article: article)
        await h.engine.waitForDeliveries()
        let row = try XCTUnwrap(h.thread.pending.first)
        XCTAssertEqual(row.state, .failed)
        XCTAssertEqual(row.helpArticle, article)
        await h.retry(pendingUuid: row.uuid)
        let context: JSONValue = ["hc_source": "help_center", "hc_article_url": "https://help.acme.com/hc/returns", "hc_article_title": "Returns"]
        XCTAssertEqual(h.sentBody(0)?["context"], context)
        XCTAssertEqual(h.sentBody(1)?["context"], context, "the retry carries it too")
        await h.send("And another thing")
        XCTAssertNil(h.sentBody(2)?["context"])
    }

    func testClosedRefusalMakesTheChatReadOnly() async {
        let h = Harness()
        h.http.on(.post, "/api/widget/messages", .refused(403, code: "conversation_closed"))
        await h.start()
        await h.send("Hello")
        XCTAssertTrue(h.thread.closed)
        XCTAssertTrue(h.thread.pending.isEmpty, "the text is not offered again")
        XCTAssertFalse(h.thread.canSend)
    }

    func testRefusalsMapToTheirOwnFailures() async {
        let cases: [(HttpResult, SendFailure)] = [
            (.refused(413, code: "message_too_long"), .messageTooLong),
            (.refused(429, code: "new_conversation_limit"), .newConversationLimit),
            (.refused(429), .rateLimited),
            (.refused(403, code: "monthly_conversation_limit"), .monthlyConversationLimit),
            (.refused(409), .conversationResolved),
            (.refused(400), .rejected),
        ]
        for (answer, failure) in cases {
            let h = Harness()
            h.http.on(.post, "/api/widget/messages", answer)
            await h.start()
            await h.send("Hello")
            XCTAssertEqual(h.thread.pending.first?.state, .failed)
            XCTAssertEqual(h.thread.pending.first?.error, failure)
            XCTAssertEqual(h.sendCount, 1, "a 4xx is final")
        }
    }
}
