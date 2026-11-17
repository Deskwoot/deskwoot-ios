import CoreGraphics
import Foundation

/// The web messenger's icons (`native-design/icons/*.svg`, a 24 x 24 grid,
/// `currentColor`), as path data drawn natively: they tint with the theme
/// and stay sharp at every size. Lines, polylines, circles and rounded
/// rectangles are written as the equivalent path data.
enum Icon: String, CaseIterable, Sendable {
    case arrowRight, arrowUpRight, book, cardReplySend, chat, check, chevronDown, chevronLeft, chevronRight, clock, close
    case doc, emoji, external, file, folder, fynnMark, launcherClose, launcherLogo, paperclip, pencil
    case person, reply, robot, search, send, thumbsDown, thumbsUp

    /// How one icon is drawn.
    struct Glyph: Sendable {
        /// The width in the file; the UI may pass another (design 5.1).
        let strokeWidth: CGFloat
        /// Path data drawn as lines.
        let strokes: [String]
        /// Path data filled (even odd).
        let fills: [String]
        let roundCaps: Bool
        let roundJoins: Bool
        /// Chevrons and the arrow point the other way in right to left (design 3.6).
        let mirrorsInRightToLeft: Bool

        init(stroke: CGFloat = 0, strokes: [String] = [], fills: [String] = [], roundCaps: Bool = true, roundJoins: Bool = true, mirrors: Bool = false) {
            strokeWidth = stroke
            self.strokes = strokes
            self.fills = fills
            self.roundCaps = roundCaps
            self.roundJoins = roundJoins
            mirrorsInRightToLeft = mirrors
        }
    }

    var glyph: Glyph {
        switch self {
        case .arrowRight: return Glyph(stroke: 2, strokes: ["M5 12h14", "M13 6l6 6-6 6"], mirrors: true)
        // "Open in the help center ↗": the arrow drawn, not a character added in code.
        case .arrowUpRight: return Glyph(stroke: 2, strokes: ["M7 17 17 7", "M8 7h9v9"])
        case .book: return Glyph(stroke: 1.8, strokes: ["M4 5.5A2.5 2.5 0 0 1 6.5 3H20v15H6.5A2.5 2.5 0 0 0 4 20.5z", "M4 20.5A2.5 2.5 0 0 1 6.5 18H20v3H6.5A2.5 2.5 0 0 1 4 20.5"])
        case .cardReplySend: return Glyph(stroke: 2.4, strokes: [Self.line(12, 19, 12, 5), Self.polyline([6, 11, 12, 5, 18, 11])])
        case .chat: return Glyph(stroke: 1.8, strokes: ["M20 12a8 8 0 0 1-11.7 7.1L4 20l.9-4.3A8 8 0 1 1 20 12z"])
        case .check: return Glyph(stroke: 2, strokes: [Self.polyline([20, 6, 9, 17, 4, 12])])
        case .chevronDown: return Glyph(stroke: 1.8, strokes: [Self.polyline([6, 9, 12, 15, 18, 9])])
        case .chevronLeft: return Glyph(stroke: 2, strokes: [Self.polyline([15, 18, 9, 12, 15, 6])], mirrors: true)
        case .chevronRight: return Glyph(stroke: 1.8, strokes: [Self.polyline([9, 18, 15, 12, 9, 6])], mirrors: true)
        case .clock: return Glyph(stroke: 1.8, strokes: [Self.circle(12, 12, 9), "M12 7v5l3 2"])
        case .close: return Glyph(stroke: 1.8, strokes: [Self.line(18, 6, 6, 18), Self.line(6, 6, 18, 18)])
        case .doc: return Glyph(stroke: 1.8, strokes: ["M14 3H7a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2V8z", "M14 3v5h5", "M9 13h6M9 17h4"])
        case .emoji: return Glyph(stroke: 2, strokes: [Self.circle(12, 12, 10), "M8 14s1.5 2 4 2 4-2 4-2", Self.line(9, 9, 9.01, 9), Self.line(15, 9, 15.01, 9)])
        case .external: return Glyph(stroke: 1.8, strokes: ["M14 4h6v6", "M20 4l-9 9", "M19 14v5a1 1 0 0 1-1 1H5a1 1 0 0 1-1-1V6a1 1 0 0 1 1-1h5"])
        case .file: return Glyph(stroke: 2, strokes: ["M14 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V8z", Self.polyline([14, 2, 14, 8, 20, 8])], roundCaps: false, roundJoins: false)
        case .folder: return Glyph(stroke: 1.8, strokes: ["M3 7a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z"])
        case .fynnMark: return Glyph(fills: ["M7.68 3H16.32A4.68 4.68 0 0 1 21 7.68V16.32A4.68 4.68 0 0 1 16.32 21H3V7.68A4.68 4.68 0 0 1 7.68 3ZM11.1 7.68A0.9 0.9 0 0 1 12.9 7.68A3.42 3.42 0 0 0 16.32 11.1A0.9 0.9 0 0 1 16.32 12.9A3.42 3.42 0 0 0 12.9 16.32A0.9 0.9 0 0 1 11.1 16.32A3.42 3.42 0 0 0 7.68 12.9A0.9 0.9 0 0 1 7.68 11.1A3.42 3.42 0 0 0 11.1 7.68Z"])
        case .launcherClose: return Glyph(stroke: 2.4, strokes: ["M6 9.5l6 6 6-6"])
        case .launcherLogo: return Glyph(fills: [
            "M6.683 0.923H17.317A5.76 5.76 0 0 1 23.077 6.683V17.317A5.76 5.76 0 0 1 17.317 23.077H0.923V6.683A5.76 5.76 0 0 1 6.683 0.923ZM5.538 8.869A2.769 2.769 0 0 1 11.077 8.869V13.931A2.769 2.769 0 0 1 5.538 13.931ZM12.923 8.869A2.769 2.769 0 0 1 18.462 8.869V13.931A2.769 2.769 0 0 1 12.923 13.931Z",
            "M7.385 8.835A1.385 1.385 0 0 1 10.154 8.835V10.865A1.385 1.385 0 0 1 7.385 10.865ZM14.769 8.835A1.385 1.385 0 0 1 17.538 8.835V10.865A1.385 1.385 0 0 1 14.769 10.865Z",
        ])
        case .paperclip: return Glyph(stroke: 2, strokes: ["M21.44 11.05l-9.19 9.19a6 6 0 0 1-8.49-8.49l9.19-9.19a4 4 0 0 1 5.66 5.66l-9.2 9.19a2 2 0 0 1-2.83-2.83l8.49-8.48"])
        case .pencil: return Glyph(stroke: 1.8, strokes: ["M12 20h9", "M16.5 3.5a2.12 2.12 0 0 1 3 3L7 19l-4 1 1-4z"])
        case .person: return Glyph(stroke: 1.8, strokes: [Self.circle(12, 8, 4), "M4 21a8 8 0 0 1 16 0"])
        case .reply: return Glyph(stroke: 2, strokes: [Self.polyline([9, 14, 4, 9, 9, 4]), "M20 20v-7a4 4 0 0 0-4-4H4"])
        case .robot: return Glyph(
            stroke: 2,
            strokes: ["M12 7V4", Self.rect(4.5, 7, 15, 11, 3.2), "M9.5 15.4h5"],
            fills: [Self.circle(12, 3, 1.1), Self.circle(9.2, 12.2, 1.15), Self.circle(14.8, 12.2, 1.15)]
        )
        case .search: return Glyph(stroke: 1.8, strokes: [Self.circle(11, 11, 7), "m20 20-3.6-3.6"])
        case .send: return Glyph(stroke: 2.2, strokes: ["M12 19V5", "M5.5 11.5 12 5l6.5 6.5"])
        case .thumbsDown: return Glyph(stroke: 1.8, strokes: ["M17 14V3", "M9 18.1 10 14H4.2a2 2 0 0 1-2-2.3l1.4-7A2 2 0 0 1 5.6 3H17v11l-4.4 7.3A1.9 1.9 0 0 1 9 19.4z"])
        case .thumbsUp: return Glyph(stroke: 1.8, strokes: ["M7 10v11", "M15 5.9 14 10h5.8a2 2 0 0 1 2 2.3l-1.4 7A2 2 0 0 1 18.4 21H7V10l4.4-7.3A1.9 1.9 0 0 1 15 4.6z"])
        }
    }

