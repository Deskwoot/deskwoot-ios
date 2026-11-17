import XCTest
@testable import Deskwoot

/// Visitor uploads (spec 6, A1.1, A2.5).
@MainActor
final class UploadTests: XCTestCase {
    private func openThread(config: JSONValue = Fixtures.config()) async -> Harness {
        let h = Harness.returning(config: config)
        h.restoreOpen()
        await h.start()
        h.engine.setVisible(true)
        await settle()
        return h
    }

    private let png = Data([0x89, 0x50, 0x4E, 0x47])

    func testSuccessFollowsTheServerAndPolls() async throws {
        let h = await openThread()
        h.http.on(.post, "/api/widget/attachments", .ok([
            "messageId": "m9", "conversationId": "c2", "reopened": false, "newConversation": true,
            "attachment": ["id": "a1", "fileUrl": "/api/widget/files/a1?exp=1&sig=00", "fileName": "shot.png", "fileType": "IMAGE", "contentType": "image/png"],
        ]))
        let before = h.pollCount
        // The poll that follows brings the file's row.
        h.http.on(.get, "/api/widget/messages", .ok(Fixtures.poll([Fixtures.row("f1", "INCOMING", content: nil, conversationId: "c2", attachments: [
            ["id": "a1", "fileUrl": "/api/widget/files/a1?exp=1&sig=00", "fileName": "shot.png", "fileType": "IMAGE"],
        ])])))
        let error = await h.engine.upload(.data(png), fileName: "shot.png", mimeType: "image/png")
        XCTAssertNil(error)
        XCTAssertEqual(h.thread.conversationId, "c2", "the file landed in another conversation: follow it")
        XCTAssertEqual(h.thread.uploads.first?.phase, .sent)
        let request = try XCTUnwrap(h.http.requests(.post, "/api/widget/attachments").first)
        XCTAssertEqual(request.timeout, HttpRequest.uploadTimeout(bytes: png.count))
        XCTAssertEqual(request.idleTimeout, 30)
        guard case .multipart(let fields, let file)? = request.body else { return XCTFail("multipart expected") }
        XCTAssertEqual(fields.map(\.name), ["widgetToken", "contactIdentifier", "conversationId"])
        XCTAssertEqual(fields.map(\.value), [Fixtures.widgetToken, Fixtures.bearer, "c1"])
        XCTAssertEqual(file.fieldName, "file")
        XCTAssertEqual(file.mimeType, "image/png")
        await waitUntil { h.pollCount > before }
        await waitUntil { h.thread.uploads.isEmpty }
    }

    func testEachRefusalCodeMapsToItsOwnError() async {
        let cases: [(HttpResult, UploadErrorCode)] = [
            (.refused(400, code: "file_too_large"), .fileTooLarge),
            (.refused(413), .fileTooLarge),
            (.refused(400, code: "file_type_not_allowed"), .fileTypeNotAllowed),
            (.refused(400, code: "file_rejected"), .fileRejected),
            (.refused(503, code: "scan_unavailable"), .scanUnavailable),
            (.refused(503, code: "storage_unavailable"), .storageUnavailable),
            (.refused(429, code: "rate_limited"), .rateLimited),
            (.refused(403, code: "uploads_disabled"), .uploadsDisabled),
            (.refused(409, code: "conversation_closed"), .conversationClosed),
            (.refused(429, code: "new_conversation_limit"), .failed),
            (.refused(404), .failed),
            (.offline, .failed),
        ]
        for (answer, expected) in cases {
            let h = await openThread()
            h.http.on(.post, "/api/widget/attachments", answer)
            let error = await h.engine.upload(.data(png), fileName: "a.png", mimeType: "image/png")
            XCTAssertEqual(error, expected)
            XCTAssertEqual(h.thread.uploads.first?.phase, .failed)
            XCTAssertEqual(h.thread.uploads.first?.error, expected)
            XCTAssertFalse(h.thread.closed, "only a 403 closes the chat")
            h.engine.dismissUpload(id: h.thread.uploads.first?.id ?? "")
            XCTAssertTrue(h.thread.uploads.isEmpty)
        }
    }

    /// A retry named with the earlier id replaces that row in place: no
    /// second bubble, and the row keeps where it sorts in the thread.
    func testARetryUnderTheSameIdReplacesItsRowInPlace() async throws {
        let h = await openThread()
        // No poll answer takes a sent row away during this test.
        h.http.on(.get, "/api/widget/messages", .networkFailure(.cancelled))
        h.http.enqueue(.post, "/api/widget/attachments", .refused(503, code: "storage_unavailable"), .refused(503, code: "storage_unavailable"))
        h.http.on(.post, "/api/widget/attachments", .ok(["messageId": "m9", "conversationId": "c1", "reopened": false]))
        let first = await h.engine.upload(.data(png), fileName: "shot.png", mimeType: "image/png", id: "u1")
        XCTAssertEqual(first, .storageUnavailable)
        let failed = try XCTUnwrap(h.thread.uploads.first)
        XCTAssertEqual(failed.phase, .failed)
        _ = await h.engine.upload(.data(png), fileName: "other.png", mimeType: "image/png", id: "u2")
        XCTAssertEqual(h.thread.uploads.map(\.id), ["u1", "u2"])

        await h.clock.advance(by: 30)
        let retry = await h.engine.upload(.data(png), fileName: "shot.png", mimeType: "image/png", id: "U1")
        XCTAssertNil(retry)
        XCTAssertEqual(h.thread.uploads.map(\.id), ["u1", "u2"], "one row for u1, where it was")
        let replaced = try XCTUnwrap(h.thread.uploads.first)
        XCTAssertEqual(replaced.phase, .sent)
        XCTAssertNil(replaced.error)
        XCTAssertEqual(replaced.messageId, "m9")
        XCTAssertEqual(replaced.startedAt, failed.startedAt, "it does not jump to the end of the thread")
    }

