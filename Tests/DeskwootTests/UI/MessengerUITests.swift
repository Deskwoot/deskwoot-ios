#if canImport(UIKit)
import UIKit
import XCTest
@testable import Deskwoot

/// The real screens against a scripted session (fake HTTP, fake clock):
/// what shows, what a tap sends, failures, offline, release after closing,
/// and scrolling a long thread. Runs on the iOS simulator
/// (`xcodebuild test`); `swift test` on the Mac skips this file.
@MainActor
final class MessengerUITests: XCTestCase {
    private var window: UIWindow!
    /// The session on screen (its own engine, sharing the harness's fakes).
    private var chat: ChatSession!

    override func setUp() async throws {
        window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        window.rootViewController = UIViewController()
        window.makeKeyAndVisible()
    }

    override func tearDown() async throws {
        window.rootViewController?.presentedViewController?.dismiss(animated: false)
        window.isHidden = true
        window = nil
    }

    // MARK: - Helpers

    private func session(_ h: Harness) -> ChatSession {
        let session = ChatSession(baseURL: URL(string: "https://deskwoot.test")!, dependencies: h.engine.deps)
        chat = session
        return session
    }

    /// The messenger as its own window's root (no sheet animation in tests).
    private func show(_ session: ChatSession, entry: MessengerEntry) async -> MessengerViewController {
        await session.start()
        let messenger = MessengerViewController(session: session, entry: entry, hostStyle: .light)
        window.rootViewController = messenger
        messenger.loadViewIfNeeded()
        window.layoutIfNeeded()
        await settle()
        return messenger
    }

    private func find(_ identifier: String, in root: UIView? = nil) -> UIView? {
        let start = root ?? window
        guard let start else { return nil }
        if start.accessibilityIdentifier == identifier && !start.isHidden { return start }
        for subview in start.subviews where !subview.isHidden {
            if let hit = find(identifier, in: subview) { return hit }
        }
        return nil
    }

    private func all(_ identifier: String, in root: UIView? = nil) -> [UIView] {
        guard let start = root ?? window else { return [] }
        var out: [UIView] = start.accessibilityIdentifier == identifier && !start.isHidden ? [start] : []
        for subview in start.subviews where !subview.isHidden { out += all(identifier, in: subview) }
        return out
    }

    private func waitFor(_ identifier: String, file: StaticString = #filePath, line: UInt = #line) async -> UIView? {
        await waitUntil(5, file: file, line: line) {
            self.window.layoutIfNeeded()
            return self.find(identifier) != nil
        }
        return find(identifier)
    }

    private func tap(_ identifier: String) async {
        guard let control = await waitFor(identifier) as? UIControl else { return XCTFail("no control \(identifier)") }
        control.sendActions(for: .touchUpInside)
        await settle()
        window.layoutIfNeeded()
    }

    private func navigation(_ messenger: MessengerViewController) -> UINavigationController? {
        messenger.children.first as? UINavigationController
    }

    // MARK: - Start page

    func testTheStartPageShowsTheInboxTheTeamAndWriteToUs() async {
        let h = Harness(config: Fixtures.config(Fixtures.botOn.merging([
            "welcomeTitle": "Hi there", "welcomeTagline": "We usually reply in a few minutes.",
            "team": [["name": "Maya", "avatarUrl": nil]], "helpCenterEnabled": true,
        ]) { $1 }), language: "en")
        let messenger = await show(session(h), entry: .start)
        let write = await waitFor("deskwoot.start.writeToUs")
        XCTAssertNotNil(write)
        XCTAssertNotNil(find("deskwoot.tab.help"), "the help center is on: the switch shows")
        XCTAssertNotNil(find("deskwoot.close"))
        XCTAssertEqual((find("deskwoot.start.writeToUs") as? PrimaryButton)?.title, "Write to us")
        XCTAssertTrue(navigation(messenger)?.topViewController is KlartextStartViewController)
        // The texts come from the session's language, never the device's.
        XCTAssertEqual(find("deskwoot.close")?.accessibilityLabel, "Close")
    }