    /// The stroked and the filled outline in the 24 x 24 space.
    var paths: (stroke: CGPath?, fill: CGPath?) {
        IconPathCache.shared.paths(for: self)
    }

    // MARK: - Shapes as path data

    static func line(_ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat) -> String {
        "M\(x1) \(y1)L\(x2) \(y2)"
    }

    static func polyline(_ values: [CGFloat]) -> String {
        var out = ""
        var index = 0
        while index + 1 < values.count {
            out += (index == 0 ? "M" : "L") + "\(values[index]) \(values[index + 1])"
            index += 2
        }
        return out
    }

    static func circle(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat) -> String {
        "M\(cx - r) \(cy)a\(r) \(r) 0 1 0 \(2 * r) 0a\(r) \(r) 0 1 0 \(-2 * r) 0z"
    }

    static func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> String {
        "M\(x + r) \(y)H\(x + w - r)A\(r) \(r) 0 0 1 \(x + w) \(y + r)V\(y + h - r)A\(r) \(r) 0 0 1 \(x + w - r) \(y + h)H\(x + r)A\(r) \(r) 0 0 1 \(x) \(y + h - r)V\(y + r)A\(r) \(r) 0 0 1 \(x + r) \(y)z"
    }
}

/// Every icon's outline is parsed once per process.
private final class IconPathCache: @unchecked Sendable {
    static let shared = IconPathCache()
    private let lock = NSLock()
    private var cache: [Icon: (CGPath?, CGPath?)] = [:]

    func paths(for icon: Icon) -> (stroke: CGPath?, fill: CGPath?) {
        lock.lock()
        defer { lock.unlock() }
        if let hit = cache[icon] { return hit }
        let glyph = icon.glyph
        func build(_ list: [String]) -> CGPath? {
            guard !list.isEmpty else { return nil }
            let path = CGMutablePath()
            for data in list {
                if let commands = try? SVGPath.parse(data) { path.addPath(SVGPath.cgPath(commands)) }
            }
            return path
        }
        let entry = (build(glyph.strokes), build(glyph.fills))
        cache[icon] = entry
        return entry
    }
}
