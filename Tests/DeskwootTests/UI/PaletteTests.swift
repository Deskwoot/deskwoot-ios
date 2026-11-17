import XCTest
@testable import Deskwoot

/// The palette algorithm against the web's test vectors (design 1.2,
/// `shared/colors.test.ts`).
final class PaletteTests: XCTestCase {
    /// input, dark, brand, deep, soft, fill, onBrand, onBrandMuted, band, onBand, text, on/fill contrast
    private let vectors: [(String, Bool, String, String, String, String, String, String, String, String, String, Double)] = [
        ("#2563eb", false, "#2563eb", "#1e51c1", "rgba(37,99,235,0.12)", "#2563eb", "#ffffff", "rgba(255,255,255,0.8)", "#2563eb", "#ffffff", "#2563eb", 5.17),
        ("#2563eb", true, "#2563eb", "#1e51c1", "rgba(37,99,235,0.12)", "#366fed", "#ffffff", "rgba(255,255,255,0.8)", "#1e4aaf", "#ffffff", "#5182ef", 4.51),
        ("#049593", false, "#049593", "#037a79", "rgba(4,149,147,0.12)", "#049593", "#000000", "rgba(0,0,0,0.8)", "#049593", "#000000", "#037776", 5.73),
        ("#049593", true, "#049593", "#037a79", "rgba(4,149,147,0.12)", "#189d9c", "#000000", "rgba(0,0,0,0.8)", "#066e6f", "#ffffff", "#049593", 6.34),
        ("#00f080", false, "#00f080", "#00c569", "rgba(0,240,128,0.12)", "#00f080", "#000000", "rgba(0,0,0,0.8)", "#00f080", "#000000", "#007840", 13.78),
        ("#00f080", true, "#00f080", "#00c569", "rgba(0,240,128,0.12)", "#14f18a", "#000000", "rgba(0,0,0,0.8)", "#03b062", "#000000", "#00f080", 13.98),
        ("#111827", false, "#111827", "#0e1420", "rgba(17,24,39,0.12)", "#111827", "#ffffff", "rgba(255,255,255,0.8)", "#111827", "#ffffff", "#111827", 17.74),
        ("#111827", true, "#111827", "#0e1420", "rgba(17,24,39,0.12)", "#242a38", "#ffffff", "rgba(255,255,255,0.8)", "#0f1422", "#ffffff", "#888c93", 14.35),
        ("#ef4444", false, "#ef4444", "#c43838", "rgba(239,68,68,0.12)", "#ef4444", "#000000", "rgba(0,0,0,0.8)", "#ef4444", "#000000", "#cb3a3a", 5.58),
        ("#ef4444", true, "#ef4444", "#c43838", "rgba(239,68,68,0.12)", "#f05353", "#000000", "rgba(0,0,0,0.8)", "#af3437", "#ffffff", "#f04d4d", 6.07),
        ("#f97316", false, "#f97316", "#cc5e12", "rgba(249,115,22,0.12)", "#f97316", "#000000", "rgba(0,0,0,0.8)", "#f97316", "#000000", "#ae510f", 7.49),
        ("#f97316", true, "#f97316", "#cc5e12", "rgba(249,115,22,0.12)", "#f97e29", "#000000", "rgba(0,0,0,0.8)", "#b65615", "#ffffff", "#f97316", 8.04),
        ("#10b981", false, "#10b981", "#0d986a", "rgba(16,185,129,0.12)", "#10b981", "#000000", "rgba(0,0,0,0.8)", "#10b981", "#000000", "#0a7854", 8.28),
        ("#10b981", true, "#10b981", "#0d986a", "rgba(16,185,129,0.12)", "#23bf8b", "#000000", "rgba(0,0,0,0.8)", "#0f8862", "#000000", "#10b981", 8.90),
        ("#fde047", false, "#fde047", "#cfb83a", "rgba(253,224,71,0.12)", "#fde047", "#000000", "rgba(0,0,0,0.8)", "#fde047", "#000000", "#7f7024", 15.93),
        ("#fde047", true, "#fde047", "#cfb83a", "rgba(253,224,71,0.12)", "#fde256", "#000000", "rgba(0,0,0,0.8)", "#b9a439", "#000000", "#fde047", 16.19),
        ("#3f3be8", false, "#3f3be8", "#3430be", "rgba(63,59,232,0.12)", "#3f3be8", "#ffffff", "rgba(255,255,255,0.8)", "#3f3be8", "#ffffff", "#3f3be8", 6.99),
        ("#3f3be8", true, "#3f3be8", "#3430be", "rgba(63,59,232,0.12)", "#4e4bea", "#ffffff", "rgba(255,255,255,0.8)", "#302ead", "#ffffff", "#7976ef", 5.97),
        ("#808080", false, "#808080", "#696969", "rgba(128,128,128,0.12)", "#808080", "#000000", "rgba(0,0,0,0.8)", "#808080", "#000000", "#6d6d6d", 5.32),
        ("#808080", true, "#808080", "#696969", "rgba(128,128,128,0.12)", "#8a8a8a", "#000000", "rgba(0,0,0,0.8)", "#5f5f62", "#ffffff", "#868686", 6.08),
        ("#767676", false, "#767676", "#616161", "rgba(118,118,118,0.12)", "#767676", "#ffffff", "rgba(255,255,255,0.8)", "#767676", "#ffffff", "#707070", 4.54),
        ("#767676", true, "#767676", "#616161", "rgba(118,118,118,0.12)", "#818181", "#000000", "rgba(0,0,0,0.8)", "#58585b", "#ffffff", "#8b8b8b", 5.39),
        ("#1e1b4b", false, "#1e1b4b", "#19163e", "rgba(30,27,75,0.12)", "#1e1b4b", "#ffffff", "rgba(255,255,255,0.8)", "#1e1b4b", "#ffffff", "#1e1b4b", 15.99),
        ("#1e1b4b", true, "#1e1b4b", "#19163e", "rgba(30,27,75,0.12)", "#302d59", "#ffffff", "rgba(255,255,255,0.8)", "#19173c", "#ffffff", "#83829c", 12.76),
        ("#0f8", false, "#00ff88", "#00d170", "rgba(0,255,136,0.12)", "#00ff88", "#000000", "rgba(0,0,0,0.8)", "#00ff88", "#000000", "#008044", 15.66),
        ("#0f8", true, "#00ff88", "#00d170", "rgba(0,255,136,0.12)", "#14ff92", "#000000", "rgba(0,0,0,0.8)", "#03bb68", "#000000", "#00ff88", 15.75),
    ]

