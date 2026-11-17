#if canImport(UIKit)
import UIKit

/// The help's start (design 2.14.1, 2.14.2): the search, then the topics and
/// suggested articles, or the search's results with the ask card. Klartext
/// puts it under its top bar with "Help" selected and a big title; Empfang
/// in its band hero with the tab bar; Direkt in a sheet over the chat.
final class HelpViewController: MessengerScreen, StartScreen {
    private var topBar: KlartextTopBar?
    private var hero: EmpfangHero?
    private let scroll: FillingScrollView
    private let titleLabel = TextLabel(size: 28, weight: .semibold, lineHeight: 1.14)
    private let ownSearch = HelpSearchField()
    private let body = UIStackView()
    private let powered = PoweredByView()
    private let focusSearch: Bool
    private let kind: DesignKind
    private var collections: [HelpCollection]?
    private var results: [HelpArticleSummary]?
    private var searchFailed = false
    private var searching = false
    private var searchTask: Task<Void, Never>?
    private var loadTask: Task<Void, Never>?
    /// What the body was last built from: a session change that changes
    /// none of it rebuilds nothing.
    private var bodyKey = ""

    init(context: MessengerContext, focusSearch: Bool) {
        self.focusSearch = focusSearch
        kind = context.design.kind
        switch kind {
        case .klartext: scroll = FillingScrollView(padding: UIEdgeInsets(top: 18, left: 20, bottom: 0, right: 20))
        case .empfang: scroll = FillingScrollView(padding: UIEdgeInsets(top: 14, left: 14, bottom: 0, right: 14))
        case .direkt: scroll = FillingScrollView(padding: UIEdgeInsets(top: 4, left: 18, bottom: 0, right: 18))
        }
        super.init(context: context)
    }

    deinit {
        searchTask?.cancel()
        loadTask?.cancel()
    }

