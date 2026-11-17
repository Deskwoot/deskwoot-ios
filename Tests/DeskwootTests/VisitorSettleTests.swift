import XCTest
@testable import Deskwoot

/// What waits for the visitor to settle, and what goes on by itself when
/// the step before the chat goes away: a notification tap opens only the
/// visitor's own conversation and only once their conversations are known;
/// held texts are sent when the step disappears without the visitor
/// leaving it; "Start a new conversation" and the step's answers belong to
/// the send that carried them; a visitor's end reaches the UI at once.
@MainActor
final class VisitorSettleTests: XCTestCase {
    private let verify = "/api/widget/identity/verify"

    /// The restore names `restored`; the list has `listed`.
    private func conversations(_ h: Harness, restored: String = "c1", listed: [String]) {
        h.http.on(.get, "/api/widget/conversations") { request in
            if request.queryValue("list") == "1" {
                let rows: [JSONValue] = listed.enumerated().map { index, id in
                    ["id": .string(id), "status": "OPEN", "lastActivityAt": .string(Fixtures.date(Double(index))), "unread": 0]
                }
                return .ok(["conversations": .array(rows)])
            }
            return .ok(["conversationId": .string(restored), "status": "OPEN", "resolvedAt": nil, "unreadCount": 0, "latestAgentMessage": nil])
        }
    }

    // MARK: A notification tap opens on load

    func testAColdStartTapOpensTheTappedConversation() async {
        let h = Harness.returning()
        conversations(h, listed: ["c1", "c2"])
        let boot = Task { await h.engine.start() }
        // The tap comes before the store was read.
        h.engine.requestOpen("c2")
        XCTAssertEqual(h.state.pendingOpen, "c2", "the messenger shows its loading state meanwhile")
        await boot.value
        await settle()
        XCTAssertEqual(h.thread.conversationId, "c2", "the tapped conversation, not the restored one")
        XCTAssertNil(h.state.pendingOpen)
        XCTAssertEqual(h.store.current.lastConversationId, "c2")
    }

    func testAColdStartTapForADormantUserWaitsForTheirIdentify() async {
        let h = Harness(stored: StoredVisitor(bearer: Fixtures.bearer, verifiedExternalId: "u_42"))
        conversations(h, listed: ["c1", "c2"])
        h.http.on(.post, verify, .ok(["contactIdentifier": .string(Fixtures.bearer), "name": "Anna", "email": nil]))
        await h.start()
        h.engine.requestOpen("c2")
        await settle()
        XCTAssertEqual(h.state.pendingOpen, "c2", "a stored user waits for the app's identify")
        XCTAssertNil(h.thread.conversationId, "never the anonymous visitor's chat meanwhile")
        await h.engine.identify(DeskwootUser(identifier: "u_42", identifierHash: Fixtures.hash))
        await settle()
        XCTAssertEqual(h.thread.conversationId, "c2", "the tapped conversation")
        XCTAssertNil(h.state.pendingOpen)
    }

    func testATapWaitsForTheIdentifyOfThisLaunchToAnswer() async {
        let h = Harness()
        conversations(h, restored: "c5", listed: ["c5", "c6"])
        let answer = Gate()
        h.http.on(.post, verify) { _ in
            await answer.wait()
            return .ok(["contactIdentifier": .string(Fixtures.otherBearer), "name": "Anna", "email": nil])
        }
        await h.start()
        let identify = Task { await h.engine.identify(DeskwootUser(identifier: "u_42", identifierHash: Fixtures.hash)) }
        await settle()
        h.engine.requestOpen("c6")
        await settle()
        XCTAssertEqual(h.state.pendingOpen, "c6", "the verification has not answered")
        answer.open()
        await identify.value
        await settle()
        XCTAssertEqual(h.thread.conversationId, "c6")
    }

