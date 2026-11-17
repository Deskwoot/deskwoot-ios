import Foundation

/// The visitor email check of the web widget and the server
/// (`checkVisitorEmail`, spec C4.3).
enum EmailCheck: String, Sendable, Equatable {
    case valid
    case invalid
    /// A throwaway or placeholder domain: "Please use a real email address."
    case blocked

    private static let blockedDomains: Set<String> = [
        "test.com", "test.de", "test.org", "test.net", "test.io",
        "example.com", "example.org", "example.net",
        "localhost", "local.dev", "local.com",
        "mailinator.com", "mailinator.org", "yopmail.com",
        "guerrillamail.com", "guerrillamail.de",
        "tempmail.com", "tempmail.org", "10minutemail.com", "trash-mail.com",
        "throwaway.email", "fake.com", "fake.de",
    ]

    static func check(_ raw: String) -> EmailCheck {
        let email = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let parts = email.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return .invalid }
        let local = String(parts[0])
        let domain = String(parts[1])
        guard local.range(of: "^[a-z0-9._%+-]+$", options: .regularExpression) != nil,
              domain.range(of: "^[a-z0-9.-]+\\.[a-z]{2,}$", options: .regularExpression) != nil
        else { return .invalid }
        if blockedDomains.contains(domain) { return .blocked }
        if domain.range(of: "^test\\.[a-z]{2,}$", options: .regularExpression) != nil { return .blocked }
        return .valid
    }
}
