import Foundation

/// One question of the inbox's pre chat form (spec C4.2).
struct PreChatField: Sendable, Equatable {
    enum FieldType: String, Sendable {
        case text, email, tel, phone, textarea, select
    }

    /// The key the answer is sent under.
    let name: String
    let type: FieldType
    /// Already translated by the server; the UI falls back to `name`.
    let label: String?
    let required: Bool
    /// A select's values as the owner wrote them: what is submitted.
    let options: [String]
    /// Translations of `options`, only when there is one per option.
    let optionLabels: [String]?
    let placeholder: String?

    /// An email question: by type or by name (`PreChatForm.tsx:22-24`).
    var isEmail: Bool { type == .email || name == "email" }

    static func parse(_ json: JSONValue) -> PreChatField? {
        guard let name = json["name"]?.text else { return nil }
        let options = json["options"]?.arrayValue?.compactMap(\.stringValue) ?? []
        let labels = json["optionLabels"]?.arrayValue?.compactMap(\.stringValue)
        return PreChatField(
            name: name,
            type: json["type"]?.stringValue.flatMap(FieldType.init(rawValue:)) ?? .text,
            label: json["label"]?.text,
            required: json["required"]?.isTrue ?? false,
            options: options,
            optionLabels: labels?.count == options.count ? labels : nil,
            placeholder: json["placeholder"]?.text
        )
    }

    /// `preChatFormFields` is `{ fields: [...] }`, or a bare array on very
    /// old inbox rows (spec 9.3).
    static func parseList(_ json: JSONValue?) -> [PreChatField] {
        let list = json?["fields"]?.arrayValue ?? json?.arrayValue ?? []
        return list.compactMap(parse)
    }
}