    /// Whether a conversation is the visitor's: unknown (nil) until the
    /// visitor has settled, then true for one the restore or the list named
    /// and false for any other. A tap waits for the answer, never guesses.
    func testOwnershipIsUnknownUntilTheVisitorHasSettled() async {
        let h = Harness.returning()
        let answer = Gate()
        h.http.on(.get, "/api/widget/conversations") { request in
            if request.queryValue("list") == "1" {
                return .ok(["conversations": [["id": "c2", "status": "OPEN", "lastActivityAt": .string(Fixtures.date(1)), "unread": 0]]])
            }
            await answer.wait()
            return .ok(["conversationId": "c1", "status": "OPEN"])
        }
        let starting = Task { await h.start() }
        await waitUntil { h.http.requests(.get, "/api/widget/conversations").contains { $0.queryValue("list") == nil } }
        XCTAssertNil(h.engine.ownsConversation("c1"))
        XCTAssertNil(h.engine.ownsConversation("c9"))
        h.engine.requestOpen("c2")
        XCTAssertEqual(h.state.pendingOpen, "c2", "the tap waits")
        answer.open()
        await starting.value
        XCTAssertEqual(h.engine.ownsConversation("c1"), true, "the restore named it")
        XCTAssertEqual(h.engine.ownsConversation("c2"), true, "the list named it")
        XCTAssertEqual(h.engine.ownsConversation("c9"), false)
        XCTAssertNil(h.state.pendingOpen)
        XCTAssertEqual(h.thread.conversationId, "c2")
    }

    // MARK: A tap's visitor key

    private let annaKey = VisitorKey.of(Fixtures.bearer)

    func testTheVisitorKeyIsTheStartOfTheBearersSHA256() {
        // printf %s 'abc' | shasum -a 256: ba7816bf8f01cfea414140de5dae2223...
        XCTAssertEqual(VisitorKey.of("abc"), "ba7816bf8f01cfea")
        // The vector the server's test pins.
        XCTAssertEqual(VisitorKey.of("wb_" + String(repeating: "a", count: 43)), "b543967f6eccfbc8")
        XCTAssertEqual(VisitorKey.of(Fixtures.bearer).count, 16)
        let payload: [AnyHashable: Any] = ["deskwoot": ["conversationId": "c1", "widgetToken": "wt", "visitor": "BA7816BF8F01CFEA"]]
        XCTAssertEqual(PushPayload(userInfo: payload)?.visitor, "ba7816bf8f01cfea")
        XCTAssertNil(PushPayload(userInfo: ["deskwoot": ["conversationId": "c1", "widgetToken": "wt"]])?.visitor)
    }

    /// The key says the conversation is the visitor's: it opens once the
    /// visitor has settled, also when the list does not name it, and it
    /// becomes the last conversation once the server showed its rows.
    func testATapWithTheVisitorsKeyOpensItsConversation() async {
        let h = Harness.returning()
        conversations(h, listed: ["c1"])
        rows(h, of: "c7")
        let boot = Task { await h.engine.start() }
        h.engine.requestOpen("c7", source: .push(visitorKey: annaKey))
        XCTAssertEqual(h.state.pendingOpen, "c7")
        await boot.value
        await settle()
        XCTAssertEqual(h.thread.conversationId, "c7")
        XCTAssertNil(h.state.pendingOpen)
        await waitUntil { h.store.current.lastConversationId == "c7" }
        XCTAssertNil(h.engine.refusedTap)
    }

