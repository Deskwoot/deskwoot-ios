#if canImport(UIKit)
import UIKit
import WebKit

/// One help article (design 2.14.4). Everything is native except the
/// authored body, which is HTML (tables, images) and shows in a system web
/// view with the messenger's fonts and colors, without scripts, at its full
/// height inside the native scroll view. Links open in the in app browser.
final class ArticleViewController: MessengerScreen, WKNavigationDelegate {
    let slug: String
    let initialTitle: String?
    private let style: DesignStyle
    private let scroll: FillingScrollView
    private let category = UIStackView()
    private let categoryIcon = IconView(.folder, stroke: 1.8)
    private let categoryName = TextLabel(size: 12.5, weight: .semibold, lines: 1)
    private let titleLabel: TextLabel
    private let authorRow = UIStackView()
    private let authorFace = FaceView()
    private let authorName = TextLabel(size: 13.5, weight: .semibold, lines: 1)
    private let meta = TextLabel(size: 12.5)
    private let rule = Hairline()
    private var webView: WKWebView!
    private var webHeight: NSLayoutConstraint!
    private let status = TextLabel(size: 14)
    private let vote = UIView()
    private let voteTitle = TextLabel(size: 14, weight: .semibold)
    private let voteButtons = UIStackView()
    private let yes = VoteButton(.thumbsUp)
    private let no = VoteButton(.thumbsDown)
    private let thanks = TextLabel(size: 14, lineHeight: 1.45)
    private let openLink = TargetButton(type: .custom)
    private let ask = AskCardView()
    private let powered = PoweredByView()
    /// Empfang's and Direkt's bar under the article (design 2.14.4).
    private let askBar = UIView()
    private let askBarLine = Hairline()
    private let askBarText = UILabel()
    private let askBarButton = PrimaryButton()
    private let askBarFull = PrimaryButton(leading: .chat)
    private var article: HelpArticle?
    private var failed = false
    private var voted: Bool?
    private var loadTask: Task<Void, Never>?
    private var sizeObservation: NSKeyValueObservation?
    private var lastWidth: CGFloat = 0
    /// The body has its height: what follows it shows (no jump under it).
    private var bodyReady = false

    init(context: MessengerContext, slug: String, title: String?) {
        self.slug = slug
        initialTitle = title
        style = context.design.style
        // Direkt's sheet starts the article 6 under its head (`.art` padding-top).
        scroll = FillingScrollView(padding: UIEdgeInsets(top: style.articleAsk == .buttonBar ? 6 : 22, left: 22, bottom: 0, right: 22))
        titleLabel = TextLabel(size: style.articleTitleSize, weight: style.articleTitleWeight, lineHeight: 1.22)
        super.init(context: context)
    }

