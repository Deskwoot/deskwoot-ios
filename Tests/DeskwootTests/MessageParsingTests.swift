import XCTest
@testable import Deskwoot

final class MessageParsingTests: XCTestCase {
    func testRolesFollowTheWebRule() throws {
        let visitor = try XCTUnwrap(Message.parse(Fixtures.row("1", "INCOMING")))
        let bot = try XCTUnwrap(Message.parse(Fixtures.botReply("2")))
        let agent = try XCTUnwrap(Message.parse(Fixtures.agentRow("3")))
        let system = try XCTUnwrap(Message.parse(Fixtures.row("4", "ACTIVITY", attrs: ["activityKind": "agent_joined", "agentName": "Mia"])))
        let template = try XCTUnwrap(Message.parse(Fixtures.row("5", "TEMPLATE")))
        XCTAssertEqual(visitor.role, .visitor)
        XCTAssertEqual(bot.role, .bot)
        XCTAssertEqual(bot.sender.name, "Fynn")
        XCTAssertEqual(agent.role, .agent)
        XCTAssertEqual(agent.sender, MessageSender(name: "Mia", avatarUrl: nil, kind: .agent))
        XCTAssertEqual(system.role, .system)
        XCTAssertEqual(system.agentName, "Mia")
        XCTAssertEqual(template.role, .agent, "an unknown type reads as OUTGOING")
    }

    func testQuestionResolvedLineIsTheVisitorsOwnChoice() throws {
        let line = try XCTUnwrap(Message.parse(Fixtures.row(
            "r", "ACTIVITY", content: "Question answered",
            attrs: ["activityKind": "resolved_by_contact", "source": "fynn_resolved"]
        )))
        XCTAssertEqual(line.role, .visitor)
        XCTAssertTrue(line.questionResolved)
        XCTAssertNil(line.content)
    }

    func testAttributesAndCards() throws {
        let row = Fixtures.botReply("b", extra: [
            "buttons": [["label": "A"], ["label": " "], ["label": "B"], ["label": "C"], ["label": "D"], ["label": "E"], ["label": "F"]],
            "fynnEnd": ["resolved": "Frage geklärt", "team": "Team", "teamAway": nil],
            "trackingCard": ["trackingUrl": "https://track.example/1", "status": "In Transit", "estimatedDelivery": "2026-02-30"],
            "fynnReadback": ["intro": "So:", "rows": [["label": "Name", "value": "Ann"]], "ask": "Right?"],
            "reply_to": ["message_id": "m0", "text": "earlier"],
        ])
        let message = try XCTUnwrap(Message.parse(row))
        XCTAssertEqual(message.buttons, ["A", "B", "C", "D", "E"], "empty labels go, at most 5")
        XCTAssertEqual(message.fynnEnd, FynnEnd(resolved: "Frage geklärt", team: "Team", teamAway: nil))
        XCTAssertEqual(message.trackingCard?.status, .shipped)
        XCTAssertNil(message.trackingCard?.expectedDay, "February 30 is no real day")
        XCTAssertEqual(message.readback?.rows, [ReadbackList.Row(label: "Name", value: "Ann")])
        XCTAssertEqual(message.replyTo, MessageQuote(messageId: "m0", text: "earlier"))
    }

    func testMalformedReadbackAndUnsafeTrackingLinkAreDropped() throws {
        let row = Fixtures.botReply("b", extra: [
            "fynnReadback": ["intro": "So:", "rows": [["label": "Name", "value": " "]], "ask": "Right?"],
            "trackingCard": ["trackingUrl": "javascript:alert(1)"],
        ])
        let message = try XCTUnwrap(Message.parse(row))
        XCTAssertNil(message.readback)
        XCTAssertNil(message.trackingCard)
    }

    func testFixedButtonsOnlyOnBotRows() throws {
        let agent = Fixtures.row("a", attrs: ["fynnEnd": ["resolved": "Done"]], sender: ["name": "Mia"])
        XCTAssertNil(try XCTUnwrap(Message.parse(agent)).fynnEnd)
    }