    /// The server answers a conversation of another contact with an empty
    /// list, never a refusal: the first empty answer of a tapped
    /// conversation nobody confirmed as the visitor's ends on the start
    /// page. The id is never stored, and the visitor's own conversation
    /// comes back.
    func testATappedConversationTheServerShowsNoRowOfIsNotTheVisitors() async {
        let h = Harness.returning()
        conversations(h, listed: ["c1"])
        rows(h, of: "c1")
        await h.start()
        await waitUntil { h.store.current.lastConversationId == "c1" }
        h.engine.requestOpen("c_of_ben", source: .push(visitorKey: annaKey))
        await waitUntil { h.pollCount(of: "c_of_ben") >= 1 }
        await settle()
        XCTAssertEqual(h.engine.refusedTap, "c_of_ben", "its first answer was empty")
        XCTAssertNotEqual(h.thread.conversationId, "c_of_ben", "the thread let go of it")
        XCTAssertNotEqual(h.store.current.lastConversationId, "c_of_ben", "never stored")
        await waitUntil { h.thread.conversationId == "c1" }
        XCTAssertEqual(h.store.current.lastConversationId, "c1", "the visitor's own conversation is back")
    }

    /// Answers the polls of `id` with one team reply.
    private func rows(_ h: Harness, of id: String) {
        h.http.on(.get, "/api/widget/messages") { request in
            guard request.queryValue("conversationId") == id else { return .ok(Fixtures.poll([])) }
            return .ok(Fixtures.poll([Fixtures.agentRow("a_\(id)", content: "Your parcel left today", conversationId: id)]))
        }
    }

    /// A push without a key, or with another visitor's, never opens a
    /// conversation: the start page shows at once, and the forgotten
    /// visitor's pending removal goes now.
    func testATapForAForgottenVisitorShowsTheStartPageAndSendsTheirRemoval() async {
        let remove = "/api/widget/push/devices/remove"
        let h = Harness.returning()
        conversations(h, listed: ["c1", "c2"])
        h.http.on(.post, "/api/widget/push/devices", .ok(["ok": true]))
        h.http.on(.post, remove, .offline)
        h.store.recordRemoval("bearer_of_ben")
        await h.start()
        h.engine.setPushToken(String(repeating: "ab", count: 32))
        await waitUntil { h.http.count(.post, remove) == 1 }
        await settle()
        XCTAssertEqual(h.store.removalList, ["bearer_of_ben"], "its first try got no answer")

        h.engine.requestOpen("c2", source: .push(visitorKey: nil))
        await settle()
        XCTAssertNil(h.state.pendingOpen, "a push without a key is decided at once")
        XCTAssertEqual(h.thread.conversationId, "c1", "nothing opens")

        h.http.on(.post, remove, .ok(["ok": true]))
        h.engine.requestOpen("c_of_ben", source: .push(visitorKey: VisitorKey.of("bearer_of_ben")))
        await settle()
        XCTAssertNil(h.state.pendingOpen)
        XCTAssertEqual(h.thread.conversationId, "c1")
        XCTAssertEqual(h.pollCount(of: "c_of_ben"), 0, "never asked for")
        await waitUntil { h.http.count(.post, remove) == 2 }
        await waitUntil { h.store.removalList.isEmpty }
    }

    /// The stored user who waits for `identify` has not settled: their
    /// tap waits, and opens once `identify` of that user verified them.
    func testATapForTheStoredUserWaitsForTheirIdentify() async {
        let h = Harness(stored: StoredVisitor(bearer: Fixtures.bearer, verifiedExternalId: "u_42"))
        conversations(h, listed: ["c1", "c2"])
        h.http.on(.post, verify, .ok(["contactIdentifier": .string(Fixtures.bearer), "name": "Anna", "email": nil]))
        await h.start()
        h.engine.requestOpen("c2", source: .push(visitorKey: annaKey))
        await h.clock.advance(by: 5)
        XCTAssertEqual(h.state.pendingOpen, "c2", "waits for identify")
        XCTAssertNil(h.thread.conversationId)
        await h.engine.identify(DeskwootUser(identifier: "u_42", identifierHash: Fixtures.hash))
        await settle()
        XCTAssertEqual(h.thread.conversationId, "c2")
        XCTAssertNil(h.state.pendingOpen)
    }

