import Foundation

/// An article in a list: search results, a collection, "Suggested for you"
/// (spec H4.3, H5).
struct HelpArticleSummary: Sendable, Equatable, Identifiable {
    let id: String
    let title: String
    let slug: String
    let description: String?

    static func parse(_ json: JSONValue) -> HelpArticleSummary? {
        guard let id = json["id"]?.text, let slug = json["slug"]?.text, let title = json["title"]?.stringValue else { return nil }
        return HelpArticleSummary(id: id, title: title, slug: slug, description: json["description"]?.text)
    }
}

/// One article with its body (spec H4.5).
struct HelpArticle: Sendable, Equatable, Identifiable {
    struct Category: Sendable, Equatable {
        let id: String
        let name: String
        let slug: String
    }

    let id: String
    let title: String
    let slug: String
    /// The widget's help center language, for the "open in help center"
    /// link only (not necessarily the text's language).
    let locale: String?
    /// HTML from the help center editor; sanitize before showing (spec H8).
    let content: String
    let description: String?
    let views: Int
    let createdAt: Date?
    let updatedAt: Date?
    let authorName: String?
    let category: Category?

    static func parse(_ json: JSONValue) -> HelpArticle? {
        guard let id = json["id"]?.text, let slug = json["slug"]?.text else { return nil }
        let category = json["category"].flatMap { c -> Category? in
            guard let id = c["id"]?.text, let name = c["name"]?.text else { return nil }
            return Category(id: id, name: name, slug: c["slug"]?.text ?? id)
        }
        return HelpArticle(
            id: id,
            title: json["title"]?.stringValue ?? "",
            slug: slug,
            locale: json["locale"]?.text,
            content: json["content"]?.stringValue ?? "",
            description: json["description"]?.text,
            views: json["views"]?.intValue ?? 0,
            createdAt: ISODate.parse(json["createdAt"]?.stringValue),
            updatedAt: ISODate.parse(json["updatedAt"]?.stringValue),
            authorName: json["authorName"]?.text,
            category: category
        )
    }

    /// The article on the public help center: `<base>/<slug>`, plus
    /// `?locale=` unless English (spec H7). Nil without a public base.
    func publicURL(helpCenterBaseUrl: String?) -> URL? {
        guard let base = helpCenterBaseUrl, !base.isEmpty else { return nil }
        let trimmed = base.hasSuffix("/") ? String(base.dropLast()) : base
        var link = "\(trimmed)/\(slug)"
        if let locale, !locale.isEmpty, locale != "en" {
            link += "?locale=\(locale)"
        }
        return URL(string: link)
    }
}
