import XCTest
@testable import Deskwoot

/// Who speaks, the start page, the header, list rows and the date formats
/// (design 2.4, 2.6, 2.7, 2.8).
final class ScreenModelTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC")!
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func models(_ overrides: [String: JSONValue] = [:], locale: String = "en") -> ScreenModels {
        ScreenModels(config: WidgetConfig(json: Fixtures.config(overrides)), strings: Strings(locale: locale))
    }

    func testStartPageWithABot() {
        let config: [String: JSONValue] = Fixtures.botOn.merging([
            "welcomeTitle": "Hi there", "welcomeTagline": "We usually reply in a few minutes.",
            "team": [["name": "Maya", "avatarUrl": nil], ["name": "Ruben Ortiz", "avatarUrl": "https://x.io/r.png"], ["name": "QA", "avatarUrl": nil]],
        ]) { $1 }
        let start = models(config).start(conversations: [], formatting: DateFormatting(strings: Strings(locale: "en"), timeZone: utc), now: now)
        XCTAssertEqual(start.faces, [.fynn(url: nil), .initials("M"), .photo(url: "https://x.io/r.png", initials: "RO")], "the bot first, at most 3")
        XCTAssertEqual(start.teamLead, "Fynn answers right away.")
        XCTAssertEqual(start.teamRest, "The team usually in a few minutes.")
        XCTAssertNil(start.seeAllCount)
        XCTAssertEqual(start.poweredBy?.absoluteString, "https://deskwoot.com/")
        XCTAssertEqual(start.logo, .logo(url: nil, letter: "A"))
    }

    func testStartPageWithoutABotOrTeam() {
        let start = models(["replyTime": "in_a_day", "showBranding": false]).start(conversations: [], formatting: DateFormatting(strings: Strings(locale: "en"), timeZone: utc), now: now)
        XCTAssertEqual(start.faces, [.logo(url: nil, letter: "A")])
        XCTAssertEqual(start.teamLead, "Typically replies in a day")
        XCTAssertNil(start.teamRest)
        XCTAssertNil(start.poweredBy)
    }

    func testConversationRowsAndSeeAll() {
        var list: [ConversationSummary] = []
        for index in 0..<3 {
            let row: JSONValue = index == 0 ? Fixtures.visitorRow("v", uuid: "u", content: "Thanks!") : Fixtures.agentRow("a\(index)", content: "**Sure**")
            let activity: Date = now.addingTimeInterval(TimeInterval(-index * 120))
            list.append(ConversationSummary(
                id: "c\(index)", status: .open, lastActivityAt: activity, resolvedAt: nil, createdAt: nil,
                lastMessage: Message.parse(row), unread: index == 1 ? 2 : 0
            ))
        }
        let start = models().start(conversations: list, formatting: DateFormatting(strings: Strings(locale: "en"), timeZone: utc), now: now)
        XCTAssertEqual(start.rows.count, 2)
        XCTAssertEqual(start.seeAllCount, 3)
        XCTAssertEqual(start.rows[0].preview, "You: Thanks!")
        XCTAssertEqual(start.rows[0].name, "Acme", "the visitor wrote last: the business")
        XCTAssertEqual(start.rows[0].time, "just now")
        XCTAssertEqual(start.rows[1].name, "Mia")
        XCTAssertEqual(start.rows[1].preview, "Sure")
        XCTAssertEqual(start.rows[1].time, "2m ago")
        XCTAssertTrue(start.rows[1].unread)
    }

    func testHeaderSublines() {
        let m = models(Fixtures.botOn)
        var thread = ThreadState()
        XCTAssertEqual(m.header(thread: thread), HeaderModel(name: "Fynn", face: .fynn(url: nil), subline: "AI assistant · answers right away", online: false))
        thread.messages = [Message.parse(Fixtures.agentRow("a1"))!]
        XCTAssertEqual(m.header(thread: thread).subline, "Acme · in the chat")
        XCTAssertTrue(m.header(thread: thread).online)
        thread.inEndState = true
        XCTAssertEqual(m.header(thread: thread).subline, "Acme")
        thread.waitingForTeam = true
        thread.inEndState = false
        XCTAssertEqual(m.header(thread: thread).subline, "Connecting you...")

        let noBot = models(["available": false])
        XCTAssertEqual(noBot.header(thread: ThreadState()).subline, "Typically replies in a few minutes")
        var replied = ThreadState()
        replied.hasAgentReply = true
        XCTAssertEqual(noBot.header(thread: replied).subline, "Away")
    }

    func testPeopleRules() {
        let config = WidgetConfig(json: Fixtures.config(Fixtures.botOn.merging(["featureUseInboxAvatar": true, "inboxAvatarUrl": "https://x.io/inbox.png", "team": []]) { $1 }))
        let people = People(config: config, fallbackName: "Support")
        let agent = Message.parse(Fixtures.agentRow("a1"))!
        XCTAssertEqual(people.author(of: agent).face, .photo(url: "https://x.io/inbox.png", initials: "M"), "the inbox picture for the team")
        let botWithoutSender = Message.parse(Fixtures.row("b1", attrs: ["bot_id": "bot1"]))!
        XCTAssertEqual(people.author(of: botWithoutSender).role, .business, "a bot row the server names nobody for is the business")
        let trigger = Message.parse(Fixtures.row("t1", attrs: ["chatTrigger": ["id": "tr1"]], sender: ["name": "Mia", "avatarUrl": nil]))!
        XCTAssertEqual(people.author(of: trigger).role, .bot, "a trigger speaks as the first answerer")
        XCTAssertEqual(People.initials("Jonas Keller"), "JK")
        XCTAssertEqual(People.initials("  "), "?")
    }

    func testFormatting() {
        let en = DateFormatting(strings: Strings(locale: "en"), timeZone: utc)
        XCTAssertNil(en.clock(Date(timeIntervalSince1970: 0)), "the greeting's epoch has no time")
        XCTAssertEqual(en.clock(now)?.spaced, "8:00 AM")
        XCTAssertEqual(en.listTime(now.addingTimeInterval(-30), now: now), "just now")
        XCTAssertEqual(en.listTime(now.addingTimeInterval(-3 * 3600), now: now).spaced, "5:00 AM")
        XCTAssertEqual(en.listTime(now.addingTimeInterval(-10 * 86400), now: now), "Jan 5")
        XCTAssertEqual(en.listTime(now.addingTimeInterval(-400 * 86400), now: now), "Dec 11, 2025")
        XCTAssertEqual(en.cardAge(now.addingTimeInterval(-5 * 3600), now: now), "5h ago")
        XCTAssertEqual(en.updatedAge(now.addingTimeInterval(-3 * 86400), now: now), "3d ago")
        XCTAssertEqual(en.updatedAge(now.addingTimeInterval(-30 * 86400), now: now), "Dec 16, 2026")
        XCTAssertEqual(DateFormatting.readingMinutes(html: "<p>" + String(repeating: "word ", count: 231) + "</p>"), 2)
        XCTAssertEqual(DateFormatting.readingMinutes(html: ""), 1)

        let de = DateFormatting(strings: Strings(locale: "de"), timeZone: utc)
        XCTAssertEqual(de.clock(now), "08:00")
        let ar = DateFormatting(strings: Strings(locale: "ar"), timeZone: utc)
        XCTAssertTrue(ar.dayLine(now.addingTimeInterval(-5 * 86400), now: now)?.contains("١٠") ?? false, "Arabic dates use the locale's digits")
    }
}
