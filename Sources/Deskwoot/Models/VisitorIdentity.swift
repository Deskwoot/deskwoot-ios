import Foundation

/// Who the visitor is to the inbox. Never exposes the bearer.
enum VisitorIdentity: Sendable, Equatable {
    /// No bearer yet: a placeholder in memory until the first send brings
    /// one back (spec 2.2).
    case anonymousNew
    /// An anonymous visitor the server knows (a stored or adopted bearer).
    case anonymousKnown
    /// A user the host app identified and the server verified (spec 2.4).
    case verified(externalId: String)

    var isVerified: Bool {
        if case .verified = self { return true }
        return false
    }

    var externalId: String? {
        if case .verified(let id) = self { return id }
        return nil
    }
}
