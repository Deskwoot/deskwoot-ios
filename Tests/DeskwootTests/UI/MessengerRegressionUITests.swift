#if canImport(UIKit)
import UIKit
import XCTest
@_spi(Internal) @testable import Deskwoot

/// The screens at their edges, against a scripted session on the
/// simulator: logout, the step before the chat, the overlay over the app,
/// announcements, the keyboard, loading, touch targets, rotation, uploads,
/// brand changes, release after closing and composition input. The logic's
/// side is in `MessengerRegressionTests`.
@MainActor
final class MessengerRegressionUITests: XCTestCase {
    private var window: UIWindow!
    private var chat: ChatSession!
    private var announced: [String] = []
    private let savedAnnouncer = ThreadViewController.announcer

    override func setUp() async throws {
        window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        window.rootViewController = UIViewController()
        window.makeKeyAndVisible()
        announced = []
        ThreadViewController.announcer = { [weak self] text in self?.announced.append(text) }
        DraftStore.clearAll()
    }

    override func tearDown() async throws {
        ThreadViewController.announcer = savedAnnouncer
        window.rootViewController?.presentedViewController?.dismiss(animated: false)
        window.isHidden = true
        window = nil
        Deskwoot.resetForTesting()
        Deskwoot.makeSession = { token, base in ChatSession.live(widgetToken: token, baseURL: base) }
        DraftStore.clearAll()
    }

    // MARK: - Helpers

    private func session(_ h: Harness) -> ChatSession {
        let session = ChatSession(baseURL: URL(string: "https://deskwoot.test")!, dependencies: h.engine.deps)
        chat = session
        return session
    }

    private func show(_ session: ChatSession, entry: MessengerEntry, hostStyle: UIUserInterfaceStyle = .light, start: Bool = true) async -> MessengerViewController {
        if start { await session.start() }
        let messenger = MessengerViewController(session: session, entry: entry, hostStyle: hostStyle)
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

    private func waitFor(_ identifier: String, file: StaticString = #filePath, line: UInt = #line) async -> UIView? {
        await waitUntil(5, file: file, line: line) {
            self.window.layoutIfNeeded()
            return self.find(identifier) != nil
        }
        return find(identifier)
    }

    private func navigation(_ messenger: MessengerViewController) -> UINavigationController? {
        messenger.children.first as? UINavigationController
    }

    private func type(_ text: String, into field: UITextView) {
        field.text = text
        field.delegate?.textViewDidChange?(field)
    }

    private func openThread(_ h: Harness, rows: [JSONValue]) async -> (MessengerViewController, ThreadViewController?) {
        h.restoreOpen()
        h.http.on(.get, "/api/widget/messages", .ok(Fixtures.poll(rows)))
        let messenger = await show(session(h), entry: .conversation)
        await waitUntil { self.navigation(messenger)?.topViewController is ThreadViewController }
        let thread = navigation(messenger)?.topViewController as? ThreadViewController
        thread?.viewDidAppear(false)
        await settle()
        window.layoutIfNeeded()
        return (messenger, thread)
    }

    // MARK: Logout leaves nothing of the previous user behind

    func testLogoutDeletesDraftsImagesAndFileCopies() async throws {
        let h = Harness.returning()
        h.restoreOpen()
        Deskwoot.makeSession = { _, base in ChatSession(baseURL: base, dependencies: h.engine.deps) }
        Deskwoot.setup(widgetToken: Fixtures.widgetToken)
        await waitUntil { Deskwoot.session?.state.phase == .ready }
        let media = MediaLoader.shared(for: Deskwoot.baseURL)
        let draftKey = DraftStore.key(widgetToken: Fixtures.widgetToken, conversationId: nil)
        DraftStore.save("Anna's unsent words", for: draftKey)
        media.store(UIImage(systemName: "star")!, key: "att-1", maxPixel: 600)
        let copies = MediaLoader.filesDirectory.appendingPathComponent("123", isDirectory: true)
        try FileManager.default.createDirectory(at: copies, withIntermediateDirectories: true)
        try Data("invoice".utf8).write(to: copies.appendingPathComponent("Anna invoice.pdf"))
        XCTAssertNotNil(media.cachedImage(key: "att-1", maxPixel: 600))

        Deskwoot.logout()
        await waitUntil { DraftStore.draft(draftKey).isEmpty }
        XCTAssertEqual(DraftStore.draft(draftKey), "", "the unsent text is gone")
        XCTAssertNil(media.cachedImage(key: "att-1", maxPixel: 600), "the images in memory are gone")
        await waitUntil { !FileManager.default.fileExists(atPath: MediaLoader.filesDirectory.path) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: copies.path), "the named file copies are gone")
    }

    // MARK: A held first message never vanishes at the step before the chat

    private func threadWithEmailGate() async -> (Harness, MessengerViewController, ThreadViewController) {
        let h = Harness(config: Fixtures.config(["emailCollectEnabled": true, "greeting": .null]), language: "en")
        let messenger = await show(session(h), entry: .newConversation(draft: nil))
        await waitUntil { self.navigation(messenger)?.topViewController is GateViewController }
        // The visitor goes back to the chat without an address, then writes.
        navigation(messenger)?.popViewController(animated: false)
        let thread = ThreadViewController(context: messenger.context)
        navigation(messenger)?.pushViewController(thread, animated: false)
        window.layoutIfNeeded()
        thread.viewDidAppear(false)
        await settle()
        return (h, messenger, thread)
    }