    func testTheStartPageSpeaksGermanSieAndArabicRightToLeft() async {
        let de = Harness(config: Fixtures.config(["formOfAddress": "sie"]), language: "de")
        _ = await show(session(de), entry: .start)
        let german = await waitFor("deskwoot.start.writeToUs") as? PrimaryButton
        XCTAssertEqual(german?.title, "Schreiben Sie uns")
        XCTAssertEqual(find("deskwoot.close")?.accessibilityLabel, "Schließen")

        let ar = Harness(config: Fixtures.config(), language: "ar")
        let messenger = await show(session(ar), entry: .start)
        let button = await waitFor("deskwoot.start.writeToUs")
        XCTAssertEqual(button?.effectiveUserInterfaceLayoutDirection, .rightToLeft)
        XCTAssertEqual(navigation(messenger)?.view.effectiveUserInterfaceLayoutDirection, .rightToLeft)
    }

    // MARK: - Steps before the chat

    func testWriteToUsGoesThroughTheEmailStepIntoTheThread() async {
        let h = Harness(config: Fixtures.config(["emailCollectEnabled": true]), language: "en")
        let messenger = await show(session(h), entry: .start)
        await tap("deskwoot.start.writeToUs")
        await waitUntil { self.navigation(messenger)?.topViewController is GateViewController }
        XCTAssertTrue(navigation(messenger)?.topViewController is GateViewController, "top \(String(describing: navigation(messenger)?.topViewController)), gate \(String(describing: chat.state.thread?.gate)), phase \(chat.state.phase)")
        guard let email = await waitFor("deskwoot.gate.email") as? UITextField else { return XCTFail("no email field") }
        // A throwaway domain is refused with the web's words.
        email.text = "anna@example.com"
        await tap("deskwoot.gate.submit")
        XCTAssertTrue(navigation(messenger)?.topViewController is GateViewController)
        email.text = "anna@acme.org"
        await tap("deskwoot.gate.submit")
        await waitUntil { self.navigation(messenger)?.topViewController is ThreadViewController }
        XCTAssertEqual(navigation(messenger)?.viewControllers.count, 2, "the form replaced itself with the thread")
    }

    // MARK: - Thread

    private func openThread(rows: [JSONValue], config: [String: JSONValue] = Fixtures.botOn, extraPoll: [String: JSONValue] = [:]) async -> (Harness, MessengerViewController) {
        let h = Harness(config: Fixtures.config(config.merging(["greeting": .null]) { $1 }), stored: StoredVisitor(bearer: Fixtures.bearer), language: "en")
        h.restoreOpen()
        h.http.on(.get, "/api/widget/messages", .ok(Fixtures.poll(rows, extra: extraPoll)))
        let messenger = await show(session(h), entry: .conversation)
        await waitUntil { self.navigation(messenger)?.topViewController is ThreadViewController }
        messenger.viewDidAppear(false)
        (navigation(messenger)?.topViewController as? ThreadViewController)?.viewDidAppear(false)
        await settle()
        window.layoutIfNeeded()
        return (h, messenger)
    }

