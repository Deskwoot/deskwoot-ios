import Foundation

/// Every text the messenger shows or says, in the session's language.
///
/// Made from the session's locale (the inbox's fixed widget language, else
/// the app's override, else the app's language; never the device's
/// implicitly) and the inbox's form of address, which switches German to the
/// "Sie" table (design 3.7, 3.8). Lookup: the full tag, then the base
/// language, then English; `pt` reads Brazilian Portuguese and every `zh`
/// tag Simplified Chinese, as the web does. Numbers go in as text, so they
/// keep Western digits in every language (`strings/placeholders.md`).
struct Strings: Sendable, Equatable {
    /// The languages the messenger speaks (the widget's 10 visitor languages).
    static let languages = ["en", "de", "es", "fr", "pt-BR", "ar", "hi", "it", "ja", "zh-Hans"]

    /// The `.lproj` folder in use.
    let language: String
    /// German "Sie".
    let formal: Bool
    /// The tag dates and times format with (the session's locale, else the language).
    let localeIdentifier: String

    init(locale: String?, formOfAddress: String? = nil) {
        let language = Strings.resolve(locale)
        self.language = language
        formal = language == "de" && formOfAddress == "sie"
        let tag = locale?.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "_", with: "-")
        localeIdentifier = (tag?.isEmpty ?? true) ? language : (tag ?? language)
    }

    /// Arabic draws right to left (design 3.6).
    var isRightToLeft: Bool { language == "ar" }

    /// Japanese and Chinese join sentences without a space and end them
    /// with their own marks.
    private var isCJK: Bool { language == "ja" || language == "zh-Hans" }

    var locale: Locale { Locale(identifier: localeIdentifier) }

    /// The folder for a language tag: full tag, base language, English.
    static func resolve(_ tag: String?) -> String {
        guard let raw = tag?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return "en" }
        let clean = raw.replacingOccurrences(of: "_", with: "-")
        let lower = clean.lowercased()
        if let exact = languages.first(where: { $0.lowercased() == lower }) { return exact }
        let base = String(lower.split(separator: "-").first ?? "")
        switch base {
        case "pt": return "pt-BR"
        case "zh": return "zh-Hans"
        default: return languages.first { $0 == base } ?? "en"
        }
    }

    // MARK: - Lookup

    func callAsFunction(_ key: L) -> String {
        Strings.lookup(key, language: language, formal: formal)
    }

    /// A text with arguments: `%1$@`, `%2$@` take the arguments in order of
    /// their number, wherever the translation puts them.
    func callAsFunction(_ key: L, _ arguments: String...) -> String {
        Strings.fill(Strings.lookup(key, language: language, formal: formal), arguments)
    }

    static func fill(_ template: String, _ arguments: [String]) -> String {
        guard template.contains("%") else { return template }
        var out = template
        for (index, value) in arguments.enumerated() {
            out = out.replacingOccurrences(of: "%\(index + 1)$@", with: value)
        }
        return out.replacingOccurrences(of: "%%", with: "%")
    }

    // MARK: - Plural forms

    /// The CLDR cardinal plural categories.
    enum PluralCategory: Sendable, Equatable {
        case zero, one, two, few, many, other
    }

    /// The category of a whole number in a language (CLDR cardinal rules;
    /// the counts here never have decimals).
    static func pluralCategory(_ count: Int, language: String) -> PluralCategory {
        let n = abs(count)
        let millions = n != 0 && n % 1_000_000 == 0
        switch language {
        case "ar":
            if n == 0 { return .zero }
            if n == 1 { return .one }
            if n == 2 { return .two }
            if (3...10).contains(n % 100) { return .few }
            if (11...99).contains(n % 100) { return .many }
            return .other
        case "fr", "pt-BR":
            if n == 0 || n == 1 { return .one }
            return millions ? .many : .other
        case "es", "it":
            if n == 1 { return .one }
            return millions ? .many : .other
        case "hi":
            return n == 0 || n == 1 ? .one : .other
        case "ja", "zh-Hans":
            return .other
        default:
            return n == 1 ? .one : .other
        }
    }

    /// "3 new messages" in the language's plural form, for VoiceOver.
    func unreadCount(_ count: Int) -> String {
        let key: L
        switch Strings.pluralCategory(count, language: language) {
        case .zero: key = .unreadCountZero
        case .one: key = .unreadCountOne
        case .two: key = .unreadCountTwo
        case .few: key = .unreadCountFew
        case .many: key = .unreadCountMany
        case .other: key = .unreadCountOther
        }
        return self(key, String(count))
    }

    // MARK: - Composition helpers (`sentence`, `twoSentences`, `withoutFullStop`)

    private static let sentenceEnds: Set<Character> = [".", "!", "?", "。", "！", "？", "।"]

    /// A text as a sentence: the language's full stop unless it ends with a mark already.
    func sentence(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = trimmed.last else { return trimmed }
        if Strings.sentenceEnds.contains(last) { return trimmed }
        return self(.sentence, trimmed)
    }

    /// 2 sentences in a row: a space, none in Japanese and Chinese.
    func twoSentences(_ first: String, _ second: String) -> String {
        if first.isEmpty { return second }
        if second.isEmpty { return first }
        return self(.twoSentences, first, second)
    }

    func withoutFullStop(_ text: String) -> String {
        var out = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = out.last, last == "." || last == "。" || last == "।" { out.removeLast() }
        return out
    }

    // MARK: - Bundle access

    private static let cache = BundleCache()

    private static func lookup(_ key: L, language: String, formal: Bool) -> String {
        let table: String
        if key.isSDKText {
            table = "DeskwootSDK"
        } else {
            table = formal ? "LocalizableFormal" : "Localizable"
        }
        if let value = cache.value(key.rawValue, table: table, language: language) { return value }
        if let value = cache.value(key.rawValue, table: key.isSDKText ? "DeskwootSDK" : "Localizable", language: "en") {
            return value
        }
        return key.rawValue
    }
}

/// The `.lproj` bundles of the package, opened once each.
private final class BundleCache: @unchecked Sendable {
    private let lock = NSLock()
    private var bundles: [String: Bundle] = [:]
    private var tables: [String: [String: String]] = [:]

    func value(_ key: String, table: String, language: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        let tableKey = language + "/" + table
        if let loaded = tables[tableKey] { return loaded[key] }
        let entries = load(table: table, language: language)
        tables[tableKey] = entries
        return entries[key]
    }

    /// Reads a whole table as a dictionary: the lookup never mixes in the
    /// device's language, which `Bundle.localizedString` might.
    private func load(table: String, language: String) -> [String: String] {
        guard let bundle = bundle(for: language),
              let url = bundle.url(forResource: table, withExtension: "strings")
        else { return [:] }
        if let dictionary = NSDictionary(contentsOf: url) as? [String: String] { return dictionary }
        return [:]
    }

    private func bundle(for language: String) -> Bundle? {
        if let bundle = bundles[language] { return bundle }
        let base = Bundle.module
        let path = base.path(forResource: language, ofType: "lproj")
            ?? base.path(forResource: language.lowercased(), ofType: "lproj")
            ?? base.path(forResource: language.replacingOccurrences(of: "-", with: "_"), ofType: "lproj")
        guard let path, let bundle = Bundle(path: path) else { return nil }
        bundles[language] = bundle
        return bundle
    }
}
