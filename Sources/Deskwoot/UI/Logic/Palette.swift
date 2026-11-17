import Foundation

/// One sRGB color with alpha, channels 0...255 (alpha 0...1). The UI
/// turns it into a `UIColor`; the logic and its tests never need UIKit.
struct RGBA: Sendable, Equatable, Hashable {
    var r: Double
    var g: Double
    var b: Double
    var a: Double = 1

    init(r: Double, g: Double, b: Double, a: Double = 1) {
        self.r = r
        self.g = g
        self.b = b
        self.a = a
    }

    /// `#rrggbb` (always valid input; `Palette.safeColor` checks first).
    init(hex: String) {
        let rgb = Palette.hexToRgb(hex) ?? (0, 0, 0)
        self.init(r: Double(rgb.0), g: Double(rgb.1), b: Double(rgb.2))
    }

    /// The same color at another alpha (`colorAlpha`, `color-mix(... transparent)`).
    func alpha(_ value: Double) -> RGBA {
        RGBA(r: r, g: g, b: b, a: value)
    }

    var hex: String { Palette.toHex(r, g, b) }

    /// The CSS form the web writes, for the tests: `#rrggbb` or `rgba(r,g,b,a)`.
    var css: String {
        if a >= 1 { return hex }
        return "rgba(\(Int(r.rounded())),\(Int(g.rounded())),\(Int(b.rounded())),\(Palette.trim(a)))"
    }
}

/// The 9 brand colors of the panel (design 1.2), for one theme.
struct BrandPalette: Sendable, Equatable {
    /// The owner's color as given: reply quote stripes, the queue dot, the robot gradient start.
    let brand: String
    /// The robot face's gradient end and the launcher's gradient end.
    let deep: String
    /// Write button, visitor bubbles, send button, unread dots, Fynn's face, badges.
    let fill: String
    /// Text and icons on `fill`.
    let onBrand: String
    /// `--dw-brand-soft`: the brand at 12 %: queue line, help article icon tile.
    let soft: RGBA
    let onBrandMuted: RGBA
    /// Empfang's hero and chat header.
    let band: String
    let onBand: String
    /// Brand colored text on the panel: links, choice labels, focused borders.
    let text: String
}

/// The web's color helpers and palette (`shared/colors.ts`), ported exactly,
/// with the web's test vectors as unit tests.
enum Palette {
    static let defaultBrand = "#2563eb"
    static let brandDeepAmount = 0.18
    static let darkFillLighten = 0.08
    static let darkBandDeepen = 0.28
    static let darkBandGround = "#0b0b14"
    static let onBrandMinContrast = 4.5
    /// The panel's background and sunken surface per theme.
    static let panelSurfacesLight = ["#ffffff", "#f5f5f9"]
    static let panelSurfacesDark = ["#14141f", "#1c1c2a"]

    /// `#rgb` or `#rrggbb`, trimmed, lower case; anything else is the default blue.
    static func safeColor(_ input: String?) -> String {
        guard let raw = input?.trimmingCharacters(in: .whitespacesAndNewlines),
              raw.range(of: "^#([0-9a-fA-F]{3}|[0-9a-fA-F]{6})$", options: .regularExpression) != nil
        else { return defaultBrand }
        let digits = raw.dropFirst().lowercased()
        if digits.count == 3 {
            return "#" + digits.map { "\($0)\($0)" }.joined()
        }
        return "#" + digits
    }

    /// The channels of a `#rgb` or `#rrggbb` color; nil for anything else.
    static func hexToRgb(_ hex: String) -> (Int, Int, Int)? {
        let raw = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard raw.range(of: "^#([0-9a-fA-F]{3}|[0-9a-fA-F]{6})$", options: .regularExpression) != nil else { return nil }
        let clean = safeColor(raw)
        guard let value = Int(clean.dropFirst(), radix: 16) else { return nil }
        return ((value >> 16) & 0xff, (value >> 8) & 0xff, value & 0xff)
    }

    /// JavaScript's `Math.round`: halves round up (towards +infinity).
    static func jsRound(_ value: Double) -> Double {
        (value + 0.5).rounded(.down)
    }

