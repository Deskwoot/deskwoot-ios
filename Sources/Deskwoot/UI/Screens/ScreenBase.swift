#if canImport(UIKit)
import UIKit

/// The base of every messenger screen: the shared context, the session's
/// state as it changes, and (for screens below the top level) the design's
/// header with back and close.
@MainActor
class MessengerScreen: UIViewController {
    let context: MessengerContext
    private var observation: SessionObservation?
    /// The design's header; nil for top level screens with their own bar.
    private(set) var header: MessengerHeader?
    /// The row VoiceOver was on when this screen opened over another one in
    /// Direkt's sheet: focus goes back to it when this screen leaves.
    weak var accessibilityOpener: UIView?
    /// The bottom slot of the section bar, and the bar while the design
    /// wants one (Empfang's tab bar while the help center is on).
    private(set) var sectionSlot: UIView?
    private var sectionBar: SectionBar?
    private var section = MessengerSection.conversation

    init(context: MessengerContext) {
        self.context = context
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var navigator: MessengerNavigator? { context.navigator }
    var theme: MessengerTheme { context.theme }
    var strings: Strings { context.strings }

    /// Adds the design's header for this screen at the top; returns it for
    /// the screen's layout.
    @discardableResult
    func installHeader(_ kind: ScreenKind) -> MessengerHeader {
        let header = context.design.makeHeader(context, for: kind)
        header.onBack = { [weak self] in
            guard let self else { return }
            self.navigator?.back(from: self)
        }
        header.onClose = { [weak self] in
            guard let self else { return }
            self.navigator?.close(from: self)
        }
        view.addSubview(header)
        header.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            header.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        self.header = header
        return header
    }

    /// Adds the slot of the design's section bar at the bottom; the screen
    /// pins its content above it. The bar comes and goes with the help
    /// center and follows the language and the theme (`refreshSectionBar`).
    @discardableResult
    func installSectionBar(_ section: MessengerSection) -> UIView {
        let slot = UIView()
        slot.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(slot)
        let empty = slot.heightAnchor.constraint(equalToConstant: 0)
        empty.priority = .defaultLow
        NSLayoutConstraint.activate([
            slot.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            slot.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            slot.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            empty,
        ])
        self.section = section
        sectionSlot = slot
        refreshSectionBar()
        return slot
    }

    func refreshSectionBar() {
        guard let slot = sectionSlot else { return }
        let wanted = context.config?.helpCenterEnabled == true
        if wanted, sectionBar == nil, let bar = context.design.makeSectionBar(context, section: section) {
            slot.addSubview(bar)
            bar.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                bar.topAnchor.constraint(equalTo: slot.topAnchor),
                bar.bottomAnchor.constraint(equalTo: slot.bottomAnchor),
                bar.leadingAnchor.constraint(equalTo: slot.leadingAnchor),
                bar.trailingAnchor.constraint(equalTo: slot.trailingAnchor),
            ])
            sectionBar = bar
        } else if !wanted, let bar = sectionBar {
            bar.removeFromSuperview()
            sectionBar = nil
        }
        sectionBar?.apply(context)
    }

    /// Starts following the session; `render` runs now and after every change.
    func startObserving() {
        observation = context.observe { [weak self] state in self?.render(state) }
    }

    func render(_ state: SessionState) {}

    /// Screen transitions: the body fades up 6 pt in 220 ms (design 1.8).
    func fadeUp(_ body: UIView) {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        body.alpha = 0
        body.transform = CGAffineTransform(translationX: 0, y: 6)
        UIView.animate(withDuration: 0.22, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
            body.alpha = 1
            body.transform = .identity
        }
    }
}

/// A vertical scroll view whose content is at least as tall as the view,
/// so a line pinned to the end (the powered line) sits at the bottom. A
/// tap outside its fields and buttons puts the keyboard away.
final class FillingScrollView: UIScrollView, UIGestureRecognizerDelegate {
    let content = UIStackView()

    init(padding: UIEdgeInsets) {
        super.init(frame: .zero)
        alwaysBounceVertical = true
        keyboardDismissMode = .interactive
        let tap = UITapGestureRecognizer(target: self, action: #selector(tappedOutside))
        tap.cancelsTouchesInView = false
        tap.delegate = self
        addGestureRecognizer(tap)
        content.axis = .vertical
        content.isLayoutMarginsRelativeArrangement = true
        content.directionalLayoutMargins = NSDirectionalEdgeInsets(top: padding.top, leading: padding.left, bottom: padding.bottom, trailing: padding.right)
        addSubview(content)
        content.translatesAutoresizingMaskIntoConstraints = false
        let fill = content.heightAnchor.constraint(greaterThanOrEqualTo: frameLayoutGuide.heightAnchor)
        fill.priority = .defaultHigh
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: contentLayoutGuide.topAnchor),
            content.bottomAnchor.constraint(equalTo: contentLayoutGuide.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: contentLayoutGuide.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: contentLayoutGuide.trailingAnchor),
            content.widthAnchor.constraint(equalTo: frameLayoutGuide.widthAnchor),
            fill,
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func tappedOutside() {
        // The field may sit outside the scroll view (Empfang's search in its hero).
        (window ?? self).endEditing(true)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        var view = touch.view
        while let current = view, current !== self {
            if current is UIControl || current is UITextView { return false }
            view = current.superview
        }
        return true
    }
}

/// An empty view that takes the space left (pushes what follows to the end).
final class FlexibleSpace: UIView {
    init() {
        super.init(frame: .zero)
        setContentHuggingPriority(.init(1), for: .vertical)
        setContentCompressionResistancePriority(.init(1), for: .vertical)
        isAccessibilityElement = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

/// A fixed gap in a stack.
@MainActor
func spacer(_ height: CGFloat) -> UIView {
    let view = UIView()
    view.translatesAutoresizingMaskIntoConstraints = false
    view.heightAnchor.constraint(equalToConstant: height).isActive = true
    view.isAccessibilityElement = false
    return view
}
#endif
