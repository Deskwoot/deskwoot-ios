import Foundation

/// Writes a small file so that a crash or a power cut leaves either the old
/// file or the new one, never a torn one, and no temporary file behind.
/// Called only on a store's own queue.
enum DurableFile {
    /// The temporary file of `url`: hidden, next to it, named after it.
    static func temporaryPrefix(of url: URL) -> String {
        "." + url.lastPathComponent + ".tmp-"
    }

    /// Writes `data` to a temporary file next to `url` with the given
    /// protection, flushes it through the drive's cache (`F_FULLFSYNC`),
    /// renames it over `url` and flushes the directory. The temporary file
    /// goes on any failure.
    static func write(_ data: Data, to url: URL, protection: Data.WritingOptions) throws {
        DurableWrites.shared.note(url, protection)
        let directory = url.deletingLastPathComponent()
        let temporary = directory.appendingPathComponent(temporaryPrefix(of: url) + UUID().uuidString.lowercased())
        do {
            try data.write(to: temporary, options: [.withoutOverwriting, protection])
            try flush(temporary)
            guard rename(temporary.path, url.path) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
        let descriptor = open(directory.path, O_RDONLY)
        if descriptor >= 0 {
            _ = fsync(descriptor)
            close(descriptor)
        }
    }

    /// Removes temporary files of `url` that a crash left behind.
    static func removeLeftovers(of url: URL) {
        let directory = url.deletingLastPathComponent()
        let prefix = temporaryPrefix(of: url)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return }
        for name in names where name.hasPrefix(prefix) {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    private static func flush(_ url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        // F_FULLFSYNC reaches the medium; plain fsync only the drive's cache.
        if fcntl(handle.fileDescriptor, F_FULLFSYNC) != 0 {
            try handle.synchronize()
        }
    }
}

/// The protection each durable write asked for, by file. A simulator and a
/// Mac keep no protection class on disk, so tests read what was asked here.
final class DurableWrites: @unchecked Sendable {
    static let shared = DurableWrites()
    private let lock = NSLock()
    private var asked: [String: Data.WritingOptions] = [:]

    func note(_ url: URL, _ protection: Data.WritingOptions) {
        lock.lock()
        asked[url.standardizedFileURL.path] = protection
        lock.unlock()
    }

    func protection(of url: URL) -> Data.WritingOptions? {
        lock.lock()
        defer { lock.unlock() }
        return asked[url.standardizedFileURL.path]
    }
}