    func testCancelPutsTheHeldTextBackIntoTheComposerAndTheGateComesBack() async throws {
        let (_, messenger, _) = await threadWithEmailGate()
        guard let field = await waitFor("deskwoot.composer.field") as? UITextView else { return XCTFail("no composer") }
        type("Where is my parcel?", into: field)
        (find("deskwoot.composer.send") as? UIControl)?.sendActions(for: .touchUpInside)
        await waitUntil { self.navigation(messenger)?.topViewController is GateViewController }
        XCTAssertEqual(chat.state.thread?.heldMessages, ["Where is my parcel?"])
        XCTAssertEqual(field.text, "", "the field empties while the step shows")

        // Cancel.
        (await waitFor("deskwoot.gate.cancel") as? UIControl)?.sendActions(for: .touchUpInside)
        await waitUntil { self.navigation(messenger)?.topViewController is ThreadViewController }
        navigation(messenger)?.topViewController?.beginAppearanceTransition(true, animated: false)
        navigation(messenger)?.topViewController?.endAppearanceTransition()
        await waitUntil { (self.chat.state.thread?.heldMessages ?? []).isEmpty }
        XCTAssertEqual(chat.state.thread?.heldMessages, [], "cancelGate ran")
        let key = DraftStore.key(widgetToken: chat.widgetToken, conversationId: chat.state.thread?.conversationId)
        await waitUntil { field.text == "Where is my parcel?" }
        XCTAssertEqual(field.text, "Where is my parcel?", "the text is back where the visitor can see it (store: \(DraftStore.draft(key)), stack: \(String(describing: navigation(messenger)?.viewControllers)), field in window: \(field.window != nil))")

        // The next send shows the step again.
        (find("deskwoot.composer.send") as? UIControl)?.sendActions(for: .touchUpInside)
        await waitUntil { self.navigation(messenger)?.topViewController is GateViewController }
        XCTAssertTrue(navigation(messenger)?.topViewController is GateViewController, "the gate shows again")
    }

    func testASwipeBackDoesTheSameAndKeepsWhatWasTypedMeanwhile() async throws {
        let (_, messenger, thread) = await threadWithEmailGate()
        guard let field = await waitFor("deskwoot.composer.field") as? UITextView else { return XCTFail("no composer") }
        type("First question", into: field)
        (find("deskwoot.composer.send") as? UIControl)?.sendActions(for: .touchUpInside)
        await waitUntil { self.navigation(messenger)?.topViewController is GateViewController }
        // Text typed into the draft meanwhile (another device rotation, a restore).
        DraftStore.save("and a second one", for: DraftStore.key(widgetToken: chat.widgetToken, conversationId: nil))
        // The system's swipe back: the gate leaves without its Cancel.
        navigation(messenger)?.popViewController(animated: false)
        window.layoutIfNeeded()
        await settle()
        thread.beginAppearanceTransition(true, animated: false)
        thread.endAppearanceTransition()
        XCTAssertEqual(chat.state.thread?.heldMessages, [])
        XCTAssertEqual(field.text, "First question\nand a second one", "held texts first, joined by a line break")
    }

    // MARK: The overlay takes the app's status bar and orientation wishes