    func testEveryVectorMatchesTheWeb() {
        for v in vectors {
            let p = Palette.brandPalette(v.0, isDark: v.1)
            let label = "\(v.0) \(v.1 ? "dark" : "light")"
            XCTAssertEqual(p.brand, v.2, "brand \(label)")
            XCTAssertEqual(p.deep, v.3, "deep \(label)")
            XCTAssertEqual(p.soft.css, v.4, "soft \(label)")
            XCTAssertEqual(p.fill, v.5, "fill \(label)")
            XCTAssertEqual(p.onBrand, v.6, "onBrand \(label)")
            XCTAssertEqual(p.onBrandMuted.css, v.7, "onBrandMuted \(label)")
            XCTAssertEqual(p.band, v.8, "band \(label)")
            XCTAssertEqual(p.onBand, v.9, "onBand \(label)")
            XCTAssertEqual(p.text, v.10, "text \(label)")
            XCTAssertEqual(Palette.contrastRatio(p.onBrand, p.fill), v.11, accuracy: 0.006, "contrast \(label)")
        }
    }

    func testInvalidColorsFallBackToTheDefaultPalette() {
        XCTAssertEqual(Palette.brandPalette("yellow", isDark: false), Palette.brandPalette("#2563eb", isDark: false))
        XCTAssertEqual(Palette.brandPalette("#10b9b580", isDark: true), Palette.brandPalette("#2563eb", isDark: true))
    }

    /// `--g-canvas` (design 1.1): for the default brand #f6f9fe light and #151a2f dark.
    func testDirektCanvas() {
        XCTAssertEqual(Palette.direktCanvas("#2563eb", isDark: false), "#f6f9fe")
        XCTAssertEqual(Palette.direktCanvas("#2563eb", isDark: true), "#151a2f")
        XCTAssertEqual(Palette.direktCanvas("not a color", isDark: false), Palette.direktCanvas(Palette.defaultBrand, isDark: false))
    }

    func testSafeColor() {
        XCTAssertEqual(Palette.safeColor("#00F080"), "#00f080")
        XCTAssertEqual(Palette.safeColor("#0f8"), "#00ff88")
        XCTAssertEqual(Palette.safeColor(" #0F8 "), "#00ff88")
        for bad in ["#10b9b580", "#0f88", "rgb(0,240,128)", "yellow", "", "#12345"] {
            XCTAssertEqual(Palette.safeColor(bad), "#2563eb", bad)
        }
        XCTAssertEqual(Palette.safeColor(nil), "#2563eb")
    }

    func testContrastFactsThePaletteTestsPin() {
        XCTAssertEqual(Palette.contrastRatio("#ffffff", "#049593"), 3.668, accuracy: 0.001)
        XCTAssertEqual(Palette.contrastRatio("#000000", "#049593"), 5.725, accuracy: 0.001)
        for brand in ["#2563eb", "#049593", "#00f080", "#111827", "#ef4444", "#f97316", "#10b981", "#fde047", "#3f3be8", "#808080"] {
            for dark in [false, true] {
                let p = Palette.brandPalette(brand, isDark: dark)
                XCTAssertGreaterThanOrEqual(Palette.contrastRatio(p.onBrand, p.fill), 4.5, brand)
                XCTAssertGreaterThanOrEqual(Palette.contrastRatio(p.onBand, p.band), 4.5, brand)
                for surface in dark ? Palette.panelSurfacesDark : Palette.panelSurfacesLight {
                    XCTAssertGreaterThanOrEqual(Palette.contrastRatio(p.text, surface), 4.5, brand)
                }
            }
        }
    }

    func testAReadableBrandKeepsItsExactValueAsText() {
        XCTAssertEqual(Palette.brandPalette("#111827", isDark: false).text, "#111827")
    }

    func testColorMixAndRounding() {
        // design 1.1: --g-canvas for the default brand.
        XCTAssertEqual(Palette.colorMix("#2563eb", 0.04, "#ffffff"), "#f6f9fe")
        XCTAssertEqual(Palette.colorMix("#2563eb", 0.08, "#14141f"), "#151a2f")
        XCTAssertEqual(Palette.toHex(127.5, 0.49, 300), "#8000ff", "halves round up, channels clamp")
    }
}
