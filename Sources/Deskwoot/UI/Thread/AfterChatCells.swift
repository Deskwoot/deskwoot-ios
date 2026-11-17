#if canImport(UIKit)
import UIKit

/// What the rating card and the transcript offer keep while the visitor
/// fills them in (the thread owns it, so cell reuse loses nothing).
@MainActor
final class AfterChatState {
    var rating: Int? { didSet { onStore?() } }
    var comment = "" { didSet { onStore?() } }
    var transcriptEmail = "" { didSet { onStore?() } }
    /// The screen keeps these per conversation across a rebuild.
    var onStore: (() -> Void)?
    /// "Failed. Retry" shows 3 s, then the offer again (design 2.13.5).
    var transcriptFailedUntil: Date?
    var onChange: (() -> Void)?
    var submitCsat: ((Int, String) -> Void)?
    var requestTranscript: ((String?) -> Void)?

    func reset() {
        rating = nil
        comment = ""
        transcriptEmail = ""
        transcriptFailedUntil = nil
    }
}

/// The rating card (design 2.13.4): the prompt, 5 glyphs in the inbox's
/// style, an optional comment and Submit; then the thanks.
final class CsatCell: UICollectionViewCell, UITextViewDelegate {
    static let reuseId = "csat"
    private let card = UIView()
    private let stack = UIStackView()
    private let title = UILabel()
    private let sub = UILabel()
    private let glyphRow = UIStackView()
    private var glyphs: [UIButton] = []
    private let comment = UITextView()
    private let placeholder = UILabel()
    private let error = UILabel()
    private let submit = PrimaryButton()
    private let thanks = UILabel()
    private let thanksSub = UILabel()
    private weak var state: AfterChatState?
    private var style: CsatConfig.RatingStyle = .stars
    private weak var env: ThreadEnvironment?

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.addSubview(card)
        card.layer.cornerRadius = 14
        card.layer.cornerCurve = .continuous
        card.layer.borderWidth = 1
        card.addSubview(stack)
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 0
        for label in [title, sub, error, thanks, thanksSub] {
            label.numberOfLines = 0
            label.textAlignment = .center
            label.adjustsFontForContentSizeCategory = true
        }
        glyphRow.axis = .horizontal
        glyphRow.spacing = 8
        for index in 1...5 {
            let button = TargetButton(type: .custom)
            button.tag = index
            button.accessibilityIdentifier = "deskwoot.csat.rating.\(index)"
            button.addAction(UIAction { [weak self] _ in self?.rate(index) }, for: .touchUpInside)
            button.translatesAutoresizingMaskIntoConstraints = false
            button.widthAnchor.constraint(equalToConstant: 44).isActive = true
            button.heightAnchor.constraint(equalToConstant: 44).isActive = true
            glyphRow.addArrangedSubview(button)
            glyphs.append(button)
        }
        glyphRow.spacing = 0
        comment.isScrollEnabled = false
        comment.delegate = self
        comment.layer.cornerRadius = 12
        comment.layer.borderWidth = 1
        comment.textContainerInset = UIEdgeInsets(top: 12, left: 10, bottom: 12, right: 10)
        comment.adjustsFontForContentSizeCategory = true
        comment.accessibilityIdentifier = "deskwoot.csat.feedback"
        comment.addSubview(placeholder)
        placeholder.isAccessibilityElement = false
        submit.accessibilityIdentifier = "deskwoot.csat.submit"
        submit.onTap = { [weak self] in
            guard let self, let state = self.state, let rating = state.rating else { return }
            Haptics.tap()
            self.endEditing(true)
            state.submitCsat?(rating, state.comment)
        }
        for view in [title, sub, glyphRow, comment, error, submit, thanks, thanksSub] { stack.addArrangedSubview(view) }
        stack.setCustomSpacing(4, after: title)
        stack.setCustomSpacing(10, after: sub)
        stack.setCustomSpacing(8, after: glyphRow)
        stack.setCustomSpacing(12, after: comment)
        stack.setCustomSpacing(8, after: error)
        stack.setCustomSpacing(4, after: thanks)
        for view in [card, stack, comment, placeholder] { view.translatesAutoresizingMaskIntoConstraints = false }
        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: contentView.topAnchor),
            card.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            card.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            card.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 20),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -20),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -20),
            comment.widthAnchor.constraint(equalTo: stack.widthAnchor),
            comment.heightAnchor.constraint(greaterThanOrEqualToConstant: 48),
            submit.widthAnchor.constraint(greaterThanOrEqualToConstant: 120),
            title.widthAnchor.constraint(equalTo: stack.widthAnchor),
            sub.widthAnchor.constraint(equalTo: stack.widthAnchor),
            thanks.widthAnchor.constraint(equalTo: stack.widthAnchor),
            thanksSub.widthAnchor.constraint(equalTo: stack.widthAnchor),
            error.widthAnchor.constraint(equalTo: stack.widthAnchor),
            placeholder.topAnchor.constraint(equalTo: comment.topAnchor, constant: 12),
            placeholder.leadingAnchor.constraint(equalTo: comment.leadingAnchor, constant: 14),
            placeholder.trailingAnchor.constraint(lessThanOrEqualTo: comment.trailingAnchor, constant: -14),
        ])
        accessibilityIdentifier = "deskwoot.csat"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(thread: ThreadState, config: WidgetConfig, state: AfterChatState, env: ThreadEnvironment) {
        self.state = state
        self.env = env
        style = config.csat.ratingStyle
        let theme = env.theme
        let strings = env.strings
        card.backgroundColor = theme.bg
        card.layer.borderColor = theme.line.resolvedColor(with: traitCollection).cgColor
        theme.applySmallShadow(to: card.layer, traits: traitCollection)
        let done = thread.csatState == .submitted
        for view in [title, sub, glyphRow, comment, submit] { view.setShown(!done) }
        error.setShown(!done && thread.csatState == .failed)
        thanks.setShown(done)
        thanksSub.setShown(done)
        thanks.attributedText = env.text(strings(.csatThankYou), font: MessengerFont.font(15, .semibold, traits: traitCollection), color: theme.ink, alignment: .center)
        thanksSub.attributedText = env.text(strings(.csatFeedbackHelps), font: MessengerFont.font(13, traits: traitCollection), color: theme.ink2, alignment: .center)
        let prompt = config.csat.promptText ?? strings(.csatPrompt)
        title.attributedText = env.text(prompt, font: MessengerFont.font(15, .semibold, traits: traitCollection), color: theme.ink, alignment: .center)
        let kind: String
        switch style {
        case .stars: kind = strings(.csatStar)
        case .hearts: kind = strings(.csatHeart)
        case .fire, .smileys: kind = strings(.csatRating)
        }
        sub.attributedText = env.text(strings(.csatTap, kind), font: MessengerFont.font(13, traits: traitCollection), color: theme.ink2, alignment: .center)
        let font = MessengerFont.font(15, traits: traitCollection)
        comment.font = font
        comment.textColor = theme.ink
        comment.tintColor = theme.brandText
        comment.backgroundColor = theme.bg2
        comment.layer.borderColor = theme.line.resolvedColor(with: traitCollection).cgColor
        if comment.text != state.comment { comment.text = state.comment }
        comment.accessibilityLabel = strings(.csatFeedbackPlaceholder)
        placeholder.text = strings(.csatFeedbackPlaceholder)
        placeholder.font = font
        placeholder.textColor = theme.ink3
        placeholder.isHidden = !state.comment.isEmpty
        error.attributedText = env.text(strings(.csatSubmitError), font: env.fonts.small, color: theme.error, alignment: .center)
        let sending = thread.csatState == .sending
        submit.title = sending ? strings(.csatSubmitting) : strings(.csatSubmit)
        submit.apply(theme)
        submit.isEnabled = state.rating != nil && !sending
        updateGlyphs(env: env)
    }

    private func updateGlyphs(env: ThreadEnvironment) {
        let theme = env.theme
        let rating = state?.rating
        let smileys = ["😡", "🙁", "😐", "🙂", "😍"]
        for (offset, button) in glyphs.enumerated() {
            let value = offset + 1
            let chosen: Bool
            let glyph: String
            switch style {
            case .stars:
                chosen = rating.map { value <= $0 } ?? false
                glyph = chosen ? "★" : "☆"
            case .hearts:
                chosen = rating.map { value <= $0 } ?? false
                glyph = chosen ? "♥" : "♡"
            case .fire:
                chosen = rating == value
                glyph = "🔥"
            case .smileys:
                chosen = rating == value
                glyph = smileys[offset]
            }
            let color: UIColor = chosen ? theme.brandText : theme.ink3
            button.setAttributedTitle(NSAttributedString(string: glyph, attributes: [.font: UIFont.systemFont(ofSize: 26), .foregroundColor: color]), for: .normal)
            button.alpha = rating == nil || chosen ? 1 : 0.4
            button.transform = chosen ? CGAffineTransform(scaleX: 1.15, y: 1.15) : .identity
            button.accessibilityLabel = env.strings(.csatRateAria, String(value), "5")
            button.accessibilityTraits = chosen && rating == value ? [.button, .selected] : .button
        }
    }

    private func rate(_ value: Int) {
        guard let env, let state else { return }
        Haptics.tap()
        state.rating = value
        UIView.animate(withDuration: 0.15) { self.updateGlyphs(env: env) }
        submit.isEnabled = true
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard let env else { return }
        card.layer.borderColor = env.theme.line.resolvedColor(with: traitCollection).cgColor
        comment.layer.borderColor = env.theme.line.resolvedColor(with: traitCollection).cgColor
        env.theme.applySmallShadow(to: card.layer, traits: traitCollection)
    }

    func textViewDidChange(_ textView: UITextView) {
        state?.comment = textView.text
        placeholder.isHidden = !textView.text.isEmpty
        state?.onChange?()
    }
}

