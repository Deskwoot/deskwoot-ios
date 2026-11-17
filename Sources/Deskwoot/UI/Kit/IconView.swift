#if canImport(UIKit)
import UIKit

/// One of the web's icons, drawn from its path data at any size in the
/// view's `tintColor` (design 5.1). Chevrons and the arrow mirror in right
/// to left. Decorative: hidden from VoiceOver; the button it sits in
/// carries the label.
extension Icon {
    /// The icon as an image (for text that carries an icon at its end).
    @MainActor
    func image(side: CGFloat, color: UIColor, stroke: CGFloat? = nil, traits: UITraitCollection? = nil) -> UIImage {
        let view = IconView(self, stroke: stroke)
        view.frame = CGRect(x: 0, y: 0, width: side, height: side)
        view.tintColor = traits.map { color.resolvedColor(with: $0) } ?? color
        view.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat.preferred()
        return UIGraphicsImageRenderer(bounds: view.bounds, format: format).image { context in
            view.layer.render(in: context.cgContext)
        }
    }
}

final class IconView: UIView {
    var icon: Icon { didSet { if icon != oldValue { setNeedsLayout() } } }
    /// The stroke width in the 24 grid (the web's `stroke-width`).
    var strokeWidth: CGFloat { didSet { setNeedsLayout() } }
    /// Fills the inside of a line icon (the web's `fill` on an outline:
    /// Empfang's selected tab fills its icon with the brand's soft tint).
    var outlineFill: UIColor? { didSet { applyColor() } }

    private let strokeLayer = CAShapeLayer()
    private let fillLayer = CAShapeLayer()

    init(_ icon: Icon, stroke: CGFloat? = nil) {
        self.icon = icon
        strokeWidth = stroke ?? icon.glyph.strokeWidth
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        backgroundColor = .clear
        strokeLayer.fillColor = nil
        fillLayer.fillRule = .evenOdd
        layer.addSublayer(fillLayer)
        layer.addSublayer(strokeLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var intrinsicContentSize: CGSize { CGSize(width: UIView.noIntrinsicMetric, height: UIView.noIntrinsicMetric) }

    override func layoutSubviews() {
        super.layoutSubviews()
        let glyph = icon.glyph
        let side = min(bounds.width, bounds.height)
        guard side > 0 else { return }
        let scale = side / 24
        var transform = CGAffineTransform(translationX: (bounds.width - side) / 2, y: (bounds.height - side) / 2).scaledBy(x: scale, y: scale)
        if glyph.mirrorsInRightToLeft && effectiveUserInterfaceLayoutDirection == .rightToLeft {
            transform = transform.translatedBy(x: 24, y: 0).scaledBy(x: -1, y: 1)
        }
        let paths = icon.paths
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        strokeLayer.path = paths.stroke.flatMap { path in withUnsafePointer(to: transform) { path.copy(using: $0) } }
        fillLayer.path = paths.fill.flatMap { path in withUnsafePointer(to: transform) { path.copy(using: $0) } }
        strokeLayer.lineWidth = strokeWidth * scale
        strokeLayer.lineCap = glyph.roundCaps ? .round : .butt
        strokeLayer.lineJoin = glyph.roundJoins ? .round : .miter
        applyColor()
        CATransaction.commit()
    }

    override func tintColorDidChange() {
        super.tintColorDidChange()
        applyColor()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        applyColor()
        if previousTraitCollection?.layoutDirection != traitCollection.layoutDirection { setNeedsLayout() }
        if previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory { updateTextSide() }
    }

    private var sideConstraints: [NSLayoutConstraint] = []
    private var textSide: (base: CGFloat, maxScale: CGFloat)?

    /// Sizes the icon `side` points square, grown with Dynamic Type like the
    /// text it sits next to (a row's chevron, a search field's glyph), up to
    /// the same limit as that text.
    func sizeWithText(_ side: CGFloat, maxScale: CGFloat = MessengerFont.contentScale) {
        textSide = (side, maxScale)
        translatesAutoresizingMaskIntoConstraints = false
        if sideConstraints.isEmpty {
            sideConstraints = [widthAnchor.constraint(equalToConstant: side), heightAnchor.constraint(equalToConstant: side)]
            NSLayoutConstraint.activate(sideConstraints)
        }
        updateTextSide()
    }

    /// The side `sizeWithText` gave it for the current text size.
    var textScaledSide: CGFloat? { sideConstraints.first?.constant }

    private func updateTextSide() {
        guard let textSide else { return }
        let side = MessengerFont.scaled(textSide.base, traits: traitCollection, maxScale: textSide.maxScale)
        for constraint in sideConstraints where constraint.constant != side { constraint.constant = side }
    }

    private func applyColor() {
        let color = tintColor.resolvedColor(with: traitCollection).cgColor
        strokeLayer.strokeColor = color
        strokeLayer.fillColor = outlineFill?.resolvedColor(with: traitCollection).cgColor
        fillLayer.fillColor = color
    }
}
#endif
