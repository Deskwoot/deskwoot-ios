import Foundation

/// The disk cache in the app's Caches directory (`Deskwoot/cache-<hex of
/// the widget token>.json`). The system may purge it; it is only for an
/// instant first paint. It holds message text, so it is excluded from
/// backups like everything else of the SDK. Reads and writes run in order
/// on the cache's own serial queue, never on the main thread.
final class FileDiskCache: DiskCache, @unchecked Sendable {
    private let widgetToken: String
    /// The store's queue: a wipe runs to its end before any later read.
    private var queue: DispatchQueue { KeychainVisitorStore.queue }
    // Touched only on `queue`.
    private var directory: URL??
    private var lastWritten: Data?

    /// `directory` nil: `Caches/Deskwoot`, resolved on the queue.
    init(widgetToken: String, directory: URL? = nil) {
        self.widgetToken = widgetToken
        self.directory = directory.map { .some($0) }
    }

    func load() async -> CachedSession? {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                if let fileURL = fileURL() { DurableFile.removeLeftovers(of: fileURL) }
                guard let fileURL = fileURL(), let data = try? Data(contentsOf: fileURL), let json = JSONValue.parse(data) else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: CachedSession(json: json))
            }
        }
    }

    func save(_ snapshot: CachedSession) {
        let json = snapshot.json
        queue.async { [self] in
            guard let fileURL = fileURL() else { return }
            let data = json.encoded()
            guard data != lastWritten else { return }
            do {
                try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try DurableFile.write(data, to: fileURL, protection: .completeFileProtectionUntilFirstUserAuthentication)
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                var url = fileURL
                try url.setResourceValues(values)
                lastWritten = data
            } catch {
                Log.debug("cache not written: \(error.localizedDescription)")
            }
        }
    }

    func clear() {
        queue.async { [self] in
            lastWritten = nil
            guard let fileURL = fileURL() else { return }
            try? FileManager.default.removeItem(at: fileURL)
            DurableFile.removeLeftovers(of: fileURL)
        }
    }

    /// Every widget token's cache file but that of `except` goes; runs on
    /// the store's queue.
    static func removeAllOnQueue(directory: URL?, except: String? = nil) {
        guard let folder = directory ?? defaultDirectory(),
              let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return }
        let kept = except.map(fileName)
        for name in names where name.hasPrefix("cache-") && name != kept {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    /// The cache file's name for a widget token.
    static func fileName(_ widgetToken: String) -> String {
        "cache-" + widgetToken.utf8.map { String(format: "%02x", $0) }.joined() + ".json"
    }

    static func defaultDirectory() -> URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Deskwoot", isDirectory: true)
    }

    private func fileURL() -> URL? {
        if directory == nil {
            directory = .some(Self.defaultDirectory())
        }
        return directory??.appendingPathComponent(Self.fileName(widgetToken))
    }
}