    deinit {
        loadTask?.cancel()
        sizeObservation?.invalidate()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.accessibilityIdentifier = "deskwoot.article"
        let header = installHeader(.article)
        view.addSubview(scroll)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
        ])
        if style.articleAsk == .card {
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor).isActive = true
        } else {
            setUpAskBar()
            scroll.bottomAnchor.constraint(equalTo: askBar.topAnchor).isActive = true
        }

        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.websiteDataStore = .nonPersistent()
        configuration.dataDetectorTypes = []
        webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = self
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        // Pinch zoom works; the page is as tall as its
        // content, so a zoomed page only pans sideways inside the native scroll.
        webView.scrollView.isScrollEnabled = true
        webView.scrollView.alwaysBounceVertical = false
        webView.scrollView.bounces = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.accessibilityIdentifier = "deskwoot.article.body"
        webHeight = webView.heightAnchor.constraint(equalToConstant: 1)
        webHeight.isActive = true
        // The body's height follows its content (images that load, a new width).
        sizeObservation = webView.scrollView.observe(\.contentSize, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in self?.measureBody() }
        }

        category.axis = .horizontal
        category.spacing = 6
        category.alignment = .center
        category.addArrangedSubview(categoryIcon)
        category.addArrangedSubview(categoryName)
        categoryIcon.sizeWithText(15)
        titleLabel.accessibilityTraits = .header
        authorFace.translatesAutoresizingMaskIntoConstraints = false
        authorFace.widthAnchor.constraint(equalToConstant: 32).isActive = true
        authorFace.heightAnchor.constraint(equalToConstant: 32).isActive = true
        let authorText = UIStackView(arrangedSubviews: [authorName, meta])
        authorText.axis = .vertical
        authorRow.axis = .horizontal
        authorRow.spacing = 8
        authorRow.alignment = .center
        authorRow.addArrangedSubview(authorFace)
        authorRow.addArrangedSubview(authorText)

        // The vote (design 2.14.4).
        vote.layer.cornerRadius = 14
        vote.layer.cornerCurve = .continuous
        let voteStack = UIStackView(arrangedSubviews: [voteTitle, voteButtons, thanks])
        voteStack.axis = .vertical
        voteStack.spacing = 10
        voteButtons.axis = .horizontal
        voteButtons.spacing = 8
        voteButtons.addArrangedSubview(yes)
        voteButtons.addArrangedSubview(no)
        voteButtons.addArrangedSubview(UIView())
        yes.accessibilityIdentifier = "deskwoot.article.voteYes"
        no.accessibilityIdentifier = "deskwoot.article.voteNo"
        yes.onTap = { [weak self] in self?.castVote(true) }
        no.onTap = { [weak self] in self?.castVote(false) }
        vote.addSubview(voteStack)
        voteStack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            voteStack.topAnchor.constraint(equalTo: vote.topAnchor, constant: 14),
            voteStack.bottomAnchor.constraint(equalTo: vote.bottomAnchor, constant: -14),
            voteStack.leadingAnchor.constraint(equalTo: vote.leadingAnchor, constant: 16),
            voteStack.trailingAnchor.constraint(equalTo: vote.trailingAnchor, constant: -14),
        ])
        openLink.contentHorizontalAlignment = .leading
        openLink.accessibilityIdentifier = "deskwoot.article.openInHelpCenter"
        openLink.addAction(UIAction { [weak self] _ in self?.openPublic() }, for: .touchUpInside)
        // The article's ask starts a new conversation (`articleAsk`, no draft).
        ask.onAsk = { [weak self] in self?.askAboutArticle() }
        powered.onTap = { [weak self] in if let url = self?.powered.url { self?.navigator?.open(url) } }

        let content = scroll.content
        let tail: [UIView] = style.articleAsk == .card ? [ask, FlexibleSpace(), powered, spacer(10)] : [FlexibleSpace(), spacer(10)]
        for view in [category, titleLabel, authorRow, rule, status, webView!, vote, openLink] + tail {
            content.addArrangedSubview(view)
        }
        content.setCustomSpacing(8, after: category)
        content.setCustomSpacing(12, after: titleLabel)
        content.setCustomSpacing(18, after: authorRow)
        content.setCustomSpacing(18, after: rule)
        content.setCustomSpacing(28, after: webView)
        content.setCustomSpacing(18, after: vote)
        content.setCustomSpacing(18, after: openLink)
        content.setCustomSpacing(28, after: ask)
        startObserving()
        load()
        fadeUp(content)
    }

    private func load() {
        let help = context.session.help
        let slug = self.slug
        voted = help.votes[slug]
        loadTask = Task { @MainActor [weak self] in
            let result = await help.article(slug: slug)
            guard let self else { return }
            if case .success(let article?) = result {
                self.article = article
            } else {
                self.failed = true
            }
            self.render(self.context.state)
            if let article = self.article { self.loadBody(article) }
            UIAccessibility.post(notification: .screenChanged, argument: self.titleLabel)
        }
    }

    override func render(_ state: SessionState) {
        let theme = context.theme
        view.backgroundColor = theme.bg
        let publicURL = article?.publicURL(helpCenterBaseUrl: context.config?.helpCenterBaseUrl)
        var headerContent = HeaderContent(title: strings(.help), collectionName: article?.category?.name)
        if let publicURL {
            headerContent.extra = (.external, strings(.openInHelpCenter), "deskwoot.article.external", { [weak self] in self?.navigator?.open(publicURL) })
        }
        header?.configure(headerContent, context: context)
        let loaded = article != nil
        for view in [category, authorRow, rule, webView!] { view.isHidden = !loaded }
        for view in [vote, openLink, ask] as [UIView] { view.isHidden = !(loaded && bodyReady) }
        titleLabel.isHidden = !loaded && initialTitle == nil
        titleLabel.kernEm = style.articleAsk == .card ? -0.016 : -0.012
        titleLabel.set(article?.title ?? initialTitle, color: theme.ink)
        configureAskBar()
        status.isHidden = loaded
        status.set(failed ? strings(.articleLoadError) : strings(.articleLoading), color: failed ? theme.error : theme.ink3)
        powered.configure(url: context.models?.poweredBy, strings: strings, theme: theme)
        guard let article else { return }

        category.isHidden = article.category == nil
        categoryIcon.tintColor = theme.brandText
        categoryName.set(article.category?.name, color: theme.brandText)
        authorFace.isHidden = article.authorName == nil
        if let name = article.authorName {
            authorFace.configure(.initials(People.initials(name)), theme: theme, media: nil)
        }
        authorName.set(article.authorName, color: theme.ink)
        authorName.isHidden = article.authorName == nil
        var parts: [String] = []
        if let updated = article.updatedAt ?? article.createdAt {
            parts.append(strings(.updated, context.formatting.updatedAge(updated, now: Date())))
        }
        parts.append(strings(.minRead, String(DateFormatting.readingMinutes(html: article.content))))
        meta.set(parts.joined(separator: " · "), color: theme.ink3)
        rule.backgroundColor = theme.line

        vote.backgroundColor = theme.bg2
        voteTitle.set(strings(.articleHelpful), color: theme.ink)
        yes.configure(strings(.yes), theme: theme)
        no.configure(strings(.no), theme: theme)
        voteButtons.isHidden = voted != nil
        voteTitle.isHidden = voted != nil
        thanks.isHidden = voted == nil
        thanks.set(voted == true ? strings(.feedbackThanksYes) : strings(.feedbackThanksNo), color: theme.ink2)
        openLink.isHidden = publicURL == nil || !bodyReady
        let linkFont = MessengerFont.font(13, traits: traitCollection)
        let linkText = NSMutableAttributedString(string: strings(.openOnHelpCenter) + "\u{00A0}", attributes: [
            .font: linkFont, .foregroundColor: theme.ink3,
        ])
        let arrow = NSTextAttachment()
        let side = (linkFont.pointSize * 0.9).rounded()
        arrow.image = Icon.arrowUpRight.image(side: side, color: theme.ink3, traits: traitCollection)
        arrow.bounds = CGRect(x: 0, y: (linkFont.capHeight - side) / 2, width: side, height: side)
        linkText.append(NSAttributedString(attachment: arrow))
        openLink.setAttributedTitle(linkText, for: .normal)
        openLink.accessibilityLabel = strings(.openOnHelpCenter)
        if let models = context.models {
            ask.configure(context: context, words: (strings(.stillQuestions), models.replyLine))
        }
    }

    // MARK: - The ask bar (Empfang, Direkt)

    private func setUpAskBar() {
        view.addSubview(askBar)
        askBar.addSubview(askBarLine)
        askBar.translatesAutoresizingMaskIntoConstraints = false
        askBarLine.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            askBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            askBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            askBar.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            askBarLine.topAnchor.constraint(equalTo: askBar.topAnchor),
            askBarLine.leadingAnchor.constraint(equalTo: askBar.leadingAnchor),
            askBarLine.trailingAnchor.constraint(equalTo: askBar.trailingAnchor),
        ])
        let start: () -> Void = { [weak self] in
            Haptics.tap()
            self?.askAboutArticle()
        }
        if style.articleAsk == .questionBar {
            // "Still have questions?" over the team line, a pill "Write to us"
            // (padding 12/14/12 + the home indicator/18, `e-askbar`).
            askBarText.numberOfLines = 0
            askBarButton.pill = true
            askBarButton.pillPadding = 18
            askBarButton.minHeight = 42
            askBarButton.accessibilityIdentifier = "deskwoot.ask"
            askBarButton.onTap = start
            askBarButton.setContentHuggingPriority(.required, for: .horizontal)
            askBarButton.setContentCompressionResistancePriority(.required, for: .horizontal)
            let row = UIStackView(arrangedSubviews: [askBarText, askBarButton])
            row.axis = .horizontal
            row.alignment = .center
            row.spacing = 12
            askBar.addSubview(row)
            row.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                row.topAnchor.constraint(equalTo: askBar.topAnchor, constant: 12),
                row.leadingAnchor.constraint(equalTo: askBar.leadingAnchor, constant: 18),
                row.trailingAnchor.constraint(equalTo: askBar.trailingAnchor, constant: -14),
                row.bottomAnchor.constraint(equalTo: askBar.safeAreaLayoutGuide.bottomAnchor, constant: -12),
            ])
        } else {
            // One full width button with the chat icon (padding 12/16/12, `g-askbar`).
            askBarFull.accessibilityIdentifier = "deskwoot.ask"
            askBarFull.onTap = start
            askBar.addSubview(askBarFull)
            askBarFull.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                askBarFull.topAnchor.constraint(equalTo: askBar.topAnchor, constant: 12),
                askBarFull.leadingAnchor.constraint(equalTo: askBar.leadingAnchor, constant: 16),
                askBarFull.trailingAnchor.constraint(equalTo: askBar.trailingAnchor, constant: -16),
                askBarFull.bottomAnchor.constraint(equalTo: askBar.safeAreaLayoutGuide.bottomAnchor, constant: -12),
            ])
        }
    }

    /// A question about this article carries it: its card waits above the
    /// field and the message sends it as its `context` (the web's shape).
    private func askAboutArticle() {
        let ref = article.flatMap { article in
            article.publicURL(helpCenterBaseUrl: context.config?.helpCenterBaseUrl).map { HelpArticleRef(url: $0.absoluteString, title: article.title) }
        }
        navigator?.startConversation(draft: nil, article: ref)
    }

    private func configureAskBar() {
        guard style.articleAsk != .card, let models = context.models else { return }
        let theme = context.theme
        askBar.backgroundColor = theme.bg
        askBarLine.backgroundColor = theme.line
        if style.articleAsk == .questionBar {
            let rtl = strings.isRightToLeft
            let text = NSMutableAttributedString(attributedString: .styled(
                strings(.stillQuestions) + "\n", font: MessengerFont.font(14.5, .semibold, traits: traitCollection), color: theme.ink, lineHeight: 1.35, direction: rtl ? .rightToLeft : .natural
            ))
            text.append(.styled(models.replyLine, font: MessengerFont.font(14, traits: traitCollection), color: theme.ink2, lineHeight: 1.35, direction: rtl ? .rightToLeft : .natural))
            askBarText.attributedText = text
            askBarButton.title = strings(.writeToUs)
            askBarButton.apply(theme)
        } else {
            let bot = models.people.botActive
            askBarFull.title = bot ? strings(.askAboutArticle, models.people.botName ?? models.people.businessName) : strings(.writeAboutArticle)
            askBarFull.apply(theme)
        }
    }

    // MARK: - The body

    private func loadBody(_ article: HelpArticle) {
        let base = context.config?.helpCenterBaseUrl.flatMap(URL.init(string:)) ?? context.session.baseURL
        webView.loadHTMLString(ArticleHTML.document(article.content, theme: context.theme, traits: traitCollection, rightToLeft: strings.isRightToLeft), baseURL: base)
    }

    /// The page's height, read from its scroll view: the web view is kept
    /// smaller than its content, so the content size is the document's
    /// height. No script is needed.
    private func measureBody() {
        guard let webView else { return }
        let height = ceil(webView.scrollView.contentSize.height)
        guard height > 1, abs(webHeight.constant - height) > 0.5 else { return }
        webHeight.constant = height
        guard !bodyReady else { return }
        bodyReady = true
        render(context.state)
        for view in [webView, vote, openLink, ask] as [UIView] {
            view.alpha = 0
            UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.2) { view.alpha = 1 }
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        measureBody()
    }

    /// Only the article itself loads in the web view. A tap on a link: an
    /// article of this help center opens natively, other web links in the in
    /// app browser, mail and phone links by the system, anything else not at
    /// all (an author never reaches the app's deep links).
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        if navigationAction.navigationType == .other, navigationAction.targetFrame?.isMainFrame ?? true,
           navigationAction.request.url?.scheme == "about" || navigationAction.request.url == webView.url || webView.url == nil {
            decisionHandler(.allow)
            return
        }
        decisionHandler(.cancel)
        guard navigationAction.navigationType == .linkActivated, let url = navigationAction.request.url else { return }
        switch ArticleLinks.route(url, helpCenterBaseUrl: context.config?.helpCenterBaseUrl) {
        case .article(let slug):
            navigator?.show(.article(slug: slug, title: nil), animated: true)
        case .web, .system:
            navigator?.open(url)
        case .ignore:
            break
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let width = webView.bounds.width
        guard width > 0, width != lastWidth else { return }
        lastWidth = width
        // A new width reflows the text: measure from the smallest height again.
        webHeight.constant = 1
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 50_000_000)
            self?.measureBody()
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if let article, previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle
            || previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            loadBody(article)
        }
    }

    // MARK: - Vote and links

    private func castVote(_ helpful: Bool) {
        Haptics.tap()
        voted = helpful
        render(context.state)
        Speech.announce(helpful ? strings(.feedbackThanksYes) : strings(.feedbackThanksNo))
        let help = context.session.help
        let slug = self.slug
        Task { @MainActor [weak self] in
            let ok = await help.vote(slug: slug, helpful: helpful)
            guard let self, !ok else { return }
            // A failed vote quietly brings the buttons back.
            self.voted = help.votes[slug]
            self.render(self.context.state)
        }
    }

    private func openPublic() {
        if let url = article?.publicURL(helpCenterBaseUrl: context.config?.helpCenterBaseUrl) { navigator?.open(url) }
    }
}

