#if canImport(UIKit)
import UIKit

extension RGBA {
    var uiColor: UIColor {
        UIColor(red: CGFloat(r / 255), green: CGFloat(g / 255), blue: CGFloat(b / 255), alpha: CGFloat(a))
    }
}

/// The messenger's colors as dynamic `UIColor`s: one value per token that
/// resolves to the light or the dark palette by the trait collection, so a
/// change of appearance repaints without a reload (design 1.1, 1.2).
@MainActor
final class MessengerTheme {
    let brandColor: String
    let lightPalette: BrandPalette
    let darkPalette: BrandPalette

    let bg: UIColor
    let bg2: UIColor
    let bg3: UIColor
    let line: UIColor
    let line2: UIColor
    let ink: UIColor
    let ink2: UIColor
    let ink3: UIColor
    let ok: UIColor
    let scrim: UIColor
    let error: UIColor
    let errorBg: UIColor
    let initialsBg: UIColor
    let initialsInk: UIColor
    /// Klartext's incoming bubble, link and tracking cards (`--k-bub`).
    let incomingBubble: UIColor
    /// Empfang's canvas and cards, Direkt's canvas and incoming bubble.
    let eCanvas: UIColor
    let eCard: UIColor
    let gCanvas: UIColor
    let gBubble: UIColor
    /// The soft shadow's color (`--soft-shadow`).
    let softShadow: UIColor

    /// The owner's color as given.
    let brand: UIColor
    let deep: UIColor
    /// Buttons, visitor bubbles, send, unread dots.
    let fill: UIColor
    let onBrand: UIColor
    /// Brand colored text on the panel: links, choice labels, focused borders.
    let brandText: UIColor
    let band: UIColor
    let onBand: UIColor
    /// `--dw-brand-soft`, 12 %: the queue line, the help article icon tile.
    let brandSoft12: UIColor
    /// `--brand-soft`, 9 % light and 24 % dark: search marks, choice presses, collection tiles.
    let brandSoft: UIColor
    /// Card shadows (`--dw-shadow-sm`).
    let shadow: UIColor
    /// The edge of what is filled with the brand (visitor bubbles, the send
    /// button, primary buttons): the line color when the fill has less than
    /// 3:1 contrast against the panel (white, yellow, black in dark), else
    /// clear.
    let fillEdge: UIColor

    init(brandColor: String) {
        self.brandColor = Palette.safeColor(brandColor)
        let light = Palette.brandPalette(brandColor, isDark: false)
        let dark = Palette.brandPalette(brandColor, isDark: true)
        lightPalette = light
        darkPalette = dark
        let l = NeutralTokens.light
        let d = NeutralTokens.dark
        func pair(_ a: RGBA, _ b: RGBA) -> UIColor { MessengerTheme.dynamic(a.uiColor, b.uiColor) }
        func hex(_ a: String, _ b: String) -> UIColor { pair(RGBA(hex: a), RGBA(hex: b)) }
        bg = pair(l.bg, d.bg)
        bg2 = pair(l.bg2, d.bg2)
        bg3 = pair(l.bg3, d.bg3)
        line = pair(l.line, d.line)
        line2 = pair(l.line2, d.line2)
        ink = pair(l.ink, d.ink)
        ink2 = pair(l.ink2, d.ink2)
        ink3 = pair(l.ink3, d.ink3)
        ok = pair(l.ok, d.ok)
        scrim = pair(l.scrim, d.scrim)
        error = pair(l.error, d.error)
        errorBg = pair(l.errorBg, d.errorBg)
        initialsBg = pair(l.initialsBg, d.initialsBg)
        initialsInk = pair(l.initialsInk, d.initialsInk)
        incomingBubble = pair(l.incomingBubble, d.incomingBubble)
        eCanvas = pair(l.eCanvas, d.eCanvas)
        eCard = pair(l.eCard, d.eCard)
        gBubble = pair(l.gBubble, d.gBubble)
        gCanvas = hex(Palette.direktCanvas(brandColor, isDark: false), Palette.direktCanvas(brandColor, isDark: true))
        softShadow = MessengerTheme.dynamic(UIColor(red: 22 / 255, green: 22 / 255, blue: 60 / 255, alpha: 1), .black)
        brand = hex(light.brand, dark.brand)
        deep = hex(light.deep, dark.deep)
        fill = hex(light.fill, dark.fill)
        onBrand = hex(light.onBrand, dark.onBrand)
        brandText = hex(light.text, dark.text)
        band = hex(light.band, dark.band)
        onBand = hex(light.onBand, dark.onBand)
        brandSoft12 = pair(light.soft, dark.soft)
        brandSoft = pair(RGBA(hex: light.brand).alpha(l.brandSoftAlpha), RGBA(hex: dark.brand).alpha(d.brandSoftAlpha))
        let lightEdge = Palette.fillEdge(fill: light.fill, isDark: false).map { RGBA(hex: $0).uiColor } ?? .clear
        let darkEdge = Palette.fillEdge(fill: dark.fill, isDark: true).map { RGBA(hex: $0).uiColor } ?? .clear
        fillEdge = MessengerTheme.dynamic(lightEdge, darkEdge)
        shadow = MessengerTheme.dynamic(UIColor(red: 15 / 255, green: 23 / 255, blue: 42 / 255, alpha: 1), .black)
    }

