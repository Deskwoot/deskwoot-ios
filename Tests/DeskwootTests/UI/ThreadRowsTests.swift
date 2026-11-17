import XCTest
@testable import Deskwoot

/// The thread's rows from the session state: grouping, faces, who lines,
/// times, day lines, dividers, activity wording, pending sends, uploads,
/// buttons and typing (design 2.10, spec C1, C2).
final class ThreadRowsTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC")!
    private let base = Date(timeIntervalSince1970: 1_800_000_000)

    private func build(
        _ rows: [JSONValue],
        config: [String: JSONValue] = [:],
        locale: String = "en",
        change: (inout ThreadState) -> Void = { _ in }
    ) -> [ThreadItem] {
        // No greeting unless a test asks for one.
        let widget = WidgetConfig(json: Fixtures.config(["greeting": .null].merging(config) { $1 }))
        var thread = ThreadState()
        thread.conversationId = "c1"
        thread.messages = MessageMerge.sorted(rows.compactMap { Message.parse($0) })
        thread.canSend = true
        change(&thread)
        let strings = Strings(locale: locale)
        return ThreadRowBuilder.build(.init(
            thread: thread, config: widget, strings: strings,
            formatting: DateFormatting(strings: strings, timeZone: utc), now: base.addingTimeInterval(600)
        ))
    }

    private func messages(_ items: [ThreadItem]) -> [MessageItem] {
        items.compactMap { if case .message(let m) = $0.content { return m } else { return nil } }
    }

    func testGroupingWhoLineFaceAndTimes() {
        let items = build([
            Fixtures.visitorRow("v1", uuid: "u1", content: "Hi", at: 0),
            Fixtures.visitorRow("v2", uuid: "u2", content: "Anyone?", at: 30),
            Fixtures.agentRow("a1", content: "Hello", at: 60),
            Fixtures.agentRow("a2", content: "How can I help?", at: 90),
        ])
        XCTAssertEqual(items.first?.content, .dayLine("Today"))
        let rows = messages(items).map(\.normalized)
        XCTAssertEqual(rows.count, 4)
        // Visitor group: time only under the last, tail only on the last, 4 pt inside the group.
        XCTAssertNil(rows[0].time)
        XCTAssertEqual(rows[1].time, "8:00 AM")
        XCTAssertFalse(rows[0].tail)
        XCTAssertTrue(rows[1].tail)
        XCTAssertEqual(items[1].bottom, 4)
        XCTAssertEqual(items[2].bottom, 14)
        // Incoming group: who line with the time of the group's last row, face on the last.
        XCTAssertEqual(rows[2].who, "Mia · 8:01 AM")
        XCTAssertNil(rows[3].who)
        XCTAssertNil(rows[2].face)
        XCTAssertEqual(rows[3].face, .initials("M"))
        // Ids follow the visitor's uuid, so the pending copy becomes the stored row in place.
        XCTAssertEqual(items[1].id, "u:u1")
        XCTAssertEqual(items[3].id, "m:a1")
    }

    func testGroupsBreakAfterThreeMinutesAndBetweenWriters() {
        let items = build([
            Fixtures.agentRow("a1", at: 0),
            Fixtures.agentRow("a2", at: 200),
            Fixtures.row("b1", content: "Bot here", at: 210, attrs: ["bot_id": "bot1"], sender: ["name": "Fynn", "avatarUrl": nil]),
        ], config: Fixtures.botOn)
        let rows = messages(items)
        XCTAssertNotNil(rows[0].who)
        XCTAssertNotNil(rows[1].who, "over 3 minutes: a new group")
        XCTAssertEqual(rows[2].who?.spaced, "Fynn · AI assistant · 8:03 AM")
        XCTAssertEqual(rows[2].face, .fynn(url: nil))
    }

    func testAIAgentBadge() {
        let row = Fixtures.row("x1", content: "Nova here", at: 0, sender: ["name": "Ignored", "avatarUrl": nil])
        var object = row.objectValue!
        object["aiAgent"] = "Nova"
        let rows = messages(build([.object(object)]))
        XCTAssertEqual(rows[0].who?.spaced, "Nova · AI agent · 8:00 AM")
        XCTAssertTrue(rows[0].whoIsAIAgent)
        XCTAssertEqual(rows[0].face, .robot)
    }

    func testDayLinesAcrossDays() {
        let items = build([
            Fixtures.agentRow("a1", at: -2 * 86400),
            Fixtures.agentRow("a2", at: -86400 + 3600),
            Fixtures.agentRow("a3", at: 0),
        ])
        let days = items.compactMap { if case .dayLine(let d) = $0.content { return d } else { return nil } }
        XCTAssertEqual(days, ["January 13", "Yesterday", "Today"])
    }

    func testDayLinesInGerman() {
        let items = build([Fixtures.agentRow("a1", at: -3 * 86400), Fixtures.agentRow("a2", at: 0)], locale: "de")
        let days = items.compactMap { if case .dayLine(let d) = $0.content { return d } else { return nil } }
        XCTAssertEqual(days, ["12. Januar", "Heute"])
        XCTAssertEqual(messages(items)[1].who, "Mia · 08:00")
    }

    func testGreetingWithStartButtonsUntilTheVisitorWrites() {
        let config: [String: JSONValue] = ["greeting": "Hi! How can we help?", "greetingButtons": ["Track order", "Returns"]]
        let fresh = build([], config: config)
        XCTAssertEqual(fresh.first?.id, "greeting")
        XCTAssertFalse(fresh.contains { if case .dayLine = $0.content { return true } else { return false } }, "only the greeting: no day line")
        guard case .buttons(let start) = fresh[1].content else { return XCTFail("no start buttons") }
        XCTAssertEqual(start.buttons.map(\.label), ["Track order", "Returns"])
        XCTAssertEqual(start.buttons.first?.action, .greeting(label: "Track order"))
        let greeting = messages(fresh)[0]
        XCTAssertEqual(greeting.who, "Acme", "the greeting has no time")

        let later = build([Fixtures.visitorRow("v1", uuid: "u1", at: 0)], config: config)
        XCTAssertFalse(later.contains { $0.id == "start:greeting" })
        XCTAssertEqual(later[0].content, .dayLine("Today"), "the greeting counts as the day of the first real row")
    }

    func testChoiceAndFixedButtons() {
        let items = build([
            Fixtures.visitorRow("v1", uuid: "u1", at: 0),
            Fixtures.botReply("b1", content: "Pick one", at: 10, extra: [
                "buttons": [["label": "Standard"], ["label": "Express"]],
                "fynnEnd": ["resolved": "That answered my question", "team": "Talk to the team", "teamAway": "Leave a message"],
            ]),
        ], config: Fixtures.botOn) { thread in
            thread.choicesMessageId = "b1"
        }
        guard case .buttons(let choices)? = items.first(where: { $0.id == "choices:b1" })?.content else { return XCTFail("no choices") }
        XCTAssertEqual(choices.kind, .choices)
        XCTAssertFalse(items.contains { $0.id == "fynn:b1" }, "fixed buttons only under the answer the engine names")
        XCTAssertEqual(choices.buttons.map(\.action), [.choice(label: "Standard"), .choice(label: "Express")])

        let fixed = build([Fixtures.botReply("b1", at: 10, extra: [
            "fynnEnd": ["resolved": "That answered my question", "team": "Talk to the team", "teamAway": "Leave a message"],
        ])], config: Fixtures.botOn.merging(["available": false]) { $1 }) { thread in
            thread.fynnEndMessageId = "b1"
        }
        guard case .buttons(let end)? = fixed.first(where: { $0.id == "fynn:b1" })?.content else { return XCTFail("no fixed buttons") }
        XCTAssertEqual(end.kind, .fixed)
        XCTAssertEqual(end.buttons.map(\.label), ["That answered my question", "Leave a message"], "away: the away label")
        XCTAssertEqual(end.buttons.map(\.icon), [.check, .person])

        // Both kinds under one answer: the choices first, then the fixed buttons.
        let both = build([Fixtures.botReply("b1", at: 10, extra: [
            "buttons": [["label": "Standard"]],
            "fynnEnd": ["resolved": "That answered my question", "team": "Talk to the team", "teamAway": nil],
        ])], config: Fixtures.botOn) { thread in
            thread.choicesMessageId = "b1"
            thread.fynnEndMessageId = "b1"
        }
        XCTAssertEqual(both.suffix(2).map(\.id), ["choices:b1", "fynn:b1"])
        XCTAssertEqual(both.suffix(2).first?.bottom, 8)
    }

    func testTypingRowTakesThePlaceholdersIdAndTheToolLine() {
        let items = build([
            Fixtures.visitorRow("v1", uuid: "u1", at: 0),
            Fixtures.botTyping("t1", at: 5, tool: "order"),
        ], config: Fixtures.botOn) { thread in
            thread.botThinking = true
            thread.botTool = "order"
        }
        XCTAssertFalse(items.contains { $0.id == "m:t1" && { if case .message = $0.content { return true } else { return false } }($0) })
        let typing = items.last
        XCTAssertEqual(typing?.id, "m:t1", "the answer that fills the placeholder takes this row's place")
        XCTAssertEqual(typing?.content, .typing(TypingItem(face: .fynn(url: nil), name: "Fynn", toolLine: "Checking your order…")))

        // Filled: the same id is now a message.
        let filled = build([
            Fixtures.visitorRow("v1", uuid: "u1", at: 0),
            Fixtures.botReply("t1", content: "Your order ships today.", at: 5),
        ], config: Fixtures.botOn)
        XCTAssertEqual(filled.last?.id, "m:t1")
        guard case .message = filled.last?.content else { return XCTFail("not a message") }
    }

    func testAgentTypingShowsTheLastPersonsFace() {
        let items = build([Fixtures.agentRow("a1", at: 0)]) { $0.agentTyping = true }
        XCTAssertEqual(items.last?.content, .typing(TypingItem(face: .initials("M"), name: "Mia", toolLine: nil)))
    }

    func testPendingFailedAndUploadingRows() {
        let now = base.addingTimeInterval(500)
        let items = build([Fixtures.agentRow("a1", at: 0)]) { thread in
            thread.pending = [
                PendingSend(uuid: "p1", text: "First", state: .sending, error: nil, createdAt: now, replyTo: nil, fynnAction: nil, questionResolved: false, lineId: nil, conversationId: "c1"),
                PendingSend(uuid: "p2", text: "Second", state: .failed, error: .notSent, createdAt: now.addingTimeInterval(1), replyTo: nil, fynnAction: nil, questionResolved: false, lineId: nil, conversationId: "c1"),
            ]
            thread.uploads = [UploadState(id: "up1", fileName: "photo.jpg", phase: .uploading, error: nil, mimeType: "image/jpeg", progress: 0.4, startedAt: now.addingTimeInterval(2))]
        }
        let rows = messages(items)
        XCTAssertEqual(rows[1].delivery, .sending(since: now))
        XCTAssertEqual(rows[1].pendingUuid, "p1")
        XCTAssertEqual(rows[2].delivery, .failed)
        XCTAssertEqual(rows[3].delivery, .uploading(progress: 0.4))
        XCTAssertEqual(rows[3].attachments.first?.isImage, true)
        XCTAssertEqual(rows[3].attachments.first?.uploadId, "up1")
        XCTAssertFalse(rows[1].canReply, "an unconfirmed send cannot be answered")
        XCTAssertTrue(rows[0].canReply)
    }

    func testAnUploadKeepsItsRowWhenItsStoredMessageArrives() {
        let now = base.addingTimeInterval(500)
        let stored = Fixtures.row("m9", "INCOMING", content: .null, at: 501, attachments: [["id": "a1", "fileUrl": "/api/widget/files/a1", "fileType": "IMAGE"]])
        let widget = WidgetConfig(json: Fixtures.config(["greeting": .null]))
        var thread = ThreadState()
        thread.conversationId = "c1"
        thread.canSend = true
        thread.uploads = [UploadState(id: "up1", fileName: "photo.jpg", phase: .sent, error: nil, mimeType: "image/jpeg", progress: 1, startedAt: now, messageId: "m9")]
        thread.messages = [Message.parse(stored)!]
        let strings = Strings(locale: "en")
        let items = ThreadRowBuilder.build(.init(
            thread: thread, config: widget, strings: strings, formatting: DateFormatting(strings: strings, timeZone: utc),
            now: now, uploadMessages: ["m9": "up1"]
        ))
        let rows = items.filter { if case .message = $0.content { return true } else { return false } }
        XCTAssertEqual(rows.map(\.id), ["up:up1"], "one row: the stored message takes the upload's place")
        guard case .message(let message)? = rows.first?.content else { return XCTFail() }
        XCTAssertEqual(message.attachments.first?.uploadId, "up1", "the local preview stays until the stored copy is in")
        XCTAssertEqual(message.delivery, .stored)
    }

    func testQuestionResolvedKeepsOneRowFromTapToServerLine() {
        let answer = Fixtures.botReply("b1", content: "Done", at: 0, extra: ["fynnEnd": ["resolved": "That answered my question", "team": nil, "teamAway": nil]])
        let tapped = build([answer], config: Fixtures.botOn) { thread in
            thread.pending = [PendingSend(uuid: "q1", text: "That answered my question", state: .sending, error: nil, createdAt: self.base.addingTimeInterval(1), replyTo: nil, fynnAction: nil, questionResolved: true, lineId: nil, conversationId: "c1")]
        }
        let line = Fixtures.row("r1", "ACTIVITY", content: "", at: 1, attrs: ["activityKind": "resolved_by_contact", "source": "fynn_resolved"])
        let stored = build([answer, line], config: Fixtures.botOn)
        XCTAssertEqual(tapped.last?.id, "qr:b1")
        XCTAssertEqual(stored.last?.id, "qr:b1")
        XCTAssertEqual(messages(stored).last?.text, "That answered my question")
        XCTAssertEqual(messages(stored).last?.side, .visitor)
    }

    func testActivityWording() {
        let items = build([
            Fixtures.row("s1", "ACTIVITY", content: "Priya joined the conversation", at: 0, attrs: ["activityKind": "agent_joined", "agentName": "Priya"]),
            Fixtures.row("s2", "ACTIVITY", content: "x", at: 1, attrs: ["activityKind": "bot_handoff", "handoff": "queued"]),
            Fixtures.row("s3", "ACTIVITY", content: "Conversation resolved by Priya", at: 2, attrs: ["activityKind": "status_changed"]),
            Fixtures.row("s4", "ACTIVITY", content: "Server words", at: 3, attrs: ["activityKind": "something_new"]),
        ], locale: "de")
        let lines = items.compactMap { if case .activity(let t) = $0.content { return t } else { return nil } }
        XCTAssertEqual(lines.count, 4)
        XCTAssertTrue(lines[0].contains("Priya"))
        XCTAssertEqual(lines[2], Strings(locale: "de")(.conversationResolved))
        XCTAssertEqual(lines[3], "Server words")
    }

    func testLinkCardsQuotesAndTracking() {
        let items = build([
            Fixtures.visitorRow("v1", uuid: "u1", content: "Where is it?", at: 0),
            Fixtures.row("b1", content: "Here:\n[Track it](https://track.example.com/1)", at: 10, attrs: [
                "bot_id": "bot1", "reply_to": ["message_id": "v1", "text": "Where is it?"],
                "trackingCard": ["trackingUrl": "https://track.example.com/1", "status": "out-for-delivery", "carrier": "DHL", "orderNumber": "1042", "estimatedDelivery": "2027-01-19"],
            ], sender: ["name": "Fynn", "avatarUrl": nil]),
            Fixtures.row("b2", content: "https://deskwoot.com/help", at: 20, attrs: ["bot_id": "bot1"], sender: ["name": "Fynn", "avatarUrl": nil]),
        ], config: Fixtures.botOn)
        let rows = messages(items)
        XCTAssertEqual(rows[1].text, "Here:")
        XCTAssertEqual(rows[1].linkCard?.title, "Track it")
        XCTAssertEqual(rows[1].quote, .init(author: "You", text: "Where is it?", targetItemId: "u:u1"))
        XCTAssertEqual(rows[1].tracking, .init(title: "Out for delivery", meta: "Order 1042 · DHL", expected: "Expected Tue, Jan 19", url: "https://track.example.com/1"))
        XCTAssertFalse(rows[2].hasBubble, "a reply that is only a link is the card alone")
        XCTAssertEqual(rows[2].linkCard?.title, "deskwoot.com/help")
    }

    func testContinuousChatDividers() {
        let items = build([
            Fixtures.agentRow("a1", at: 0, conversationId: "c0"),
            Fixtures.visitorRow("v1", uuid: "u1", at: 100, conversationId: "c1"),
        ], config: ["continuousChat": true]) { thread in
            thread.segments = [
                ConversationSummary(id: "c0", status: .resolved, lastActivityAt: nil, resolvedAt: self.base.addingTimeInterval(50), createdAt: nil, lastMessage: nil, unread: 0),
                ConversationSummary(id: "c1", status: .open, lastActivityAt: nil, resolvedAt: nil, createdAt: nil, lastMessage: nil, unread: 0),
            ]
        }
        let dividers = items.compactMap { if case .divider(let d) = $0.content { return d } else { return nil } }
        XCTAssertEqual(dividers.map(\.spaced), ["Conversation closed · Jan 15, 8:00 AM", "New conversation"])
    }

    func testCsatAndTranscriptRowsAtTheEnd() {
        let items = build([Fixtures.agentRow("a1", at: 0)]) { thread in
            thread.csatDue = true
            thread.transcriptOffered = true
        }
        XCTAssertEqual(items.suffix(2).map(\.content), [.csat(.idle), .transcript(.idle)])
    }

    func testEmptyPlaceholdersAndEmptyRowsNeverShow() {
        let items = build([
            Fixtures.botTyping("t1", at: 0),
            Fixtures.row("e1", content: "", at: 1, sender: ["name": "Mia", "avatarUrl": nil]),
        ])
        XCTAssertTrue(messages(items).isEmpty)
    }

    func testFiveHundredRowsBuildQuickly() {
        var rows: [JSONValue] = []
        for index in 0..<500 {
            rows.append(index % 3 == 0
                ? Fixtures.visitorRow("v\(index)", uuid: "u\(index)", content: "Message \(index) with **bold** text", at: TimeInterval(index * 70))
                : Fixtures.agentRow("a\(index)", content: "Reply \(index): see [docs](https://x.io/\(index))", at: TimeInterval(index * 70)))
        }
        measure {
            XCTAssertGreaterThan(build(rows).count, 500)
        }
    }
}

extension String {
    /// Formatters put a narrow no break space before AM and PM.
    var spaced: String { replacingOccurrences(of: "\u{202F}", with: " ") }
}

extension MessageItem {
    /// The same row with plain spaces in its times, for comparisons.
    var normalized: MessageItem {
        MessageItem(
            side: side, messageId: messageId, pendingUuid: pendingUuid, uploadId: uploadId, text: text, readback: readback,
            quote: quote, attachments: attachments, linkCard: linkCard, tracking: tracking, helpArticle: helpArticle,
            who: who?.spaced, whoIsAIAgent: whoIsAIAgent, face: face, time: time?.spaced, tail: tail, hasBubble: hasBubble,
            delivery: delivery, canReply: canReply, replyAuthor: replyAuthor, replyText: replyText, authorName: authorName, plainText: plainText,
            failureText: failureText, canRetry: canRetry
        )
    }
}
