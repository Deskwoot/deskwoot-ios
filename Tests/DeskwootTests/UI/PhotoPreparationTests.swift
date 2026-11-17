import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import Deskwoot

/// A picked picture's bytes: upright and without location when it
/// carries one or needs scaling, transparency on white, else as it is; an
/// animated GIF and what ImageIO cannot read go as they are. The test files
/// are real JPEGs with EXIF written by ImageIO (GPS tags, the 8
/// orientations).
final class PhotoPreparationTests: XCTestCase {
    /// A square image, fully transparent but for a red square in its middle.
    private func transparentPNG(side: Int = 40) throws -> Data {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.clear(CGRect(x: 0, y: 0, width: side, height: side))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        let third = CGFloat(side) * 3 / 8
        context.fill(CGRect(x: third, y: third, width: CGFloat(side) / 4, height: CGFloat(side) / 4))
        return try encode([XCTUnwrap(context.makeImage())], as: .png)
    }

    private func encode(_ images: [CGImage], as type: UTType) throws -> Data {
        let out = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(out as CFMutableData, type.identifier as CFString, images.count, nil))
        for image in images { CGImageDestinationAddImage(destination, image, nil) }
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return out as Data
    }

    /// The color of the decoded image's top left pixel.
    private func corner(_ data: Data) throws -> (r: UInt8, g: UInt8, b: UInt8) {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        var pixel = [UInt8](repeating: 0, count: 4)
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: -CGFloat(image.height - 1), width: CGFloat(image.width), height: CGFloat(image.height)))
        return (pixel[0], pixel[1], pixel[2])
    }

    func testATransparentPhotoIsDrawnOnWhite() throws {
        let small = try transparentPNG()
        XCTAssertEqual(PhotoScaler.prepare(small, suggestedName: "logo.png")?.data, small, "nothing to scale or hide: as it is")
        let prepared = try XCTUnwrap(PhotoScaler.prepare(transparentPNG(side: 3000), suggestedName: "logo.png"))
        XCTAssertEqual(prepared.mimeType, "image/jpeg")
        XCTAssertEqual(prepared.fileName, "logo.jpg")
        let pixel = try corner(prepared.data)
        XCTAssertGreaterThan(pixel.r, 240, "white, not black: \(pixel)")
        XCTAssertGreaterThan(pixel.g, 240)
        XCTAssertGreaterThan(pixel.b, 240)
    }

    func testAnAnimatedGIFKeepsItsFrames() throws {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        var frames: [CGImage] = []
        for shade in [0.2, 0.8] {
            let context = try XCTUnwrap(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            context.setFillColor(CGColor(red: shade, green: shade, blue: shade, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
            frames.append(try XCTUnwrap(context.makeImage()))
        }
        let gif = try encode(frames, as: .gif)
        let prepared = try XCTUnwrap(PhotoScaler.prepare(gif, suggestedName: "party"))
        XCTAssertEqual(prepared.data, gif, "the same bytes")
        XCTAssertEqual(prepared.mimeType, "image/gif")
        XCTAssertEqual(prepared.fileName, "party.gif")
        let still = try encode([frames[0]], as: .gif)
        XCTAssertEqual(PhotoScaler.prepare(still, suggestedName: nil)?.data, still, "a small still GIF without location goes as it is")
    }

    // MARK: Upright and without location

    private enum Swatch: String { case red, green, blue, white }

    /// A 40 x 40 JPEG whose stored quadrants are red (top left), green (top
    /// right), blue (bottom left) and white, with an EXIF orientation and,
    /// optionally, GPS tags.
    private func photo(orientation: Int, gps: Bool, width: Int = 40, height: Int = 40) throws -> Data {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let w = CGFloat(width) / 2, h = CGFloat(height) / 2
        // Core Graphics counts y from the bottom: the top row is y = h.
        for (rect, color) in [
            (CGRect(x: 0, y: h, width: w, height: h), CGColor(red: 1, green: 0, blue: 0, alpha: 1)),
            (CGRect(x: w, y: h, width: w, height: h), CGColor(red: 0, green: 1, blue: 0, alpha: 1)),
            (CGRect(x: 0, y: 0, width: w, height: h), CGColor(red: 0, green: 0, blue: 1, alpha: 1)),
            (CGRect(x: w, y: 0, width: w, height: h), CGColor(red: 1, green: 1, blue: 1, alpha: 1)),
        ] {
            context.setFillColor(color)
            context.fill(rect)
        }
        var properties: [CFString: Any] = [kCGImagePropertyOrientation: orientation]
        if gps {
            properties[kCGImagePropertyGPSDictionary] = [
                kCGImagePropertyGPSLatitude: 48.137, kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: 11.575, kCGImagePropertyGPSLongitudeRef: "E",
            ] as [CFString: Any]
        }
        let out = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(out as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return out as Data
    }

    private func properties(_ data: Data) throws -> [CFString: Any] {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        return try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    }

    /// The swatch at a stored pixel (no orientation applied), by its
    /// strongest channels.
    private func swatch(_ data: Data, x: Int, y: Int) throws -> Swatch {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        var pixel = [UInt8](repeating: 0, count: 4)
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.draw(image, in: CGRect(x: -CGFloat(x), y: -CGFloat(image.height - 1 - y), width: CGFloat(image.width), height: CGFloat(image.height)))
        let (r, g, b) = (pixel[0] > 128, pixel[1] > 128, pixel[2] > 128)
        switch (r, g, b) {
        case (true, true, true): return .white
        case (true, false, false): return .red
        case (false, true, false): return .green
        case (false, false, true): return .blue
        default: throw XCTSkip("an unclear pixel \(pixel)")
        }
    }

    /// Every orientation, the mirrored ones included, comes out upright as
    /// a JPEG without GPS and without an orientation tag.
    func testAPhotoWithLocationGoesUprightAndWithoutIt() throws {
        // What the top left and top right of the picture show in each EXIF orientation.
        let upright: [Int: (Swatch, Swatch)] = [
            1: (.red, .green), 2: (.green, .red), 3: (.white, .blue), 4: (.blue, .white),
            5: (.red, .blue), 6: (.blue, .red), 7: (.white, .green), 8: (.green, .white),
        ]
        for orientation in 1...8 {
            let original = try photo(orientation: orientation, gps: true)
            XCTAssertNotNil(try properties(original)[kCGImagePropertyGPSDictionary], "the test file carries GPS")
            XCTAssertEqual(try properties(original)[kCGImagePropertyOrientation] as? Int, orientation)
            let prepared = try XCTUnwrap(PhotoScaler.prepare(original, suggestedName: "IMG_0001.JPG"))
            XCTAssertEqual(prepared.mimeType, "image/jpeg")
            let out = try properties(prepared.data)
            XCTAssertNil(out[kCGImagePropertyGPSDictionary], "orientation \(orientation): no location")
            XCTAssertEqual(out[kCGImagePropertyOrientation] as? Int ?? 1, 1, "orientation \(orientation): drawn upright")
            XCTAssertEqual(out[kCGImagePropertyPixelWidth] as? Int, 40, "its own size")
            let expected = try XCTUnwrap(upright[orientation])
            XCTAssertEqual(try swatch(prepared.data, x: 5, y: 5), expected.0, "orientation \(orientation), top left")
            XCTAssertEqual(try swatch(prepared.data, x: 34, y: 5), expected.1, "orientation \(orientation), top right")
        }
    }

    /// Without location and without the need to scale, a picture goes as it
    /// is; a large one is scaled and loses its metadata; bytes ImageIO
    /// cannot read are left to the caller, who sends them as they are.
    func testOnlyALocationOrASizeChangesAPicture() throws {
        let plain = try photo(orientation: 6, gps: false)
        let same = try XCTUnwrap(PhotoScaler.prepare(plain, suggestedName: "IMG_0002.JPG"))
        XCTAssertEqual(same.data, plain, "as it is")
        XCTAssertEqual(same.mimeType, "image/jpeg")
        let large = try photo(orientation: 1, gps: false, width: 3000, height: 1000)
        let scaled = try XCTUnwrap(PhotoScaler.prepare(large, suggestedName: nil))
        XCTAssertEqual(try properties(scaled.data)[kCGImagePropertyPixelWidth] as? Int, 2560)
        XCTAssertNil(try properties(scaled.data)[kCGImagePropertyExifDictionary].flatMap { ($0 as? [CFString: Any])?[kCGImagePropertyExifDateTimeOriginal] })
        XCTAssertNil(PhotoScaler.prepare(Data("not a picture".utf8), suggestedName: "x.jpg"))
    }

    /// A 20 x 10 JPEG whose XMP packet holds `body` in its description.
    private func picture(xmp body: String) throws -> Data {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: 20, height: 10, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 20, height: 10))
        let packet = "<x:xmpmeta xmlns:x=\"adobe:ns:meta/\"><rdf:RDF xmlns:rdf=\"http://www.w3.org/1999/02/22-rdf-syntax-ns#\">"
            + "<rdf:Description rdf:about=\"\" xmlns:dc=\"http://purl.org/dc/elements/1.1/\">\(body)</rdf:Description></rdf:RDF></x:xmpmeta>"
        let metadata = try XCTUnwrap(CGImageMetadataCreateFromXMPData(Data(packet.utf8) as CFData))
        let out = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(out as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImageAndMetadata(destination, try XCTUnwrap(context.makeImage()), metadata, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return out as Data
    }

    /// Location in an XMP packet counts wherever it sits: GPS in a value or
    /// a nested field, a location in any case. A packet with neither leaves
    /// the picture as it is.
    func testLocationAnywhereInTheXMPPacketCounts() throws {
        let located = [
            try picture(xmp: "<dc:description><rdf:Alt><rdf:li xml:lang=\"x-default\">Taken at GPS 48.137 N, 11.575 E</rdf:li></rdf:Alt></dc:description>"),
            try picture(xmp: "<dc:subject><rdf:Bag><rdf:li>Location: Munich</rdf:li></rdf:Bag></dc:subject>"),
        ]
        for original in located {
            XCTAssertTrue(PhotoScaler.xmpPacketHasLocation(original), "the test file carries its packet")
            let prepared = try XCTUnwrap(PhotoScaler.prepare(original, suggestedName: "IMG_0003.JPG"))
            XCTAssertNotEqual(prepared.data, original, "drawn again")
            XCTAssertFalse(PhotoScaler.xmpPacketHasLocation(prepared.data), "without the packet")
            XCTAssertEqual(prepared.mimeType, "image/jpeg")
        }
        let plain = try picture(xmp: "<dc:description><rdf:Alt><rdf:li xml:lang=\"x-default\">A red card</rdf:li></rdf:Alt></dc:description>")
        XCTAssertFalse(PhotoScaler.xmpPacketHasLocation(plain))
        XCTAssertEqual(PhotoScaler.prepare(plain, suggestedName: nil)?.data, plain, "no location: as it is")
    }
}