    /// The search field: in Empfang's hero, else on the page.
    private var search: HelpSearchField { hero?.search ?? ownSearch }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.accessibilityIdentifier = "deskwoot.help"
        let top: UIView
        switch kind {
        case .klartext:
            let bar = KlartextTopBar(context: context, selected: 1)
            bar.onClose = { [weak self] in self?.navigator?.close() }
            bar.onSection = { [weak self] index in if index == 0 { self?.navigator?.show(.start, animated: false) } }
            topBar = bar
            top = bar
            view.addSubview(bar)
        case .empfang:
            let field = EmpfangHero(help: true)
            field.onClose = { [weak self] in self?.navigator?.close() }
            hero = field
            top = field
            view.addSubview(field)
        case .direkt:
            top = installHeader(.help)
        }
        view.addSubview(scroll)
        let bar = installSectionBar(.help)
        top.translatesAutoresizingMaskIntoConstraints = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        if kind != .direkt {
            NSLayoutConstraint.activate([
                top.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
                top.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                top.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            ])
        }
        let keyboardBottom = scroll.bottomAnchor.constraint(lessThanOrEqualTo: view.keyboardLayoutGuide.topAnchor)
        let bottom = scroll.bottomAnchor.constraint(equalTo: bar.topAnchor)
        bottom.priority = .defaultHigh
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: top.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            keyboardBottom,
            bottom,
        ])
        body.axis = .vertical
        let content = scroll.content
        switch kind {
        case .klartext:
            titleLabel.kernEm = -0.018
            titleLabel.accessibilityTraits = .header
            content.addArrangedSubview(titleLabel)
            content.setCustomSpacing(10, after: titleLabel)
            content.addArrangedSubview(ownSearch)
            content.addArrangedSubview(body)
        case .empfang:
            body.spacing = 12
            content.spacing = 12
            content.addArrangedSubview(body)
        case .direkt:
            content.addArrangedSubview(ownSearch)
            content.addArrangedSubview(body)
        }
        content.addArrangedSubview(FlexibleSpace())
        if kind == .direkt {
            content.addArrangedSubview(spacer(16))
        } else {
            content.addArrangedSubview(powered)
            content.setCustomSpacing(0, after: powered)
            content.addArrangedSubview(spacer(10))
        }
        powered.onTap = { [weak self] in if let url = self?.powered.url { self?.navigator?.open(url) } }
        search.onChange = { [weak self] text in self?.queryChanged(text) }
        startObserving()
        loadCollections()
        if !context.helpQuery.trimmingCharacters(in: .whitespaces).isEmpty { runSearch(context.helpQuery) }
        fadeUp(content)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if focusSearch { search.field.becomeFirstResponder() }
    }

    override func render(_ state: SessionState) {
        refreshSectionBar()
        let theme = context.theme
        view.backgroundColor = kind == .empfang ? theme.eCanvas : theme.bg
        topBar?.apply(context)
        hero?.configure(context: context)
        header?.configure(HeaderContent(title: strings(.help), showsBack: false), context: context)
        titleLabel.set(strings(.helpTitle), color: theme.ink)
        if hero == nil { ownSearch.configure(context: context, text: context.helpQuery) }
        powered.configure(url: context.models?.poweredBy, strings: strings, theme: theme)
        renderBody()
    }

    private func loadCollections() {
        let help = context.session.help
        loadTask = Task { @MainActor [weak self] in
            let result = await help.collections()
            guard let self else { return }
            switch result {
            case .success(let list):
                self.collections = list
            case .failure, .networkFailure:
                self.collections = []
            }
            self.renderBody()
        }
    }

    private func queryChanged(_ text: String) {
        context.helpQuery = text
        searchTask?.cancel()
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty {
            results = nil
            searchFailed = false
            searching = false
            renderBody()
            return
        }
        // 250 ms after the last key (design 2.14.2).
        searchTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            self?.runSearch(query)
        }
    }

    private func runSearch(_ query: String) {
        searching = true
        renderBody()
        let help = context.session.help
        searchTask = Task { @MainActor [weak self] in
            let result = await help.search(query)
            guard let self, !Task.isCancelled, self.context.helpQuery.trimmingCharacters(in: .whitespacesAndNewlines) == query.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
            self.searching = false
            switch result {
            case .success(let hits):
                self.results = hits
                self.searchFailed = false
            case .failure, .networkFailure:
                self.results = []
                self.searchFailed = true
            }
            self.renderBody()
            let count = self.results?.count ?? 0
            Speech.announce(count == 1 ? self.strings(.resultsForOne, query) : self.strings(.resultsFor, String(count), query))
        }
    }

    // MARK: - The body

    private var collectionLook: HelpRowLook {
        switch kind {
        case .klartext: return .klartext
        case .empfang: return .empfangCollection
        case .direkt: return .direktCollection
        }
    }

    private var articleLook: HelpRowLook {
        switch kind {
        case .klartext: return .klartext
        case .empfang: return .empfangArticle
        case .direkt: return .direktArticle
        }
    }

    /// The space before a section: 26 in Klartext, 22 in Direkt's sheets,
    /// Empfang's cards stand 12 apart (the body's gap).
    private var sectionGap: CGFloat { kind == .direkt ? 22 : 26 }

    private func renderBody() {
        let theme = context.theme
        let query = context.helpQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let suggestedIds = context.session.help.suggestedArticles.map(\.id)
        let key = [
            query, strings.language, theme.brandColor, String(searching), String(searchFailed),
            collections.map { $0.map(\.id).joined(separator: ",") } ?? "loading",
            results.map { $0.map(\.id).joined(separator: ",") } ?? "none",
            suggestedIds.joined(separator: ","),
        ].joined(separator: "|")
        guard key != bodyKey else { return }
        bodyKey = key
        body.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if !query.isEmpty {
            renderResults(query: query, theme: theme)
            return
        }
        guard let collections else {
            body.addArrangedSubview(SkeletonRows(theme: theme))
            return
        }
        let suggested = context.session.help.suggestedArticles
        if kind == .empfang {
            if !collections.isEmpty {
                body.addArrangedSubview(empfangLabel(strings(.topics), theme: theme))
                for collection in collections { body.addArrangedSubview(collectionRow(collection, separator: false)) }
            }
            if !suggested.isEmpty {
                let label = empfangLabel(strings(.suggested), theme: theme)
                if let last = body.arrangedSubviews.last { body.setCustomSpacing(18, after: last) }
                body.addArrangedSubview(label)
                body.addArrangedSubview(articleCard(suggested, showsDescription: false, query: nil, theme: theme))
            }
            return
        }
        if !collections.isEmpty {
            body.addArrangedSubview(spacer(sectionGap))
            body.addArrangedSubview(sectionLabel(strings(.topics), theme: theme))
            body.addArrangedSubview(spacer(kind == .direkt ? 4 : 2))
            for (index, collection) in collections.enumerated() {
                body.addArrangedSubview(collectionRow(collection, separator: index < collections.count - 1))
            }
        }
        if !suggested.isEmpty {
            body.addArrangedSubview(spacer(sectionGap))
            body.addArrangedSubview(sectionLabel(strings(.suggested), theme: theme))
            body.addArrangedSubview(spacer(kind == .direkt ? 4 : 2))
            addArticleRows(suggested, showsDescription: false, query: nil)
        }
    }

    private func renderResults(query: String, theme: MessengerTheme) {
        if searching && results == nil {
            body.addArrangedSubview(SkeletonRows(theme: theme))
            return
        }
        let hits = results ?? []
        if kind != .empfang { body.addArrangedSubview(spacer(22)) }
        if searchFailed {
            body.addArrangedSubview(emptyLine(strings(.searchError), color: theme.error))
        } else if hits.isEmpty {
            body.addArrangedSubview(emptyLine(strings(.noResults, query), color: theme.ink2))
        } else {
            let label = hits.count == 1 ? strings(.resultsForOne, query) : strings(.resultsFor, String(hits.count), query)
            if kind == .empfang {
                body.addArrangedSubview(empfangLabel(label, theme: theme))
                body.addArrangedSubview(articleCard(hits, showsDescription: true, query: query, theme: theme))
            } else {
                body.addArrangedSubview(sectionLabel(label, theme: theme))
                body.addArrangedSubview(spacer(2))
                addArticleRows(hits, showsDescription: true, query: query)
            }
        }
        let askDraft: () -> Void = { [weak self] in
            guard let self else { return }
            self.navigator?.startConversation(draft: self.context.helpQuery.trimmingCharacters(in: .whitespacesAndNewlines), article: nil)
        }
        if kind == .empfang, let models = context.models {
            let ask = EmpfangAskCard()
            ask.accessibilityIdentifier = "deskwoot.ask"
            ask.configure(title: strings(.nothingFitting), text: models.botAnswers ?? models.replyLine, label: models.askButton, theme: theme)
            ask.onTap = {
                Haptics.tap()
                askDraft()
            }
            body.addArrangedSubview(ask)
            return
        }
        body.addArrangedSubview(spacer(14))
        let ask = AskCardView()
        ask.configure(context: context)
        ask.onAsk = askDraft
        body.addArrangedSubview(ask)
    }

    private func collectionRow(_ collection: HelpCollection, separator: Bool) -> HelpRowView {
        let row = HelpRowView(look: collectionLook)
        row.configureCollection(collection, context: context, separator: separator)
        row.onTap = { [weak self] in self?.navigator?.show(.collection(collection), animated: true) }
        return row
    }

    private func addArticleRows(_ articles: [HelpArticleSummary], showsDescription: Bool, query: String?) {
        for (index, article) in articles.enumerated() {
            let row = HelpRowView(look: articleLook)
            // Klartext draws the line under a row, Direkt above the next one.
            let line = articleLook.line == .above ? index > 0 : index < articles.count - 1
            row.configureArticle(article, showsDescription: showsDescription, highlight: query, context: context, separator: line)
            row.onTap = { [weak self] in self?.navigator?.show(.article(slug: article.slug, title: article.title), animated: true) }
            body.addArrangedSubview(row)
        }
    }

    /// Empfang: the articles inside one card (`.e-arts`, padding 4/6).
    private func articleCard(_ articles: [HelpArticleSummary], showsDescription: Bool, query: String?, theme: MessengerTheme) -> EmpfangCard {
        let card = EmpfangCard(padding: NSDirectionalEdgeInsets(top: 4, leading: 6, bottom: 4, trailing: 6))
        card.apply(theme)
        for (index, article) in articles.enumerated() {
            let row = HelpRowView(look: .empfangArticle)
            row.configureArticle(article, showsDescription: showsDescription, highlight: query, context: context, separator: index > 0)
            row.onTap = { [weak self] in self?.navigator?.show(.article(slug: article.slug, title: article.title), animated: true) }
            card.stack.addArrangedSubview(row)
        }
        return card
    }

    /// Empfang's section title (`.e-sec-t`: 13/600 ink 2, padding 6/4/0).
    private func empfangLabel(_ text: String, theme: MessengerTheme) -> UIView {
        let label = sectionLabel(text, theme: theme)
        let wrap = UIView()
        wrap.addSubview(label)
        label.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: wrap.topAnchor, constant: 6),
            label.bottomAnchor.constraint(equalTo: wrap.bottomAnchor),
            label.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: 4),
            label.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -4),
        ])
        return wrap
    }

    /// `.empty`: padding 22/4, 14.5/1.5.
    private func emptyLine(_ text: String, color: UIColor) -> UIView {
        let line = TextLabel(size: 14.5, lineHeight: 1.5)
        line.set(text, color: color)
        guard kind == .empfang else { return line }
        let wrap = UIView()
        wrap.addSubview(line)
        line.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            line.topAnchor.constraint(equalTo: wrap.topAnchor, constant: 22),
            line.bottomAnchor.constraint(equalTo: wrap.bottomAnchor, constant: -22),
            line.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: 4),
            line.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -4),
        ])
        return wrap
    }
}

