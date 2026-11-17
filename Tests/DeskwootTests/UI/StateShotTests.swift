#if canImport(UIKit)
import UIKit
import XCTest
@testable import Deskwoot

/// Pictures of the thread's states the local server cannot produce on
/// demand (a team member typing needs realtime; closed, a failed send, no
/// connection and the transcript that asks for an email need a refusal).
/// The real screens draw them against the scripted session; each picture is
/// written to `DW_SHOTS` (pass `TEST_RUNNER_DW_SHOTS=<folder>` to
/// `xcodebuild test`). Without it the tests are skipped.
@MainActor
final class StateShotTests: XCTestCase {
    private var window: UIWindow!
    private var chat: ChatSession!
    /// Kept for the whole test: its fake realtime outlives a screen.
    private var harness: Harness?
    private var folder: URL!

    override func setUp() async throws {
        guard let path = ProcessInfo.processInfo.environment["DW_SHOTS"], !path.isEmpty else {
            throw XCTSkip("set TEST_RUNNER_DW_SHOTS to write the pictures")
        }
        folder = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.rootViewController = UIViewController()
        window.makeKeyAndVisible()
    }

    override func tearDown() async throws {
        chat?.stop()
        window?.isHidden = true
        window = nil
    }

    private func openThread(_ rows: [JSONValue], config: [String: JSONValue] = [:], extraPoll: [String: JSONValue] = [:]) async -> (Harness, MessengerViewController) {
        let h = Harness(config: Fixtures.config(config.merging(["greeting": .null, "businessName": "Fernhill Coffee"]) { $1 }), stored: StoredVisitor(bearer: Fixtures.bearer), language: "en")
        harness = h
        h.restoreOpen()
        h.http.on(.get, "/api/widget/messages", .ok(Fixtures.poll(rows, extra: extraPoll)))
        let session = ChatSession(baseURL: URL(string: "https://deskwoot.test")!, dependencies: h.engine.deps)
        chat = session
        await session.start()
        let messenger = MessengerViewController(session: session, entry: .conversation, hostStyle: .light)
        window.rootViewController = messenger
        messenger.loadViewIfNeeded()
        window.layoutIfNeeded()
        await waitUntil { (messenger.children.first as? UINavigationController)?.topViewController is ThreadViewController }
        (messenger.children.first as? UINavigationController)?.topViewController?.viewDidAppear(false)
        await settle()
        window.layoutIfNeeded()
        return (h, messenger)
    }

    private func find(_ identifier: String, in root: UIView? = nil) -> UIView? {
        guard let start = root ?? window else { return nil }
        if start.accessibilityIdentifier == identifier && !start.isHidden { return start }
        for subview in start.subviews where !subview.isHidden {
            if let hit = find(identifier, in: subview) { return hit }
        }
        return nil
    }

    private func shoot(_ name: String) async throws {
        await settle()
        // Animated updates (a row that grows, a line that slides in) end first.
        try? await Task.sleep(nanoseconds: 600_000_000)
        window.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { context in
            window.layer.render(in: context.cgContext)
        }
        try XCTUnwrap(image.pngData()).write(to: folder.appendingPathComponent(name + ".png"))
    }

    /// A few minutes before the test clock's now, so a send made in the
    /// test sorts after them.
    private let conversation: [JSONValue] = [
        Fixtures.visitorRow("v1", uuid: "u1", content: "Hi! Can I still change my delivery address?", at: -300),
        Fixtures.agentRow("a1", content: "Hi Anna, yes, until the parcel leaves the roastery.", at: -260),
    ]

    func testTeamTyping() async throws {
        let (h, _) = await openThread(conversation)
        let client = try XCTUnwrap(h.realtime.live)
        client.emit("typing:start", ["conversationId": "c1", "userId": "u_priya"])
        _ = await waitUntil { self.find("deskwoot.typing") != nil }
        try await shoot("s-team-typing")
    }

    func testClosed() async throws {
        let (h, _) = await openThread(conversation)
        try XCTUnwrap(h.realtime.live).emit("conversation:closed", ["conversationId": "c1"])
        _ = await waitUntil { self.find("deskwoot.closed") != nil }
        try await shoot("s-closed")
    }

