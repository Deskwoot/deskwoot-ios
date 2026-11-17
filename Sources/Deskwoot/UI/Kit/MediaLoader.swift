#if canImport(UIKit)
import ImageIO
import UIKit

/// Images and files of the chat: downloads through the SDK's own
/// `URLSession` configuration (no cookies, the SDK's user agent; signed links work
/// without credentials, spec A1.2), an in memory cache of decoded images
/// and a disk cache with a size limit. Images are decoded and scaled down
/// off the main thread, so scrolling never decodes.
///
/// Keys are the attachment ids, not the links: a signed link changes every
/// hour, the file does not.
final class MediaLoader: @unchecked Sendable {
    let baseURL: URL

    private let configuration: URLSessionConfiguration
    /// A file the visitor opens stops past this size (50 MB, as on Android).
    let maxFileBytes: Int64
    private let memory = NSCache<NSString, UIImage>()
    private let ratios = NSCache<NSString, NSNumber>()
    private let lock = NSLock()
    private var inflight: [String: Task<Data?, Never>] = [:]
    private let directory: URL?
    private let diskLimit = 100 * 1024 * 1024
    /// Moves on every purge: a download that started before it never
    /// lands in memory or on disk afterwards. Guarded by `lock`.
    private var generation = 0
    /// False in a cookieless inbox: nothing of the visitor goes into the
    /// image cache on disk, and nothing is read from it. Guarded by `lock`.
    private var diskAllowed = true
    /// A picture stops past this size (15 MB, as on Android).
    static let maxImageBytes: Int64 = 15 * 1024 * 1024

    /// The media files on disk: every write checks the visitor generation
    /// on this queue, and a purge's deletions run in order with the writes.
    static let diskQueue = DispatchQueue(label: "com.deskwoot.sdk.media", qos: .utility)

    var diskEnabled: Bool {
        get { lock.locked { diskAllowed } }
        set { lock.locked { diskAllowed = newValue } }
    }

    private final class Registry: @unchecked Sendable {
        let lock = NSLock()
        var loaders: [URL: MediaLoader] = [:]
    }

    private static let registry = Registry()

    /// One loader per server for the process.
    static func shared(for base: URL) -> MediaLoader {
        registry.lock.lock()
        defer { registry.lock.unlock() }
        if let loader = registry.loaders[base] { return loader }
        let loader = MediaLoader(baseURL: base)
        registry.loaders[base] = loader
        return loader
    }

    /// The limits of a download's try.
    let deadline: DownloadDeadline

    init(
        baseURL: URL, directory: URL? = MediaLoader.defaultDirectory(),
        configuration: URLSessionConfiguration = .ephemeral, maxFileBytes: Int64 = 50 * 1024 * 1024,
        deadline: DownloadDeadline = DownloadDeadline()
    ) {
        self.baseURL = baseURL
        self.directory = directory
        self.maxFileBytes = maxFileBytes
        self.deadline = deadline
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        // A try ends after 30 s without a byte.
        configuration.timeoutIntervalForRequest = deadline.idle
        configuration.httpAdditionalHeaders = ["User-Agent": UserAgent.value]
        self.configuration = configuration
        memory.totalCostLimit = 48 * 1024 * 1024
        if let directory { try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
    }

    /// Where Quick Look gets its named copies of files.
    static var filesDirectory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("deskwoot-files", isDirectory: true)
    }

    // MARK: - Purge

    /// Forgets the previous visitor's images and files:
    /// the memory caches at once, downloads on their way are dropped.
    func purge() {
        lock.locked {
            generation += 1
            inflight.values.forEach { $0.cancel() }
            inflight = [:]
        }
        memory.removeAllObjects()
        ratios.removeAllObjects()
    }

    private var currentGeneration: Int { lock.locked { generation } }

