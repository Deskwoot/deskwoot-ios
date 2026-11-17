import XCTest
@testable import Deskwoot

/// The 1 pt edge of a brand fill without contrast, by the web widget's rule
/// (`edgeColor`): an edge only under 3:1 against the panel's background, in
/// the fill moved towards black or white until it has 3:1 against both
/// panel surfaces. The SDK's two surfaces are the web's: `#ffffff` and
/// `#f5f5f9` (also Empfang's canvas) in light, `#14141f` and `#1c1c2a` in
/// dark.
final class EdgeColorTests: XCTestCase {
    private func edge(_ brand: String, dark: Bool) -> String? {
        Palette.fillEdge(fill: Palette.brandPalette(brand, isDark: dark).fill, isDark: dark)
    }

    func testTheSurfacesAreTheWebs() {
        XCTAssertEqual(Palette.panelSurfacesLight, ["#ffffff", "#f5f5f9"])
        XCTAssertEqual(Palette.panelSurfacesDark, ["#14141f", "#1c1c2a"])
        XCTAssertEqual(NeutralTokens.light.eCanvas, RGBA(hex: "#f5f5f9"), "Empfang's canvas is one of them")
    }

    func testTheRulesVectors() {
        XCTAssertEqual(edge("#ffffff", dark: false), "#8c8c8c")
        XCTAssertEqual(edge("#fde047", dark: false), "#98862b", "a dark olive edge, not a gray one")
        XCTAssertEqual(Palette.brandPalette("#000000", isDark: true).fill, "#141414")
        XCTAssertEqual(edge("#000000", dark: true), "#727272")
        XCTAssertEqual(edge("#111827", dark: true), "#666a74")
        XCTAssertNil(edge("#2563eb", dark: false), "5.17:1 against white: no edge")
    }

    func testTheEdgeReadsOnBothSurfaces() {
        for (brand, dark) in [("#ffffff", false), ("#fde047", false), ("#000000", true), ("#111827", true)] {
            let color = try? XCTUnwrap(edge(brand, dark: dark))
            for surface in dark ? Palette.panelSurfacesDark : Palette.panelSurfacesLight {
                XCTAssertGreaterThanOrEqual(Palette.contrastRatio(color ?? "", surface), 3, "\(brand) on \(surface)")
            }
        }
    }
}
