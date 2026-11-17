import CoreGraphics
import Foundation

/// SVG path data (`d`) to absolute drawing commands and a `CGPath`, so the
/// web's icons draw sharp at any size without an asset catalog. Supports
/// every path command (M L H V C S Q T A Z, absolute and relative), implicit
/// repeats, compact numbers (`.5`, `-6-6`, `1e-3`) and compact arc flags.
/// Arcs become cubic curves.
enum SVGPath {
    enum Command: Equatable {
        case move(CGPoint)
        case line(CGPoint)
        case cubic(CGPoint, CGPoint, CGPoint)
        case quad(CGPoint, CGPoint)
        case close
    }

    enum ParseError: Error, Equatable {
        case unexpected(Character, at: Int)
        case missingNumber(at: Int)
    }

    /// The absolute commands of a path. Throws on malformed data.
    static func parse(_ data: String) throws -> [Command] {
        var scanner = Scanner(Array(data))
        var out: [Command] = []
        var current = CGPoint.zero
        var start = CGPoint.zero
        var lastControl: CGPoint?
        var lastQuad: CGPoint?
        var command: Character?

        while true {
            scanner.skipSeparators()
            guard let next = scanner.peek else { break }
            if next.isLetter {
                command = next
                scanner.advance()
            } else if command == nil {
                throw ParseError.unexpected(next, at: scanner.index)
            }
            guard let cmd = command else { break }
            let relative = cmd.isLowercase
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                relative ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
            }

            switch cmd.uppercased() {
            case "M":
                let p = point(try scanner.number(), try scanner.number())
                out.append(.move(p))
                current = p
                start = p
                lastControl = nil
                lastQuad = nil
                // Further pairs after a move are lines (SVG 1.1, 8.3.2).
                command = relative ? "l" : "L"
            case "L":
                let p = point(try scanner.number(), try scanner.number())
                out.append(.line(p))
                current = p
                lastControl = nil
                lastQuad = nil
            case "H":
                let x = try scanner.number()
                let p = CGPoint(x: relative ? current.x + x : x, y: current.y)
                out.append(.line(p))
                current = p
                lastControl = nil
                lastQuad = nil
            case "V":
                let y = try scanner.number()
                let p = CGPoint(x: current.x, y: relative ? current.y + y : y)
                out.append(.line(p))
                current = p
                lastControl = nil
                lastQuad = nil
            case "C":
                let c1 = point(try scanner.number(), try scanner.number())
                let c2 = point(try scanner.number(), try scanner.number())
                let p = point(try scanner.number(), try scanner.number())
                out.append(.cubic(c1, c2, p))
                lastControl = c2
                lastQuad = nil
                current = p
            case "S":
                let c1 = lastControl.map { CGPoint(x: 2 * current.x - $0.x, y: 2 * current.y - $0.y) } ?? current
                let c2 = point(try scanner.number(), try scanner.number())
                let p = point(try scanner.number(), try scanner.number())
                out.append(.cubic(c1, c2, p))
                lastControl = c2
                lastQuad = nil
                current = p
            case "Q":
                let c = point(try scanner.number(), try scanner.number())
                let p = point(try scanner.number(), try scanner.number())
                out.append(.quad(c, p))
                lastQuad = c
                lastControl = nil
                current = p
            case "T":
                let c = lastQuad.map { CGPoint(x: 2 * current.x - $0.x, y: 2 * current.y - $0.y) } ?? current
                let p = point(try scanner.number(), try scanner.number())
                out.append(.quad(c, p))
                lastQuad = c
                lastControl = nil
                current = p
            case "A":
                let rx = try scanner.number()
                let ry = try scanner.number()
                let rotation = try scanner.number()
                let large = try scanner.flag()
                let sweep = try scanner.flag()
                let p = point(try scanner.number(), try scanner.number())
                out.append(contentsOf: arc(from: current, to: p, rx: rx, ry: ry, rotation: rotation, large: large, sweep: sweep))
                current = p
                lastControl = nil
                lastQuad = nil
            case "Z":
                out.append(.close)
                current = start
                lastControl = nil
                lastQuad = nil
                command = nil
            default:
                throw ParseError.unexpected(cmd, at: scanner.index)
            }
        }
        return out
    }

    /// The commands as a `CGPath` in the 24 x 24 icon space.
    static func cgPath(_ commands: [Command]) -> CGPath {
        let path = CGMutablePath()
        for command in commands {
            switch command {
            case .move(let p): path.move(to: p)
            case .line(let p): path.addLine(to: p)
            case .cubic(let c1, let c2, let p): path.addCurve(to: p, control1: c1, control2: c2)
            case .quad(let c, let p): path.addQuadCurve(to: p, control: c)
            case .close: path.closeSubpath()
            }
        }
        return path
    }

    // MARK: - Arcs (SVG 1.1 implementation notes, F.6.5 and F.6.6)

    static func arc(from p0: CGPoint, to p1: CGPoint, rx rxIn: CGFloat, ry ryIn: CGFloat, rotation: CGFloat, large: Bool, sweep: Bool) -> [Command] {
        if p0 == p1 { return [] }
        var rx = abs(rxIn)
        var ry = abs(ryIn)
        if rx == 0 || ry == 0 { return [.line(p1)] }
        let phi = rotation * .pi / 180
        let cosPhi = cos(phi)
        let sinPhi = sin(phi)
        let dx = (p0.x - p1.x) / 2
        let dy = (p0.y - p1.y) / 2
        let x1p = cosPhi * dx + sinPhi * dy
        let y1p = -sinPhi * dx + cosPhi * dy
        let lambda = (x1p * x1p) / (rx * rx) + (y1p * y1p) / (ry * ry)
        if lambda > 1 {
            let s = sqrt(lambda)
            rx *= s
            ry *= s
        }
        let numerator = rx * rx * ry * ry - rx * rx * y1p * y1p - ry * ry * x1p * x1p
        let denominator = rx * rx * y1p * y1p + ry * ry * x1p * x1p
        var coefficient = denominator == 0 ? 0 : sqrt(max(0, numerator / denominator))
        if large == sweep { coefficient = -coefficient }
        let cxp = coefficient * rx * y1p / ry
        let cyp = -coefficient * ry * x1p / rx
        let cx = cosPhi * cxp - sinPhi * cyp + (p0.x + p1.x) / 2
        let cy = sinPhi * cxp + cosPhi * cyp + (p0.y + p1.y) / 2

        func angle(_ ux: CGFloat, _ uy: CGFloat, _ vx: CGFloat, _ vy: CGFloat) -> CGFloat {
            let dot = ux * vx + uy * vy
            let length = sqrt(ux * ux + uy * uy) * sqrt(vx * vx + vy * vy)
            var a = acos(max(-1, min(1, dot / length)))
            if ux * vy - uy * vx < 0 { a = -a }
            return a
        }
        let theta1 = angle(1, 0, (x1p - cxp) / rx, (y1p - cyp) / ry)
        var delta = angle((x1p - cxp) / rx, (y1p - cyp) / ry, (-x1p - cxp) / rx, (-y1p - cyp) / ry)
        if !sweep && delta > 0 { delta -= 2 * .pi }
        if sweep && delta < 0 { delta += 2 * .pi }

        let segments = max(1, Int(ceil(abs(delta) / (.pi / 2))))
        let step = delta / CGFloat(segments)
        let k = 4.0 / 3.0 * tan(step / 4)
        var out: [Command] = []
        var t = theta1
        func pointAt(_ a: CGFloat) -> CGPoint {
            CGPoint(x: cx + rx * cos(a) * cosPhi - ry * sin(a) * sinPhi,
                    y: cy + rx * cos(a) * sinPhi + ry * sin(a) * cosPhi)
        }
        func derivative(_ a: CGFloat) -> CGPoint {
            CGPoint(x: -rx * sin(a) * cosPhi - ry * cos(a) * sinPhi,
                    y: -rx * sin(a) * sinPhi + ry * cos(a) * cosPhi)
        }
        for index in 0..<segments {
            let t2 = t + step
            let a = pointAt(t)
            let b = index == segments - 1 ? p1 : pointAt(t2)
            let da = derivative(t)
            let db = derivative(t2)
            out.append(.cubic(
                CGPoint(x: a.x + k * da.x, y: a.y + k * da.y),
                CGPoint(x: b.x - k * db.x, y: b.y - k * db.y),
                b
            ))
            t = t2
        }
        return out
    }

    // MARK: - Scanner

    private struct Scanner {
        let chars: [Character]
        var index = 0

        init(_ chars: [Character]) { self.chars = chars }

        var peek: Character? { index < chars.count ? chars[index] : nil }
        mutating func advance() { index += 1 }

        mutating func skipSeparators() {
            while let c = peek, c == " " || c == "," || c == "\n" || c == "\t" || c == "\r" { advance() }
        }

        /// A number: sign, digits, one dot, exponent. "0.5.5" is 0.5 then .5.
        mutating func number() throws -> CGFloat {
            skipSeparators()
            let begin = index
            if let c = peek, c == "+" || c == "-" { advance() }
            var digits = false
            while let c = peek, c.isASCII, c.isNumber { advance(); digits = true }
            if peek == "." {
                advance()
                while let c = peek, c.isASCII, c.isNumber { advance(); digits = true }
            }
            if digits, let c = peek, c == "e" || c == "E" {
                let mark = index
                advance()
                if let s = peek, s == "+" || s == "-" { advance() }
                var exponent = false
                while let d = peek, d.isASCII, d.isNumber { advance(); exponent = true }
                if !exponent { index = mark }
            }
            guard digits, let value = Double(String(chars[begin..<index])) else {
                throw ParseError.missingNumber(at: begin)
            }
            return CGFloat(value)
        }

        /// An arc flag: one character, 0 or 1, separators optional.
        mutating func flag() throws -> Bool {
            skipSeparators()
            guard let c = peek, c == "0" || c == "1" else { throw ParseError.missingNumber(at: index) }
            advance()
            return c == "1"
        }
    }
}
