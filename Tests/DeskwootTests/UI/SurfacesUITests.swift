#if canImport(UIKit)
import UIKit
import XCTest
@testable import Deskwoot

/// Every surface follows the language's direction, the safe area in
/// landscape, and keeps its touch targets; Empfang's tab bar follows the
/// language and the help center. Against a scripted session on the
/// simulator.
@MainActor
final class SurfacesUITests: XCTestCase {
    private var window: UIWindow!
    private var chat: ChatSession!
    private var harness: Harness?

    override func setUp() async throws {
        window = UIWindow(frame: CGRect(x: 0, y: 0, width: 852, height: 393))
        window.rootViewController = UIViewController()
        window.makeKeyAndVisible()
        UIView.setAnimationsEnabled(false)
        DraftStore.clearAll()
    }

    override func tearDown() async throws {
        UIView.setAnimationsEnabled(true)
        window.isHidden = true
        window = nil
        DraftStore.clearAll()
    }

    private func show(_ config: [String: JSONValue], entry: MessengerEntry, language: String = "en", rows: [JSONValue] = [], size: CGSize = CGSize(width: 393, height: 852)) async -> MessengerViewController {
        window.frame = CGRect(origin: .zero, size: size)
        let h = Harness(config: Fixtures.config(config.merging(["greeting": .null, "helpCenterEnabled": true]) { $1 }), stored: StoredVisitor(bearer: Fixtures.bearer), language: language)
        harness = h
        h.restoreOpen()
        h.http.on(.get, "/api/widget/messages", .ok(Fixtures.poll(rows)))
        h.http.on(.get, "/api/widget/articles", .ok(["categories": [["id": "k1", "name": "Orders", "slug": "orders", "articleCount": 2]]]))
        let session = ChatSession(baseURL: URL(string: "https://deskwoot.test")!, dependencies: h.engine.deps)
        chat = session
        await session.start()
        let messenger = MessengerViewController(session: session, entry: entry, hostStyle: .light)
        window.rootViewController = messenger
        messenger.loadViewIfNeeded()
        window.layoutIfNeeded()
        await settle()
        return messenger
    }

    private func find(_ identifier: String, in root: UIView? = nil) -> UIView? {
        guard let start = root ?? window else { return nil }
        if start.accessibilityIdentifier == identifier && !start.isHidden { return start }
        for subview in start.subviews where !subview.isHidden {
            if let hit = find(identifier, in: subview) { return hit }
        }
        return nil
    }

    private func navigation(_ messenger: MessengerViewController) -> UINavigationController? {
        messenger.children.first as? UINavigationController
    }

    private func frameInWindow(_ view: UIView) -> CGRect {
        view.convert(view.bounds, to: window)
    }

    // MARK: - Right to left everywhere

    func testEmpfangsTabBarTheTrayTheCardAndTheLauncherFollowArabic() async throws {
        let messenger = await show(["widgetDesign": "empfang"], entry: .start, language: "ar")
        let bar = try XCTUnwrap(find("deskwoot.tabBar"))
        XCTAssertEqual(bar.effectiveUserInterfaceLayoutDirection, .rightToLeft, "the tab bar")
        let conversation = try XCTUnwrap(find("deskwoot.tab.conversation"))
        let help = try XCTUnwrap(find("deskwoot.tab.help"))
        XCTAssertGreaterThan(frameInWindow(conversation).minX, frameInWindow(help).minX, "the first tab sits on the right")
        _ = messenger

        let tray = ArticleTrayView()
        let direkt = await show(["widgetDesign": "direkt"], entry: .start, language: "ar")
        let thread = try XCTUnwrap(direkt.children.first as? UINavigationController)
        thread.topViewController?.view.addSubview(tray)
        XCTAssertEqual(tray.effectiveUserInterfaceLayoutDirection, .rightToLeft, "Direkt's tray under the composer")
        tray.removeFromSuperview()

        let card = MessageCardView()
        let strings = Strings(locale: "ar")
        let theme = MessengerTheme(brandColor: "#2563eb")
        card.configure(author: People(config: try XCTUnwrap(chat.state.config), fallbackName: "x").business, text: "مرحبا", age: "1", theme: theme, strings: strings, media: MediaLoader.shared(for: chat.baseURL))
        forceDirection(card, rightToLeft: strings.isRightToLeft)
        window.addSubview(card)
        XCTAssertEqual(card.effectiveUserInterfaceLayoutDirection, .rightToLeft, "the in app card")
        card.removeFromSuperview()

        let launcher = LauncherButton()
        window.addSubview(launcher)
        launcher.configure(state: chat.state)
        launcher.frame = CGRect(x: 100, y: 100, width: 48, height: 48)
        launcher.layoutIfNeeded()
        let badge = try XCTUnwrap(launcher.subviews.compactMap { $0 as? UILabel }.first)
        XCTAssertLessThan(badge.frame.minX, 0, "the badge at the top end corner, on the left in Arabic")
        launcher.removeFromSuperview()
    }

