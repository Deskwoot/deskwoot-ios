#if canImport(UIKit)
import ImageIO
import QuickLook
import XCTest
@testable import Deskwoot

/// A file the visitor opens goes straight to disk under its name and is
/// never kept past its cap, announced or not; every download keeps the
/// deadline rule; a cookieless inbox keeps no picture on disk.
final class FileDownloadTests: XCTestCase {
    private func loader(cap: Int64 = 50 * 1024 * 1024, directory: URL? = nil, deadline: DownloadDeadline = DownloadDeadline()) -> MediaLoader {
        MediaLoader(baseURL: URL(string: "https://deskwoot.test")!, directory: directory, configuration: StubURLProtocol.configuration(), maxFileBytes: cap, deadline: deadline)
    }

    func testAFileGoesToDiskUnderItsName() async throws {
        let part = Data(repeating: 7, count: 300)
        StubURLProtocol.answer { _, _ in .init(status: 200, chunks: [part, part, part]) }
        let file = await loader(cap: 1000).localFile(key: "f-\(UUID().uuidString)", link: "/api/widget/files/f1?sig=1", name: "Invoice.pdf")
        let url = try XCTUnwrap(file)
        XCTAssertEqual(url.lastPathComponent, "Invoice.pdf")
        XCTAssertEqual(try Data(contentsOf: url), part + part + part)
        XCTAssertEqual(StubURLProtocol.requests.first?.0.url?.absoluteString, "https://deskwoot.test/api/widget/files/f1?sig=1")
    }

    func testAFileOverTheCapIsNeverKept() async {
        let part = Data(repeating: 7, count: 600)
        let key = "f-\(UUID().uuidString)"
        let kept = MediaLoader.filesDirectory
            .appendingPathComponent(String(MediaLoader.hash(key)), isDirectory: true)
            .appendingPathComponent("big.pdf")

        StubURLProtocol.answer { _, _ in .init(status: 200, headers: ["Content-Length": "1200"], chunks: [part, part]) }
        let announced = await loader(cap: 1000).localFile(key: key, link: "/f", name: "big.pdf")
        XCTAssertNil(announced, "a length over the cap stops it")

        StubURLProtocol.answer { _, _ in .init(status: 200, chunks: [part, part, part], chunkDelay: 0.05) }
        let arrived = await loader(cap: 1000).localFile(key: key, link: "/f", name: "big.pdf")
        XCTAssertNil(arrived, "bytes over the cap stop it")
        XCTAssertFalse(FileManager.default.fileExists(atPath: kept.path), "no part of it stays")

        StubURLProtocol.answer { _, _ in .init(status: 404, chunks: [Data("{}".utf8)]) }
        let missing = await loader(cap: 1000).localFile(key: key, link: "/f", name: "big.pdf")
        XCTAssertNil(missing)
    }

    // MARK: The deadline of a download

    func testTheDeadlineGrowsWithTheAnnouncedSize() {
        let rule = DownloadDeadline()
        XCTAssertEqual(rule.idle, 30)
        XCTAssertEqual(rule.total(announced: 5 * 1024 * 1024) ?? 0, 60 + 256, accuracy: 0.001, "5 MB: 60 s plus 1 s per 20 KB")
        XCTAssertNil(rule.total(announced: 0), "no size announced: only the idle rule and the cap")
        XCTAssertNil(rule.total(announced: -1))
    }

    /// A trickle past the total limit of its announced size ends the try;
    /// the same trickle without a size goes through; silence past the idle
    /// limit ends it too. Pictures and files keep the same rule.
    func testADownloadEndsAtItsDeadline() async {
        let part = Data(repeating: 7, count: 100)
        let fast = DownloadDeadline(idle: 5, base: 0.25, bytesPerSecond: 1_000_000)
        StubURLProtocol.answer { _, _ in .init(status: 200, headers: ["Content-Length": "400"], chunks: [part, part, part, part], chunkDelay: 0.2) }
        let late = await loader(deadline: fast).localFile(key: "f-\(UUID().uuidString)", link: "/f", name: "a.pdf")
        XCTAssertNil(late, "announced 400 bytes: 0.25 s, the trickle needs 0.8 s")
        let image = await loader(deadline: fast).data(key: "i-\(UUID().uuidString)", link: "/i")
        XCTAssertNil(image, "a picture keeps the same rule")

        StubURLProtocol.answer { _, _ in .init(status: 200, chunks: [part, part, part, part], chunkDelay: 0.2) }
        let unannounced = await loader(deadline: fast).localFile(key: "f-\(UUID().uuidString)", link: "/f", name: "b.pdf")
        XCTAssertNotNil(unannounced, "no size: only the idle rule")

        StubURLProtocol.answer { _, _ in .init(status: 200, chunks: [part, part], chunkDelay: 1.0) }
        let silent = await loader(deadline: DownloadDeadline(idle: 0.3, base: 60, bytesPerSecond: 20_480)).localFile(key: "f-\(UUID().uuidString)", link: "/f", name: "c.pdf")
        XCTAssertNil(silent, "nothing for longer than the idle limit")
    }

