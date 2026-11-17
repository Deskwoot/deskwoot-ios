import XCTest
@testable import Deskwoot

/// What the core gained for the messenger UI: named uploads with their type
/// and progress, the offline flag, the launcher's side and label.
@MainActor
final class UICoreTests: XCTestCase {
    private let png = Data([0x89, 0x50, 0x4E, 0x47])

    private func openThread() async -> Harness {
        let h = Harness.returning()
        h.restoreOpen()
        await h.start()
        h.engine.setVisible(true)
        await settle()
        return h
    }

    func testAnUploadKeepsTheIdTheUIGaveItWithTypeAndStart() async {
        let h = await openThread()
        let gate = Gate()
        h.http.on(.post, "/api/widget/attachments") { _ in
            await gate.wait()
            return .ok(["messageId": "m9", "conversationId": "c1", "reopened": false])
        }
        let task = Task { await h.engine.upload(.data(png), fileName: "shot.png", mimeType: "image/png", id: "ABC-1") }
        await waitUntil { !h.thread.uploads.isEmpty }
        let upload = h.thread.uploads[0]
        XCTAssertEqual(upload.id, "abc-1", "lower case, like every id the SDK makes")
        XCTAssertEqual(upload.mimeType, "image/png")
        XCTAssertEqual(upload.phase, .uploading)
        XCTAssertEqual(upload.startedAt, h.clock.now())
        XCTAssertEqual(upload.progress, 0)
        gate.open()
        _ = await task.value
        XCTAssertEqual(h.thread.uploads.first?.progress, 1)
        XCTAssertEqual(h.thread.uploads.first?.messageId, "m9", "the stored message the upload became")
    }

    func testProgressIsPublishedInSteps() async {
        let h = await openThread()
        let gate = Gate()
        h.http.on(.post, "/api/widget/attachments") { request in
            request.onProgress?(0.12)
            request.onProgress?(0.13)
            request.onProgress?(0.51)
            await gate.wait()
            return .ok(["messageId": "m9", "conversationId": "c1", "reopened": false])
        }
        let task = Task { await h.engine.upload(.data(png), fileName: "a.png", mimeType: "image/png", id: "u1") }
        await waitUntil { h.thread.uploads.first?.progress == 0.5 }
        gate.open()
        _ = await task.value
    }

    func testARefusedUploadKeepsItsTypeForTheErrorLine() async {
        let h = await openThread()
        let error = await h.engine.upload(.data(Data(count: 6 * 1024 * 1024)), fileName: "big.pdf", mimeType: "application/pdf", id: "u2")
        XCTAssertEqual(error, .fileTooLarge)
        XCTAssertEqual(h.thread.uploads.first?.id, "u2")
        XCTAssertEqual(h.thread.uploads.first?.mimeType, "application/pdf")
    }

    func testOfflineRisesOnNoConnectionAndClearsOnTheNextAnswer() async {
        let h = await openThread()
        XCTAssertFalse(h.state.offline)
        h.http.on(.get, "/api/widget/messages", .offline)
        h.engine.pollNow()
        await waitUntil { h.state.offline }
        // A refusal is an answer too: the device is online.
        h.http.on(.get, "/api/widget/messages", .refused(500))
        h.engine.pollNow()
        await waitUntil { !h.state.offline }
        // Any other kind of failure says nothing about the connection.
        h.http.on(.get, "/api/widget/messages", .networkFailure(.cancelled))
        h.engine.pollNow()
        await settle()
        XCTAssertFalse(h.state.offline)
    }

    /// Not only config, list and poll: every call of the engine reports. A
    /// send without an answer raises the line while it retries, its answered
    /// try clears it; a typing call raises it, a push registration clears it.
    func testEveryCallOfTheEngineReportsOffline() async {
        let h = await openThread()
        // Poll and list say nothing about the connection in this test.
        h.http.on(.get, "/api/widget/messages", .networkFailure(.cancelled))
        h.http.on(.get, "/api/widget/conversations", .networkFailure(.cancelled))
        h.http.enqueue(.post, "/api/widget/messages", .offline)
        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer()))
        let sending = Task { _ = await h.send("Hello") }
        await waitUntil { h.sendCount == 1 }
        XCTAssertTrue(h.state.offline, "the send's try reported it")
        await h.clock.advance(by: 1)
        await sending.value
        XCTAssertEqual(h.sendCount, 2)
        XCTAssertFalse(h.state.offline, "its next try was answered")

        h.http.on(.post, "/api/widget/typing", .offline)
        h.engine.postTyping(conversationId: "c1", isTyping: true)
        await waitUntil { h.state.offline }
        h.http.on(.post, "/api/widget/push/devices", .ok(["ok": true]))
        h.engine.setPushToken(String(repeating: "ab", count: 32))
        await waitUntil { !h.state.offline }
    }

    func testOfflineAtBootWithoutACachedConfig() async {
        let h = Harness()
        h.http.on(.get, "/api/widget/config", .offline)
        let task = Task { await h.engine.start() }
        await waitUntil { h.state.offline }
        h.http.on(.get, "/api/widget/config", .ok(Fixtures.config()))
        await h.clock.advance(by: 12)
        await task.value
        XCTAssertEqual(h.state.phase, .ready)
        XCTAssertFalse(h.state.offline)
    }

    func testLauncherSideAndTitle() {
        let left = WidgetConfig(json: Fixtures.config(["widgetPosition": "LEFT", "launcherTitle": "Need help?"]))
        XCTAssertEqual(left.widgetPosition, "left")
        XCTAssertEqual(left.launcherTitle, "Need help?")
        let fallback = WidgetConfig(json: Fixtures.config(["widgetPosition": "middle", "launcherTitle": ""]))
        XCTAssertEqual(fallback.widgetPosition, "right")
        XCTAssertNil(fallback.launcherTitle)
    }
}
