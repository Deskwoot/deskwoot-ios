import CoreGraphics
import XCTest
@testable import Deskwoot

/// The SVG path parser behind the icons.
final class SVGPathTests: XCTestCase {
    func testAbsoluteAndRelativeCommands() throws {
        let commands = try SVGPath.parse("M5 12h14M13 6l6 6-6 6")
        XCTAssertEqual(commands, [
            .move(CGPoint(x: 5, y: 12)), .line(CGPoint(x: 19, y: 12)),
            .move(CGPoint(x: 13, y: 6)), .line(CGPoint(x: 19, y: 12)), .line(CGPoint(x: 13, y: 18)),
        ])
    }

    func testImplicitLinesAfterAMoveAndCompactNumbers() throws {
        let commands = try SVGPath.parse("M5.5 11.5 12 5l6.5 6.5")
        XCTAssertEqual(commands, [.move(CGPoint(x: 5.5, y: 11.5)), .line(CGPoint(x: 12, y: 5)), .line(CGPoint(x: 18.5, y: 11.5))])
        let dots = try SVGPath.parse("M.5.5l.5-.5")
        XCTAssertEqual(dots, [.move(CGPoint(x: 0.5, y: 0.5)), .line(CGPoint(x: 1, y: 0))])
        let exponent = try SVGPath.parse("M1e1 2E-1")
        XCTAssertEqual(exponent, [.move(CGPoint(x: 10, y: 0.2))])
    }

    func testVerticalHorizontalAndClose() throws {
        let commands = try SVGPath.parse("M3 3H20v15H6Z")
        XCTAssertEqual(commands.last, .close)
        XCTAssertEqual(commands[2], .line(CGPoint(x: 20, y: 18)))
    }

    func testCubicsAndSmoothCubics() throws {
        let commands = try SVGPath.parse("M8 14s1.5 2 4 2 4-2 4-2")
        // The first S has no previous control: its first control is the current point.
        XCTAssertEqual(commands[1], .cubic(CGPoint(x: 8, y: 14), CGPoint(x: 9.5, y: 16), CGPoint(x: 12, y: 16)))
        // The second mirrors the previous second control.
        XCTAssertEqual(commands[2], .cubic(CGPoint(x: 14.5, y: 16), CGPoint(x: 16, y: 14), CGPoint(x: 16, y: 14)))
    }

    func testArcsBecomeCubicsThatEndOnTheTarget() throws {
        let commands = try SVGPath.parse("M4 5.5A2.5 2.5 0 0 1 6.5 3")
        guard case .cubic(_, _, let end)? = commands.last else { return XCTFail("no cubic") }
        XCTAssertEqual(end.x, 6.5, accuracy: 0.0001)
        XCTAssertEqual(end.y, 3, accuracy: 0.0001)
        // A quarter circle stays on the circle in its middle.
        let path = SVGPath.cgPath(commands)
        XCTAssertEqual(path.boundingBoxOfPath.minX, 4, accuracy: 0.01)
        XCTAssertEqual(path.boundingBoxOfPath.minY, 3, accuracy: 0.01)
    }

    func testCompactArcFlags() throws {
        // "a1 1 0 011 1": flags 0 and 1 written without separators.
        let commands = try SVGPath.parse("M0 0a1 1 0 011 1")
        guard case .cubic(_, _, let end)? = commands.last else { return XCTFail("no cubic") }
        XCTAssertEqual(end.x, 1, accuracy: 0.0001)
        XCTAssertEqual(end.y, 1, accuracy: 0.0001)
    }

    func testAFullCircleFromTwoArcs() throws {
        let path = SVGPath.cgPath(try SVGPath.parse(Icon.circle(12, 12, 9)))
        let box = path.boundingBoxOfPath
        XCTAssertEqual(box.minX, 3, accuracy: 0.05)
        XCTAssertEqual(box.maxX, 21, accuracy: 0.05)
        XCTAssertEqual(box.minY, 3, accuracy: 0.05)
        XCTAssertEqual(box.maxY, 21, accuracy: 0.05)
    }

    func testMalformedDataThrows() {
        XCTAssertThrowsError(try SVGPath.parse("12 4"))
        XCTAssertThrowsError(try SVGPath.parse("M1"))
        XCTAssertThrowsError(try SVGPath.parse("M1 1 Q"))
    }

    func testEveryIconParsesAndStaysInsideItsGrid() throws {
        for icon in Icon.allCases {
            let glyph = icon.glyph
            for data in glyph.strokes + glyph.fills {
                XCTAssertNoThrow(try SVGPath.parse(data), "\(icon): \(data)")
            }
            let paths = icon.paths
            XCTAssertTrue(paths.stroke != nil || paths.fill != nil, "\(icon) draws nothing")
            for path in [paths.stroke, paths.fill].compactMap({ $0 }) {
                let box = path.boundingBoxOfPath
                XCTAssertGreaterThanOrEqual(box.minX, -0.01, "\(icon)")
                XCTAssertGreaterThanOrEqual(box.minY, -0.01, "\(icon)")
                XCTAssertLessThanOrEqual(box.maxX, 24.01, "\(icon)")
                XCTAssertLessThanOrEqual(box.maxY, 24.01, "\(icon)")
            }
        }
        XCTAssertTrue(Icon.chevronRight.glyph.mirrorsInRightToLeft)
        XCTAssertFalse(Icon.send.glyph.mirrorsInRightToLeft)
    }
}