    // MARK: - Landscape: the safe area at the sides

    func testLandscapeKeepsHeadersThreadComposerAndFormsInsideTheSafeArea() async throws {
        let messenger = await show([:], entry: .conversation, rows: [Fixtures.agentRow("a1", content: "Hi", at: 0)], size: CGSize(width: 852, height: 393))
        // A phone in landscape: the island's band on the left, the corners right.
        messenger.additionalSafeAreaInsets = UIEdgeInsets(top: 0, left: 59, bottom: 21, right: 59)
        window.layoutIfNeeded()
        await settle()
        window.layoutIfNeeded()
        let field = try XCTUnwrap(find("deskwoot.composer.field"))
        XCTAssertGreaterThanOrEqual(frameInWindow(field).minX, 59, "the composer")
        XCTAssertLessThanOrEqual(frameInWindow(field).maxX, 852 - 59)
        let title = try XCTUnwrap(find("deskwoot.header.title"))
        XCTAssertGreaterThanOrEqual(frameInWindow(title).minX, 59, "the header's content")
        let close = try XCTUnwrap(find("deskwoot.close"))
        XCTAssertLessThanOrEqual(frameInWindow(close).maxX, 852 - 59)
        let list = try XCTUnwrap(find("deskwoot.thread.list"))
        XCTAssertGreaterThanOrEqual(frameInWindow(list).minX, 59, "the thread")
        let bubble = try XCTUnwrap(find("deskwoot.message.incoming"))
        XCTAssertGreaterThanOrEqual(frameInWindow(bubble).minX, 59)

        messenger.show(.gate, animated: false)
        await settle()
        window.layoutIfNeeded()
        let submit = find("deskwoot.gate.submit")
        if let submit { XCTAssertGreaterThanOrEqual(frameInWindow(submit).minX, 59, "the form") }
    }

    func testTheEmojiGridStaysOnScreenAboveTheFieldInLandscape() async throws {
        let messenger = await show(["featureEmojiPicker": true], entry: .conversation, size: CGSize(width: 852, height: 393))
        messenger.additionalSafeAreaInsets = UIEdgeInsets(top: 0, left: 59, bottom: 21, right: 59)
        window.layoutIfNeeded()
        let thread = try XCTUnwrap(navigation(messenger)?.topViewController as? ThreadViewController)
        let emoji = try XCTUnwrap(find("deskwoot.composer.emoji"))
        thread.toggleEmoji(emoji)
        window.layoutIfNeeded()
        let grid = try XCTUnwrap(find("deskwoot.emojiPicker"))
        let frame = frameInWindow(grid)
        XCTAssertGreaterThanOrEqual(frame.minY, 0, "not above the screen: \(frame)")
        XCTAssertGreaterThanOrEqual(frame.minX, 59)
        XCTAssertLessThanOrEqual(frame.maxX, 852 - 59)
        XCTAssertLessThanOrEqual(frame.maxY, frameInWindow(emoji).minY, "above the field")
    }

    // MARK: - Empfang's tab bar follows the session

    func testEmpfangsTabBarFollowsALanguageChangeAndTheHelpCenter() async throws {
        _ = await show(["widgetDesign": "empfang"], entry: .start)
        let before = find("deskwoot.tab.help")?.accessibilityLabel
        await chat.engine.setLanguage("de")
        await settle()
        window.layoutIfNeeded()
        XCTAssertEqual(chat.state.locale, "de")
        let after = find("deskwoot.tab.help")?.accessibilityLabel
        XCTAssertNotEqual(after, before, "before \(before ?? "nil"), after \(after ?? "nil")")
        XCTAssertEqual(after, Strings(locale: "de")(.help))

        let bar = try XCTUnwrap(find("deskwoot.tabBar"))
        XCTAssertTrue(bar.accessibilityTraits.contains(.tabBar), "announced as a tab bar")
        XCTAssertTrue(find("deskwoot.tab.conversation")?.accessibilityTraits.contains(.selected) == true, "the current tab")

        let h = try XCTUnwrap(harness)
        h.http.on(.get, "/api/widget/config", .ok(Fixtures.config(["widgetDesign": "empfang", "greeting": .null, "helpCenterEnabled": false])))
        await chat.engine.refresh()
        await settle()
        window.layoutIfNeeded()
        XCTAssertNil(find("deskwoot.tabBar"), "no tab bar without a help center")
        h.http.on(.get, "/api/widget/config", .ok(Fixtures.config(["widgetDesign": "empfang", "greeting": .null, "helpCenterEnabled": true])))
        await chat.engine.refresh()
        await settle()
        window.layoutIfNeeded()
        XCTAssertNotNil(find("deskwoot.tabBar"), "back with it")
    }

    // MARK: - 44 pt to touch, also where the parent is smaller