    /// The wait for `identify` ends after 10 s, at an identify of another
    /// user and at a logout: the tap is dropped.
    func testATapForTheStoredUserIsDroppedAfterTenSecondsOrAnotherUser() async {
        let h = Harness(stored: StoredVisitor(bearer: Fixtures.bearer, verifiedExternalId: "u_42"))
        conversations(h, listed: ["c1", "c2"])
        await h.start()
        h.engine.requestOpen("c2", source: .push(visitorKey: annaKey))
        await h.clock.advance(by: 9)
        XCTAssertEqual(h.state.pendingOpen, "c2")
        await h.clock.advance(by: 1.5)
        XCTAssertNil(h.state.pendingOpen, "10 s passed")
        XCTAssertNil(h.thread.conversationId, "nothing opened")
        XCTAssertEqual(h.engine.tapWaitRanOut, "c2", "an open messenger keeps what it showed")

        let other = Harness(stored: StoredVisitor(bearer: Fixtures.bearer, verifiedExternalId: "u_42"))
        conversations(other, listed: ["c1", "c2"])
        other.http.on(.post, verify, .ok(["contactIdentifier": .string(Fixtures.otherBearer), "name": "Ben", "email": nil]))
        await other.start()
        other.engine.requestOpen("c2", source: .push(visitorKey: annaKey))
        await other.engine.identify(DeskwootUser(identifier: "u_77", identifierHash: Fixtures.hash))
        await settle()
        XCTAssertNil(other.state.pendingOpen, "another user: Anna's tap is dropped")
        XCTAssertNotEqual(other.thread.conversationId, "c2")
        XCTAssertNil(other.engine.tapWaitRanOut, "the start page, not what showed before")
    }

    /// `identify` of the stored user, before the session took them back,
    /// makes their key this visitor's at once: their tap then waits for the
    /// identify without a time limit.
    func testAnIdentifyOfTheStoredUserMakesTheirKeyTheVisitorsAtOnce() async {
        let h = Harness(stored: StoredVisitor(bearer: Fixtures.bearer, verifiedExternalId: "u_42"))
        conversations(h, listed: ["c1", "c2"])
        h.http.on(.post, verify, .ok(["contactIdentifier": .string(Fixtures.bearer), "name": "Anna", "email": nil]))
        await h.start()
        h.engine.requestOpen("c2", source: .push(visitorKey: annaKey))
        await h.clock.advance(by: 5)
        XCTAssertEqual(h.engine.pushOwner(visitorKey: annaKey), .dormant)
        let anna = DeskwootUser(identifier: "u_42", identifierHash: Fixtures.hash)
        // The app's call: the identify itself runs a moment later.
        let ticket = h.engine.identifyTicket(for: anna)
        XCTAssertEqual(h.engine.pushOwner(visitorKey: annaKey), .current, "theirs from the call on")
        await h.clock.advance(by: 6)
        XCTAssertEqual(h.state.pendingOpen, "c2", "past 10 s from the tap, still waiting for the identify")
        if let ticket { await h.engine.identify(anna, ticket: ticket) }
        await settle()
        XCTAssertEqual(h.thread.conversationId, "c2")
    }

    /// A stored anonymous visitor's key is theirs once the store was read,
    /// before the first request answered: a tap with it waits for their
    /// conversations, then opens.
    func testAStoredAnonymousVisitorsKeyIsTheirsBeforeTheFirstAnswer() async {
        let h = Harness.returning()
        conversations(h, listed: ["c1", "c2"])
        let config = Gate()
        h.http.on(.get, "/api/widget/config") { _ in
            await config.wait()
            return .ok(Fixtures.config())
        }
        let boot = Task { await h.engine.start() }
        await waitUntil { h.engine.localLoaded }
        XCTAssertEqual(h.engine.pushOwner(visitorKey: annaKey), .current, "the store was read, nothing has answered")
        h.engine.requestOpen("c2", source: .push(visitorKey: annaKey))
        XCTAssertEqual(h.state.pendingOpen, "c2", "it waits for the visitor's conversations")
        config.open()
        await boot.value
        await settle()
        XCTAssertEqual(h.thread.conversationId, "c2")
    }

