import Foundation

/// The file name an upload goes out with (spec A2.4 step 1).
/// The server takes a file only when its name ends in an allowed extension;
/// a picked file often has none (a shared item, a generated document) or
/// the wrong one (a HEIC photo handed over as JPEG data). So the name gets
/// the extension of its MIME type when its own is not on the list, and a
/// file that would be refused anyway is refused before its bytes go out.
enum UploadNaming {
    /// The server's list (`attachments/route.ts:37-45`).
    static let allowedExtensions: Set<String> = [
        "jpg", "jpeg", "png", "gif", "webp", "svg", "bmp", "ico",
        "mp4", "webm", "mov", "avi", "mp3", "wav", "ogg", "m4a",
        "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx",
        "txt", "csv", "json", "xml", "zip", "gz", "tar", "rar", "eml", "msg",
    ]

    /// Every MIME type of the allowed extensions, with the usual aliases.
    static let extensionByMimeType: [String: String] = [
        "image/jpeg": "jpg", "image/jpg": "jpg", "image/pjpeg": "jpg",
        "image/png": "png", "image/gif": "gif", "image/webp": "webp",
        "image/svg+xml": "svg", "image/bmp": "bmp", "image/x-ms-bmp": "bmp",
        "image/x-icon": "ico", "image/vnd.microsoft.icon": "ico",
        "video/mp4": "mp4", "video/webm": "webm", "video/quicktime": "mov",
        "video/x-msvideo": "avi", "video/avi": "avi", "video/msvideo": "avi",
        "audio/mpeg": "mp3", "audio/mp3": "mp3",
        "audio/wav": "wav", "audio/x-wav": "wav", "audio/wave": "wav", "audio/vnd.wave": "wav",
        "audio/ogg": "ogg", "application/ogg": "ogg",
        "audio/mp4": "m4a", "audio/x-m4a": "m4a", "audio/m4a": "m4a", "audio/aac": "m4a",
        "application/pdf": "pdf",
        "application/msword": "doc",
        "application/vnd.openxmlformats-officedocument.wordprocessingml.document": "docx",
        "application/vnd.ms-excel": "xls",
        "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet": "xlsx",
        "application/vnd.ms-powerpoint": "ppt",
        "application/vnd.openxmlformats-officedocument.presentationml.presentation": "pptx",
        "text/plain": "txt", "text/csv": "csv", "application/csv": "csv",
        "application/json": "json", "text/json": "json",
        "application/xml": "xml", "text/xml": "xml",
        "application/zip": "zip", "application/x-zip-compressed": "zip",
        "application/gzip": "gz", "application/x-gzip": "gz",
        "application/x-tar": "tar",
        "application/vnd.rar": "rar", "application/x-rar-compressed": "rar", "application/x-rar": "rar",
        "message/rfc822": "eml",
        "application/vnd.ms-outlook": "msg",
    ]

    /// The name to upload, or nil when the server would refuse the type.
    static func name(for picked: String, mimeType: String) -> String? {
        let trimmed = picked.trimmingCharacters(in: .whitespacesAndNewlines)
        let (base, ext) = split(trimmed)
        if let ext, allowedExtensions.contains(ext.lowercased()) { return trimmed }
        let type = mimeType.split(separator: ";").first.map(String.init)?
            .trimmingCharacters(in: .whitespaces).lowercased() ?? ""
        guard let mapped = extensionByMimeType[type] else { return nil }
        return (base.isEmpty ? "file" : base) + "." + mapped
    }

    /// `report.final.heic` is `report.final` and `heic`; a leading dot is
    /// part of the name, not an extension.
    private static func split(_ name: String) -> (String, String?) {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return (name, nil) }
        let ext = String(name[name.index(after: dot)...])
        guard !ext.isEmpty else { return (String(name[..<dot]), nil) }
        return (String(name[..<dot]), ext)
    }
}