    /// A touch `inset` points outside the control's drawn edge reaches it
    /// through every parent.
    private func reaches(_ identifier: String, file: StaticString = #filePath, line: UInt = #line) {
        guard let control = find(identifier) else { return XCTFail("no \(identifier)", file: file, line: line) }
        let frame = frameInWindow(control)
        let room = max(0, (44 - frame.height) / 2) - 1
        guard room > 0 else { return }
        for point in [CGPoint(x: frame.midX, y: frame.minY - room), CGPoint(x: frame.midX, y: frame.maxY + room)] {
            let hit = window.hitTest(point, with: nil)
            XCTAssertTrue(hit === control || hit?.isDescendant(of: control) == true, "\(identifier) at \(point): \(String(describing: hit))", file: file, line: line)
        }
    }

    func testSmallHeaderButtonsKeepTheirWholeTouchTarget() async throws {
        let direkt = await show(["widgetDesign": "direkt"], entry: .start)
        reaches("deskwoot.direkt.help")
        reaches("deskwoot.direkt.conversations")
        reaches("deskwoot.close")
        direkt.show(.help(focusSearch: false), animated: false)
        await settle()
        window.layoutIfNeeded()
        reaches("deskwoot.sheet.close")

        let klartext = await show([:], entry: .start)
        reaches("deskwoot.close")
        klartext.open(.conversation)
        await settle()
        window.layoutIfNeeded()
        reaches("deskwoot.back")

        let empfang = await show(["widgetDesign": "empfang"], entry: .start)
        empfang.open(.conversation)
        await settle()
        window.layoutIfNeeded()
        reaches("deskwoot.back")
    }

    func testTryAgainKeepsItsTouchTargetUnderAFailedMessage() async throws {
        let messenger = await show([:], entry: .conversation)
        let h = try XCTUnwrap(harness)
        h.http.on(.post, "/api/widget/messages", .refused(400, code: "invalid_request"))
        chat.send("This one fails")
        await chat.engine.waitForDeliveries()
        await settle()
        window.layoutIfNeeded()
        reaches("deskwoot.message.retry")
        reaches("deskwoot.message.discard")
        _ = messenger
    }

    // MARK: - VoiceOver

    func testEveryAnnouncementIsQueued() async throws {
        var said: [NSAttributedString] = []
        let saved = Speech.poster
        Speech.poster = { said.append($0) }
        defer { Speech.poster = saved }
        Speech.announce("A reply from Mia")
        Speech.announce("No connection")
        XCTAssertEqual(said.map(\.string), ["A reply from Mia", "No connection"])
        for text in said {
            let queued = text.attribute(.accessibilitySpeechQueueAnnouncement, at: 0, effectiveRange: nil) as? Bool
            XCTAssertEqual(queued, true, "\(text.string) waits for the one before")
        }
    }

    func testTheLauncherSaysTheUnreadCountInArabicPluralForms() throws {
        let launcher = LauncherButton()
        var state = SessionState()
        state.config = WidgetConfig(json: Fixtures.config())
        state.locale = "ar"
        for (count, words) in [(1, "رسالة جديدة واحدة"), (2, "رسالتان جديدتان"), (3, "3 رسائل جديدة"), (11, "11 رسالة جديدة")] {
            state.unreadCount = count
            launcher.configure(state: state)
            XCTAssertEqual(launcher.accessibilityValue, words)
        }
    }

    // MARK: - The launcher steps aside at once

    func testTheOverlayLooksAtTheAppsTopScreenEveryTurnOfTheRunLoop() {
        let overlay = Overlay.shared
        overlay.startWatching()
        defer { overlay.stopWatching() }
        let before = overlay.hostChecks
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertGreaterThan(overlay.hostChecks, before, "within 50 ms, not after half a second")
        overlay.stopWatching()
        let stopped = overlay.hostChecks
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(overlay.hostChecks, stopped, "nothing runs once the overlay is gone")
    }

    // MARK: - The status bar over the app

    /// The app's screen says `.default`; the overlay window is forced to the
    /// messenger's theme. The status bar follows the app's screen, not the
    /// overlay's theme: a dark app under a light messenger and the reverse.
    func testADefaultStatusBarFollowsTheAppsScreenNotTheOverlaysTheme() {
        let app = UIViewController()
        let root = OverlayRootViewController()
        root.hostTop = { app }
        let overlay = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        overlay.rootViewController = root
        app.loadViewIfNeeded()
        window.rootViewController = app

        app.overrideUserInterfaceStyle = .dark
        overlay.overrideUserInterfaceStyle = .light
        XCTAssertEqual(root.preferredStatusBarStyle, .lightContent, "light text on the dark app")
        app.overrideUserInterfaceStyle = .light
        overlay.overrideUserInterfaceStyle = .dark
        XCTAssertEqual(root.preferredStatusBarStyle, .darkContent, "dark text on the light app")
        overlay.isHidden = true
    }
}
#endif