/// The offer to mail the conversation (design 2.13.5).
final class TranscriptCell: UICollectionViewCell, UITextFieldDelegate {
    /// The link's 44 pt target reaches past the cell's edge.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        super.point(inside: point, with: event) || linkTarget(at: point, with: event) != nil
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        linkTarget(at: point, with: event) ?? super.hitTest(point, with: event)
    }

    private func linkTarget(at point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !link.isHidden, link.isEnabled, isUserInteractionEnabled else { return nil }
        return link.point(inside: convert(point, to: link), with: event) ? link : nil
    }

    static let reuseId = "transcript"
    private let banner = UIView()
    private let stack = HitStack()
    private let text = UILabel()
    private let link = TargetButton(type: .custom)
    private let emailRow = UIStackView()
    private let email = PaddedTextField()
    private let send = PrimaryButton()
    private weak var state: AfterChatState?
    private weak var env: ThreadEnvironment?
    private var transcript: TranscriptState = .idle

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.addSubview(banner)
        banner.layer.cornerRadius = 14
        banner.layer.cornerCurve = .continuous
        banner.addSubview(stack)
        stack.axis = .vertical
        stack.spacing = 4
        stack.alignment = .leading
        text.numberOfLines = 0
        link.contentHorizontalAlignment = .leading
        // While the stack folds the link away its title must not spill over the text.
        link.clipsToBounds = true
        link.titleLabel?.numberOfLines = 0
        link.accessibilityIdentifier = "deskwoot.transcript.send"
        link.addAction(UIAction { [weak self] _ in
            Haptics.tap()
            self?.state?.requestTranscript?(nil)
        }, for: .touchUpInside)
        email.layer.cornerRadius = 12
        email.layer.borderWidth = 1
        email.keyboardType = .emailAddress
        email.textContentType = .emailAddress
        email.autocapitalizationType = .none
        email.autocorrectionType = .no
        email.returnKeyType = .send
        email.delegate = self
        email.accessibilityIdentifier = "deskwoot.transcript.email"
        email.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.state?.transcriptEmail = self.email.text ?? ""
            self.send.isEnabled = Self.looksValid(self.email.text ?? "")
        }, for: .editingChanged)
        send.accessibilityIdentifier = "deskwoot.transcript.emailSend"
        send.compact = true
        send.setContentCompressionResistancePriority(.required, for: .horizontal)
        send.onTap = { [weak self] in self?.sendEmail() }
        emailRow.axis = .horizontal
        emailRow.spacing = 8
        emailRow.addArrangedSubview(email)
        emailRow.addArrangedSubview(send)
        for view in [text, link, emailRow] { stack.addArrangedSubview(view) }
        stack.setCustomSpacing(8, after: link)
        for view in [banner, stack] { view.translatesAutoresizingMaskIntoConstraints = false }
        NSLayoutConstraint.activate([
            banner.topAnchor.constraint(equalTo: contentView.topAnchor),
            banner.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            banner.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            banner.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            stack.topAnchor.constraint(equalTo: banner.topAnchor, constant: 12),
            stack.leadingAnchor.constraint(equalTo: banner.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: banner.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: banner.bottomAnchor, constant: -12),
            emailRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            email.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            send.widthAnchor.constraint(greaterThanOrEqualToConstant: 80),
        ])
        send.setContentHuggingPriority(.required, for: .horizontal)
        accessibilityIdentifier = "deskwoot.transcript"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    static func looksValid(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespaces).range(of: "^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$", options: .regularExpression) != nil
    }

    func configure(thread: ThreadState, state: AfterChatState, env: ThreadEnvironment) {
        self.state = state
        self.env = env
        let previous = transcript
        transcript = thread.transcriptState
        let theme = env.theme
        let strings = env.strings
        banner.backgroundColor = theme.bg2
        let small = MessengerFont.font(13, traits: traitCollection)
        let strong = MessengerFont.font(13, .semibold, traits: traitCollection)
        let failedShowing = (state.transcriptFailedUntil ?? .distantPast) > Date()
        emailRow.setShown(transcript == .needsEmail)
        link.setShown(transcript != .sent && transcript != .needsEmail)
        link.isEnabled = true
        link.alpha = 1
        func linkTitle(_ title: String, underline: Bool) {
            var attributes: [NSAttributedString.Key: Any] = [.font: strong, .foregroundColor: theme.brandText]
            if underline { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
            link.setAttributedTitle(NSAttributedString(string: title, attributes: attributes), for: .normal)
            link.accessibilityLabel = title
        }
        switch transcript {
        case .sent:
            text.attributedText = env.text(strings(.transcriptSent), font: strong, color: theme.ok, lineHeight: 1.5)
        case .sending:
            text.attributedText = env.text(strings(.transcriptOffer), font: small, color: theme.ink3, lineHeight: 1.5)
            linkTitle(strings(.transcriptSending), underline: false)
            link.isEnabled = false
            link.alpha = 0.6
        case .needsEmail:
            text.attributedText = env.text(strings(.transcriptNeedEmail), font: small, color: theme.ink3, lineHeight: 1.5)
            email.font = MessengerFont.font(15, traits: traitCollection)
            email.textColor = theme.ink
            email.tintColor = theme.brandText
            email.backgroundColor = theme.bg
            email.layer.borderColor = theme.line.resolvedColor(with: traitCollection).cgColor
            email.attributedPlaceholder = NSAttributedString(string: strings(.emailPlaceholder), attributes: [.foregroundColor: theme.ink3])
            email.accessibilityLabel = strings(.transcriptNeedEmail)
            if email.text != state.transcriptEmail { email.text = state.transcriptEmail }
            send.title = strings(.send)
            send.apply(theme)
            send.isEnabled = Self.looksValid(state.transcriptEmail)
            // The field takes the focus at once (design 2.13.5), only on
            // screen (the measuring copy has no window) and only on arrival.
            if previous != .needsEmail {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.window != nil, self.transcript == .needsEmail else { return }
                    self.email.becomeFirstResponder()
                }
            }
        case .failed where failedShowing:
            text.attributedText = env.text(strings(.transcriptOffer), font: small, color: theme.ink3, lineHeight: 1.5)
            linkTitle(strings(.transcriptRetry), underline: true)
        case .idle, .failed:
            text.attributedText = env.text(strings(.transcriptOffer), font: small, color: theme.ink3, lineHeight: 1.5)
            linkTitle(strings(.transcriptSend), underline: true)
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if let env { email.layer.borderColor = env.theme.line.resolvedColor(with: traitCollection).cgColor }
    }

    private func sendEmail() {
        guard let state, Self.looksValid(state.transcriptEmail) else { return }
        Haptics.tap()
        endEditing(true)
        state.requestTranscript?(state.transcriptEmail.trimmingCharacters(in: .whitespaces))
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        sendEmail()
        return false
    }
}
#endif