/// One collection's articles (design 2.14.3). Klartext: the name as a big
/// title over "description · count"; Empfang: the name in the bar, the
/// intro as 2 sentences, the articles in one card; Direkt: a sheet titled
/// with the name, the intro, the rows.
final class CollectionViewController: MessengerScreen {
    let collection: HelpCollection
    private let kind: DesignKind
    private let scroll: FillingScrollView
    private let name = TextLabel(size: 24, weight: .semibold)
    private let intro = TextLabel(size: 14, lineHeight: 1.5)
    private let rows = UIStackView()
    private let powered = PoweredByView()
    private var articles: [HelpArticleSummary]?
    private var failed = false
    private var loadTask: Task<Void, Never>?

    init(context: MessengerContext, collection: HelpCollection) {
        self.collection = collection
        kind = context.design.kind
        switch kind {
        case .klartext: scroll = FillingScrollView(padding: UIEdgeInsets(top: 18, left: 20, bottom: 0, right: 20))
        case .empfang: scroll = FillingScrollView(padding: UIEdgeInsets(top: 14, left: 14, bottom: 0, right: 14))
        case .direkt: scroll = FillingScrollView(padding: UIEdgeInsets(top: 4, left: 18, bottom: 0, right: 18))
        }
        super.init(context: context)
    }