/// Yes or No under an article: 36 high, 1 pt line 2, the thumb and the word.
final class VoteButton: PressableControl {
    private let icon: IconView
    private let label = UILabel()
    private var theme: MessengerTheme?

    init(_ glyph: Icon) {
        icon = IconView(glyph, stroke: 1.8)
        super.init(frame: .zero)
        layer.cornerRadius = 10
        layer.cornerCurve = .continuous
        layer.borderWidth = 1
        let stack = UIStackView(arrangedSubviews: [icon, label])
        stack.spacing = 6
        stack.alignment = .center
        stack.isUserInteractionEnabled = false
        addSubview(stack)
        for view in [stack, icon] { view.translatesAutoresizingMaskIntoConstraints = false }
        icon.sizeWithText(16, maxScale: MessengerFont.chromeScale)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -14),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            heightAnchor.constraint(greaterThanOrEqualToConstant: 36),
        ])
    }

    func configure(_ text: String, theme: MessengerTheme) {
        self.theme = theme
        accessibilityLabel = text
        restyle(pressed: false)
        label.attributedText = .styled(text, font: MessengerFont.font(13.5, .semibold, maxScale: MessengerFont.chromeScale), color: theme.ink)
    }

    private func restyle(pressed: Bool) {
        guard let theme else { return }
        backgroundColor = theme.bg
        layer.borderColor = (pressed ? theme.brandText : theme.line2).resolvedColor(with: traitCollection).cgColor
        icon.tintColor = pressed ? theme.brandText : theme.ink2
    }

    override func applyPressed(_ pressed: Bool) { restyle(pressed: pressed) }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        restyle(pressed: isHighlighted)
    }
}

