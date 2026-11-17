#if canImport(UIKit)
import UIKit

/// The steps before a chat (design 2.12): the inbox's pre chat form with
/// every field type, or the email step. Errors show after the first submit
/// try, then live while typing. Once the gate is answered the thread takes
/// this screen's place (back never returns to it).
final class GateViewController: MessengerScreen, UITextFieldDelegate {
    private let scroll = FillingScrollView(padding: UIEdgeInsets(top: 20, left: 20, bottom: 16, right: 20))
    private let intro = TextLabel(size: 15, lineHeight: 1.5)
    private let submit = PrimaryButton()
    private let cancel = UIButton.padded(NSDirectionalEdgeInsets(top: 8, leading: 14, bottom: 8, trailing: 14))
    private var inputs: [FormFieldView] = []
    private var fields: [PreChatField] = []
    private var isEmailStep = false
    private var tried = false
    private var submitted = false
    private var built = false
    /// The gate was answered or is no longer needed: leaving keeps the held texts going out.
    private var finished = false
    private var left = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.accessibilityIdentifier = "deskwoot.gate"
        let header = installHeader(.form)
        view.addSubview(scroll)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
        ])
        scroll.content.spacing = 14
        submit.accessibilityIdentifier = "deskwoot.gate.submit"
        submit.onTap = { [weak self] in self?.send() }
        cancel.accessibilityIdentifier = "deskwoot.gate.cancel"
        cancel.addAction(UIAction { [weak self] _ in self?.leave() }, for: .touchUpInside)
        startObserving()
        fadeUp(scroll.content)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if isEmailStep { inputs.first?.focus() }
    }

    /// However the visitor leaves the screen (Cancel, back, a swipe back,
    /// closing the messenger), the held texts return to the composer, once.
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        guard !finished, !submitted, !left, isLeaving else { return }
        left = true
        context.leaveGate()
    }

    /// The messenger builds its screens anew (another look, a new visitor):
    /// this screen goes without the visitor leaving the step.
    func replacedWithoutLeaving() {
        left = true
    }

    private var isLeaving: Bool {
        if isMovingFromParent { return true }
        guard let navigation = navigationController else { return true }
        if !navigation.viewControllers.contains(self) { return true }
        var current: UIViewController? = navigation
        while let controller = current {
            if controller.isBeingDismissed { return true }
            current = controller.parent
        }
        return false
    }

    override func render(_ state: SessionState) {
        let theme = context.theme
        view.backgroundColor = theme.bg
        header?.configure(HeaderContent(title: strings(.beforeWeStart)), context: context)
        let gate = context.thread.gate
        if gate == .none {
            // Answered, or no longer needed (the app's user was verified
            // meanwhile, also before this screen first drew): the thread
            // takes this screen's place, once it is on the stack.
            guard !finished else { return }
            finished = true
            submitted = false
            built = false
            Task { @MainActor [weak self] in self?.navigator?.finishGate() }
            return
        }
        guard !built else { return }
        switch gate {
        case .preChatForm(let list):
            fields = list
            isEmailStep = false
        case .emailCollect:
            isEmailStep = true
        case .none:
            return
        }
        built = true
        build()
    }

    private func build() {
        let theme = context.theme
        let content = scroll.content
        intro.set(isEmailStep ? strings(.emailPrompt) : strings(.preChatIntro), color: theme.ink2)
        content.addArrangedSubview(intro)
        if isEmailStep {
            let input = FormFieldView(field: PreChatField(name: "email", type: .email, label: nil, required: true, options: [], optionLabels: nil, placeholder: nil), showsLabel: false)
            input.configure(context: context, placeholder: strings(.emailPlaceholder))
            input.textField?.accessibilityLabel = strings(.emailPrompt)
            input.textField?.accessibilityIdentifier = "deskwoot.gate.email"
            inputs = [input]
        } else {
            inputs = fields.map { field in
                let input = FormFieldView(field: field, showsLabel: true)
                input.configure(context: context, placeholder: field.placeholder ?? field.label ?? field.name)
                return input
            }
        }
        for (index, input) in inputs.enumerated() {
            input.textField?.delegate = self
            input.textField?.returnKeyType = index == inputs.count - 1 ? (isEmailStep ? .continue : .send) : .next
            input.onChange = { [weak self] in self?.revalidate() }
            input.onFocus = { [weak self, weak input] in
                guard let self, let input else { return }
                self.reveal(input)
            }
            content.addArrangedSubview(input)
        }
        let actions = HitStack(arrangedSubviews: [submit, cancel])
        actions.axis = .vertical
        actions.spacing = 4
        actions.alignment = .fill
        content.setCustomSpacing(20, after: content.arrangedSubviews.last ?? intro)
        content.addArrangedSubview(actions)
        content.addArrangedSubview(FlexibleSpace())
        submit.title = isEmailStep ? strings(.continueBtn) : strings(.preChatSubmit)
        submit.apply(theme)
        cancel.setAttributedTitle(.styled(strings(.cancel), font: MessengerFont.font(14, maxScale: MessengerFont.chromeScale), color: theme.ink2, alignment: .center), for: .normal)
        cancel.setAttributedTitle(.styled(strings(.cancel), font: MessengerFont.font(14, maxScale: MessengerFont.chromeScale), color: theme.ink, alignment: .center), for: .highlighted)
        cancel.accessibilityLabel = strings(.cancel)
    }

    /// A focused field (and its error line) stays above the keyboard.
    private func reveal(_ field: UIView) {
        Task { @MainActor [weak self] in
            // After the keyboard's frame is known.
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard let self else { return }
            self.view.layoutIfNeeded()
            let rect = field.convert(field.bounds, to: self.scroll).insetBy(dx: 0, dy: -12)
            self.scroll.scrollRectToVisible(rect, animated: !UIAccessibility.isReduceMotionEnabled)
        }
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        guard let index = inputs.firstIndex(where: { $0.textField === textField }) else { return true }
        if index + 1 < inputs.count {
            inputs[index + 1].focus()
        } else {
            send()
        }
        return false
    }

    private var values: [String: String] {
        Dictionary(inputs.map { ($0.field.name, $0.value) }, uniquingKeysWith: { _, last in last })
    }

    /// The errors of the current answers (the engine checks the same way).
    private func errors() -> [String: L] {
        if isEmailStep {
            switch EmailCheck.check(inputs.first?.value ?? "") {
            case .valid: return [:]
            case .invalid: return ["email": .invalidEmail]
            case .blocked: return ["email": .realEmail]
            }
        }
        return PreChatGate.validate(values, fields: fields).mapValues { error in
            switch error {
            case .required: return .fieldRequired
            case .invalidEmail: return .invalidEmail
            case .blockedEmail: return .realEmail
            }
        }
    }

    private func revalidate() {
        guard tried else { return }
        let found = errors()
        for input in inputs { input.showError(found[input.field.name].map { strings($0) }) }
    }

    private func send() {
        tried = true
        let found = errors()
        for input in inputs { input.showError(found[input.field.name].map { strings($0) }) }
        if let first = inputs.first(where: { found[$0.field.name] != nil }) {
            first.focus()
            UIAccessibility.post(notification: .layoutChanged, argument: first)
            return
        }
        Haptics.tap()
        view.endEditing(true)
        submitted = true
        let session = context.session
        // Both answer at once; a held message goes out in the background.
        if isEmailStep {
            _ = session.submitEmail(inputs.first?.value ?? "")
        } else {
            _ = session.submitPreChat(values)
        }
    }

    /// Cancel and back only go back; the texts return when the screen has gone.
    private func leave() {
        navigator?.back()
    }
}

