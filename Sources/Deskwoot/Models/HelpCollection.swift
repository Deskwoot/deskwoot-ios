import Foundation

/// A collection of the help center (spec H4.2).
struct HelpCollection: Sendable, Equatable, Identifiable {
    let id: String
    let slug: String
    let name: String
    let description: String?
    let articleCount: Int

    /// Entries without articles are dropped, as the web does.
    static func parse(_ json: JSONValue) -> HelpCollection? {
        guard let id = json["id"]?.text, let name = json["name"]?.stringValue else { return nil }
        let count = json["articleCount"]?.intValue ?? 0
        guard count > 0 else { return nil }
        return HelpCollection(id: id, slug: json["slug"]?.text ?? id, name: name, description: json["description"]?.text, articleCount: count)
    }
}