    /// Every loader forgets, and the folders go: the disk cache, Quick Look's
    /// copies and the upload copies an earlier version kept. The folders
    /// are deleted in the background; nothing of the new visitor is in them yet.
    static func purgeAll() {
        let loaders = registry.lock.locked { Array(registry.loaders.values) }
        loaders.forEach { $0.purge() }
        let folders = [defaultDirectory(), filesDirectory, FileManager.default.temporaryDirectory.appendingPathComponent("deskwoot-uploads", isDirectory: true)].compactMap { $0 }
        diskQueue.async {
            for folder in folders { try? FileManager.default.removeItem(at: folder) }
            if let cache = defaultDirectory() { try? FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true) }
        }
    }

    /// The files on disk only (the image cache and Quick Look's copies): a
    /// stored user who never showed in this process ends, while the visitor
    /// on screen keeps the images in memory.
    static func purgeStoredFiles() {
        let folders = [defaultDirectory(), filesDirectory].compactMap { $0 }
        diskQueue.async {
            for folder in folders { try? FileManager.default.removeItem(at: folder) }
            if let cache = defaultDirectory() { try? FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true) }
        }
    }

    /// The named copies Quick Look got go at every start: they are
    /// only for showing or sharing a file.
    static func removeFileCopies() {
        let folder = filesDirectory
        diskQueue.async { try? FileManager.default.removeItem(at: folder) }
    }

    /// A named copy goes when its screen closes.
    static func removeFileCopy(_ file: URL) {
        let folder = file.deletingLastPathComponent()
        guard folder.deletingLastPathComponent().standardizedFileURL == filesDirectory.standardizedFileURL else { return }
        diskQueue.async { try? FileManager.default.removeItem(at: folder) }
    }

    static func defaultDirectory() -> URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("com.deskwoot.sdk", isDirectory: true)
            .appendingPathComponent("media", isDirectory: true)
    }

    /// A row's link: relative to the API base, or an absolute web link.
    func resolve(_ link: String) -> URL? {
        if link.hasPrefix("/") { return URL(string: link, relativeTo: baseURL)?.absoluteURL }
        guard let url = URL(string: link), let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else { return nil }
        return url
    }

    // MARK: - Images

    /// A decoded image already in memory (for a cell's first paint).
    func cachedImage(key: String, maxPixel: CGFloat) -> UIImage? {
        memory.object(forKey: memoryKey(key, maxPixel) as NSString)
    }

    /// Width over height of an image once known (kept for the session).
    func aspectRatio(key: String) -> CGFloat? {
        ratios.object(forKey: key as NSString).map { CGFloat($0.doubleValue) }
    }

    /// The image scaled to at most `maxPixel` on its longer side.
    func image(key: String, link: String, maxPixel: CGFloat) async -> UIImage? {
        if let hit = cachedImage(key: key, maxPixel: maxPixel) { return hit }
        let started = currentGeneration
        guard let data = await data(key: key, link: link) else { return nil }
        let decoded = await Task.detached(priority: .userInitiated) { MediaLoader.downsample(data, maxPixel: maxPixel) }.value
        guard let decoded, currentGeneration == started else { return nil }
        if decoded.size.height > 0 { ratios.setObject(NSNumber(value: Double(decoded.size.width / decoded.size.height)), forKey: key as NSString) }
        memory.setObject(decoded, forKey: memoryKey(key, maxPixel) as NSString, cost: Int(decoded.size.width * decoded.size.height * decoded.scale * decoded.scale * 4))
        return decoded
    }

    /// An image the visitor picked, put in memory under its upload's key so
    /// the pending row shows it at once.
    func store(_ image: UIImage, key: String, maxPixel: CGFloat) {
        if image.size.height > 0 { ratios.setObject(NSNumber(value: Double(image.size.width / image.size.height)), forKey: key as NSString) }
        memory.setObject(image, forKey: memoryKey(key, maxPixel) as NSString)
    }

    private func memoryKey(_ key: String, _ maxPixel: CGFloat) -> String {
        "\(key)@\(Int(maxPixel))"
    }

    static func downsample(_ data: Data, maxPixel: CGFloat) -> UIImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) else { return nil }
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, maxPixel),
        ] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        return UIImage(cgImage: image)
    }

    // MARK: - Bytes

    /// The file's bytes: disk cache, else one download (shared by callers).
    func data(key: String, link: String) async -> Data? {
        let started = currentGeneration
        let file = diskEnabled ? diskURL(key) : nil
        if let file, let cached = await Task.detached(priority: .userInitiated, operation: { try? Data(contentsOf: file) }).value {
            return cached
        }
        guard let url = resolve(link) else { return nil }
        let task: Task<Data?, Never> = lock.locked {
            if let running = inflight[key] { return running }
            let rule = self.deadline
            let task = Task<Data?, Never> { [self] in
                // Through a file of its own: the download's limits and
                // the picture's cap hold, then the bytes are read once.
                let part = FileManager.default.temporaryDirectory.appendingPathComponent("deskwoot-part-\(UUID().uuidString)")
                defer { try? FileManager.default.removeItem(at: part) }
                let download = CappedDownload(target: part, cap: MediaLoader.maxImageBytes, deadline: rule)
                guard await download.run(url, configuration: self.configuration) else { return nil }
                return try? Data(contentsOf: part)
            }
            inflight[key] = task
            return task
        }
        let data = await task.value
        lock.locked { if inflight[key] == task { inflight[key] = nil } }
        // A purge meanwhile: the bytes were the previous visitor's.
        guard currentGeneration == started else { return nil }
        if let data, let file { write(data, to: file, generation: started) }
        return data
    }

    /// A local copy with the file's name, for Quick Look and sharing. The
    /// download goes straight to disk, never whole into memory, and stops
    /// past `maxFileBytes`; a copy in the image cache is copied on disk.
    func localFile(key: String, link: String, name: String) async -> URL? {
        let started = currentGeneration
        let folder = Self.filesDirectory.appendingPathComponent(String(Self.hash(key)), isDirectory: true)
        let safeName = name.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
        let target = folder.appendingPathComponent(safeName.isEmpty ? "file" : safeName)
        let cached = diskEnabled ? diskURL(key) : nil
        let copied = await Task.detached(priority: .userInitiated) { () -> Bool in
            guard let cached, FileManager.default.fileExists(atPath: cached.path) else { return false }
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: target)
            return (try? FileManager.default.copyItem(at: cached, to: target)) != nil
        }.value
        if !copied {
            guard let url = resolve(link) else { return nil }
            let download = CappedDownload(target: target, cap: maxFileBytes, deadline: deadline)
            guard await download.run(url, configuration: configuration) else { return nil }
        }
        // A purge meanwhile: the file was the previous visitor's, and
        // nothing of it stays, its folder included.
        guard currentGeneration == started else {
            try? FileManager.default.removeItem(at: folder)
            return nil
        }
        return target
    }

    // MARK: - Disk

    private func diskURL(_ key: String) -> URL? {
        directory?.appendingPathComponent(String(Self.hash(key), radix: 16))
    }

    private func write(_ data: Data, to file: URL, generation started: Int) {
        guard let directory, diskEnabled else { return }
        let limit = diskLimit
        Self.diskQueue.async { [self] in
            // Checked on the disk queue: a purge queued before this write
            // has run, and one that comes later deletes it.
            guard self.currentGeneration == started, self.diskEnabled else { return }
            try? data.write(to: file, options: .atomic)
            MediaLoader.trim(directory, limit: limit)
        }
    }

    /// Oldest files go first once the folder is over its limit.
    private static func trim(_ directory: URL, limit: Int) {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys) else { return }
        var entries = files.compactMap { url -> (URL, Int, Date)? in
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            return (url, values.fileSize ?? 0, values.contentModificationDate ?? .distantPast)
        }
        var total = entries.reduce(0) { $0 + $1.1 }
        guard total > limit else { return }
        entries.sort { $0.2 < $1.2 }
        for entry in entries where total > limit * 3 / 4 {
            try? FileManager.default.removeItem(at: entry.0)
            total -= entry.1
        }
    }

    /// FNV-1a, for file names.
    static func hash(_ text: String) -> UInt64 {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return hash
    }
}

