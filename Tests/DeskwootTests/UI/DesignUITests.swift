#if canImport(UIKit)
import UIKit
import XCTest
@testable import Deskwoot

/// Empfang and Direkt on the simulator against a scripted session: which
/// screens and headers each design draws, and Direkt's sheets over the chat.
@MainActor
final class DesignUITests: XCTestCase {
    private var window: UIWindow!
    private var chat: ChatSession!
    private var harness: Harness?

    override func setUp() async throws {
        window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        window.rootViewController = UIViewController()
        window.makeKeyAndVisible()
        UIView.setAnimationsEnabled(false)
    }

    override func tearDown() async throws {
        UIView.setAnimationsEnabled(true)
        window.isHidden = true
        window = nil
    }

    private func show(_ config: [String: JSONValue], entry: MessengerEntry, rows: [JSONValue] = []) async -> MessengerViewController {
        let h = Harness(config: Fixtures.config(config.merging(["greeting": .null, "helpCenterEnabled": true]) { $1 }), stored: StoredVisitor(bearer: Fixtures.bearer), language: "en")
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

    /// A color as lower case sRGB hex.
    private static func hex(_ color: CGColor) -> String {
        let srgb = color.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil) ?? color
        let parts = (srgb.components ?? []).prefix(3).map { Int(($0 * 255).rounded()) }
        return "#" + parts.map { String(format: "%02x", $0) }.joined()
    }

    private func sheet(_ messenger: MessengerViewController) -> SheetHost? {
        messenger.children.compactMap { $0 as? SheetHost }.first
    }

    func testEmpfangStartsOnItsHeroWithTheTabBarAndItsChatHeaderSitsOnTheBand() async {
        let messenger = await show(["widgetDesign": "empfang"], entry: .start)
        XCTAssertTrue(navigation(messenger)?.topViewController is EmpfangStartViewController)
        XCTAssertNotNil(find("deskwoot.tab.help"), "the tab bar")
        XCTAssertNotNil(find("deskwoot.start.writeToUs"), "the ask card")
        messenger.open(.conversation)
        await settle()
        window.layoutIfNeeded()
        let thread = navigation(messenger)?.topViewController as? ThreadViewController
        XCTAssertNotNil(thread)
        XCTAssertTrue(thread?.header is EmpfangChatHeader, "the band header")
        XCTAssertEqual(thread?.view.backgroundColor?.resolvedColor(with: thread!.traitCollection), RGBA(hex: "#f5f5f9").uiColor, "the canvas")
        messenger.show(.help(focusSearch: false), animated: false)
        await settle()
        XCTAssertTrue(navigation(messenger)?.topViewController is HelpViewController)
        XCTAssertNotNil(find("deskwoot.tab.help"))
    }

    /// Empfang's round send button on the start page gets the edge of a
    /// brand fill without contrast (a white or a yellow brand), and none
    /// for a brand that stands out.
    func testEmpfangsSendCircleGetsTheEdgeOfABrandWithoutContrast() async throws {
        for brand in ["#ffffff", "#fde047", "#2563eb"] {
            _ = await show(["widgetDesign": "empfang", "brandColor": .string(brand)], entry: .start)
            let card = try XCTUnwrap(find("deskwoot.start.writeToUs") as? EmpfangAskCard)
            let circle = card.sendCircle
            let fill = Palette.brandPalette(brand, isDark: false).fill
            if let expected = Palette.fillEdge(fill: fill, isDark: false) {
                XCTAssertEqual(circle.layer.borderWidth, 1, brand)
                XCTAssertEqual(circle.layer.borderColor.map(Self.hex), expected, brand)
            } else {
                XCTAssertEqual(circle.layer.borderWidth, 0, "\(brand) stands out by itself")
            }
        }
    }

    func testDirektStartsInTheChatAndLaysTheHelpAsASheetOverIt() async throws {
        let messenger = await show(["widgetDesign": "direkt"], entry: .start, rows: [Fixtures.agentRow("a1", content: "Hello from the team", at: 0)])
        let chatScreen = try XCTUnwrap(navigation(messenger)?.viewControllers.first as? ThreadViewController)
        XCTAssertTrue(chatScreen is StartScreen, "the chat is the start")
        XCTAssertTrue(chatScreen.header is DirektHead)
        XCTAssertNotNil(find("deskwoot.direkt.help"))
        XCTAssertNotNil(find("deskwoot.direkt.conversations"))
        chatScreen.viewDidAppear(false)
        XCTAssertTrue(chat.engine.visible, "the chat is on screen")

        (find("deskwoot.direkt.help") as? UIControl)?.sendActions(for: .touchUpInside)
        await settle()
        let host = try XCTUnwrap(sheet(messenger), "the help lies as a sheet over the chat")
        XCTAssertTrue(host.navigation.topViewController is HelpViewController)
        XCTAssertFalse(chat.engine.visible, "under a sheet the chat is not on screen (no seen=1)")
        XCTAssertTrue(navigation(messenger)?.topViewController === chatScreen, "the chat stays underneath")

        messenger.show(.collection(HelpCollection(id: "k1", slug: "orders", name: "Orders", description: nil, articleCount: 2)), animated: false)
        await settle()
        XCTAssertEqual(host.navigation.viewControllers.count, 2, "a collection steps into the sheet")
        messenger.back(from: host.navigation.topViewController!)
        XCTAssertEqual(host.navigation.viewControllers.count, 1, "back steps back inside the sheet")
        messenger.close(from: host.navigation.topViewController!)
        await settle()
        XCTAssertNil(sheet(messenger), "close goes back to the chat")
        XCTAssertTrue(chat.engine.visible, "the chat is on screen again")
    }

    /// The messenger opened with a cached config whose look is not the
    /// inbox's any more: the fresh config draws it anew in the new look.
    func testTheMessengerFollowsAChangeOfTheLook() async throws {
        let messenger = await show([:], entry: .start)
        XCTAssertTrue(navigation(messenger)?.topViewController is KlartextStartViewController, "Klartext's start")
        let h = try XCTUnwrap(harness)
        h.http.on(.get, "/api/widget/config", .ok(Fixtures.config(["widgetDesign": "empfang", "greeting": .null, "helpCenterEnabled": true])))
        await chat.engine.refresh()
        await settle()
        window.layoutIfNeeded()
        XCTAssertTrue(navigation(messenger)?.topViewController is EmpfangStartViewController, "Empfang's start now")
        XCTAssertNotNil(find("deskwoot.tab.help"), "with its tab bar")
    }

    func testDirektsNewConversationShowsTheGreetingBlockInTheChat() async throws {
        let messenger = await show(["widgetDesign": "direkt", "welcomeTitle": "Hi there"], entry: .newConversation(draft: nil))
        window.layoutIfNeeded()
        XCTAssertTrue(navigation(messenger)?.topViewController is ThreadViewController)
        await settle()
        window.layoutIfNeeded()
        XCTAssertNotNil(find("deskwoot.direkt.greeting"), "the greeting block at the top of the chat")
    }
}
#endif