    static func dynamic(_ light: UIColor, _ dark: UIColor) -> UIColor {
        UIColor { traits in traits.userInterfaceStyle == .dark ? dark : light }
    }

    /// `--soft-shadow`: 0 2px 10px at 6 % (light) or 25 % (dark): Empfang's
    /// floating button, Direkt's composer and tray.
    func applySoftShadow(to layer: CALayer, traits: UITraitCollection) {
        layer.shadowColor = softShadow.resolvedColor(with: traits).cgColor
        layer.shadowOpacity = Float(traits.userInterfaceStyle == .dark ? NeutralTokens.dark.softShadowAlpha : NeutralTokens.light.softShadowAlpha)
        layer.shadowRadius = 5
        layer.shadowOffset = CGSize(width: 0, height: 2)
    }

    /// `--dw-shadow-sm`: 0 1px 2px at 6 % (light) or 30 % (dark).
    func applySmallShadow(to layer: CALayer, traits: UITraitCollection) {
        layer.shadowColor = shadow.resolvedColor(with: traits).cgColor
        layer.shadowOpacity = traits.userInterfaceStyle == .dark ? 0.3 : 0.06
        layer.shadowRadius = 2
        layer.shadowOffset = CGSize(width: 0, height: 1)
    }
}

/// The messenger's type: the system font, scaled with Dynamic Type
/// (design 1.3). Sizes are the web's px as points; weights 650 and 750
/// read as semibold and bold.
enum MessengerFont {
    /// Text that may grow a lot (bubbles, forms, rows): up to 2.4 times.
    static let contentScale: CGFloat = 2.4
    /// Chrome (headers, buttons, small lines): up to 2 times, so bars stay usable.
    static let chromeScale: CGFloat = 2

    static func font(
        _ size: CGFloat,
        _ weight: UIFont.Weight = .regular,
        style: UIFont.TextStyle = .body,
        maxScale: CGFloat = contentScale,
        traits: UITraitCollection? = nil
    ) -> UIFont {
        let base = UIFont.systemFont(ofSize: size, weight: weight)
        return UIFontMetrics(forTextStyle: style).scaledFont(for: base, maximumPointSize: size * maxScale, compatibleWith: traits)
    }

    static func mono(_ size: CGFloat, traits: UITraitCollection? = nil) -> UIFont {
        let base = UIFont.monospacedSystemFont(ofSize: size, weight: .regular)
        return UIFontMetrics(forTextStyle: .body).scaledFont(for: base, maximumPointSize: size * contentScale, compatibleWith: traits)
    }

    /// A value that grows with the text (paddings that keep their ratio to it).
    static func scaled(_ value: CGFloat, traits: UITraitCollection?, maxScale: CGFloat = contentScale) -> CGFloat {
        UIFontMetrics(forTextStyle: .body).scaledValue(for: value, compatibleWith: traits).clamped(to: value...(value * maxScale))
    }
}

extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}

extension NSAttributedString {
    /// A line of text with the web's line height and letter spacing.
    static func styled(
        _ text: String, font: UIFont, color: UIColor, lineHeight: CGFloat? = nil, kern: CGFloat = 0,
        alignment: NSTextAlignment = .natural, lineBreak: NSLineBreakMode = .byWordWrapping,
        direction: NSWritingDirection = .natural
    ) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        // The messenger's direction, not the text's: in Arabic every line of
        // the interface starts at the right, also one that begins with a
        // Latin name (the web sets dir="rtl" on the panel). `.natural`
        // would follow the host app's localization instead.
        paragraph.baseWritingDirection = direction
        if alignment == .natural, direction != .natural {
            paragraph.alignment = direction == .rightToLeft ? .right : .left
        } else {
            paragraph.alignment = alignment
        }
        paragraph.lineBreakMode = lineBreak
        if let lineHeight {
            let height = (font.pointSize * lineHeight).rounded()
            paragraph.minimumLineHeight = height
            paragraph.maximumLineHeight = height
        }
        var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: paragraph]
        if kern != 0 { attributes[.kern] = kern * font.pointSize }
        if let lineHeight {
            let height = (font.pointSize * lineHeight).rounded()
            attributes[.baselineOffset] = max(0, (height - font.lineHeight) / 4)
        }
        return NSAttributedString(string: text, attributes: attributes)
    }

    /// The size this text needs at a width.
    func measured(width: CGFloat) -> CGSize {
        let rect = boundingRect(with: CGSize(width: max(1, width), height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        return CGSize(width: ceil(rect.width), height: ceil(rect.height))
    }
}
#endif
