import Foundation

/// The web's allow list for a help article's HTML (`ArticleDetailView.tsx`,
/// design 2.14.4): only these tags and attributes stay. A tag outside the
/// list goes and keeps its text; scripts, styles, frames and the like go
/// with their content. `href` and `src` keep only a safe address (the web's
/// sanitizer does the same with its URI rule).
///
/// One pass from start to end, never over its own output: every `<` that
/// does not start a tag the pass rebuilds is written as `&lt;`, so taking a
/// tag out can never join its neighbours into a new one (`<<x>script>`
/// stays text).
enum ArticleSanitizer {
    static let allowedTags: Set<String> = [
        "p", "br", "hr", "h1", "h2", "h3", "h4",
        "strong", "b", "em", "i", "u", "s", "del", "ins", "mark",
        "ul", "ol", "li", "blockquote", "code", "pre", "a", "img",
        "table", "thead", "tbody", "tr", "th", "td",
    ]
    static let allowedAttributes: Set<String> = ["href", "title", "alt", "src", "target", "rel", "class"]
    /// Gone with everything inside them.
    static let droppedWithContent: Set<String> = ["script", "style", "iframe", "object", "embed", "template", "svg", "math", "noscript", "textarea", "select", "title", "head", "frameset"]
    private static let voidTags: Set<String> = ["br", "hr", "img"]
    private static let tagPattern = try? NSRegularExpression(pattern: "<(/?)([a-zA-Z][a-zA-Z0-9]*)\\b([^>]*)>")

    static func clean(_ html: String) -> String {
        let text = html as NSString
        let length = text.length
        var out = ""
        var index = 0
        var plainStart = 0
        func flushPlain(to end: Int) {
            if end > plainStart { out += text.substring(with: NSRange(location: plainStart, length: end - plainStart)) }
        }
        while index < length {
            guard text.character(at: index) == 0x3C else {
                index += 1
                continue
            }
            flushPlain(to: index)
            // A comment goes whole.
            if text.length - index >= 4, text.substring(with: NSRange(location: index, length: 4)) == "<!--" {
                let close = text.range(of: "-->", range: NSRange(location: index + 4, length: length - index - 4))
                index = close.location == NSNotFound ? length : close.location + close.length
                plainStart = index
                continue
            }
            guard let match = tagPattern?.firstMatch(in: html, options: [.anchored], range: NSRange(location: index, length: length - index)) else {
                // A `<` that starts no tag stays text.
                out += "&lt;"
                index += 1
                plainStart = index
                continue
            }
            let closing = text.substring(with: match.range(at: 1)) == "/"
            let name = text.substring(with: match.range(at: 2)).lowercased()
            let tagEnd = match.range.location + match.range.length
            if droppedWithContent.contains(name) {
                index = tagEnd
                if !closing, let close = try? NSRegularExpression(pattern: "</\\s*\(name)\\s*>", options: [.caseInsensitive]),
                   let end = close.firstMatch(in: html, range: NSRange(location: tagEnd, length: length - tagEnd)) {
                    index = end.range.location + end.range.length
                }
            } else {
                if allowedTags.contains(name) {
                    if closing {
                        if !voidTags.contains(name) { out += "</\(name)>" }
                    } else {
                        out += "<\(name)\(cleanAttributes(text.substring(with: match.range(at: 3)), tag: name))>"
                    }
                }
                index = tagEnd
            }
            plainStart = index
        }
        flushPlain(to: length)
        return out
    }

    private static func cleanAttributes(_ raw: String, tag: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: "([a-zA-Z_:][-a-zA-Z0-9_:.]*)(?:\\s*=\\s*(\"[^\"]*\"|'[^']*'|[^\\s\"'>`=]+))?") else { return "" }
        var out = ""
        let text = raw as NSString
        for match in regex.matches(in: raw, range: NSRange(location: 0, length: text.length)) {
            let name = text.substring(with: match.range(at: 1)).lowercased()
            guard allowedAttributes.contains(name) else { continue }
            var value = match.range(at: 2).location == NSNotFound ? "" : text.substring(with: match.range(at: 2))
            if value.hasPrefix("\"") || value.hasPrefix("'") { value = String(value.dropFirst().dropLast()) }
            value = MessageText.decodeEntities(value)
            if name == "href", !safeLink(value) { continue }
            if name == "src", !safeImage(value, tag: tag) { continue }
            let escaped = value.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "<", with: "&lt;")
            out += " \(name)=\"\(escaped)\""
        }
        return out
    }

    /// The scheme of an address, or nil for a relative one.
    static func scheme(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
        guard let colon = trimmed.firstIndex(of: ":") else { return nil }
        let head = trimmed[..<colon]
        // "a/b:c" or "?q=a:b" is relative: a scheme comes before any / ? #.
        guard !head.contains("/"), !head.contains("?"), !head.contains("#"), !head.isEmpty else { return nil }
        return head.lowercased().filter { !$0.isWhitespace }
    }

    static func safeLink(_ value: String) -> Bool {
        guard let scheme = scheme(value) else { return true }
        return ["http", "https", "mailto", "tel"].contains(scheme)
    }

    static func safeImage(_ value: String, tag: String) -> Bool {
        guard let scheme = scheme(value) else { return true }
        if scheme == "data" { return tag == "img" && value.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("data:image/") && !value.lowercased().contains("svg") }
        return scheme == "http" || scheme == "https"
    }
}

/// Where a tap on a link in an article goes.
enum ArticleLinks {
    enum Route: Equatable {
        /// An article of this help center: the native article screen.
        case article(slug: String)
        /// Another web page: the in app browser.
        case web
        /// Mail and phone: the system.
        case system
        /// Any other scheme (an app's deep link, `javascript:`): nothing.
        case ignore
    }

    static func route(_ url: URL, helpCenterBaseUrl: String?) -> Route {
        switch url.scheme?.lowercased() {
        case "http", "https":
            if let base = helpCenterBaseUrl.flatMap(URL.init(string:)), let slug = articleSlug(url, base: base) { return .article(slug: slug) }
            return .web
        case "mailto", "tel":
            return .system
        default:
            return .ignore
        }
    }

    /// "https://help.acme.com/hc/orders" with the base "https://help.acme.com/hc": "orders".
    static func articleSlug(_ url: URL, base: URL) -> String? {
        guard url.host?.lowercased() == base.host?.lowercased() else { return nil }
        var basePath = base.path
        if basePath.hasSuffix("/") { basePath.removeLast() }
        let path = url.path
        guard path.hasPrefix(basePath + "/") else { return nil }
        let rest = String(path.dropFirst(basePath.count + 1))
        guard !rest.isEmpty, !rest.contains("/") else { return nil }
        return rest.removingPercentEncoding ?? rest
    }
}