    func testForbiddenClosedClosesTheChatWithoutALine() async {
        let h = await openThread()
        h.http.on(.post, "/api/widget/attachments", .refused(403, code: "conversation_closed"))
        let error = await h.engine.upload(.data(png), fileName: "a.png", mimeType: "image/png")
        XCTAssertEqual(error, .conversationClosed)
        XCTAssertTrue(h.thread.closed)
        XCTAssertTrue(h.thread.uploads.isEmpty)
    }

    func testRefusedBeforeTheNetwork() async {
        let fresh = Harness()
        await fresh.start()
        let notStarted = await fresh.engine.upload(.data(png), fileName: "a.png", mimeType: "image/png")
        XCTAssertEqual(notStarted, .conversationNotStarted)

        let small = await openThread(config: Fixtures.config(["maxUploadBytes": 3]))
        let tooLarge = await small.engine.upload(.data(png), fileName: "a.png", mimeType: "image/png")
        XCTAssertEqual(tooLarge, .fileTooLarge)

        let off = await openThread(config: Fixtures.config(["featureFilePicker": false]))
        let disabled = await off.engine.upload(.data(png), fileName: "a.png", mimeType: "image/png")
        XCTAssertEqual(disabled, .uploadsDisabled)
        XCTAssertEqual(off.http.count(.post, "/api/widget/attachments"), 0)
    }

    func testMultipartBody() async throws {
        let body = try await MultipartBody.build(
            fields: [.init(name: "widgetToken", value: "t")],
            file: MultipartFile(fieldName: "file", fileName: "my \"pic\".png", mimeType: "image/png", source: .data(Data("PNG".utf8))),
            boundary: "B"
        )
        let text = String(decoding: body, as: UTF8.self)
        XCTAssertEqual(text, """
        --B\r
        Content-Disposition: form-data; name="widgetToken"\r
        \r
        t\r
        --B\r
        Content-Disposition: form-data; name="file"; filename="my %22pic%22.png"\r
        Content-Type: image/png\r
        \r
        PNG\r
        --B--\r

        """)
    }

    // MARK: Limits that grow with the file

    func testAnUploadsLimitGrowsWithItsSizeAndEndsOnlyOnSilence() async throws {
        let h = await openThread(config: Fixtures.config(["maxUploadBytes": 10_485_760]))
        h.http.on(.post, "/api/widget/attachments", .ok(["messageId": "m9", "conversationId": "c1"]))
        let fiveMegabytes = Data(repeating: 0xFF, count: 5 * 1_048_576)
        _ = await h.engine.upload(.data(fiveMegabytes), fileName: "scan.pdf", mimeType: "application/pdf")
        let request = try XCTUnwrap(h.http.requests(.post, "/api/widget/attachments").first)
        XCTAssertEqual(request.timeout, 60 + 256, accuracy: 0.01, "about 5 minutes for 5 MB")
        XCTAssertEqual(request.idleTimeout, 30, "30 s without a byte ends the try")
        let json = try XCTUnwrap(h.http.requests(.get, "/api/widget/messages").first)
        XCTAssertEqual(json.timeout, 15, "other requests keep their limits")
        XCTAssertNil(json.idleTimeout)
    }

    func testTheSilenceLimitIsWhatURLSessionWaitsFor() async throws {
        let base = try XCTUnwrap(URL(string: "https://stub.deskwoot.test"))
        let client = URLSessionHttpClient(baseURL: base, userAgent: "test", configuration: StubURLProtocol.configuration())
        StubURLProtocol.answer { _, _ in .init(status: 200, chunks: [Data("{\"messageId\":\"m1\"}".utf8)]) }
        var upload = HttpRequest(
            method: .post, target: .api("/api/widget/attachments"),
            body: .multipart(fields: [], file: MultipartFile(fieldName: "file", fileName: "a.pdf", mimeType: "application/pdf", source: .data(Data([1, 2, 3])))),
            timeout: HttpRequest.uploadTimeout(bytes: 3_000_000)
        )
        upload.idleTimeout = HttpRequest.uploadIdleTimeout
        _ = await client.send(upload)
        _ = await client.send(HttpRequest(method: .get, target: .api("/api/widget/config")))
        let sent = StubURLProtocol.requests.map(\.0)
        XCTAssertEqual(sent.first?.timeoutInterval, 30, "the upload's silence limit")
        XCTAssertEqual(sent.last?.timeoutInterval, 15, "a JSON call's limit")
    }
}
