import Foundation

/// A type that holds a bearer or a signature never prints it, in `print`, `String(describing:)`, `String(reflecting:)`,
/// `dump`, the debugger's summary or a crash reporter's capture. Each such
/// type describes itself through `Redacted.describe`, which shows only
/// whether a secret is set.
enum Redacted {
    static let mark = "<redacted>"

    /// `Name(field: value, secret: <redacted>, ...)`.
    static func describe(_ type: String, _ fields: [(String, Any?)]) -> String {
        let parts = fields.map { name, value -> String in
            guard let value else { return "\(name): nil" }
            return "\(name): \(value)"
        }
        return "\(type)(\(parts.joined(separator: ", ")))"
    }

    /// The secret as `<redacted>` when there is one, else nil.
    static func secret(_ value: String?) -> String? {
        value.map { _ in mark }
    }

    /// A mirror with the same fields, for `dump` and the debugger.
    static func mirror<T>(_ subject: T, _ fields: [(String, Any?)]) -> Mirror {
        Mirror(subject, children: fields.map { (label: Optional($0.0), value: $0.1 as Any) }, displayStyle: .struct)
    }
}

extension DeskwootUser: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    private var redactedFields: [(String, Any?)] {
        [
            ("identifier", identifier),
            ("identifierHash", Redacted.mark),
            ("email", email),
            ("name", name),
            ("attributes", attributes.map { "\($0.count) values" }),
            ("attributesHash", Redacted.secret(attributesHash)),
            ("attributesIssuedAt", attributesIssuedAt),
        ]
    }

    public var description: String { Redacted.describe("DeskwootUser", redactedFields) }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Redacted.mirror(self, redactedFields) }
}

extension StoredVisitor: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    private var redactedFields: [(String, Any?)] {
        [
            ("bearer", Redacted.secret(bearer)),
            ("verifiedExternalId", verifiedExternalId),
            ("lastReadAt", lastReadAt),
            ("lastConversationId", lastConversationId),
        ]
    }

    var description: String { Redacted.describe("StoredVisitor", redactedFields) }
    var debugDescription: String { description }
    var customMirror: Mirror { Redacted.mirror(self, redactedFields) }
}

extension SendMessageResult: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    private var redactedFields: [(String, Any?)] {
        [
            ("messageId", messageId),
            ("conversationId", conversationId),
            ("reopened", reopened),
            ("newConversation", newConversation),
            ("botWillReply", botWillReply),
            ("contactIdentifier", Redacted.secret(contactIdentifier)),
            ("emailKnown", emailKnown),
            ("quarantined", quarantined),
        ]
    }

    var description: String { Redacted.describe("SendMessageResult", redactedFields) }
    var debugDescription: String { description }
    var customMirror: Mirror { Redacted.mirror(self, redactedFields) }
}

extension VerifyResult: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    private var redactedFields: [(String, Any?)] {
        [("contactIdentifier", Redacted.mark), ("name", name), ("email", email)]
    }

    var description: String { Redacted.describe("VerifyResult", redactedFields) }
    var debugDescription: String { description }
    var customMirror: Mirror { Redacted.mirror(self, redactedFields) }
}

extension HelpCenterClient.Context: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    private var redactedFields: [(String, Any?)] {
        [
            ("locale", locale),
            ("portalSlug", portalSlug),
            ("bearer", Redacted.secret(bearer)),
            ("featuredArticles", featuredArticles.count),
            ("featuredArticlesLocale", featuredArticlesLocale),
        ]
    }

    var description: String { Redacted.describe("HelpCenterClient.Context", redactedFields) }
    var debugDescription: String { description }
    var customMirror: Mirror { Redacted.mirror(self, redactedFields) }
}

/// A request names its method, path and the names of its query values and
/// headers; values and the body (which hold the bearer) never print.
extension HttpRequest: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    private var redactedFields: [(String, Any?)] {
        [
            ("method", method.rawValue),
            ("path", path),
            ("query", query.map(\.name).joined(separator: ",")),
            ("headers", headers.keys.sorted().joined(separator: ",")),
            ("body", body.map { _ in Redacted.mark }),
            ("timeout", timeout),
        ]
    }

    var description: String { Redacted.describe("HttpRequest", redactedFields) }
    var debugDescription: String { description }
    var customMirror: Mirror { Redacted.mirror(self, redactedFields) }
}

extension PushJob: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    private var redactedFields: [(String, Any?)] {
        switch self {
        case .register(_, _, _, let locale):
            return [("job", "register"), ("bearer", Redacted.mark), ("token", Redacted.mark), ("locale", locale)]
        case .remove:
            return [("job", "remove"), ("bearer", Redacted.mark), ("token", Redacted.mark)]
        }
    }

    var description: String { Redacted.describe("PushJob", redactedFields) }
    var debugDescription: String { description }
    var customMirror: Mirror { Redacted.mirror(self, redactedFields) }
}