    func testAttachmentsResolveAgainstTheBase() throws {
        let row = Fixtures.row("f", "INCOMING", content: nil, attachments: [
            ["id": "att1", "fileUrl": "/api/widget/files/att1?exp=1&sig=ab", "fileName": "a.png", "fileType": "IMAGE", "contentType": "image/png"],
            ["fileUrl": "https://cdn.example/x.pdf", "fileType": "LOCATION"],
        ])
        let message = try XCTUnwrap(Message.parse(row))
        XCTAssertNil(message.content)
        XCTAssertEqual(message.attachments.count, 2)
        let base = try XCTUnwrap(URL(string: "https://deskwoot.com"))
        XCTAssertEqual(message.attachments[0].resolvedURL(base: base)?.absoluteString, "https://deskwoot.com/api/widget/files/att1?exp=1&sig=ab")
        XCTAssertTrue(message.attachments[0].isImage)
        XCTAssertEqual(message.attachments[1].kind, .file)
        XCTAssertEqual(message.attachments[1].id, "https://cdn.example/x.pdf")
    }

    func testRowsWithoutIdAreSkipped() {
        XCTAssertNil(Message.parse(["content": "hi"]))
        XCTAssertNil(Message.parse("text"))
    }

    func testVisibilityRules() {
        XCTAssertTrue(VisitorRules.isHiddenRow(["private": true]))
        XCTAssertTrue(VisitorRules.isHiddenRow(["contentAttributes": ["bot_internal": true]]))
        func activity(_ kind: String?, _ content: String) -> JSONValue {
            ["messageType": "ACTIVITY", "content": .string(content),
             "contentAttributes": kind.map { ["activityKind": .string($0)] } ?? nil]
        }
        XCTAssertTrue(VisitorRules.isVisibleActivity(activity("agent_joined", "Mia joined")))
        XCTAssertFalse(VisitorRules.isVisibleActivity(activity("assigned", "Assigned to Mia")))
        XCTAssertTrue(VisitorRules.isVisibleActivity(activity("status_changed", "Conversation resolved by Mia")))
        XCTAssertFalse(VisitorRules.isVisibleActivity(activity("status_changed", "Snoozed by Resolved Team")))
        XCTAssertFalse(VisitorRules.isVisibleActivity(activity(nil, "Label vip added")))
        XCTAssertTrue(VisitorRules.isVisibleActivity(activity(nil, "Bot transferred the conversation")))
        XCTAssertFalse(VisitorRules.isVisibleActivity(activity(nil, "Something internal")))
        XCTAssertTrue(VisitorRules.isVisibleActivity(Fixtures.agentRow("x")))
    }

    func testEndsBotTurnAndHandoverWait() throws {
        let typing = try XCTUnwrap(Message.parse(Fixtures.botTyping("t")))
        let reply = try XCTUnwrap(Message.parse(Fixtures.botReply("r")))
        let thanks = try XCTUnwrap(Message.parse(Fixtures.botReply("k", extra: ["replay_follows": true])))
        let handoff = try XCTUnwrap(Message.parse(Fixtures.row("h", "ACTIVITY", attrs: ["activityKind": "bot_handoff", "handoff": "queued"])))
        let agent = try XCTUnwrap(Message.parse(Fixtures.agentRow("a")))
        XCTAssertFalse(VisitorRules.endsBotTurn(typing))
        XCTAssertTrue(VisitorRules.endsBotTurn(reply))
        XCTAssertFalse(VisitorRules.endsBotTurn(thanks))
        XCTAssertTrue(VisitorRules.endsBotTurn(handoff))
        XCTAssertEqual(handoff.handoff, "queued")
        XCTAssertTrue(VisitorRules.endsHandoverWait(agent))
        XCTAssertFalse(VisitorRules.endsHandoverWait(reply))
    }

    func testJSONRoundTripKeepsIntegers() throws {
        let json: JSONValue = ["rating": 4, "ratio": 0.5, "flag": true, "list": [nil, "x"]]
        let text = String(decoding: json.encoded(), as: UTF8.self)
        XCTAssertEqual(text, #"{"flag":true,"list":[null,"x"],"rating":4,"ratio":0.5}"#)
        XCTAssertEqual(JSONValue.parse(json.encoded()), json)
    }
}