    func testFailedSendWithTryAgain() async throws {
        let (h, _) = await openThread(conversation)
        h.http.on(.post, "/api/widget/messages", .refused(400, code: "something"))
        guard let field = find("deskwoot.composer.field") as? UITextView else { return XCTFail("no composer") }
        field.text = "Please send it to Hauptstraße 5, 1010 Wien."
        field.delegate?.textViewDidChange?(field)
        (find("deskwoot.composer.send") as? UIControl)?.sendActions(for: .touchUpInside)
        _ = await waitUntil { self.find("deskwoot.message.retry") != nil }
        field.resignFirstResponder()
        try await shoot("s-failed-send-try-again")
    }

    func testOffline() async throws {
        let (h, _) = await openThread(conversation)
        h.http.on(.get, "/api/widget/messages", .offline)
        chat.engine.pollNow()
        _ = await waitUntil { self.find("deskwoot.offline") != nil }
        try await shoot("s-offline")
    }

    /// The size the messenger gets on an iPad (a form sheet of 440 x 760,
    /// regular size classes): the start and the thread. Only the DW-SDK
    /// iPhone simulator may run, so the iPad's sheet is drawn here.
    func testTheIPadFormSheetSize() async throws {
        let h = Harness(config: Fixtures.config(["greeting": .null, "businessName": "Fernhill Coffee", "helpCenterEnabled": true]),
                        stored: StoredVisitor(bearer: Fixtures.bearer), language: "en")
        harness = h
        h.restoreOpen()
        h.http.on(.get, "/api/widget/messages", .ok(Fixtures.poll(conversation)))
        h.http.on(.get, "/api/widget/articles", .ok(["categories": [["id": "k1", "name": "Orders and delivery", "slug": "orders", "articleCount": 4]]]))
        let session = ChatSession(baseURL: URL(string: "https://deskwoot.test")!, dependencies: h.engine.deps)
        chat = session
        await session.start()
        window.frame = CGRect(x: 0, y: 0, width: 440, height: 760)
        let container = UIViewController()
        window.rootViewController = container
        let messenger = MessengerViewController(session: session, entry: .start, hostStyle: .light)
        container.addChild(messenger)
        messenger.view.frame = container.view.bounds
        container.view.addSubview(messenger.view)
        messenger.didMove(toParent: container)
        container.setOverrideTraitCollection(UITraitCollection(traitsFrom: [
            UITraitCollection(horizontalSizeClass: .regular), UITraitCollection(verticalSizeClass: .regular),
        ]), forChild: messenger)
        window.layoutIfNeeded()
        await settle()
        XCTAssertEqual(messenger.traitCollection.horizontalSizeClass, .regular)
        try await shoot("s-ipad-sheet-start")
        messenger.open(.conversation)
        await waitUntil { (messenger.children.first as? UINavigationController)?.topViewController is ThreadViewController }
        (messenger.children.first as? UINavigationController)?.topViewController?.viewDidAppear(false)
        try await shoot("s-ipad-sheet-thread")
        let list = try XCTUnwrap(find("deskwoot.thread.list"))
        XCTAssertEqual(list.bounds.width, 440, accuracy: 0.5, "the thread fills the sheet")
    }

    func testTranscriptAsksForAnEmail() async throws {
        let (h, _) = await openThread(conversation, config: ["featureTranscriptEmail": true], extraPoll: ["resolved": true, "showCsatSurvey": false])
        h.http.on(.post, "/api/widget/transcript", .refused(400, code: "email_required", needsEmail: true))
        _ = await waitUntil { self.find("deskwoot.transcript.send") != nil }
        (find("deskwoot.transcript.send") as? UIControl)?.sendActions(for: .touchUpInside)
        _ = await waitUntil { self.find("deskwoot.transcript.email") != nil }
        await settle()
        XCTAssertTrue((find("deskwoot.transcript.email") as? UITextField)?.isFirstResponder ?? false, "the field takes the focus at once")
        (find("deskwoot.transcript.email") as? UITextField)?.resignFirstResponder()
        try await shoot("s-transcript-needs-email")
        // The banner holds its email row (it grew in place).
        let banner = try XCTUnwrap(find("deskwoot.transcript"))
        let field = try XCTUnwrap(find("deskwoot.transcript.email"))
        XCTAssertLessThanOrEqual(field.convert(field.bounds, to: banner).maxY, banner.bounds.maxY + 0.5, "the email row lies inside the banner")
    }
}
#endif