/// The article body as a page: the help center's HTML with the messenger's
/// type and colors (design 2.14.4), no scripts, no foreign frames.
enum ArticleHTML {
    @MainActor
    static func document(_ body: String, theme: MessengerTheme, traits: UITraitCollection, rightToLeft: Bool) -> String {
        func css(_ color: UIColor) -> String {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            color.resolvedColor(with: traits).getRed(&r, green: &g, blue: &b, alpha: &a)
            return "rgba(\(Int(r * 255)),\(Int(g * 255)),\(Int(b * 255)),\(String(format: "%.3f", a)))"
        }
        let base = UIFontMetrics(forTextStyle: .body).scaledValue(for: 15, compatibleWith: traits).clamped(to: 15...36)
        let scale = base / 15
        func px(_ value: CGFloat) -> String { String(format: "%.1fpx", value * scale) }
        let style = """
        html { -webkit-text-size-adjust: 100%; }
        body { margin: 0; padding: 0; background: transparent; color: \(css(theme.ink)); font-family: -apple-system, system-ui, sans-serif; font-size: \(px(15)); line-height: 1.62; overflow-wrap: anywhere; }
        p { margin: \(px(16)) 0 0; } body > *:first-child { margin-top: 0; }
        h1, h2, h3 { font-size: \(px(17)); font-weight: 700; line-height: 1.3; letter-spacing: -0.005em; margin: \(px(26)) 0 0; }
        h4 { font-size: \(px(15)); font-weight: 700; margin: \(px(20)) 0 0; }
        a { color: \(css(theme.brandText)); font-weight: 600; text-decoration: underline; text-underline-offset: 2px; text-decoration-thickness: 1px; }
        ul { margin: \(px(12)) 0 0; padding-inline-start: \(px(20)); } ul > li { margin-top: \(px(6)); } li::marker { color: \(css(theme.ink3)); }
        ol { list-style: none; counter-reset: step; margin: \(px(12)) 0 0; padding: 0; }
        ol > li { counter-increment: step; position: relative; padding-inline-start: \(px(36)); margin-top: \(px(12)); min-height: \(px(26)); }
        ol > li::before { content: counter(step); position: absolute; inset-inline-start: 0; top: 0; width: \(px(24)); height: \(px(24)); border-radius: 50%; background: \(css(theme.brandSoft)); color: \(css(theme.brandText)); font-size: \(px(12.5)); font-weight: 700; display: flex; align-items: center; justify-content: center; }
        img { max-width: 100%; height: auto; border-radius: 12px; display: block; margin: \(px(16)) 0 0; }
        blockquote { margin: \(px(16)) 0 0; padding-inline-start: \(px(14)); border-inline-start: 3px solid \(css(theme.line2)); color: \(css(theme.ink2)); }
        code { font-family: ui-monospace, Menlo, monospace; font-size: \(px(13)); background: \(css(theme.bg2)); padding: 1px 5px; border-radius: 6px; }
        pre { background: \(css(theme.bg2)); padding: 12px; border-radius: 10px; overflow-x: auto; margin: \(px(16)) 0 0; } pre code { padding: 0; background: none; }
        table { display: block; overflow-x: auto; border-collapse: collapse; font-size: \(px(13.5)); margin-top: \(px(16)); }
        td, th { border: 1px solid \(css(theme.line)); padding: 6px 10px; text-align: start; vertical-align: top; }
        hr { border: none; border-top: 1px solid \(css(theme.line)); margin: \(px(22)) 0; }
        mark { background: \(css(theme.brandSoft)); color: inherit; }
        """
        let policy = "default-src 'none'; img-src https: http: data:; style-src 'unsafe-inline'; font-src data:"
        let scheme = traits.userInterfaceStyle == .dark ? "dark" : "light"
        return """
        <!doctype html><html dir="\(rightToLeft ? "rtl" : "ltr")"><head><meta charset="utf-8">
        <meta name="color-scheme" content="\(scheme)">
        <meta name="viewport" content="width=device-width, initial-scale=1, minimum-scale=1, maximum-scale=4">
        <meta http-equiv="Content-Security-Policy" content="\(policy)">
        <style>\(style)</style></head><body>\(sanitized(body))</body></html>
        """
    }

    /// The help center's allow list (design 2.14.4, `ArticleDetailView.tsx`
    /// ALLOWED_TAGS and ALLOWED_ATTR), as on the web: these tags and these
    /// attributes stay, links and images only with a safe address; every
    /// other tag goes (its text stays), scripts, styles and frames go with
    /// their content.
    static func sanitized(_ html: String) -> String {
        ArticleSanitizer.clean(html)
    }
}
#endif