    static func toHex(_ r: Double, _ g: Double, _ b: Double) -> String {
        func part(_ c: Double) -> String {
            let v = Int(jsRound(min(255, max(0, c))))
            let s = String(v, radix: 16)
            return s.count == 1 ? "0" + s : s
        }
        return "#" + part(r) + part(g) + part(b)
    }

    static func mixHex(_ a: String, _ b: String, _ weight: Double) -> String {
        let x = RGBA(hex: safeColor(a))
        let y = RGBA(hex: safeColor(b))
        return toHex(x.r + (y.r - x.r) * weight, x.g + (y.g - x.g) * weight, x.b + (y.b - x.b) * weight)
    }

    static func darkenHex(_ hex: String, _ amount: Double) -> String {
        let c = RGBA(hex: safeColor(hex))
        let f = max(0, 1 - amount)
        return toHex(jsRound(c.r * f), jsRound(c.g * f), jsRound(c.b * f))
    }

    /// WCAG 2 luminance with the 0.03928 threshold the web uses.
    static func relativeLuminance(_ hex: String) -> Double {
        let c = RGBA(hex: safeColor(hex))
        func channel(_ v: Double) -> Double {
            let x = v / 255
            return x <= 0.03928 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(c.r) + 0.7152 * channel(c.g) + 0.0722 * channel(c.b)
    }

    static func contrastRatio(_ a: String, _ b: String) -> Double {
        let la = relativeLuminance(a)
        let lb = relativeLuminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    static func textOn(_ fill: String) -> String {
        contrastRatio("#ffffff", fill) >= onBrandMinContrast ? "#ffffff" : "#000000"
    }

    /// The color moved towards black or white in 5 % steps until it reads on
    /// every surface.
    static func readableOn(_ color: String, surfaces: [String], min minimum: Double) -> String {
        let towards = relativeLuminance(surfaces.first ?? "#ffffff") > 0.5 ? "#000000" : "#ffffff"
        for step in 0...20 {
            let candidate = mixHex(color, towards, Double(step) / 20)
            if surfaces.allSatisfy({ contrastRatio(candidate, $0) >= minimum }) { return candidate }
        }
        return towards
    }

    static func brandPalette(_ brandColor: String?, isDark: Bool) -> BrandPalette {
        let brand = safeColor(brandColor)
        let fill = isDark ? mixHex(brand, "#ffffff", darkFillLighten) : brand
        let band = isDark ? mixHex(brand, darkBandGround, darkBandDeepen) : brand
        let onBrand = textOn(fill)
        return BrandPalette(
            brand: brand,
            deep: darkenHex(brand, brandDeepAmount),
            fill: fill,
            onBrand: onBrand,
            soft: RGBA(hex: brand).alpha(0.12),
            onBrandMuted: RGBA(hex: onBrand).alpha(0.8),
            band: band,
            onBand: textOn(band),
            text: readableOn(brand, surfaces: isDark ? panelSurfacesDark : panelSurfacesLight, min: onBrandMinContrast)
        )
    }

    /// `color-mix(in srgb, A p, B)`: a plain per channel mix.
    static func colorMix(_ a: String, _ p: Double, _ b: String) -> String {
        mixHex(b, a, p)
    }

    /// A brand fill under 3:1 contrast against the panel gets a 1 pt edge
    /// (the web widget's `edgeColor`).
    static func needsEdge(fill: String, panel: String) -> Bool {
        contrastRatio(fill, panel) < 3
    }

    /// The edge of a brand fill that does not stand out from the panel
    /// (white, yellow, black in dark): nil when the fill has 3:1 against the
    /// panel's background. Else the fill moved towards black (light) or
    /// white (dark) in 5 % steps, each channel rounded half up, until it has
    /// 3:1 against both panel surfaces (the background and the sunken one,
    /// which is also Empfang's canvas); pure black or white when no step
    /// does. It keeps the brand's hue: a yellow shop gets a dark olive edge.
    static func fillEdge(fill: String, isDark: Bool) -> String? {
        let surfaces = isDark ? panelSurfacesDark : panelSurfacesLight
        guard needsEdge(fill: fill, panel: surfaces[0]) else { return nil }
        let towards = isDark ? "#ffffff" : "#000000"
        for step in 0...20 {
            let candidate = mixHex(fill, towards, Double(step) / 20)
            if surfaces.allSatisfy({ contrastRatio(candidate, $0) >= 3 }) { return candidate }
        }
        return towards
    }

    /// Direkt's page background, a faint brand tint (`--g-canvas`, design
    /// 1.1): the brand at 4 % over white, at 8 % over the dark panel.
    static func direktCanvas(_ brandColor: String?, isDark: Bool) -> String {
        colorMix(safeColor(brandColor), isDark ? 0.08 : 0.04, isDark ? "#14141f" : "#ffffff")
    }

    static func trim(_ value: Double) -> String {
        var text = String(format: "%.4f", value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }
}

/// The panel's neutral colors per theme (design 1.1).
struct NeutralTokens: Sendable, Equatable {
    let bg: RGBA
    let bg2: RGBA
    let bg3: RGBA
    let line: RGBA
    let line2: RGBA
    let ink: RGBA
    let ink2: RGBA
    let ink3: RGBA
    let ok: RGBA
    let scrim: RGBA
    let error: RGBA
    let errorBg: RGBA
    let initialsBg: RGBA
    let initialsInk: RGBA
    /// Klartext's incoming bubble (`--k-bub`).
    let incomingBubble: RGBA
    /// Empfang's page behind its cards (`--e-canvas`) and its cards and
    /// incoming bubble (`--e-card`); Direkt's incoming bubble (`--g-bub`).
    let eCanvas: RGBA
    let eCard: RGBA
    let gBubble: RGBA
    /// `--soft-shadow`: 0 2px 10px at this alpha.
    let softShadowAlpha: Double
    /// The brand tint of search hits and choice button presses (`--brand-soft`): 9 % light, 24 % dark.
    let brandSoftAlpha: Double

    static let light = NeutralTokens(
        bg: RGBA(hex: "#ffffff"), bg2: RGBA(hex: "#f5f5f9"), bg3: RGBA(hex: "#ebebf2"),
        line: RGBA(hex: "#e6e6ee"), line2: RGBA(hex: "#d4d4e0"),
        ink: RGBA(hex: "#16162b"), ink2: RGBA(hex: "#4e4e66"), ink3: RGBA(hex: "#82829a"),
        ok: RGBA(hex: "#16a05c"), scrim: RGBA(r: 16, g: 16, b: 34, a: 0.32),
        error: RGBA(hex: "#dc2626"), errorBg: RGBA(hex: "#fef2f2"),
        initialsBg: RGBA(hex: "#e6ddd2"), initialsInk: RGBA(hex: "#5c4636"),
        incomingBubble: RGBA(hex: "#f5f5f9"),
        eCanvas: RGBA(hex: "#f5f5f9"), eCard: RGBA(hex: "#ffffff"), gBubble: RGBA(hex: "#ffffff"),
        softShadowAlpha: 0.06, brandSoftAlpha: 0.09
    )

    static let dark = NeutralTokens(
        bg: RGBA(hex: "#14141f"), bg2: RGBA(hex: "#1c1c2a"), bg3: RGBA(hex: "#262638"),
        line: RGBA(hex: "#2a2a3d"), line2: RGBA(hex: "#3b3b54"),
        ink: RGBA(hex: "#eeeef6"), ink2: RGBA(hex: "#b5b5ca"), ink3: RGBA(hex: "#808099"),
        ok: RGBA(hex: "#34c77b"), scrim: RGBA(r: 0, g: 0, b: 0, a: 0.5),
        error: RGBA(hex: "#dc2626"), errorBg: RGBA(r: 220, g: 38, b: 38, a: 0.12),
        initialsBg: RGBA(hex: "#3a322c"), initialsInk: RGBA(hex: "#eadbcb"),
        incomingBubble: RGBA(hex: "#262638"),
        eCanvas: RGBA(hex: "#14141f"), eCard: RGBA(hex: "#1c1c2a"), gBubble: RGBA(hex: "#262638"),
        softShadowAlpha: 0.25, brandSoftAlpha: 0.24
    )
}
