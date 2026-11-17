import Foundation

/// One file of a message (spec 4.7, A2.7).
struct Attachment: Sendable, Equatable {
    enum Kind: String, Sendable {
        case image = "IMAGE"
        case video = "VIDEO"
        case audio = "AUDIO"
        case file = "FILE"
    }

    /// The attachment id; the file URL when an old row has none. Cache
    /// images by this, not by the URL, which changes every hour.
    let id: String
    /// A signed relative link (`/api/widget/files/<id>?exp&sig`) or, for
    /// imported files, an absolute URL. Opaque: never built by hand.
    let fileUrl: String
    let fileName: String?
    /// Unknown categories (LOCATION, CONTACT) read as a file.
    let kind: Kind
    let contentType: String?
    let fileSize: Int?

    /// An image by category or MIME type (`MessageBubble.tsx:222-262`).
    var isImage: Bool {
        kind == .image || (contentType?.lowercased().hasPrefix("image/") ?? false)
    }

    /// The link to load: a relative one resolves against the API base
    /// (spec A1.2). There is no refresh call; the next poll brings a fresh
    /// signed link.
    func resolvedURL(base: URL) -> URL? {
        if fileUrl.hasPrefix("/") {
            return URL(string: fileUrl, relativeTo: base)?.absoluteURL
        }
        guard let url = URL(string: fileUrl), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http"
        else { return nil }
        return url
    }

    static func parse(_ json: JSONValue) -> Attachment? {
        guard let url = json["fileUrl"]?.text else { return nil }
        let kind = json["fileType"]?.stringValue.flatMap { Kind(rawValue: $0.uppercased()) } ?? .file
        return Attachment(
            id: json["id"]?.text ?? url,
            fileUrl: url,
            fileName: json["fileName"]?.text,
            kind: kind,
            contentType: json["contentType"]?.text,
            fileSize: json["fileSize"]?.intValue
        )
    }
}
