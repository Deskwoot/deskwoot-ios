#if canImport(UIKit)
import UIKit

/// One face (design 2.3): a photo, initials, the bot (its picture or
/// Fynn's mark), the robot of an AI agent, or the business logo (a rounded
/// square). Decorative: the name next to it is what VoiceOver reads.
final class FaceView: UIView {
    private let imageView = UIImageView()
    private let label = UILabel()
    private let glyph = IconView(.fynnMark)
    private let gradient = CAGradientLayer()
    private var face: Face?
    private var theme: MessengerTheme?
    private weak var media: MediaLoader?
    private var loadTask: Task<Void, Never>?
    /// The ring that separates overlapping faces (2 pt in the surface color).
    var ringColor: UIColor? { didSet { applyRing() } }
    /// Empfang's hero: the logo's letter tile turns over on the band
    /// (`on-band` tile, the letter in the band color, design 2.7).
    var invertedLogo = false { didSet { if invertedLogo != oldValue { showFallback(failed: false) } } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = false
        clipsToBounds = false
        layer.addSublayer(gradient)
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        label.textAlignment = .center
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.5
        addSubview(label)
        addSubview(glyph)
        addSubview(imageView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    deinit { loadTask?.cancel() }

    func configure(_ face: Face, theme: MessengerTheme, media: MediaLoader?) {
        let changed = face != self.face || theme !== self.theme
        self.theme = theme
        self.media = media
        guard changed else { return }
        self.face = face
        loadTask?.cancel()
        imageView.image = nil
        imageView.isHidden = true
        if let url = face.imageURL, let media {
            let key = "face:" + url
            let pixels = max(bounds.width, 40) * UIScreen.main.scale
            if let hit = media.cachedImage(key: key, maxPixel: pixels) {
                imageView.image = hit
                imageView.isHidden = false
            } else {
                loadTask = Task { @MainActor [weak self] in
                    let image = await media.image(key: key, link: url, maxPixel: pixels)
                    guard let self, !Task.isCancelled, self.face == face else { return }
                    if let image {
                        self.imageView.image = image
                        self.imageView.isHidden = false
                    } else {
                        self.showFallback(failed: true)
                    }
                }
            }
        }
        showFallback(failed: false)
        setNeedsLayout()
    }

    private func showFallback(failed: Bool) {
        guard let face, let theme else { return }
        gradient.isHidden = true
        label.isHidden = true
        glyph.isHidden = true
        backgroundColor = .clear
        switch face {
        case .photo(_, _):
            // A photo that fails shows the person outline on the initials colors.
            backgroundColor = failed ? theme.initialsBg : theme.bg2
            glyph.icon = .person
            glyph.strokeWidth = 2
            glyph.tintColor = theme.initialsInk
            glyph.isHidden = !failed
        case .initials(let text):
            backgroundColor = theme.initialsBg
            label.text = text
            label.textColor = theme.initialsInk
            label.isHidden = false
        case .fynn:
            backgroundColor = theme.fill
            glyph.icon = .fynnMark
            glyph.tintColor = theme.onBrand
            glyph.isHidden = false
        case .robot:
            gradient.isHidden = false
            glyph.icon = .robot
            glyph.strokeWidth = 2
            glyph.tintColor = theme.onBrand
            glyph.isHidden = false
        case .logo(_, let letter):
            backgroundColor = invertedLogo ? theme.onBand : theme.fill
            label.text = letter
            label.textColor = invertedLogo ? theme.band : theme.onBrand
            label.isHidden = false
        }
        applyGradient()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let side = min(bounds.width, bounds.height)
        let square: Bool
        if case .logo = face { square = true } else { square = false }
        let radius = square ? side * 0.28 : side / 2
        layer.cornerRadius = radius
        imageView.frame = bounds
        imageView.layer.cornerRadius = radius
        gradient.frame = bounds
        gradient.cornerRadius = radius
        label.frame = bounds.insetBy(dx: side * 0.08, dy: 0)
        switch face {
        case .logo:
            label.font = .systemFont(ofSize: side * 0.52, weight: .heavy)
        default:
            label.font = .systemFont(ofSize: side * 0.38, weight: .semibold)
        }
        let glyphShare: CGFloat
        switch face {
        case .robot: glyphShare = (0.62 * side).rounded() / side
        case .photo: glyphShare = 0.55
        default: glyphShare = 0.6
        }
        let glyphSide = side * glyphShare
        glyph.frame = CGRect(x: (bounds.width - glyphSide) / 2, y: (bounds.height - glyphSide) / 2, width: glyphSide, height: glyphSide)
        applyRing()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        applyGradient()
        applyRing()
    }

    /// The AI agent's robot sits on a 135 degree gradient from the brand to its deep shade.
    private func applyGradient() {
        guard let theme else { return }
        gradient.colors = [theme.brand.resolvedColor(with: traitCollection).cgColor, theme.deep.resolvedColor(with: traitCollection).cgColor]
        gradient.startPoint = CGPoint(x: 0, y: 0)
        gradient.endPoint = CGPoint(x: 1, y: 1)
    }

    private func applyRing() {
        if let ringColor {
            layer.borderColor = ringColor.resolvedColor(with: traitCollection).cgColor
            layer.borderWidth = 0
            layer.shadowColor = ringColor.resolvedColor(with: traitCollection).cgColor
            layer.shadowOpacity = 1
            layer.shadowRadius = 0
            layer.shadowOffset = .zero
            let side = min(bounds.width, bounds.height)
            let radius: CGFloat
            if case .logo = face { radius = side * 0.28 + 2 } else { radius = side / 2 + 2 }
            layer.shadowPath = UIBezierPath(roundedRect: bounds.insetBy(dx: -2, dy: -2), cornerRadius: radius).cgPath
        } else {
            layer.shadowOpacity = 0
        }
    }
}

/// Faces in a row, each overlapping the one before by 8 with a ring in the
/// surface color (design 2.3).
final class FaceStackView: UIView {
    private var faces: [FaceView] = []
    var size: CGFloat = 32 { didSet { invalidateIntrinsicContentSize(); setNeedsLayout() } }
    var overlap: CGFloat = 8

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(_ list: [Face], theme: MessengerTheme, media: MediaLoader?, ring: UIColor) {
        while faces.count < list.count {
            let view = FaceView()
            addSubview(view)
            faces.append(view)
        }
        while faces.count > list.count { faces.removeLast().removeFromSuperview() }
        for (index, face) in list.enumerated() {
            faces[index].configure(face, theme: theme, media: media)
            faces[index].ringColor = ring
        }
        invalidateIntrinsicContentSize()
        setNeedsLayout()
    }

    override var intrinsicContentSize: CGSize {
        let count = CGFloat(faces.count)
        return CGSize(width: count == 0 ? 0 : count * size - (count - 1) * overlap, height: size)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
        for (index, face) in faces.enumerated() {
            let offset = CGFloat(index) * (size - overlap)
            let x = rtl ? bounds.width - offset - size : offset
            face.frame = CGRect(x: x, y: (bounds.height - size) / 2, width: size, height: size)
            // Later faces sit on top of earlier ones.
            face.layer.zPosition = CGFloat(index)
        }
    }
}
#endif
