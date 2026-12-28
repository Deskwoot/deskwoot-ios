import Foundation

/// `User-Agent: DeskwootSDK/<version> (<platform> <os version>; <app id>)`.
enum UserAgent {
    static let value = make(
        version: DeskwootVersion.current,
        appId: Bundle.main.bundleIdentifier ?? "unknown"
    )

    static func make(version: String, appId: String) -> String {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        #if os(iOS)
        let platform = "iOS"
        #elseif os(macOS)
        let platform = "macOS"
        #else
        let platform = "Apple"
        #endif
        let osVersion = "\(os.majorVersion).\(os.minorVersion)" + (os.patchVersion > 0 ? ".\(os.patchVersion)" : "")
        return "DeskwootSDK/\(version) (\(platform) \(osVersion); \(cleanAppId(appId)))"
    }

    /// The help center serves crawlers plain English: a user agent with
    /// "bot", "crawl", "preview" and the like gets no US English and is
    /// counted as a crawler (spec H6). An app id such as `com.acme.chatbot`
    /// must not turn the SDK into one, so those words are masked.
    static func cleanAppId(_ appId: String) -> String {
        let pattern = "(?<!cu)bot|crawl|spider|slurp|facebookexternalhit|embedly|preview|inspectiontool|lighthouse"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return appId }
        let cleaned = regex.stringByReplacingMatches(
            in: appId,
            range: NSRange(appId.startIndex..., in: appId),
            withTemplate: "x"
        )
        // Parentheses and semicolons would break the product comment.
        return cleaned.replacingOccurrences(of: "[();]", with: "", options: .regularExpression)
    }
}

/// The SDK's version, in one place.
enum DeskwootVersion {
    static let current = "1.0.1"
}