    /// The head of the answer counts as received bytes: a server that takes
    /// most of the idle limit for its head, and again from the head to the
    /// first bytes, is not cut off.
    func testTheHeadOfTheAnswerCountsAsReceivedBytes() async {
        let part = Data(repeating: 7, count: 100)
        StubURLProtocol.answer { _, _ in .init(status: 200, chunks: [part], chunkDelay: 0.6, headDelay: 0.6) }
        let rule = DownloadDeadline(idle: 1, base: 60, bytesPerSecond: 20_480)
        let file = await loader(deadline: rule).localFile(key: "f-\(UUID().uuidString)", link: "/f", name: "d.pdf")
        XCTAssertNotNil(file, "0.6 s to the head and 0.6 s on to the body: never 1 s without a byte")
    }

    // MARK: A picture chosen as a file

    /// A JPEG with GPS chosen in Files goes upright and without it; one
    /// without location goes as the file it is.
    func testAPictureChosenAsAFileLosesItsLocation() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dw-pick-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func jpeg(gps: Bool) throws -> Data {
            let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
            let context = try XCTUnwrap(CGContext(data: nil, width: 20, height: 10, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 20, height: 10))
            var properties: [CFString: Any] = [kCGImagePropertyOrientation: 6]
            if gps { properties[kCGImagePropertyGPSDictionary] = [kCGImagePropertyGPSLatitude: 48.1, kCGImagePropertyGPSLatitudeRef: "N"] as [CFString: Any] }
            let out = NSMutableData()
            let destination = try XCTUnwrap(CGImageDestinationCreateWithData(out as CFMutableData, "public.jpeg" as CFString, 1, nil))
            CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), properties as CFDictionary)
            XCTAssertTrue(CGImageDestinationFinalize(destination))
            return out as Data
        }
        let located = folder.appendingPathComponent("IMG_0042.jpg")
        try jpeg(gps: true).write(to: located)
        let picked = AttachmentPicker.preparePictureFile(located, name: "IMG_0042.jpg", mimeType: "image/jpeg")
        guard case .data(let data) = picked.source else { return XCTFail("the picture was redrawn") }
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        XCTAssertNil(properties[kCGImagePropertyGPSDictionary])
        XCTAssertEqual(properties[kCGImagePropertyPixelWidth] as? Int, 10, "turned upright")
        XCTAssertEqual(picked.mimeType, "image/jpeg")

        let plain = folder.appendingPathComponent("IMG_0043.jpg")
        try jpeg(gps: false).write(to: plain)
        let kept = AttachmentPicker.preparePictureFile(plain, name: "IMG_0043.jpg", mimeType: "image/jpeg")
        guard case .fileURL(let url) = kept.source else { return XCTFail("as the file it is") }
        XCTAssertEqual(url, plain)
    }

    // MARK: Nothing durable in a cookieless inbox

    func testACookielessInboxKeepsNoPictureOnDisk() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dw-media-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let picture = Data(repeating: 9, count: 64)
        StubURLProtocol.answer { _, _ in .init(status: 200, chunks: [picture]) }
        let media = loader(directory: folder)
        media.diskEnabled = false
        let loaded = await media.data(key: "a1", link: "/a1")
        XCTAssertEqual(loaded, picture)
        MediaLoader.diskQueue.sync {}
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.count ?? 0, 0, "nothing written")

        media.diskEnabled = true
        _ = await media.data(key: "a2", link: "/a2")
        MediaLoader.diskQueue.sync {}
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.count ?? 0, 1, "kept outside cookieless mode")
    }

    /// A picture still loading when the visitor ends writes nothing after
    /// the wipe: the generation is checked on the disk queue.
    func testAPictureStillLoadingAtAWipeWritesNothing() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dw-media-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let part = Data(repeating: 5, count: 64)
        StubURLProtocol.answer { _, _ in .init(status: 200, chunks: [part, part], chunkDelay: 0.2) }
        let media = loader(directory: folder)
        let loading = Task { await media.data(key: "anna-1", link: "/anna-1") }
        try await Task.sleep(nanoseconds: 100_000_000)
        media.purge()
        let loaded = await loading.value
        XCTAssertNil(loaded, "the previous visitor's bytes are dropped")
        MediaLoader.diskQueue.sync {}
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.count ?? 0, 0, "nothing on disk")
    }

    /// A file still loading when the visitor ends leaves nothing on disk,
    /// not even its folder.
    func testAFileStillLoadingAtAWipeLeavesNothing() async throws {
        let part = Data(repeating: 5, count: 64)
        StubURLProtocol.answer { _, _ in .init(status: 200, chunks: [part, part], chunkDelay: 0.2) }
        let media = loader()
        let key = "f-\(UUID().uuidString)"
        let loading = Task { await media.localFile(key: key, link: "/f", name: "Anna invoice.pdf") }
        try await Task.sleep(nanoseconds: 100_000_000)
        media.purge()
        let file = await loading.value
        XCTAssertNil(file, "the previous visitor's file is dropped")
        MediaLoader.diskQueue.sync {}
        let folder = MediaLoader.filesDirectory.appendingPathComponent(String(MediaLoader.hash(key)), isDirectory: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path), "nothing of it on disk")
    }

    // MARK: Pictures the visitor receives

    /// A 40 x 40 JPEG whose stored quadrants are red (top left), green (top
    /// right), blue (bottom left) and white, with an EXIF orientation.
    private func quadrants(orientation: Int) throws -> Data {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: 40, height: 40, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        // Core Graphics counts y from the bottom: the top row is y = 20.
        for (rect, color) in [
            (CGRect(x: 0, y: 20, width: 20, height: 20), CGColor(red: 1, green: 0, blue: 0, alpha: 1)),
            (CGRect(x: 20, y: 20, width: 20, height: 20), CGColor(red: 0, green: 1, blue: 0, alpha: 1)),
            (CGRect(x: 0, y: 0, width: 20, height: 20), CGColor(red: 0, green: 0, blue: 1, alpha: 1)),
            (CGRect(x: 20, y: 0, width: 20, height: 20), CGColor(red: 1, green: 1, blue: 1, alpha: 1)),
        ] {
            context.setFillColor(color)
            context.fill(rect)
        }
        let out = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(out as CFMutableData, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), [kCGImagePropertyOrientation: orientation] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return out as Data
    }

    /// The color at a pixel of a decoded image, by its strongest channels.
    private func color(_ image: CGImage, x: Int, y: Int) throws -> String {
        var pixel = [UInt8](repeating: 0, count: 4)
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.draw(image, in: CGRect(x: -CGFloat(x), y: -CGFloat(image.height - 1 - y), width: CGFloat(image.width), height: CGFloat(image.height)))
        switch (pixel[0] > 128, pixel[1] > 128, pixel[2] > 128) {
        case (true, true, true): return "white"
        case (true, false, false): return "red"
        case (false, true, false): return "green"
        case (false, false, true): return "blue"
        default: return "unclear \(pixel)"
        }
    }

    /// A picture the visitor receives shows upright in each of the 8 EXIF
    /// orientations, the mirrored ones included.
    func testAReceivedPictureShowsUprightInEveryOrientation() throws {
        // What the top left and top right show once each orientation is applied.
        let upright: [Int: (String, String)] = [
            1: ("red", "green"), 2: ("green", "red"), 3: ("white", "blue"), 4: ("blue", "white"),
            5: ("red", "blue"), 6: ("blue", "red"), 7: ("white", "green"), 8: ("green", "white"),
        ]
        for orientation in 1...8 {
            let shown = try XCTUnwrap(MediaLoader.downsample(try quadrants(orientation: orientation), maxPixel: 600)?.cgImage)
            let expected = try XCTUnwrap(upright[orientation])
            XCTAssertEqual(try color(shown, x: 5, y: 5), expected.0, "orientation \(orientation), top left")
            XCTAssertEqual(try color(shown, x: 34, y: 5), expected.1, "orientation \(orientation), top right")
        }
    }

    /// Quick Look's named copy goes when its screen closes and at the next
    /// start.
    func testANamedCopyGoesWhenItsScreenCloses() async throws {
        StubURLProtocol.answer { _, _ in .init(status: 200, chunks: [Data("invoice".utf8)]) }
        let downloaded = await loader().localFile(key: "f-\(UUID().uuidString)", link: "/f", name: "Invoice.pdf")
        let file = try XCTUnwrap(downloaded)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        FilePreviewSource(url: file).previewControllerDidDismiss(QLPreviewController())
        MediaLoader.diskQueue.sync {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.deletingLastPathComponent().path))

        let second = await loader().localFile(key: "f-\(UUID().uuidString)", link: "/f", name: "Invoice.pdf")
        let again = try XCTUnwrap(second)
        MediaLoader.removeFileCopies()
        MediaLoader.diskQueue.sync {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: again.path), "the next start deletes what is left")
    }
}
#endif
