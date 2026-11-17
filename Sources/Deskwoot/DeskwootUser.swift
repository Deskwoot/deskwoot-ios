import Foundation

/// A user of the host app, signed by the host's own backend (Identity
/// Verification). The SDK sends it to Deskwoot, which checks the signature
/// and hands back the user's chat: the same conversations on every device.
///
/// `identifierHash` is the hex HMAC-SHA256 of `identifier` with the
/// inbox's identity secret. Compute it on your server: the secret must
/// never ship inside an app.
public struct DeskwootUser: Sendable, Equatable {
    /// A value of a user attribute: text, a whole number, a flag or null.
    public enum Attribute: Sendable, Equatable, ExpressibleByStringLiteral, ExpressibleByIntegerLiteral,
        ExpressibleByBooleanLiteral, ExpressibleByNilLiteral
    {
        case string(String)
        case int(Int)
        case bool(Bool)
        case null

        public init(stringLiteral value: String) { self = .string(value) }
        public init(integerLiteral value: Int) { self = .int(value) }
        public init(booleanLiteral value: Bool) { self = .bool(value) }
        public init(nilLiteral: ()) { self = .null }
    }

    /// Your stable user id, 1 to 128 characters (sign it without leading or
    /// trailing spaces).
    public var identifier: String
    /// 64 hex characters: HMAC-SHA256(identity secret, identifier).
    public var identifierHash: String
    public var email: String?
    public var name: String?
    /// A flat map of facts about the user. Unsigned, they are display hints;
    /// signed with `attributesHash` and `attributesIssuedAt`, they are the
    /// trusted snapshot the AI reads.
    public var attributes: [String: Attribute]?
    /// 64 hex characters over the canonical attributes (see the docs).
    public var attributesHash: String?
    /// Unix seconds when `attributesHash` was made; required with it.
    public var attributesIssuedAt: Int?

    public init(
        identifier: String,
        identifierHash: String,
        email: String? = nil,
        name: String? = nil,
        attributes: [String: Attribute]? = nil,
        attributesHash: String? = nil,
        attributesIssuedAt: Int? = nil
    ) {
        self.identifier = identifier
        self.identifierHash = identifierHash
        self.email = email
        self.name = name
        self.attributes = attributes
        self.attributesHash = attributesHash
        self.attributesIssuedAt = attributesIssuedAt
    }
}

extension DeskwootUser {
    /// The id as the server checks it: trimmed (spec 2.4).
    var trimmedIdentifier: String {
        identifier.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The shape the web widget accepts: an id of 1 to 128 characters and a
    /// 64 hex hash; anything else is ignored (spec 2.4 step 1).
    var isWellFormed: Bool {
        let id = trimmedIdentifier
        guard !id.isEmpty, id.count <= 128 else { return false }
        return identifierHash.range(of: "^[0-9a-fA-F]{64}$", options: .regularExpression) != nil
    }

    /// The `user` of `POST /api/widget/identity/verify` (spec 1.6).
    var json: JSONValue {
        var user: [String: JSONValue] = [
            "identifier": .string(trimmedIdentifier),
            "identifierHash": .string(identifierHash),
        ]
        if let email = email?.trimmingCharacters(in: .whitespacesAndNewlines), !email.isEmpty { user["email"] = .string(email) }
        if let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty { user["name"] = .string(name) }
        if let attributes {
            user["attributes"] = .object(attributes.mapValues { value in
                switch value {
                case .string(let text): return .string(text)
                case .int(let number): return .number(Double(number))
                case .bool(let flag): return .bool(flag)
                case .null: return .null
                }
            })
        }
        if let attributesHash { user["attributesHash"] = .string(attributesHash) }
        if let attributesIssuedAt { user["attributesIssuedAt"] = .number(Double(attributesIssuedAt)) }
        return .object(user)
    }
}