    /// The same user verified under a new bearer: a push still on its way
    /// with the bearer it replaced is theirs, until the visitor ends.
    func testAPushForTheBearerTheUsersVerificationReplacedIsStillTheirs() async {
        let h = Harness(stored: StoredVisitor(bearer: Fixtures.bearer, verifiedExternalId: "u_42"))
        h.http.on(.post, verify, .ok(["contactIdentifier": .string(Fixtures.otherBearer), "name": "Anna", "email": nil]))
        await h.start()
        await h.engine.identify(DeskwootUser(identifier: "u_42", identifierHash: Fixtures.hash))
        await settle()
        XCTAssertEqual(h.engine.realBearer, Fixtures.otherBearer, "the verification named a new bearer")
        XCTAssertEqual(h.engine.pushOwner(visitorKey: VisitorKey.of(Fixtures.otherBearer)), .current)
        XCTAssertEqual(h.engine.pushOwner(visitorKey: annaKey), .current, "a push with the replaced bearer's key")
        h.engine.logout()
        XCTAssertEqual(h.engine.pushOwner(visitorKey: annaKey), .forgotten)
    }

    func testATapForAConversationThatIsNotTheVisitorsShowsTheStartPage() async {
        let h = Harness.returning()
        conversations(h, listed: ["c1"])
        await h.start()
        h.engine.requestOpen("c_of_someone_else")
        await settle()
        XCTAssertNil(h.state.pendingOpen, "decided")
        XCTAssertEqual(h.thread.conversationId, "c1", "the visitor's own thread stays")
        XCTAssertEqual(h.store.current.lastConversationId, "c1", "an unknown id is never stored")
        XCTAssertEqual(h.pollCount(of: "c_of_someone_else"), 0, "and never asked for")
    }

    func testLogoutDropsAWaitingTap() async {
        let h = Harness(stored: StoredVisitor(bearer: Fixtures.bearer, verifiedExternalId: "u_42"))
        conversations(h, listed: ["c1", "c2"])
        await h.start()
        h.engine.requestOpen("c2")
        h.engine.logout()
        XCTAssertNil(h.state.pendingOpen)
        await settle()
        XCTAssertNil(h.thread.conversationId)
    }

    func testACookielessVisitorOfAnEarlierLaunchGetsTheStartPage() async {
        // The process that registered the phone is gone: so is its visitor.
        let h = Harness(config: Fixtures.config(["cookielessEnabled": true]))
        await h.start()
        h.engine.requestOpen("c1")
        await settle()
        XCTAssertNil(h.state.pendingOpen)
        XCTAssertNil(h.thread.conversationId)
    }

    // MARK: Held texts when the step goes away by itself