    func testTheThreadDrawsMessagesButtonsAndAnswersAButtonTap() async {
        let (h, _) = await openThread(rows: [
            Fixtures.visitorRow("v1", uuid: "u1", content: "Where is my order?", at: 0),
            Fixtures.row("s1", "ACTIVITY", content: "Priya joined", at: 5, attrs: ["activityKind": "agent_joined", "agentName": "Priya"]),
            Fixtures.agentRow("a1", content: "It ships **today**.", at: 10),
            Fixtures.botReply("b1", content: "Anything else?", at: 20, extra: [
                "buttons": [["label": "Track it"], ["label": "No thanks"]],
                "fynnEnd": ["resolved": "That answered my question", "team": "Talk to the team", "teamAway": nil],
            ]),
        ])
        await waitUntil { self.all("deskwoot.message.incoming").count == 2 }
        XCTAssertEqual(all("deskwoot.message.visitor").count, 1)
        XCTAssertNotNil(find("deskwoot.activity"))
        XCTAssertEqual(all("deskwoot.choice").count, 2)
        XCTAssertNotNil(find("deskwoot.fynn.resolved"))
        XCTAssertNotNil(find("deskwoot.fynn.team"))
        XCTAssertEqual(find("deskwoot.message.incoming")?.accessibilityLabel?.contains("It ships today."), true, "markdown marks are not read out")

        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer()))
        (find("deskwoot.choice") as? UIControl)?.sendActions(for: .touchUpInside)
        await waitUntil { h.sendCount == 1 }
        XCTAssertEqual(h.sendCount, 1, "pending \(String(describing: chat.state.thread?.pending.map(\.state))), held \(String(describing: chat.state.thread?.heldMessages)), gate \(String(describing: chat.state.thread?.gate))")
        XCTAssertEqual(h.sentBody()?["content"]?.stringValue, "Track it")
    }

    func testTheComposerSendsKeepsTheDraftAndDisablesSendWhileEmpty() async {
        let (h, messenger) = await openThread(rows: [Fixtures.agentRow("a1", at: 0)], config: [:])
        guard let thread = navigation(messenger)?.topViewController as? ThreadViewController,
              let field = await waitFor("deskwoot.composer.field") as? UITextView,
              let send = find("deskwoot.composer.send") as? UIButton
        else { return XCTFail("no composer") }
        XCTAssertFalse(send.isEnabled, "nothing to send")
        field.text = "  "
        field.delegate?.textViewDidChange?(field)
        XCTAssertFalse(send.isEnabled, "only spaces")
        field.text = "Hello there"
        field.delegate?.textViewDidChange?(field)
        XCTAssertTrue(send.isEnabled)
        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer()))
        send.sendActions(for: .touchUpInside)
        await waitUntil { h.sendCount == 1 }
        XCTAssertEqual(h.sentBody()?["content"]?.stringValue, "Hello there")
        XCTAssertEqual(field.text, "", "the field empties at once")
        _ = thread
    }

    func testAFailedSendShowsNotSentWithTryAgainAndDelete() async {
        let (h, _) = await openThread(rows: [Fixtures.agentRow("a1", at: 0)], config: [:])
        h.http.on(.post, "/api/widget/messages", .refused(400, code: "something"))
        guard let field = await waitFor("deskwoot.composer.field") as? UITextView else { return XCTFail() }
        field.text = "This will not go"
        field.delegate?.textViewDidChange?(field)
        await tap("deskwoot.composer.send")
        guard let retry = await waitFor("deskwoot.message.retry") else { return XCTFail("no retry") }
        XCTAssertNotNil(find("deskwoot.message.discard"))
        XCTAssertEqual(find("deskwoot.message.visitor")?.accessibilityValue, "Not sent")
        _ = retry
        await tap("deskwoot.message.discard")
        await waitUntil { self.find("deskwoot.message.visitor") == nil }
    }

    func testTheOfflineLineComesAndGoes() async {
        let (h, _) = await openThread(rows: [Fixtures.agentRow("a1", at: 0)], config: [:])
        h.http.on(.get, "/api/widget/messages", .offline)
        chat.engine.pollNow()
        let line = await waitFor("deskwoot.offline")
        XCTAssertEqual(line?.accessibilityLabel, "No connection. Trying again…")
        h.http.on(.get, "/api/widget/messages", .ok(Fixtures.poll([Fixtures.agentRow("a1", at: 0)])))
        chat.engine.pollNow()
        await waitUntil { self.window.layoutIfNeeded(); return self.find("deskwoot.offline") == nil }
    }

    func testTheEndStateShowsTheRatingAndStartNew() async {
        let (_, _) = await openThread(rows: [Fixtures.agentRow("a1", at: 0)], config: [:], extraPoll: ["resolved": true, "showCsatSurvey": true])
        let startNew = await waitFor("deskwoot.startNewConversation")
        let csat = await waitFor("deskwoot.csat")
        XCTAssertNotNil(startNew)
        XCTAssertNotNil(csat)
        XCTAssertNil(find("deskwoot.composer.field"), "no composer in the end state")
        XCTAssertNotNil(find("deskwoot.transcript"))
    }

    // MARK: - Release and speed

    func testTheMessengerAndItsScreensAreReleasedAfterClosing() async {
        let h = Harness(config: Fixtures.config(["greeting": .null]), stored: StoredVisitor(bearer: Fixtures.bearer), language: "en")
        h.restoreOpen()
        h.http.on(.get, "/api/widget/messages", .ok(Fixtures.poll([Fixtures.agentRow("a1", at: 0)])))
        let chat = session(h)
        await chat.start()
        weak var weakMessenger: MessengerViewController?
        weak var weakThread: ThreadViewController?
        weak var weakStart: UIViewController?
        do {
            let messenger = MessengerViewController(session: chat, entry: .conversation, hostStyle: .light)
            weakMessenger = messenger
            window.rootViewController = messenger
            window.layoutIfNeeded()
            await waitUntil { (messenger.children.first as? UINavigationController)?.topViewController is ThreadViewController }
            let navigation = messenger.children.first as? UINavigationController
            weakThread = navigation?.topViewController as? ThreadViewController
            weakStart = navigation?.viewControllers.first
            await settle()
            // Closing: the screens leave the window.
            window.rootViewController = UIViewController()
            window.layoutIfNeeded()
        }
        await waitUntil { weakMessenger == nil && weakThread == nil && weakStart == nil }
        XCTAssertNil(weakMessenger, "the messenger is released")
        XCTAssertNil(weakThread, "the thread is released")
        XCTAssertNil(weakStart, "the start page is released")
        // The session lives on for the unread count.
        XCTAssertEqual(chat.state.phase, .ready)
    }

    func testFiveHundredMessagesScrollWithinAFrame() async {
        var rows: [JSONValue] = []
        for index in 0..<500 {
            rows.append(index % 3 == 0
                ? Fixtures.visitorRow("v\(index)", uuid: "u\(index)", content: "Message \(index) with **bold** words that wrap onto a second line now and then", at: TimeInterval(index * 70))
                : Fixtures.agentRow("a\(index)", content: "Reply \(index): see [docs](https://x.io/\(index)) and\n- a list\n- of points", at: TimeInterval(index * 70)))
        }
        let (_, messenger) = await openThread(rows: rows, config: [:])
        guard let thread = navigation(messenger)?.topViewController as? ThreadViewController,
              let list = find("deskwoot.thread.list") as? UICollectionView
        else { return XCTFail("no list") }
        await waitUntil { list.numberOfSections > 0 && list.numberOfItems(inSection: 0) > 500 }
        XCTAssertGreaterThan(list.contentSize.height, 20_000)
        XCTAssertEqual(list.contentOffset.y, max(0, list.contentSize.height - list.bounds.height), accuracy: 1, "opens at the end")
        // Every step a finger moves in one frame: lay out, measure the worst.
        var worst: TimeInterval = 0
        var offset = list.contentOffset.y
        let start = Date()
        while offset > 0 {
            offset = max(0, offset - 120)
            let before = Date()
            list.contentOffset.y = offset
            list.layoutIfNeeded()
            worst = max(worst, Date().timeIntervalSince(before))
        }
        let total = Date().timeIntervalSince(start)
        print("[thread scroll] \(list.numberOfItems(inSection: 0)) rows, content \(Int(list.contentSize.height)) pt, worst step \(String(format: "%.1f", worst * 1000)) ms, all \(Int(total * 1000)) ms")
        XCTAssertLessThan(worst, 1.0 / 60, "a frame of scrolling stays within 16 ms (worst \(Int(worst * 1000)) ms, all \(Int(total * 1000)) ms)")
        _ = thread
    }

    /// A session change that does not touch the thread (the unread count
    /// of another conversation, the offline line, a poll with nothing new)
    /// builds no rows; a new reply builds them once.
    func testOnlyAChangeOfTheThreadBuildsItsRowsAgain() async {
        let (h, messenger) = await openThread(rows: [Fixtures.agentRow("a1", at: 0)], config: [:])
        guard let thread = navigation(messenger)?.topViewController as? ThreadViewController else { return XCTFail("no thread") }
        await settle()
        let builds = thread.rowBuilds
        chat.engine.state.offline = true
        chat.engine.commit()
        await settle()
        chat.engine.state.offline = false
        chat.engine.commit()
        await h.clock.advance(by: 6)
        await settle()
        XCTAssertEqual(thread.rowBuilds, builds, "nothing the rows show changed")
        h.http.on(.get, "/api/widget/messages", .ok(Fixtures.poll([Fixtures.agentRow("a1", at: 0), Fixtures.agentRow("a2", content: "And one more", at: 5)])))
        await h.clock.advance(by: 6)
        await waitUntil { thread.rowBuilds > builds }
        XCTAssertEqual(thread.itemsForTesting.filter { if case .message = $0.content { return true } else { return false } }.count, 2)
    }
}
#endif