/// The limits of one try of a download: it ends
/// after `idle` seconds without a byte received, or after `base` seconds
/// plus 1 s per `bytesPerSecond` of the size the server announced; without
/// an announced size only the idle rule and the size cap hold.
struct DownloadDeadline: Sendable {
    var idle: TimeInterval = 30
    var base: TimeInterval = 60
    var bytesPerSecond: Double = 20_480

    func total(announced: Int64) -> TimeInterval? {
        announced > 0 ? base + Double(announced) / bytesPerSecond : nil
    }
}

/// One download straight to a file, stopped past `cap` bytes (by the
/// announced length or by what arrived) or past its deadline. A session of
/// its own carries the delegate and ends with the download.
private final class CappedDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let target: URL
    private let cap: Int64
    private let deadline: DownloadDeadline
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Bool, Never>?
    private var task: URLSessionDownloadTask?
    private var cancelled = false
    private var saved = false
    private var started = Date()
    private var limitSet = false

    init(target: URL, cap: Int64, deadline: DownloadDeadline) {
        self.target = target
        self.cap = cap
        self.deadline = deadline
    }

    func run(_ url: URL, configuration: URLSessionConfiguration) async -> Bool {
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                let task = session.downloadTask(with: url)
                let go: Bool = lock.locked {
                    guard !cancelled else { return false }
                    self.continuation = continuation
                    self.task = task
                    self.started = Date()
                    return true
                }
                if go { task.resume() } else { continuation.resume(returning: false) }
            }
        } onCancel: {
            let task: URLSessionDownloadTask? = lock.locked {
                cancelled = true
                return self.task
            }
            task?.cancel()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesWritten > cap || totalBytesExpectedToWrite > cap {
            downloadTask.cancel()
            return
        }
        // The announced size sets the try's total limit, once.
        let limit: TimeInterval? = lock.locked {
            guard !limitSet else { return nil }
            limitSet = true
            return deadline.total(announced: totalBytesExpectedToWrite)
        }
        guard let limit else { return }
        let left = limit - Date().timeIntervalSince(lock.locked { started })
        if left <= 0 {
            downloadTask.cancel()
        } else {
            DispatchQueue.global().asyncAfter(deadline: .now() + left) { [weak downloadTask] in downloadTask?.cancel() }
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // The system deletes `location` after this returns: moved now.
        guard let http = downloadTask.response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let size = (try? location.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size > 0, Int64(size) <= cap
        else { return }
        let manager = FileManager.default
        try? manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? manager.removeItem(at: target)
        let moved = (try? manager.moveItem(at: location, to: target)) != nil
        lock.locked { saved = moved }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let (waiting, result): (CheckedContinuation<Bool, Never>?, Bool) = lock.locked {
            defer { continuation = nil }
            return (continuation, error == nil && saved)
        }
        waiting?.resume(returning: result)
    }
}

extension NSLock {
    /// Runs `body` holding the lock (`withLock` needs iOS 16).
    func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}
#endif