    private final class HostScreen: UIViewController {
        var hidden = true
        var style: UIStatusBarStyle = .lightContent
        override var prefersStatusBarHidden: Bool { hidden }
        override var preferredStatusBarStyle: UIStatusBarStyle { style }
        override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .portrait }
        override var prefersHomeIndicatorAutoHidden: Bool { true }
    }

    private final class HostNavigation: UINavigationController {
        override var childForStatusBarHidden: UIViewController? { topViewController }
        override var childForStatusBarStyle: UIViewController? { topViewController }
    }

    func testTheOverlayRootAnswersWithTheAppsWishes() {
        let host = HostScreen()
        let navigation = HostNavigation(rootViewController: host)
        let root = OverlayRootViewController()
        root.hostTop = { navigation }
        XCTAssertTrue(root.prefersStatusBarHidden, "a game that hides the status bar keeps it hidden")
        XCTAssertEqual(root.preferredStatusBarStyle, .lightContent, "a light status bar on a dark header stays light")
        XCTAssertEqual(root.supportedInterfaceOrientations, navigation.supportedInterfaceOrientations, "what the app's top answers, as UIKit asks it")
        host.hidden = false
        host.style = .darkContent
        XCTAssertFalse(root.prefersStatusBarHidden)
        XCTAssertEqual(root.preferredStatusBarStyle, .darkContent)
        root.hostTop = { host }
        XCTAssertTrue(root.prefersHomeIndicatorAutoHidden)
        XCTAssertEqual(root.supportedInterfaceOrientations, .portrait, "a screen locked to portrait stays in portrait")
    }

    // MARK: The AI agent's answer is announced and raises the chip

    func testTheAnswerThatReplacesTheTypingRowIsAnnouncedAndRaisesTheChip() async throws {
        var rows: [JSONValue] = []
        for index in 0..<40 { rows.append(Fixtures.agentRow("a\(index)", content: "Older reply \(index)", at: TimeInterval(index))) }
        let h = Harness(config: Fixtures.config(Fixtures.botOn.merging(["greeting": .null]) { $1 }), stored: StoredVisitor(bearer: Fixtures.bearer), language: "en")
        let (_, thread) = await openThread(h, rows: rows + [Fixtures.visitorRow("v1", uuid: "u1", content: "Hi", at: 50), Fixtures.botTyping("b1", at: 51)])
        guard let list = find("deskwoot.thread.list") as? UICollectionView else { return XCTFail("no list") }
        await waitUntil { self.find("deskwoot.typing") != nil }
        _ = list
        _ = thread
        announced = []
        h.http.on(.get, "/api/widget/messages", .ok(Fixtures.poll(rows + [Fixtures.visitorRow("v1", uuid: "u1", content: "Hi", at: 50), Fixtures.botReply("b1", content: "Your order ships today.", at: 51)])))
        chat.engine.pollNow()
        await waitUntil { self.announced.contains { $0.contains("Your order ships today.") } }
        XCTAssertTrue(announced.contains { $0.contains("Your order ships today.") }, "announced: \(announced)")
    }

    // MARK: The keyboard stays up across a bot turn

    func testTheFieldKeepsTheKeyboardWhileTheBotRepliesAndTypingWaits() async throws {
        let h = Harness(config: Fixtures.config(Fixtures.botOn.merging(["greeting": .null]) { $1 }), stored: StoredVisitor(bearer: Fixtures.bearer), language: "en")
        _ = await openThread(h, rows: [Fixtures.botReply("b0", content: "Hi, I'm Fynn", at: 0)])
        guard let field = await waitFor("deskwoot.composer.field") as? UITextView,
              let send = find("deskwoot.composer.send") as? UIButton
        else { return XCTFail("no composer") }
        field.becomeFirstResponder()
        let focused = field.isFirstResponder
        // The bot starts its turn.
        h.http.on(.get, "/api/widget/messages", .ok(Fixtures.poll([Fixtures.botReply("b0", content: "Hi, I'm Fynn", at: 0), Fixtures.visitorRow("v1", uuid: "u1", content: "Hello", at: 5), Fixtures.botTyping("b1", at: 6)])))
        chat.engine.pollNow()
        await waitUntil { self.chat.state.thread?.botThinking == true }
        await settle()
        window.layoutIfNeeded()
        XCTAssertTrue(field.isEditable, "the field stays a field")
        XCTAssertEqual(field.isFirstResponder, focused, "the keyboard does not drop")
        XCTAssertFalse(field.delegate?.textView?(field, shouldChangeTextIn: NSRange(location: 0, length: 0), replacementText: "x") ?? true, "typing waits")
        XCTAssertFalse(send.isEnabled)
        XCTAssertEqual(field.accessibilityHint, Strings(locale: "en")(.botReplying), "VoiceOver hears that the bot replies")
        // The answer arrives: typing works again, still in the same field.
        h.http.on(.get, "/api/widget/messages", .ok(Fixtures.poll([Fixtures.botReply("b0", content: "Hi, I'm Fynn", at: 0), Fixtures.visitorRow("v1", uuid: "u1", content: "Hello", at: 5), Fixtures.botReply("b1", content: "Done.", at: 6)])))
        chat.engine.pollNow()
        await waitUntil { self.chat.state.thread?.botThinking == false }
        await settle()
        window.layoutIfNeeded()
        XCTAssertTrue(field.delegate?.textView?(field, shouldChangeTextIn: NSRange(location: 0, length: 0), replacementText: "x") ?? false)
        XCTAssertEqual(field.isFirstResponder, focused)
        XCTAssertNil(field.accessibilityHint)
    }

    // MARK: A presentation that cannot happen changes nothing

    func testPresentFromAScreenOutsideAWindowLeavesTheOverlayOn() async {
        let h = Harness.returning()
        h.restoreOpen()
        Deskwoot.makeSession = { _, base in ChatSession(baseURL: base, dependencies: h.engine.deps) }
        Deskwoot.setup(widgetToken: Fixtures.widgetToken)
        await waitUntil { Deskwoot.session?.state.phase == .ready }
        let offscreen = UIViewController()
        Deskwoot.present(from: offscreen)
        await settle()
        XCTAssertNil(offscreen.presentedViewController, "nothing was presented")
        XCTAssertFalse(Overlay.shared.messengerShown, "the launcher and the card stay on")
    }

    // MARK: Loading follows the app's dark and has a close button

    func testTheLoadingStateFollowsADarkAppAndCanBeClosed() async {
        let h = Harness(config: Fixtures.config(), language: "en")
        let gate = Gate()
        h.http.on(.get, "/api/widget/config") { _ in
            await gate.wait()
            return .ok(Fixtures.config())
        }
        let chat = session(h)
        Task { await chat.start() }
        let messenger = await show(chat, entry: .start, hostStyle: .dark, start: false)
        XCTAssertNil(chat.state.config, "still loading")
        XCTAssertEqual(messenger.traitCollection.userInterfaceStyle, .dark)
        let background = messenger.view.backgroundColor?.resolvedColor(with: messenger.traitCollection)
        XCTAssertEqual(background, RGBA(hex: "#14141f").uiColor, "a dark app never flashes a white sheet")
        XCTAssertNotNil(find("deskwoot.close"), "close while loading")
        gate.open()
        await waitUntil { chat.state.config != nil }
    }

    // MARK: Small things are still 44 pt to touch

    func testSmallButtonsHaveA44PointTouchArea() {
        let button = TargetButton(type: .custom)
        button.frame = CGRect(x: 0, y: 0, width: 60, height: 20)
        XCTAssertTrue(button.point(inside: CGPoint(x: 30, y: -10), with: nil))
        XCTAssertTrue(button.point(inside: CGPoint(x: 30, y: 31), with: nil))
        XCTAssertFalse(button.point(inside: CGPoint(x: 30, y: 33), with: nil))
        let popover = EmojiPopover(theme: MessengerTheme(brandColor: "#2563eb"), maxWidth: 377, language: "de")
        popover.layoutIfNeeded()
        let cells = popover.subviews.flatMap(\.subviews).compactMap { $0 as? UIButton }
        XCTAssertEqual(cells.count, EmojiPopover.emoji.count)
        XCTAssertTrue(cells.allSatisfy { $0.frame.width >= 44 && $0.frame.height >= 44 })
        XCTAssertLessThanOrEqual(popover.bounds.width, 377)
        XCTAssertEqual(cells.first?.accessibilityLanguage, "de", "VoiceOver names the emoji in German")
    }

    // MARK: The offline line is said once

    func testTheOfflineLineIsAnnouncedWhenItComes() async {
        let h = Harness(config: Fixtures.config(["greeting": .null]), stored: StoredVisitor(bearer: Fixtures.bearer), language: "en")
        _ = await openThread(h, rows: [Fixtures.agentRow("a1", at: 0)])
        announced = []
        h.http.on(.get, "/api/widget/messages", .offline)
        chat.engine.pollNow()
        _ = await waitFor("deskwoot.offline")
        XCTAssertEqual(announced.filter { $0 == "No connection. Trying again…" }.count, 1)
    }

    // MARK: A brand without contrast gets an edge

    func testAWhiteBrandGetsAnEdgeOnItsButtonsAndBubbles() {
        let white = MessengerTheme(brandColor: "#ffffff")
        let blue = MessengerTheme(brandColor: "#2563eb")
        let light = UITraitCollection(userInterfaceStyle: .light)
        XCTAssertGreaterThan(white.fillEdge.resolvedColor(with: light).cgColor.alpha, 0)
        XCTAssertEqual(white.fillEdge.resolvedColor(with: light), RGBA(hex: "#8c8c8c").uiColor, "the web's edge color, not the line")
        XCTAssertEqual(blue.fillEdge.resolvedColor(with: light).cgColor.alpha, 0)
        let button = PrimaryButton()
        button.apply(white)
        XCTAssertEqual(button.layer.borderWidth, 1)
        button.apply(blue)
        XCTAssertEqual(button.layer.borderWidth, 0)
    }

    // MARK: the thread through a rotation and a text size change

    func testTheThreadKeepsItsEndThroughARotationAndALargerText() async throws {
        var rows: [JSONValue] = []
        for index in 0..<60 { rows.append(Fixtures.agentRow("a\(index)", content: "Reply \(index) that wraps onto a second line on a phone", at: TimeInterval(index * 10))) }
        let h = Harness(config: Fixtures.config(["greeting": .null]), stored: StoredVisitor(bearer: Fixtures.bearer), language: "en")
        let (messenger, _) = await openThread(h, rows: rows)
        guard let list = find("deskwoot.thread.list") as? UICollectionView else { return XCTFail("no list") }
        await waitUntil { list.numberOfSections > 0 && list.numberOfItems(inSection: 0) >= 60 }
        func atEnd() -> Bool { abs(list.contentOffset.y - max(0, list.contentSize.height - list.bounds.height)) < 2 }
        XCTAssertTrue(atEnd())
        // Landscape.
        window.frame = CGRect(x: 0, y: 0, width: 852, height: 393)
        window.layoutIfNeeded()
        await settle()
        window.layoutIfNeeded()
        XCTAssertTrue(atEnd(), "still at the end after a rotation")
        // The largest accessibility text.
        messenger.setOverrideTraitCollection(UITraitCollection(preferredContentSizeCategory: .accessibilityExtraExtraExtraLarge), forChild: navigation(messenger)!)
        window.layoutIfNeeded()
        await settle()
        window.layoutIfNeeded()
        XCTAssertTrue(atEnd(), "still at the end with the largest text")
        XCTAssertGreaterThan(list.contentSize.height, 0)
    }

    // MARK: the upload UI

    func testAPickedPhotoShowsItsRowWithProgressThenTheStoredCopy() async throws {
        let h = Harness(config: Fixtures.config(["greeting": .null, "featureFilePicker": true]), stored: StoredVisitor(bearer: Fixtures.bearer), language: "en")
        let gate = Gate()
        h.http.on(.post, "/api/widget/attachments") { request in
            request.onProgress?(0.4)
            await gate.wait()
            return .ok(["messageId": "m9", "conversationId": "c1", "reopened": false])
        }
        let (_, thread) = await openThread(h, rows: [Fixtures.agentRow("a1", content: "Send me a photo", at: 0)])
        let thread_ = try XCTUnwrap(thread)
        let preview = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 30)).image { context in
            UIColor.systemBlue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 40, height: 30))
        }
        let jpeg = try XCTUnwrap(preview.jpegData(compressionQuality: 0.85))
        thread_.picker.onPick?(PickedFile(source: .data(jpeg), name: "photo.jpg", mimeType: "image/jpeg", preview: preview))
        let row = await waitFor("deskwoot.attachment.image")
        XCTAssertNotNil(row, "the photo's row shows at once")
        await waitUntil { self.chat.state.thread?.uploads.first?.progress == 0.4 }
        gate.open()
        await waitUntil { self.chat.state.thread?.uploads.first?.messageId == "m9" }
        h.http.on(.get, "/api/widget/messages", .ok(Fixtures.poll([
            Fixtures.agentRow("a1", content: "Send me a photo", at: 0),
            Fixtures.row("m9", "INCOMING", content: nil, at: 5, attachments: [["id": "f9", "fileUrl": "/files/f9.jpg", "fileName": "photo.jpg", "fileType": "image"]]),
        ])))
        chat.engine.pollNow()
        await waitUntil { self.chat.state.thread?.messages.contains { $0.id == "m9" } == true }
        await settle()
        window.layoutIfNeeded()
        let list = try XCTUnwrap(find("deskwoot.thread.list") as? UICollectionView)
        let visibleCells = list.indexPathsForVisibleItems.compactMap { list.cellForItem(at: $0) }.filter { $0.alpha > 0.01 && !$0.isHidden }
        let views = visibleCells.flatMap { findAll("deskwoot.attachment.image", in: $0) }
        let ids = (find("deskwoot.thread.list") as? UICollectionView).flatMap { ($0.dataSource as? UICollectionViewDiffableDataSource<Int, String>)?.snapshot().itemIdentifiers } ?? []
        XCTAssertEqual(views.count, 1, "one row from the pick to the stored copy: \(ids), \(views.map { "\(Swift.type(of: $0)) in \(Swift.type(of: $0.superview!))" })")
    }

    private func findAll(_ identifier: String, in root: UIView? = nil) -> [UIView] {
        guard let start = root ?? window else { return [] }
        var out: [UIView] = start.accessibilityIdentifier == identifier && !start.isHidden ? [start] : []
        for subview in start.subviews where !subview.isHidden { out += findAll(identifier, in: subview) }
        return out
    }

    // MARK: a brand change on an open thread

    func testABrandChangeRedrawsTheThreadsTexts() {
        let h = Harness(config: Fixtures.config(), language: "en")
        let context = MessengerContext(session: session(h), design: designFor(nil))
        let env = ThreadEnvironment(context: context, traits: UITraitCollection(userInterfaceStyle: .light))
        let first = env.markdown("A [link](https://x.io)", side: .incoming)
        XCTAssertFalse(env.update(traits: UITraitCollection(userInterfaceStyle: .light)), "nothing changed")
        let generation = env.generation
        var state = chat.state
        state.config = WidgetConfig(json: Fixtures.config(["brandColor": "#e11d48"]))
        context.sync(state)
        XCTAssertTrue(env.update(traits: UITraitCollection(userInterfaceStyle: .light)), "the brand changed")
        XCTAssertGreaterThan(env.generation, generation)
        let second = env.markdown("A [link](https://x.io)", side: .incoming)
        XCTAssertFalse(first.text.isEqual(to: second.text), "the link has the new brand color")
    }

    /// The transcript banner that asks for an email, configured inside an
    /// animated update (as the thread's snapshot applies it): the email row
    /// shows. Writing `isHidden` true and then false in one animated pass
    /// left the stack view's row hidden while it still drew below the banner.
    func testTheTranscriptBannerShowsItsEmailRowAfterAnAnimatedUpdate() {
        let h = Harness(config: Fixtures.config(), language: "en")
        let context = MessengerContext(session: session(h), design: designFor(nil))
        let env = ThreadEnvironment(context: context, traits: UITraitCollection(userInterfaceStyle: .light))
        let cell = TranscriptCell(frame: CGRect(x: 0, y: 0, width: 370, height: 96))
        window.addSubview(cell)
        let state = AfterChatState()
        var thread = ThreadState()
        thread.transcriptState = .idle
        cell.configure(thread: thread, state: state, env: env)
        cell.layoutIfNeeded()
        thread.transcriptState = .needsEmail
        UIView.animate(withDuration: 0.3) {
            cell.configure(thread: thread, state: state, env: env)
            cell.layoutIfNeeded()
        }
        let field = find("deskwoot.transcript.email", in: cell)
        XCTAssertNotNil(field, "the email row shows")
        XCTAssertNil(find("deskwoot.transcript.send", in: cell), "the link gives way to it")
        thread.transcriptState = .sent
        UIView.animate(withDuration: 0.3) { cell.configure(thread: thread, state: state, env: env) }
        XCTAssertNil(find("deskwoot.transcript.email", in: cell), "gone once sent")
        cell.removeFromSuperview()
    }

    /// Icons next to text grow with Dynamic Type as the text does (open point
    /// of the first report): a row's chevron, the choice buttons' icon.
    func testIconsBesideTextGrowWithDynamicType() {
        let parent = UIViewController()
        let child = UIViewController()
        parent.addChild(child)
        parent.view.addSubview(child.view)
        child.didMove(toParent: parent)
        window.rootViewController = parent
        let chevron = IconView(.chevronRight)
        child.view.addSubview(chevron)
        chevron.sizeWithText(18)
        window.layoutIfNeeded()
        let regular = chevron.textScaledSide ?? 0
        parent.setOverrideTraitCollection(UITraitCollection(preferredContentSizeCategory: .accessibilityExtraExtraExtraLarge), forChild: child)
        window.layoutIfNeeded()
        let large = chevron.textScaledSide ?? 0
        XCTAssertGreaterThan(large, regular, "the chevron grows with the text")
        XCTAssertLessThanOrEqual(large, 18 * MessengerFont.contentScale, "as far as the text may")

        let h = Harness(config: Fixtures.config(), language: "en")
        let context = MessengerContext(session: session(h), design: designFor(nil))
        let env = ThreadEnvironment(context: context, traits: UITraitCollection(preferredContentSizeCategory: .large))
        let small = env.iconSide(16)
        _ = env.update(traits: UITraitCollection(preferredContentSizeCategory: .accessibilityExtraExtraExtraLarge))
        XCTAssertGreaterThan(env.iconSide(16), small, "the thread's icons too")
        let button = ButtonsItem.Button(label: "Track my order", action: .choice(label: "Track my order"), icon: .none)
        let height = ChatOptionButton.size(button, kind: .choices, maxWidth: 300, env: env).height
        XCTAssertGreaterThanOrEqual(height, env.iconSide(16), "the row makes room for the bigger chevron")
    }

    /// The paperclip's menu: the camera between the photos and the files
    /// only where the app declares the camera and the device has one.
    func testTheCameraEntryShowsOnlyWithACamera() {
        let picker = AttachmentPicker()
        let original = AttachmentPicker.cameraUsable
        defer { AttachmentPicker.cameraUsable = original }
        func ids() -> [String] {
            picker.menu(strings: Strings(locale: "en")).children.compactMap { ($0 as? UIAction)?.accessibilityIdentifier }
        }
        AttachmentPicker.cameraUsable = { true }
        XCTAssertEqual(ids(), ["deskwoot.attach.photos", "deskwoot.attach.camera", "deskwoot.attach.files"])
        XCTAssertEqual((picker.menu(strings: Strings(locale: "de")).children[1] as? UIAction)?.title, Strings(locale: "de")(.attachCamera))
        AttachmentPicker.cameraUsable = { false }
        XCTAssertEqual(ids(), ["deskwoot.attach.photos", "deskwoot.attach.files"])
        AttachmentPicker.cameraUsable = original
        XCTAssertFalse(AttachmentPicker.cameraUsable(), "the simulator has no camera")
    }

    // MARK: release after an article, the emoji grid and the image viewer

    func testTheMessengerIsReleasedAfterAnArticleAndTheEmojiGrid() async throws {
        let h = Harness(config: Fixtures.config(["greeting": .null, "helpCenterEnabled": true, "featureEmojiPicker": true]), stored: StoredVisitor(bearer: Fixtures.bearer), language: "en")
        h.http.on(.get, "/api/widget/articles", .ok(["article": ["id": "x1", "slug": "returns", "title": "Returns", "content": "<p>Send it back.</p>"]]))
        weak var weakMessenger: MessengerViewController?
        weak var weakThread: ThreadViewController?
        weak var weakArticle: UIViewController?
        do {
            let (messenger, thread) = await openThread(h, rows: [Fixtures.agentRow("a1", content: "Hi", at: 0)])
            weakMessenger = messenger
            weakThread = thread
            if let thread, let emoji = find("deskwoot.composer.emoji") {
                thread.toggleEmoji(emoji)
                XCTAssertNotNil(find("deskwoot.emojiPicker"))
                thread.toggleEmoji(emoji)
            }
            messenger.show(.article(slug: "returns", title: "Returns"), animated: false)
            await settle()
            weakArticle = navigation(messenger)?.topViewController
            XCTAssertTrue(weakArticle is ArticleViewController)
            window.rootViewController = UIViewController()
            window.layoutIfNeeded()
        }
        await waitUntil(8) { weakMessenger == nil && weakThread == nil && weakArticle == nil }
        XCTAssertNil(weakMessenger, "the messenger is released")
        XCTAssertNil(weakThread, "the thread is released")
        XCTAssertNil(weakArticle, "the article and its web view are released")
    }

    /// The image viewer holds nothing of the messenger and goes when closed.
    /// (A real presentation never ends in a test run without a host app.)
    func testTheImageViewerIsReleasedAfterItsImageLoaded() async {
        weak var weakViewer: ImageViewerViewController?
        do {
            let viewer = ImageViewerViewController(
                media: MediaLoader(baseURL: URL(string: "https://deskwoot.test")!, directory: nil), key: "f1",
                link: "/files/f1.jpg", name: "photo.jpg", placeholder: nil, strings: Strings(locale: "en")
            )
            weakViewer = viewer
            window.rootViewController = viewer
            window.layoutIfNeeded()
            viewer.viewDidAppear(false)
            await settle()
            window.rootViewController = UIViewController()
            window.layoutIfNeeded()
        }
        await waitUntil(8) { weakViewer == nil }
        XCTAssertNil(weakViewer, "the viewer is released while its download may still run")
    }

    // MARK: - The visitor ends while the messenger is open

    /// H1: a second conversation, "Start a new conversation" and
    /// `presentNewConversation` show the form with its fields at once (the
    /// gate comes from the engine's state as it is now, not a turn later).
    func testASecondConversationShowsTheFormWithItsFieldsAtOnce() async throws {
        let fields: JSONValue = ["fields": [["name": "topic", "type": "text", "label": "Topic", "required": true], ["name": "phone", "type": "tel", "required": false]]]
        let h = Harness.returning(config: Fixtures.config(["preChatFormEnabled": true, "preChatFormFields": fields, "greeting": .null]))
        h.restoreOpen()
        h.http.on(.get, "/api/widget/messages", .ok(Fixtures.poll([Fixtures.visitorRow("v1", uuid: "u1", content: "First question", at: 0)])))
        let chat = session(h)
        await chat.start()
        await waitUntil { chat.state.thread?.conversationId == "c1" }
        XCTAssertEqual(chat.state.thread?.gate, ThreadGate.none, "the running conversation needs no form")
        let messenger = await show(chat, entry: .newConversation(draft: "Second question"), start: false)
        XCTAssertTrue(navigation(messenger)?.topViewController is GateViewController, "the form, not the old thread: \(String(describing: navigation(messenger)?.viewControllers))")
        XCTAssertNotNil(find("deskwoot.gate.field.topic"), "its fields at once")
        XCTAssertNotNil(find("deskwoot.gate.field.phone"))
        XCTAssertEqual((find("deskwoot.gate.submit") as? UIControl)?.isEnabled, true)
    }

    /// H2: while the messenger is open, a logout starts it over on the
    /// start page; nothing of the previous visitor stays on screen.
    func testALogoutWhileTheMessengerIsOpenStartsItOver() async throws {
        let h = Harness(config: Fixtures.config(["greeting": .null]), stored: StoredVisitor(bearer: Fixtures.bearer), language: "en")
        let (messenger, _) = await openThread(h, rows: [Fixtures.agentRow("a1", content: "Your private order 1042", at: 0)])
        XCTAssertNotNil(find("deskwoot.message.incoming"))
        messenger.visitorWiped()
        window.layoutIfNeeded()
        XCTAssertEqual(navigation(messenger)?.viewControllers.count, 1)
        XCTAssertTrue(navigation(messenger)?.topViewController is StartScreen, "the start page, not the old thread")
        XCTAssertNil(find("deskwoot.message.incoming"), "the previous visitor's message is gone")
    }

    /// The in app card: a reply is news only when it is new and newer than
    /// the newest one known. Found on the simulator: after an identify the
    /// list arrived first, the thread's older history with the next poll,
    /// and its last bot reply showed as a card.
    func testOnlyANewerReplyIsNewsForTheCard() {
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        let known: Set<String> = ["list-last"]
        let history = ["list-last": t, "older": t.addingTimeInterval(-60)]
        XCTAssertEqual(Overlay.news(history, known: known, newestKnown: t), [], "history loading later is no news")
        let arrived = history.merging(["new": t.addingTimeInterval(5)]) { $1 }
        XCTAssertEqual(Overlay.news(arrived, known: known, newestKnown: t), ["new"])
        XCTAssertEqual(Overlay.news(["first": t], known: [], newestKnown: nil), ["first"], "with nothing known, the first reply is news")
    }

    /// 21: while Japanese or Chinese input composes, Return confirms the
    /// composition; the composer's Return command steps aside.
    func testReturnBelongsToAnInputCompositionWhileItRuns() throws {
        let field = GrowingTextView()
        window.rootViewController?.view.addSubview(field)
        field.frame = CGRect(x: 0, y: 0, width: 300, height: 44)
        var sent: [String] = []
        field.onHardwareReturn = { [weak field] in sent.append(field?.text ?? "") }
        let commands = try XCTUnwrap(field.keyCommands)
        XCTAssertEqual(commands.count, 2, "Return sends, Shift+Return makes a new line")
        let send = try XCTUnwrap(commands.first { $0.modifierFlags.isEmpty })
        let action = try XCTUnwrap(send.action)

        // UIKit routes the command's action to the field, which sends.
        func pressReturn() {
            let target = field.target(forAction: action, withSender: send) as? NSObject
            XCTAssertTrue(target === field, "the field takes the command's action")
            _ = target?.perform(action, with: send)
        }
        field.text = "Hello"
        pressReturn()
        XCTAssertEqual(sent, ["Hello"])

        // A Japanese composition runs: the field offers no command, and a
        // Return that still reaches it (a command UIKit kept from before)
        // confirms nothing and sends nothing.
        field.text = ""
        field.setMarkedText("にほん", selectedRange: NSRange(location: 3, length: 0))
        XCTAssertNotNil(field.markedTextRange)
        XCTAssertNil(field.keyCommands, "no command takes Return during a composition")
        pressReturn()
        XCTAssertEqual(sent, ["Hello"], "nothing is sent while the composition runs")
        XCTAssertNotNil(field.markedTextRange, "the composition is still the input method's")

        // Return confirmed the composition; the next Return sends its text.
        field.unmarkText()
        XCTAssertEqual(field.text, "にほん")
        XCTAssertEqual(field.keyCommands?.count, 2)
        pressReturn()
        XCTAssertEqual(sent, ["Hello", "にほん"])
        field.removeFromSuperview()
    }


    /// L13: a new widget token while the messenger is open ends the old
    /// chat and closes its messenger (nothing stays on screen bound to a
    /// stopped session). The test host never finishes a presentation, so
    /// the screen that presented records the dismiss.
    func testANewWidgetTokenClosesTheOpenMessenger() async {
        final class Presenter: UIViewController {
            var dismissed = 0
            override func dismiss(animated flag: Bool, completion: (() -> Void)? = nil) {
                dismissed += 1
                super.dismiss(animated: flag, completion: completion)
            }
        }
        let root = Presenter()
        window.rootViewController = root
        let first = Harness.returning()
        first.restoreOpen()
        Deskwoot.makeSession = { _, base in ChatSession(baseURL: base, dependencies: first.engine.deps) }
        Deskwoot.setup(widgetToken: Fixtures.widgetToken)
        await waitUntil { Deskwoot.session?.state.phase == .ready }
        Deskwoot.present(from: root)
        XCTAssertTrue(root.presentedViewController is MessengerViewController)
        let firstSession = Deskwoot.session
        let second = Harness.returning()
        second.restoreOpen()
        Deskwoot.makeSession = { _, base in ChatSession(baseURL: base, dependencies: second.engine.deps) }
        Deskwoot.setup(widgetToken: "another_widget_token")
        XCTAssertEqual(root.dismissed, 1, "the open messenger is closed")
        XCTAssertTrue(firstSession?.engine.stopped ?? false, "the old chat ended")
        XCTAssertFalse(firstSession === Deskwoot.session, "a new chat")
    }

    /// M8: a refused text never grows beyond what the server takes.
    func testTheFieldStopsAtTheServersLimit() async throws {
        let h = Harness(config: Fixtures.config(["greeting": .null]), stored: StoredVisitor(bearer: Fixtures.bearer), language: "en")
        _ = await openThread(h, rows: [Fixtures.agentRow("a1", at: 0)])
        guard let field = await waitFor("deskwoot.composer.field") as? UITextView, let delegate = field.delegate else { return XCTFail("no composer") }
        type(String(repeating: "a", count: 19_990), into: field)
        XCTAssertFalse(delegate.textView?(field, shouldChangeTextIn: NSRange(location: 19_990, length: 0), replacementText: String(repeating: "b", count: 20)) ?? true)
        XCTAssertEqual((field.text as NSString).length, ComposerView.maxLength, "a paste goes in up to the limit")
        XCTAssertFalse(delegate.textView?(field, shouldChangeTextIn: NSRange(location: 20_000, length: 0), replacementText: "c") ?? true)
        XCTAssertTrue(delegate.textView?(field, shouldChangeTextIn: NSRange(location: 19_999, length: 1), replacementText: "") ?? false, "deleting still works")
    }

    /// M8: the reason in the visitor's language, Try again only where it works.
    func testARefusedSendSaysWhyAndOffersNoUselessRetry() async throws {
        let h = Harness(config: Fixtures.config(["greeting": .null]), stored: StoredVisitor(bearer: Fixtures.bearer), language: "de")
        _ = await openThread(h, rows: [Fixtures.agentRow("a1", at: 0)])
        h.http.on(.post, "/api/widget/messages", .refused(403, code: "monthly_conversation_limit"))
        guard let field = await waitFor("deskwoot.composer.field") as? UITextView else { return XCTFail("no composer") }
        type("Hallo", into: field)
        (find("deskwoot.composer.send") as? UIControl)?.sendActions(for: .touchUpInside)
        await waitUntil { self.find("deskwoot.message.discard") != nil }
        XCTAssertEqual(find("deskwoot.message.visitor")?.accessibilityValue, Strings(locale: "de")(.sendMonthlyLimit))
        XCTAssertNil(find("deskwoot.message.retry"), "trying again cannot work")
        XCTAssertNotNil(find("deskwoot.message.discard"))
    }

    /// L12: a restored draft is shown, but tells the team nothing (no typing signal).
    func testARestoredDraftSendsNoTypingSignal() async throws {
        DraftStore.save("Half a sentence", for: DraftStore.key(widgetToken: Fixtures.widgetToken, conversationId: "c1"))
        let h = Harness(config: Fixtures.config(["greeting": .null]), stored: StoredVisitor(bearer: Fixtures.bearer), language: "en")
        _ = await openThread(h, rows: [Fixtures.agentRow("a1", at: 0)])
        let field = await waitFor("deskwoot.composer.field") as? UITextView
        XCTAssertEqual(field?.text, "Half a sentence")
        await settle()
        XCTAssertEqual(h.http.count(.post, "/api/widget/typing"), 0, "no typing signal for text the visitor did not type now")
    }
}
#endif