/// One question of the pre chat form (design 2.12.1): label with the
/// required mark, the input (text, email, phone, a growing text area or a
/// menu of options), and the error line.
final class FormFieldView: UIStackView, UITextViewDelegate {
    let field: PreChatField
    private let label = UILabel()
    private let box = UIView()
    private(set) var textField: UITextField?
    private var textView: UITextView?
    private var placeholderLabel: UILabel?
    private var menuButton: UIButton?
    private var selected: String?
    private let error = TextLabel(size: 12, lineHeight: 1.4)
    /// Held strongly: a brand change swaps the context's theme.
    private var theme: MessengerTheme?
    private var hasFocus = false
    private var hasError = false
    var onChange: (() -> Void)?
    var onFocus: (() -> Void)?

    init(field: PreChatField, showsLabel: Bool) {
        self.field = field
        super.init(frame: .zero)
        axis = .vertical
        spacing = 12
        if showsLabel { addArrangedSubview(label) }
        addArrangedSubview(box)
        addArrangedSubview(error)
        error.isHidden = true
        box.layer.cornerRadius = 12
        box.layer.cornerCurve = .continuous
        box.layer.borderWidth = 1
        accessibilityIdentifier = "deskwoot.gate.field." + field.name
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(context: MessengerContext, placeholder: String) {
        let theme = context.theme
        let strings = context.strings
        self.theme = theme
        let title = field.label ?? field.name
        let text = NSMutableAttributedString(string: title, attributes: [
            .font: MessengerFont.font(13, .semibold), .foregroundColor: theme.ink2,
        ])
        if field.required {
            text.append(NSAttributedString(string: " *", attributes: [.font: MessengerFont.font(13, .semibold), .foregroundColor: theme.error]))
        }
        label.attributedText = text
        label.numberOfLines = 0
        label.isAccessibilityElement = false
        let font = MessengerFont.font(15)
        let accessibleName = field.required ? "\(title), \(strings(.fieldRequired))" : title

        switch field.type {
        case .textarea:
            let view = UITextView()
            view.font = font
            view.adjustsFontForContentSizeCategory = true
            view.backgroundColor = .clear
            view.textColor = theme.ink
            view.tintColor = theme.brandText
            view.textContainerInset = UIEdgeInsets(top: 12, left: 10, bottom: 12, right: 10)
            view.isScrollEnabled = false
            view.delegate = self
            view.accessibilityLabel = accessibleName
            view.accessibilityIdentifier = "deskwoot.gate.input." + field.name
            let hint = UILabel()
            hint.text = placeholder
            hint.font = font
            hint.textColor = theme.ink3
            hint.numberOfLines = 0
            hint.isAccessibilityElement = false
            box.addSubview(view)
            box.addSubview(hint)
            for item in [view, hint] { item.translatesAutoresizingMaskIntoConstraints = false }
            NSLayoutConstraint.activate([
                view.topAnchor.constraint(equalTo: box.topAnchor),
                view.bottomAnchor.constraint(equalTo: box.bottomAnchor),
                view.leadingAnchor.constraint(equalTo: box.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: box.trailingAnchor),
                view.heightAnchor.constraint(greaterThanOrEqualToConstant: 80),
                hint.topAnchor.constraint(equalTo: box.topAnchor, constant: 12),
                hint.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 14),
                hint.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -14),
            ])
            textView = view
            placeholderLabel = hint
        case .select:
            let button = UIButton(type: .custom)
            let shown = UILabel()
            shown.font = font
            shown.adjustsFontForContentSizeCategory = true
            shown.numberOfLines = 0
            shown.text = placeholder
            shown.textColor = theme.ink3
            shown.isUserInteractionEnabled = false
            button.accessibilityLabel = accessibleName
            button.accessibilityIdentifier = "deskwoot.gate.input." + field.name
            let chevron = IconView(.chevronDown, stroke: 1.8)
            chevron.tintColor = theme.ink3
            let labels = field.optionLabels ?? field.options
            button.menu = UIMenu(children: zip(field.options, labels).map { option, title in
                UIAction(title: title) { [weak self, weak shown, weak button] _ in
                    self?.selected = option
                    shown?.text = title
                    shown?.textColor = theme.ink
                    button?.accessibilityValue = title
                    self?.onChange?()
                }
            })
            button.showsMenuAsPrimaryAction = true
            // Choosing from the menu puts the keyboard away.
            button.addAction(UIAction { [weak button] _ in button?.window?.endEditing(true) }, for: .menuActionTriggered)
            box.addSubview(button)
            box.addSubview(shown)
            box.addSubview(chevron)
            for item in [button, shown, chevron] { item.translatesAutoresizingMaskIntoConstraints = false }
            NSLayoutConstraint.activate([
                button.topAnchor.constraint(equalTo: box.topAnchor),
                button.bottomAnchor.constraint(equalTo: box.bottomAnchor),
                button.leadingAnchor.constraint(equalTo: box.leadingAnchor),
                button.trailingAnchor.constraint(equalTo: box.trailingAnchor),
                button.heightAnchor.constraint(greaterThanOrEqualToConstant: 48),
                shown.topAnchor.constraint(equalTo: box.topAnchor, constant: 12),
                shown.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -12),
                shown.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 14),
                shown.trailingAnchor.constraint(equalTo: chevron.leadingAnchor, constant: -8),
                chevron.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -14),
                chevron.centerYAnchor.constraint(equalTo: box.centerYAnchor),
            ])
            chevron.sizeWithText(18)
            menuButton = button
        default:
            let input = PaddedTextField()
            input.font = font
            input.adjustsFontForContentSizeCategory = true
            input.textColor = theme.ink
            input.tintColor = theme.brandText
            input.attributedPlaceholder = NSAttributedString(string: placeholder, attributes: [.foregroundColor: theme.ink3, .font: font])
            input.accessibilityLabel = accessibleName
            input.accessibilityIdentifier = "deskwoot.gate.input." + field.name
            switch field.type {
            case .email:
                input.keyboardType = .emailAddress
                input.textContentType = .emailAddress
                input.autocapitalizationType = .none
                input.autocorrectionType = .no
            case .tel, .phone:
                input.keyboardType = .phonePad
                input.textContentType = .telephoneNumber
            default:
                if field.isEmail {
                    input.keyboardType = .emailAddress
                    input.autocapitalizationType = .none
                    input.autocorrectionType = .no
                } else if field.name == "name" {
                    input.textContentType = .name
                }
            }
            input.addAction(UIAction { [weak self] _ in self?.onChange?() }, for: .editingChanged)
            input.addAction(UIAction { [weak self] _ in self?.setFocused(true) }, for: .editingDidBegin)
            input.addAction(UIAction { [weak self] _ in self?.setFocused(false) }, for: .editingDidEnd)
            box.addSubview(input)
            input.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                input.topAnchor.constraint(equalTo: box.topAnchor),
                input.bottomAnchor.constraint(equalTo: box.bottomAnchor),
                input.leadingAnchor.constraint(equalTo: box.leadingAnchor),
                input.trailingAnchor.constraint(equalTo: box.trailingAnchor),
                input.heightAnchor.constraint(greaterThanOrEqualToConstant: 48),
            ])
            textField = input
        }
        restyle()
    }

    var value: String {
        if let textField { return textField.text ?? "" }
        if let textView { return textView.text ?? "" }
        return selected ?? ""
    }

    func focus() {
        if let textField { textField.becomeFirstResponder() } else { textView?.becomeFirstResponder() }
    }

    func showError(_ text: String?) {
        hasError = text != nil
        error.isHidden = text == nil
        if let text, let theme { error.set(text, color: theme.error) }
        error.accessibilityTraits = .staticText
        (textField ?? textView ?? menuButton)?.accessibilityHint = text
        restyle()
    }

    private func setFocused(_ value: Bool) {
        hasFocus = value
        restyle()
        if value { onFocus?() }
    }

    /// Focused: brand border on bg. Error: red border, also while focused
    /// (design 6.9: the native decision).
    private func restyle() {
        guard let theme else { return }
        UIView.animate(withDuration: 0.15) {
            self.box.backgroundColor = self.hasFocus ? theme.bg : theme.bg2
            let border: UIColor = self.hasError ? theme.error : (self.hasFocus ? theme.brandText : theme.line)
            self.box.layer.borderColor = border.resolvedColor(with: self.traitCollection).cgColor
        }
    }

    func textViewDidChange(_ textView: UITextView) {
        placeholderLabel?.isHidden = !textView.text.isEmpty
        onChange?()
    }

    func textViewDidBeginEditing(_ textView: UITextView) { setFocused(true) }
    func textViewDidEndEditing(_ textView: UITextView) { setFocused(false) }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        restyle()
    }
}

/// A text field with the form's inner padding (12 / 14).
final class PaddedTextField: UITextField {
    var padding = UIEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)
    override func textRect(forBounds bounds: CGRect) -> CGRect { bounds.inset(by: padding) }
    override func editingRect(forBounds bounds: CGRect) -> CGRect { bounds.inset(by: padding) }
    override func placeholderRect(forBounds bounds: CGRect) -> CGRect { bounds.inset(by: padding) }
}
#endif
