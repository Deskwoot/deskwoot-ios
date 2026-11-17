import XCTest
@testable import Deskwoot

/// The logic behind Empfang and Direkt (design 2.7, 2.10.13, 2.18): which
/// design an inbox shows, Direkt's header words, its greeting block, the
/// badge count, the tray's search word, Empfang's hero faces.
final class DesignLogicTests: XCTestCase {
    private func models(_ config: [String: JSONValue] = [:], locale: String = "en") -> ScreenModels {
        ScreenModels(config: WidgetConfig(json: Fixtures.config(config)), strings: Strings(locale: locale))
    }

    private func thread(_ rows: [JSONValue], conversationId: String? = "c1") -> ThreadState {
        var thread = ThreadState()
        thread.conversationId = conversationId
        thread.messages = MessageMerge.sorted(rows.compactMap { Message.parse($0) })
        return thread
    }

    func testTheDesignComesFromTheConfigAndDefaultsToKlartext() {
        XCTAssertEqual(DesignKind(config: WidgetConfig(json: Fixtures.config(["widgetDesign": "empfang"]))), .empfang)
        XCTAssertEqual(DesignKind(config: WidgetConfig(json: Fixtures.config(["widgetDesign": "direkt"]))), .direkt)
        XCTAssertEqual(DesignKind(config: WidgetConfig(json: Fixtures.config(["widgetDesign": "something"]))), .klartext)
        XCTAssertEqual(DesignKind(config: nil), .klartext)
    }

    /// Direkt names the business in its header; the sub line names the
    /// person in the chat, or says the bot answers at once (with the dot).
    func testDirektsHeaderWords() {
        let botOn = models(Fixtures.botOn.merging(["businessName": "Fernhill Coffee"]) { $1 })
        let fresh = botOn.direktHeader(thread: thread([]))
        XCTAssertEqual(fresh.name, "Fernhill Coffee")
        XCTAssertEqual(fresh.subline, "Fynn answers right away", "botAnswersNow without its full stop")
        XCTAssertTrue(fresh.online, "the dot for the bot in Direkt only")
        XCTAssertFalse(botOn.header(thread: thread([])).online, "Klartext has no dot for the bot")
        let person = botOn.direktHeader(thread: thread([Fixtures.agentRow("a1", at: 1)]))
        XCTAssertEqual(person.subline, "Mia is in the chat")
        XCTAssertEqual(person.name, "Fernhill Coffee")
        var waiting = thread([Fixtures.agentRow("a1", at: 1)])
        waiting.waitingForTeam = true
        XCTAssertEqual(botOn.direktHeader(thread: waiting).subline, Strings(locale: "en")(.connecting))
    }

    /// The greeting block: the open conversation is offered only above a
    /// fresh chat; the greeting wins over the tagline; the team without the bot.
    func testDirektsGreetingBlock() {
        let m = models(Fixtures.botOn.merging([
            "welcomeTitle": "Hi there", "welcomeTagline": "We reply fast.", "greeting": "Hello!\nAsk away.",
            "team": [["name": "Maya Keller", "avatarUrl": nil]],
        ]) { $1 })
        let formatting = DateFormatting(strings: Strings(locale: "en"))
        let running = ConversationSummary.parse(["id": "c9", "status": "OPEN", "unread": 1, "lastActivityAt": .string(Fixtures.date(5)),
                                                 "lastMessage": Fixtures.agentRow("a9", content: "Your box ships today", at: 5)])!
        let resolved = ConversationSummary.parse(["id": "c8", "status": "RESOLVED", "unread": 0, "lastActivityAt": .string(Fixtures.date(9)),
                                                  "lastMessage": Fixtures.agentRow("a8", at: 9)])!
        let lead = m.lead(thread: thread([], conversationId: nil), conversations: [resolved, running], formatting: formatting, now: Date())
        XCTAssertEqual(lead.banner?.id, "c9", "the newest one that still runs")
        XCTAssertEqual(lead.banner?.unread, true)
        XCTAssertEqual(lead.title, "Hi there")
        XCTAssertEqual(lead.text, "Hello!\nAsk away.", "the greeting, its line break kept")
        XCTAssertEqual(lead.teamFaces, [Face.initials("MK")], "the team without the bot")
        XCTAssertEqual(lead.teamLine, Strings(locale: "en")(.teamMinutes))
        guard case .fynn = lead.face else { return XCTFail("the bot's face with a bot") }
        let running2 = m.lead(thread: thread([Fixtures.visitorRow("v1", uuid: "u1")]), conversations: [running], formatting: formatting, now: Date())
        XCTAssertNil(running2.banner, "no banner over a chat that runs")
        XCTAssertEqual(models(["welcomeTagline": "We reply fast.", "greeting": .null]).lead(thread: thread([], conversationId: nil), conversations: [], formatting: formatting, now: Date()).text, "We reply fast.")
    }

    func testTheBadgeCountsOtherConversationsWithAnUnreadReply() {
        let list = [
            ConversationSummary.parse(["id": "c1", "status": "OPEN", "unread": 2])!,
            ConversationSummary.parse(["id": "c2", "status": "OPEN", "unread": 1])!,
            ConversationSummary.parse(["id": "c3", "status": "OPEN", "unread": 0])!,
        ]
        XCTAssertEqual(ScreenModels.unreadElsewhere(list, current: "c1"), 1)
        XCTAssertEqual(ScreenModels.unreadElsewhere(list, current: nil), 2)
    }

    /// The tray looks up the last word of at least 4 letters or digits (`trayQuery`).
    func testTheTraysSearchWord() {
        XCTAssertEqual(ScreenModels.trayQuery("Meine Heizung gluckert"), "gluckert")
        XCTAssertEqual(ScreenModels.trayQuery("where is my order?"), "order")
        XCTAssertEqual(ScreenModels.trayQuery("is it ok"), "")
        XCTAssertEqual(ScreenModels.trayQuery("order 1042 now"), "1042")
        XCTAssertEqual(ScreenModels.trayQuery("Rückgabe!"), "Rückgabe")
        XCTAssertEqual(ScreenModels.trayQuery("e-mail"), "e-mail")
    }

    func testEmpfangsHeroShowsTheTeamFirstAndTheBotLast() {
        let m = models(Fixtures.botOn.merging(["team": [["name": "Maya", "avatarUrl": nil], ["name": "Ravi", "avatarUrl": nil]]]) { $1 })
        let faces = m.heroFaces()
        XCTAssertEqual(faces.count, 3)
        guard case .fynn = faces.last else { return XCTFail("the bot last: \(faces)") }
        XCTAssertEqual(faces.first, Face.initials("M"))
    }

    func testEveryDesignStyleKeepsTheSpecsValues() {
        XCTAssertTrue(Palette.direktCanvas("#2563eb", isDark: false) == "#f6f9fe")
        XCTAssertEqual(NeutralTokens.light.eCanvas, NeutralTokens.light.bg2)
        XCTAssertEqual(NeutralTokens.dark.eCanvas, NeutralTokens.dark.bg)
        XCTAssertEqual(NeutralTokens.light.eCard, NeutralTokens.light.bg)
        XCTAssertEqual(NeutralTokens.dark.eCard, NeutralTokens.dark.bg2)
        XCTAssertEqual(NeutralTokens.dark.gBubble, NeutralTokens.dark.bg3)
    }
}
