import Foundation

/// The app's own language, when the host app set none (spec L2: it plays
/// the part of the web page's language).
protocol AppLanguageProvider: Sendable {
    func appLanguage() -> String?
}

/// The language the app's UI runs in, else the device's first language.
struct BundleLanguageProvider: AppLanguageProvider {
    func appLanguage() -> String? {
        if let first = Bundle.main.preferredLocalizations.first, first != "Base", !first.isEmpty {
            return first
        }
        return Locale.preferredLanguages.first
    }
}

/// Which language goes where (spec L2, L3).
enum Language {
    /// The raw language the config and the help center are asked with: the
    /// host app's override, else the app's language. Sent as it is: the
    /// server maps it (Traditional Chinese articles need the raw tag, H6).
    static func pageLanguage(override: String?, provider: AppLanguageProvider) -> String? {
        clean(override) ?? clean(provider.appLanguage())
    }

    /// The UI language: the inbox's fixed widget language unless "auto",
    /// else the page language (`effectiveLocale`).
    static func effective(config: WidgetConfig?, page: String?) -> String? {
        if let fixed = config?.widgetLocale, !fixed.isEmpty, fixed != "auto" { return fixed }
        return page
    }

    /// `widgetLocale` on sends: a BCP 47 tag the server accepts, else
    /// nothing. "auto" and "pt_BR" are ignored by the server (spec 14.1.14),
    /// so underscores become hyphens.
    static func widgetLocale(_ tag: String?) -> String? {
        guard let tag = clean(tag)?.replacingOccurrences(of: "_", with: "-") else { return nil }
        let valid = tag.range(of: "^[A-Za-z]{2,3}(-[A-Za-z0-9]{2,8}){0,2}$", options: .regularExpression) != nil
        return valid ? tag : nil
    }

    private static func clean(_ tag: String?) -> String? {
        guard let tag = tag?.trimmingCharacters(in: .whitespacesAndNewlines), !tag.isEmpty else { return nil }
        return tag
    }
}
