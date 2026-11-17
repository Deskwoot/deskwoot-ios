import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A picture the SDK uploads is upright and carries no location. One
/// that needs scaling (over 2560 px on its long side: a 24 to 48 MP shot
/// would exceed the inbox's 5 MB limit) or carries location metadata goes
/// out as an upright JPEG at quality 0.85 without any metadata: scaled, or
/// at its own size. Transparency is drawn on white, never on black. Any
/// other picture, an animated GIF and anything ImageIO cannot decode go as
/// they are. The same holds for the photo library, the camera and a
/// picture chosen as a file. Runs off the main thread (callers use a
/// detached task or the picker's own queue).
enum PhotoScaler {
    static let maxPixel: CGFloat = 2560
    static let quality: CGFloat = 0.85

    /// What a picked photo goes out as.
    struct Prepared: Equatable {
        let data: Data
        let mimeType: String
        let fileName: String
    }

    /// What a picture goes out as; nil when ImageIO cannot decode it (the
    /// caller then sends it as it is).
    static func prepare(_ data: Data, suggestedName: String?) -> Prepared? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0,
              let type = CGImageSourceGetType(source) as String?,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue
        else { return nil }
        let utType = UTType(type)
        if type == UTType.gif.identifier, CGImageSourceGetCount(source) > 1 {
            return Prepared(data: data, mimeType: "image/gif", fileName: fileName(suggestedName, extension: "gif"))
        }
        let long = CGFloat(max(width, height))
        let needsScaling = long > maxPixel
        guard needsScaling || hasLocation(source, properties: properties, data: data) else {
            // Nothing to scale and nothing to hide: the picture as it is.
            let mime = utType?.preferredMIMEType ?? "application/octet-stream"
            let ext = utType?.preferredFilenameExtension ?? "jpg"
            return Prepared(data: data, mimeType: mime, fileName: fileName(suggestedName, extension: ext))
        }
        return jpeg(from: data, maxPixel: min(long, maxPixel)).map { Prepared(data: $0, mimeType: "image/jpeg", fileName: fileName(suggestedName)) }
    }

    /// Location metadata: any EXIF GPS tag, GPS or location tags in the XMP
    /// ImageIO reads, or GPS or location data anywhere in an XMP packet near
    /// the start of the file.
    static func hasLocation(_ source: CGImageSource, properties: [CFString: Any], data: Data) -> Bool {
        if let gps = properties[kCGImagePropertyGPSDictionary] as? [CFString: Any], !gps.isEmpty { return true }
        if xmpPacketHasLocation(data) { return true }
        guard let metadata = CGImageSourceCopyMetadataAtIndex(source, 0, nil),
              let tags = CGImageMetadataCopyTags(metadata) as? [CGImageMetadataTag]
        else { return false }
        return tags.contains { tag in
            let name = (CGImageMetadataTagCopyName(tag) as String?) ?? ""
            return name.hasPrefix("GPS") || name.lowercased().contains("location")
        }
    }

    /// How far into a file the XMP packet is looked for: a JPEG keeps it in
    /// its first segments.
    static let xmpScanBytes = 512 * 1024

    /// The XMP packet in the first 512 KB names a place: "GPS" anywhere in
    /// it (a tag, a nested field or a value), or "location" in any case.
    static func xmpPacketHasLocation(_ data: Data) -> Bool {
        let head = data.prefix(xmpScanBytes)
        guard let start = head.range(of: Data("<x:xmpmeta".utf8)) else { return false }
        let end = head.range(of: Data("</x:xmpmeta>".utf8), in: start.upperBound..<head.endIndex)?.lowerBound ?? head.endIndex
        let packet = String(decoding: head[start.lowerBound..<end], as: UTF8.self)
        return packet.contains("GPS") || packet.range(of: "location", options: .caseInsensitive) != nil
    }

    /// A GIF with more than one frame.
    static func isAnimatedGIF(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let type = CGImageSourceGetType(source) as String?, type == UTType.gif.identifier
        else { return false }
        return CGImageSourceGetCount(source) > 1
    }

    /// The photo's bytes (any format ImageIO reads, its orientation applied,
    /// mirrored ones included) as a JPEG of at most `maxPixel` on the long
    /// side, without metadata; nil when the bytes are no image.
    static func jpeg(from data: Data, maxPixel: CGFloat = maxPixel) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceShouldCacheImmediately: true,
                  kCGImageSourceThumbnailMaxPixelSize: maxPixel,
              ] as CFDictionary)
        else { return nil }
        return jpeg(image)
    }

    /// An image already decoded (the camera's, drawn upright) as JPEG. A
    /// JPEG has no transparency: transparent parts become white.
    static func jpeg(_ image: CGImage) -> Data? {
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, onWhite(image) ?? image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return out as Data
    }

    /// The size an image of `size` gets: at most `maxPixel` on its long side.
    static func scaled(_ size: CGSize, maxPixel: CGFloat = maxPixel) -> CGSize {
        let long = max(size.width, size.height)
        guard long > maxPixel, long > 0 else { return size }
        let factor = maxPixel / long
        return CGSize(width: (size.width * factor).rounded(), height: (size.height * factor).rounded())
    }

    /// An image with an alpha channel drawn on white; nil for an opaque one.
    static func onWhite(_ image: CGImage) -> CGImage? {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return nil
        default: break
        }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              )
        else { return nil }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(rect)
        context.draw(image, in: rect)
        return context.makeImage()
    }

    /// "IMG_0042" becomes "IMG_0042.jpg"; no name: "photo.jpg".
    static func fileName(_ suggested: String?, extension pathExtension: String = "jpg") -> String {
        let base = (suggested ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let stem = base.isEmpty ? "photo" : (base as NSString).deletingPathExtension
        return (stem.isEmpty ? "photo" : stem) + "." + pathExtension
    }
}
