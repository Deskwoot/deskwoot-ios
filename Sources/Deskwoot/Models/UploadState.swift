import Foundation

/// A file the visitor sends. The upload itself writes the message row,
/// which arrives with the next poll or push (spec A2.6); until then the
/// thread shows this.
struct UploadState: Sendable, Equatable, Identifiable {
    enum Phase: String, Sendable {
        case uploading
        /// Stored; its row comes with the next poll.
        case sent
        case failed
    }

    let id: String
    let fileName: String
    var phase: Phase
    var error: UploadErrorCode?
    /// The file's type, so the thread draws an image or a file row.
    var mimeType: String?
    /// The sent share of the file while it uploads, 0...1.
    var progress: Double = 0
    /// When the visitor picked it: where its pending row sorts in.
    var startedAt: Date?
    /// The stored message the upload became (the answer's `messageId`), so
    /// the UI keeps one row from the pick to the stored file.
    var messageId: String?
}

/// Why an upload was refused, by the server's `code` (spec A2.5). The UI
/// words each one; the server's English text is never shown.
enum UploadErrorCode: String, Sendable, Equatable {
    case fileTooLarge = "file_too_large"
    case fileTypeNotAllowed = "file_type_not_allowed"
    case fileRejected = "file_rejected"
    case scanUnavailable = "scan_unavailable"
    case storageUnavailable = "storage_unavailable"
    case rateLimited = "rate_limited"
    case uploadsDisabled = "uploads_disabled"
    /// 409: this resolved conversation takes no more files. A 403 with the
    /// same code closes the whole chat instead and shows no line.
    case conversationClosed = "conversation_closed"
    /// Client side: there is no conversation yet; send a message first.
    case conversationNotStarted = "conversation_not_started"
    /// Anything else, a missing code, or no answer.
    case failed = "upload_failed"

    /// The code for a refusal; 413 is always "too large".
    static func from(_ error: ApiError) -> UploadErrorCode {
        if error.status == 413 { return .fileTooLarge }
        return error.code.flatMap(UploadErrorCode.init(rawValue:)) ?? .failed
    }
}

/// What to upload: bytes in memory or a file on disk (read off the main
/// thread when the request is built).
enum UploadSource: Sendable {
    case data(Data)
    case fileURL(URL)
}
