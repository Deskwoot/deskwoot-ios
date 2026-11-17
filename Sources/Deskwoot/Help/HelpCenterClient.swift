import Foundation

/// The help center inside the chat (spec 11): collections, a collection's
/// articles, search, one article, votes and "Suggested for you".
///
/// Every request names the language the config was asked with (the raw
/// app language: the server maps it, Traditional Chinese included, H6) and
/// the config's portal. Votes carry the visitor's bearer when there is one,
/// so colleagues behind one network address each keep their vote (H9).
@MainActor
final class HelpCenterClient {
    /// What the requests need from the session.
    struct Context: Sendable {
        var locale: String?
        var portalSlug: String?
        var bearer: String?
        var featuredArticles: [HelpArticleSummary]
        var featuredArticlesLocale: String?
    }

    static let maxSearchLength = 200

    private let api: WidgetApi
    private let context: @MainActor () -> Context
    private var collectionsCache: (locale: String?, collections: [HelpCollection])?
    private var suggested: (locale: String?, articles: [HelpArticleSummary])?
    /// The visitor's votes in this session, by article slug.
    private(set) var votes: [String: Bool] = [:]

    init(api: WidgetApi, context: @escaping @MainActor () -> Context) {
        self.api = api
        self.context = context
    }

    /// Collections with articles, loaded once per language (spec H11).
    func collections() async -> ApiResult<[HelpCollection]> {
        let where_ = context()
        if let cached = collectionsCache, cached.locale == where_.locale { return .success(cached.collections) }
        let result = await api.articles(locale: where_.locale, portalSlug: where_.portalSlug, extra: [])
            .map { $0["categories"]?.arrayValue?.compactMap(HelpCollection.parse) ?? [] }
        if case .success(let collections) = result { collectionsCache = (where_.locale, collections) }
        return result
    }

    /// One collection's articles, in the help center's order (spec H4.3).
    func articles(inCollection id: String) async -> ApiResult<[HelpArticleSummary]> {
        let where_ = context()
        return await api.articles(locale: where_.locale, portalSlug: where_.portalSlug, extra: [.init(name: "categoryId", value: id)])
            .map { $0["categoryArticles"]?.arrayValue?.compactMap(HelpArticleSummary.parse) ?? [] }
    }

    /// Search, at most 10 hits (spec H4.4). The text is trimmed and cut at
    /// 200 characters; an empty one finds nothing without a request.
    func search(_ query: String) async -> ApiResult<[HelpArticleSummary]> {
        let text = String(query.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxSearchLength))
        guard !text.isEmpty else { return .success([]) }
        let where_ = context()
        return await api.articles(locale: where_.locale, portalSlug: where_.portalSlug, extra: [.init(name: "search", value: text)])
            .map { $0["articles"]?.arrayValue?.compactMap(HelpArticleSummary.parse) ?? [] }
    }

    /// One article with its HTML body (spec H4.5).
    func article(slug: String) async -> ApiResult<HelpArticle?> {
        let where_ = context()
        return await api.articles(locale: where_.locale, portalSlug: where_.portalSlug, extra: [.init(name: "articleSlug", value: slug)])
            .map { $0["article"].flatMap(HelpArticle.parse) }
    }

    /// Thumbs up or down (spec H9). The same vote again sends nothing; a
    /// flip sends again. False when the server did not take it.
    @discardableResult
    func vote(slug: String, helpful: Bool) async -> Bool {
        if votes[slug] == helpful { return true }
        let previous = votes[slug]
        votes[slug] = helpful
        let result = await api.articleFeedback(slug: slug, helpful: helpful, bearer: context().bearer)
        if case .success = result { return true }
        votes[slug] = previous
        return false
    }

    /// "Suggested for you": the config's list, kept per language for the
    /// session so a config refetch does not reshuffle it (spec H5).
    var suggestedArticles: [HelpArticleSummary] {
        let where_ = context()
        if let suggested, suggested.locale == where_.featuredArticlesLocale { return suggested.articles }
        suggested = (where_.featuredArticlesLocale, where_.featuredArticles)
        return where_.featuredArticles
    }

    /// Forgets the visitor's votes (logout).
    func reset() {
        votes = [:]
    }
}