    deinit { loadTask?.cancel() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.accessibilityIdentifier = "deskwoot.collection"
        let header = installHeader(.collection)
        view.addSubview(scroll)
        let bar = installSectionBar(.help)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bar.topAnchor),
        ])
        rows.axis = .vertical
        let content = scroll.content
        switch kind {
        case .klartext:
            name.kernEm = -0.015
            name.accessibilityTraits = .header
            content.addArrangedSubview(name)
            content.setCustomSpacing(6, after: name)
            content.addArrangedSubview(intro)
            content.setCustomSpacing(14, after: intro)
        case .empfang:
            content.spacing = 12
            content.addArrangedSubview(padded(intro, NSDirectionalEdgeInsets(top: 4, leading: 4, bottom: 2, trailing: 4)))
        case .direkt:
            content.addArrangedSubview(padded(intro, NSDirectionalEdgeInsets(top: 0, leading: 0, bottom: 6, trailing: 0)))
        }
        content.addArrangedSubview(rows)
        content.addArrangedSubview(FlexibleSpace())
        if kind == .direkt {
            content.addArrangedSubview(spacer(16))
        } else {
            content.addArrangedSubview(powered)
            content.setCustomSpacing(0, after: powered)
            content.addArrangedSubview(spacer(10))
        }
        powered.onTap = { [weak self] in if let url = self?.powered.url { self?.navigator?.open(url) } }
        startObserving()
        let help = context.session.help
        let id = collection.id
        loadTask = Task { @MainActor [weak self] in
            let result = await help.articles(inCollection: id)
            guard let self else { return }
            if case .success(let list) = result { self.articles = list } else { self.failed = true; self.articles = [] }
            self.renderRows()
        }
        fadeUp(content)
    }

    private func padded(_ label: UIView, _ insets: NSDirectionalEdgeInsets) -> UIView {
        let wrap = UIView()
        wrap.addSubview(label)
        label.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: wrap.topAnchor, constant: insets.top),
            label.bottomAnchor.constraint(equalTo: wrap.bottomAnchor, constant: -insets.bottom),
            label.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: insets.leading),
            label.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -insets.trailing),
        ])
        return wrap
    }

    override func render(_ state: SessionState) {
        refreshSectionBar()
        let theme = context.theme
        view.backgroundColor = kind == .empfang ? theme.eCanvas : theme.bg
        header?.configure(HeaderContent(title: strings(.help), collectionName: collection.name), context: context)
        name.set(collection.name, color: theme.ink)
        let count = collection.articleCount == 1 ? strings(.articleCountOne) : strings(.articleCount, String(collection.articleCount))
        let description = (collection.description ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if kind == .klartext {
            intro.set(description.isEmpty ? count : "\(description) · \(count)", color: theme.ink2)
        } else {
            // The description and the count as 2 sentences, each with the language's own full stop.
            let text = description.isEmpty ? strings.sentence(count) : strings.twoSentences(strings.sentence(description), strings.sentence(count))
            intro.set(text, color: theme.ink2)
        }
        powered.configure(url: context.models?.poweredBy, strings: strings, theme: theme)
        renderRows()
    }

    private var rowsKey = ""

    private func renderRows() {
        let theme = context.theme
        // Rebuilt only when the articles, the language or the brand changed.
        let key = [strings.language, theme.brandColor, String(failed), articles.map { $0.map(\.id).joined(separator: ",") } ?? "loading"].joined(separator: "|")
        guard key != rowsKey else { return }
        rowsKey = key
        rows.arrangedSubviews.forEach { $0.removeFromSuperview() }
        guard let articles else {
            rows.addArrangedSubview(SkeletonRows(theme: theme))
            return
        }
        if failed {
            let line = TextLabel(size: 14, lineHeight: 1.5)
            line.set(strings(.articleLoadError), color: theme.error)
            rows.addArrangedSubview(line)
            return
        }
        let look: HelpRowLook = kind == .klartext ? .klartext : kind == .empfang ? .empfangArticle : .direktArticle
        var target: UIStackView = rows
        if kind == .empfang, !articles.isEmpty {
            let card = EmpfangCard(padding: NSDirectionalEdgeInsets(top: 4, leading: 6, bottom: 4, trailing: 6))
            card.apply(theme)
            rows.addArrangedSubview(card)
            target = card.stack
        }
        for (index, article) in articles.enumerated() {
            let row = HelpRowView(look: look)
            let line = look.line == .above ? index > 0 : index < articles.count - 1
            row.configureArticle(article, showsDescription: true, highlight: nil, context: context, separator: line)
            row.onTap = { [weak self] in self?.navigator?.show(.article(slug: article.slug, title: article.title), animated: true) }
            target.addArrangedSubview(row)
        }
    }
}
#endif
