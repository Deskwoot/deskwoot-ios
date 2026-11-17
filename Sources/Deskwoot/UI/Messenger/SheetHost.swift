#if canImport(UIKit)
import UIKit

/// Direkt's sheets over the chat (design 2.15): the visitor's conversations,
/// the help, a collection and an article lie on a sheet from 68 under the
/// top to the bottom (top corners 20, `bg`, a shadow upwards) over a scrim;
/// the chat stays underneath. Only the first sheet slides up (320 ms);
/// moving between sheets does not animate. A tap on the scrim or close goes
/// back to the chat; back inside the sheet steps back.
@MainActor
final class SheetHost: UIViewController, UIGestureRecognizerDelegate {
    let navigation = UINavigationController()
    var onDismiss: (() -> Void)?

    private let scrim = UIControl()
    private let card = UIView()
    private var cardTop: NSLayoutConstraint!
    private let theme: MessengerTheme

    init(theme: MessengerTheme) {
        self.theme = theme
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() {
        view = UIView()
        view.backgroundColor = .clear
        // Everything behind the sheet is out of reach, also for VoiceOver.
        view.accessibilityViewIsModal = true
        scrim.backgroundColor = theme.scrim
        scrim.isAccessibilityElement = false
        scrim.addAction(UIAction { [weak self] _ in self?.onDismiss?() }, for: .touchUpInside)
        view.addSubview(scrim)
        card.backgroundColor = theme.bg
        card.layer.cornerRadius = 20
        card.layer.cornerCurve = .continuous
        card.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        card.layer.shadowColor = UIColor(red: 10 / 255, green: 10 / 255, blue: 30 / 255, alpha: 1).cgColor
        card.layer.shadowOpacity = 0.14
        card.layer.shadowRadius = 15
        card.layer.shadowOffset = CGSize(width: 0, height: -8)
        view.addSubview(card)
        navigation.setNavigationBarHidden(true, animated: false)
        navigation.view.backgroundColor = .clear
        navigation.view.layer.cornerRadius = 20
        navigation.view.layer.cornerCurve = .continuous
        navigation.view.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        navigation.view.clipsToBounds = true
        addChild(navigation)
        card.addSubview(navigation.view)
        navigation.didMove(toParent: self)
        for item in [scrim, card, navigation.view!] { item.translatesAutoresizingMaskIntoConstraints = false }
        cardTop = card.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 68)
        NSLayoutConstraint.activate([
            scrim.topAnchor.constraint(equalTo: view.topAnchor),
            scrim.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            scrim.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrim.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            cardTop,
            card.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            card.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            card.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            navigation.view.topAnchor.constraint(equalTo: card.topAnchor),
            navigation.view.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            navigation.view.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            navigation.view.trailingAnchor.constraint(equalTo: card.trailingAnchor),
        ])
        view.accessibilityIdentifier = "deskwoot.sheet"
    }

    override func accessibilityPerformEscape() -> Bool {
        onDismiss?()
        return true
    }

    /// The first sheet slides up (320 ms) over a scrim that fades in (200 ms).
    func animateIn() {
        view.layoutIfNeeded()
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        scrim.alpha = 0
        card.transform = CGAffineTransform(translationX: 0, y: card.bounds.height + 20)
        UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseOut]) { self.scrim.alpha = 1 }
        let curve = UICubicTimingParameters(controlPoint1: CGPoint(x: 0.2, y: 0.9), controlPoint2: CGPoint(x: 0.3, y: 1))
        let animator = UIViewPropertyAnimator(duration: 0.32, timingParameters: curve)
        animator.addAnimations { self.card.transform = .identity }
        animator.startAnimation()
    }

    /// Back to the chat: the sheet slides down quickly, then goes.
    func animateOut(completion: @escaping () -> Void) {
        guard !UIAccessibility.isReduceMotionEnabled, view.window != nil else {
            completion()
            return
        }
        UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseIn], animations: {
            self.scrim.alpha = 0
            self.card.transform = CGAffineTransform(translationX: 0, y: self.card.bounds.height + 20)
        }, completion: { _ in completion() })
    }
}
#endif