    func testAHeldTextGoesOutWhenALateIdentifyVerifiesTheVisitor() async {
        let h = Harness(config: Fixtures.config(["emailCollectEnabled": true]))
        h.http.on(.post, verify, .ok(["contactIdentifier": .string(Fixtures.otherBearer), "name": "Anna", "email": nil]))
        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer(bearer: Fixtures.otherBearer)))
        await h.start()
        XCTAssertEqual(h.engine.send("Where is my parcel?"), .held)
        XCTAssertEqual(h.thread.gate, .emailCollect)
        await h.engine.identify(DeskwootUser(identifier: "u_42", identifierHash: Fixtures.hash))
        await h.engine.waitForDeliveries()
        await settle()
        XCTAssertEqual(h.thread.gate, .none, "a verified user needs no email step")
        XCTAssertTrue(h.thread.heldMessages.isEmpty)
        XCTAssertEqual(h.sentBody()?["content"], "Where is my parcel?", "sent as the verified user's message")
        XCTAssertEqual(h.sentBody()?["contactIdentifier"], .string(Fixtures.otherBearer))
    }

    func testHeldTextsGoOutInOrderWhenTheInboxSwitchesTheStepOff() async {
        let h = Harness(config: Fixtures.config(["emailCollectEnabled": true]))
        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer()))
        await h.start()
        _ = h.engine.send("One")
        _ = h.engine.send("Two")
        h.http.on(.get, "/api/widget/config", .ok(Fixtures.config(["emailCollectEnabled": false])))
        await h.engine.refresh()
        await h.engine.waitForDeliveries()
        XCTAssertEqual(h.sentBody(0)?["content"], "One")
        XCTAssertEqual(h.sentBody(1)?["content"], "Two")
        XCTAssertTrue(h.thread.heldMessages.isEmpty)
    }

    func testAHeldTextGoesIntoTheConversationOpenedWhileTheStepShowed() async {
        let h = Harness.returning(config: Fixtures.config(["emailCollectEnabled": true]))
        conversations(h, listed: ["c1", "c2"])
        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer(conversationId: "c2")))
        await h.start()
        // A returning visitor whose new conversation asks for the email first.
        h.engine.startNewConversation()
        XCTAssertEqual(h.engine.send("Is it in stock?"), .held)
        h.engine.openConversation("c2")
        await h.engine.waitForDeliveries()
        XCTAssertEqual(h.sentBody()?["content"], "Is it in stock?")
        XCTAssertEqual(h.sentBody()?["conversationId"], "c2", "into the conversation opened")
    }

    func testLeavingTheStepOnPurposeKeepsTheTextsForTheField() async {
        let h = Harness(config: Fixtures.config(["emailCollectEnabled": true]))
        await h.start()
        _ = h.engine.send("One")
        h.engine.cancelGate()
        await settle()
        XCTAssertEqual(h.sendCount, 0, "the UI puts them back into the field")
    }

    // MARK: "Start a new conversation" belongs to the send that carried it

    func testAnAnswerForTheLeftConversationKeepsStartNew() async {
        let h = Harness.returning()
        h.restoreOpen("c1")
        let answer = Gate()
        h.http.enqueue(.post, "/api/widget/messages") { _ in
            await answer.wait()
            return .ok(Fixtures.sendAnswer(conversationId: "c1"))
        }
        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer(conversationId: "c9")))
        await h.start()
        _ = h.engine.send("Still about c1")
        await settle()
        h.engine.startNewConversation()
        answer.open()
        await h.engine.waitForDeliveries()
        XCTAssertTrue(h.engine.forceNew, "the success of c1's send changes nothing")
        await h.send("A new question")
        XCTAssertEqual(h.sentBody(1)?["forceNewConversation"], true)
        XCTAssertEqual(h.sentBody(1)?["conversationId"], .null)
        XCTAssertFalse(h.engine.forceNew, "its own success clears it")
    }

    /// "Start a new conversation" while the first message of a thread
    /// without a conversation is still on its way: the new thread stays
    /// empty and new, and the next message starts its own conversation.
    func testANewConversationWhileTheFirstMessageIsOnItsWayStaysNew() async {
        let h = Harness.returning()
        await h.start()
        let answer = Gate()
        h.http.enqueue(.post, "/api/widget/messages") { _ in
            await answer.wait()
            return .ok(Fixtures.sendAnswer(conversationId: "c9"))
        }
        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer(conversationId: "c10")))
        _ = h.engine.send("First question")
        await settle()
        h.engine.startNewConversation()
        XCTAssertTrue(h.thread.pending.isEmpty, "the new thread is empty")
        answer.open()
        await h.engine.waitForDeliveries()
        await settle()
        XCTAssertNil(h.thread.conversationId, "never pulled into the conversation the first message made")
        XCTAssertTrue(h.thread.pending.isEmpty)
        XCTAssertTrue(h.engine.forceNew, "still a new conversation")
        await h.send("Second question")
        XCTAssertEqual(h.sentBody(1)?["forceNewConversation"], true)
        XCTAssertEqual(h.sentBody(1)?["conversationId"], .null)
        XCTAssertEqual(h.thread.conversationId, "c10")
    }

    func testTheStepsAnswersStayUntilTheirOwnSendSucceeds() async {
        let h = Harness.returning(config: Fixtures.config(["emailCollectEnabled": true]))
        h.restoreOpen("c1")
        let answer = Gate()
        h.http.enqueue(.post, "/api/widget/messages") { _ in
            await answer.wait()
            return .ok(Fixtures.sendAnswer(conversationId: "c1"))
        }
        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer(conversationId: "c9")))
        await h.start()
        _ = h.engine.send("Still about c1")
        await settle()
        h.engine.startNewConversation()
        XCTAssertEqual(h.engine.send("New question"), .held)
        XCTAssertEqual(h.engine.submitEmail("anna@acme.org"), .valid)
        answer.open()
        await h.engine.waitForDeliveries()
        let second = h.sentBody(1)
        XCTAssertEqual(second?["email"], "anna@acme.org", "the answers went out with their own send")
        XCTAssertEqual(second?["forceNewConversation"], true)
        XCTAssertNil(h.engine.collectedValues)
        XCTAssertEqual(h.thread.gate, .none, "the form does not come back")
    }

    // MARK: A visitor's end reaches the UI at once

    func testEveryEndOfAVisitorIsToldAtOnceAndInOrder() async {
        let h = Harness(stored: StoredVisitor(bearer: Fixtures.bearer, verifiedExternalId: "u_42"))
        h.restoreOpen()
        h.http.on(.post, verify, .ok(["contactIdentifier": .string(Fixtures.bearer), "name": "Anna", "email": nil]))
        var told: [VisitorEnd] = []
        h.engine.onVisitorEnded = { told.append($0) }
        await h.start()
        await h.engine.identify(DeskwootUser(identifier: "u_42", identifierHash: Fixtures.hash))
        XCTAssertEqual(told, [], "the stored user named: nothing ends")
        XCTAssertEqual(h.state.identity, .verified(externalId: "u_42"))
        // identify(B): A ends before the call returns, before any await.
        h.http.on(.post, verify, .ok(["contactIdentifier": .string(Fixtures.otherBearer), "name": "Ben", "email": nil]))
        let ben = DeskwootUser(identifier: "u_7", identifierHash: Fixtures.hash)
        let ticket = h.engine.identifyTicket(for: ben)
        XCTAssertEqual(told, [.shown], "told during the call")
        XCTAssertEqual(h.state.visitorGeneration, 1)
        XCTAssertNil(h.store.current.bearer, "A's data is gone")
        if let ticket { await h.engine.identify(ben, ticket: ticket) }
        h.engine.logout()
        XCTAssertEqual(told, [.shown, .shown])
        XCTAssertEqual(h.state.visitorGeneration, 2)
    }

    func testADormantUserReplacedByAnotherEndsWithoutTouchingTheScreen() async {
        let h = Harness(stored: StoredVisitor(bearer: Fixtures.bearer, verifiedExternalId: "u_42"))
        h.http.on(.post, verify, .ok(["contactIdentifier": .string(Fixtures.otherBearer), "name": "Ben", "email": nil]))
        var told: [VisitorEnd] = []
        h.engine.onVisitorEnded = { told.append($0) }
        await h.start()
        _ = h.engine.identifyTicket(for: DeskwootUser(identifier: "u_7", identifierHash: Fixtures.hash))
        XCTAssertEqual(told, [.stored], "only what the stored user left on the device")
        XCTAssertNil(h.engine.dormant)
    }
}

extension Harness {
    /// Polls that named this conversation.
    func pollCount(of conversationId: String) -> Int {
        http.requests(.get, "/api/widget/messages").filter { $0.queryValue("conversationId") == conversationId }.count
    }
}
