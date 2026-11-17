import Foundation

/// The visitor store of the app: the bearer in the Keychain, everything
/// else in a small JSON file in Application Support that doubles as the
/// install marker.
///
/// Keychain items survive the deletion of an app, files do not. A Keychain
/// entry without the marker file therefore belongs to a previous install
/// and is deleted, so a reinstall starts as a new visitor. The file is
/// excluded from backups, like the Keychain entry (ThisDeviceOnly).
///
/// All disk and Keychain work of every widget token runs on one serial
/// queue, never on the main thread: a wipe queued by one session runs to
/// its end before the next session, of any widget token, reads.
///
/// Marker file JSON (`visitor-<hex of the widget token>.json`):
/// `{ "version": 1, "verifiedExternalId": "u_42" | null,
///    "lastReadAt": "<ISO 8601>" | null, "lastConversationId": "c1" | null,
///    "pushSent": true | false }`
/// A `language` field of an older file is ignored.
///
/// Pending removals (Keychain account `push-removals|<widget token>`): a
/// JSON array of `{ "bearer": "...", "at": "<ISO 8601>" }`, oldest first.
final class KeychainVisitorStore: VisitorStore, @unchecked Sendable {
    /// The one queue of every store and cache file of the SDK.
    static let queue = DispatchQueue(label: "com.deskwoot.sdk.store", qos: .userInitiated)

    private let widgetToken: String
    private let secrets: SecretStorage
    private let now: @Sendable () -> Date
    private var queue: DispatchQueue { Self.queue }
    // Touched only on `queue`.
    private var directory: URL??
    /// The bearer last written, so the read marker's frequent saves do not
    /// touch the Keychain each time.
    private var writtenBearer: String??
    /// Whether a registration was sent for the bearer on disk, as last
    /// read or written.
    private var writtenPushSent: Bool?

    /// `directory` nil: `Application Support/Deskwoot`, resolved on the queue.
    init(widgetToken: String, secrets: SecretStorage = KeychainSecretStorage(), directory: URL? = nil, now: @escaping @Sendable () -> Date = { Date() }) {
        self.widgetToken = widgetToken
        self.secrets = secrets
        self.now = now
        self.directory = directory.map { .some($0) }
    }

    /// The token as a file name: hex of its UTF-8 bytes (it may hold any
    /// character, and it is public, so nothing is hidden by hashing).
    static func fileName(widgetToken: String) -> String {
        "visitor-" + hex(widgetToken) + ".json"
    }

    static func hex(_ text: String) -> String {
        text.utf8.map { String(format: "%02x", $0) }.joined()
    }

    func load() async -> StoredVisitor? {
        await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: loadNow()) }
        }
    }

    func save(_ visitor: StoredVisitor) {
        queue.async { [self] in saveNow(visitor) }
    }

    func clear(keeping: String?) {
        queue.async { [self] in clearNow(keeping: keeping) }
    }

    func flush() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async { continuation.resume() }
        }
    }

    // MARK: - Pending push removals

    /// The Keychain account of the pending removals, readable after the
    /// first unlock like the bearer.
    var removalsAccount: String { Self.removalsAccount(widgetToken) }

    static let removalsPrefix = "push-removals|"

    static func removalsAccount(_ widgetToken: String) -> String { removalsPrefix + widgetToken }

    func recordRemoval(_ bearer: String) {
        queue.async { [self] in addRemoval(bearer) }
    }

    func pendingRemovals() async -> [String] {
        await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: currentRemovals(of: widgetToken)) }
        }
    }

    func removalDone(_ bearer: String) {
        removalDone(bearer, widgetToken: widgetToken)
    }

    func pendingRemovalsOfOtherTokens() async -> [String: [String]] {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                var result: [String: [String]] = [:]
                for account in secrets.accounts() where account.hasPrefix(Self.removalsPrefix) {
                    let token = String(account.dropFirst(Self.removalsPrefix.count))
                    guard token != widgetToken else { continue }
                    let list = currentRemovals(of: token)
                    if !list.isEmpty { result[token] = list }
                }
                continuation.resume(returning: result)
            }
        }
    }

    func removalDone(_ bearer: String, widgetToken token: String) {
        queue.async { [self] in
            guard var list = readRemovals(of: token), list.contains(where: { $0.bearer == bearer }) else { return }
            list.removeAll { $0.bearer == bearer }
            writeRemovals(list, of: token)
        }
    }

    private struct Removal: Equatable {
        let bearer: String
        let at: Date
    }

    /// The records of `token` younger than 30 days; older ones are deleted
    /// unsent.
    private func currentRemovals(of token: String) -> [String] {
        guard let list = readRemovals(of: token) else { return [] }
        let fresh = list.filter { now().timeIntervalSince($0.at) < PushRemovals.maxAge }
        if fresh != list { writeRemovals(fresh, of: token) }
        return fresh.map(\.bearer)
    }

    /// Nil when the list cannot be read now: it is then left as it is.
    private func readRemovals(of token: String) -> [Removal]? {
        switch secrets.readChecked(account: Self.removalsAccount(token)) {
        case .missing:
            return []
        case .unreadable:
            return nil
        case .found(let text):
            let items = JSONValue.parse(Data(text.utf8))?.arrayValue ?? []
            return items.compactMap { item in
                // An early list held the bearers alone: kept as recorded now.
                if let bearer = item.stringValue { return Removal(bearer: bearer, at: now()) }
                guard let bearer = item["bearer"]?.stringValue else { return nil }
                return Removal(bearer: bearer, at: ISODate.parse(item["at"]?.stringValue) ?? now())
            }
        }
    }

    private func addRemoval(_ bearer: String) {
        guard let list = readRemovals(of: widgetToken) else {
            Log.debug("push removal not recorded: the Keychain cannot be read now")
            return
        }
        guard !list.contains(where: { $0.bearer == bearer }) else { return }
        writeRemovals(Array((list + [Removal(bearer: bearer, at: now())]).suffix(PushRemovals.limit)), of: widgetToken)
    }

    private func writeRemovals(_ list: [Removal], of token: String) {
        let account = Self.removalsAccount(token)
        if list.isEmpty {
            secrets.delete(account: account)
            return
        }
        let json = JSONValue.array(list.map { ["bearer": .string($0.bearer), "at": .date($0.at)] })
        if let text = String(data: json.encoded(), encoding: .utf8) {
            secrets.write(text, account: account)
        }
    }

    /// The bearer in the Keychain now (known after a load or a write).
    private func bearerOnDisk() -> String? {
        if let written = writtenBearer { return written }
        return secrets.read(account: widgetToken)
    }

    /// Whether a registration was sent for the bearer on disk.
    private func pushSentOnDisk() -> Bool {
        if let writtenPushSent { return writtenPushSent }
        guard let fileURL = fileURL(), let data = try? Data(contentsOf: fileURL) else { return false }
        return JSONValue.parse(data)?["pushSent"]?.boolValue ?? false
    }

    // MARK: - On the queue

    private func resolvedDirectory() -> URL? {
        if let directory { return directory }
        let resolved = Self.defaultDirectory()
        directory = .some(resolved)
        return resolved
    }

    static func defaultDirectory() -> URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Deskwoot", isDirectory: true)
    }

    private func fileURL() -> URL? {
        resolvedDirectory()?.appendingPathComponent(Self.fileName(widgetToken: widgetToken))
    }

    /// Runs on `queue` only.
    fileprivate func clearNow(keeping: String?) {
        // The phone's registration of the bearer is removed later; the
        // record is written before the bearer goes, and only when a
        // registration was sent for it.
        if let old = bearerOnDisk(), old != keeping, pushSentOnDisk() { addRemoval(old) }
        writtenBearer = .some(nil)
        writtenPushSent = false
        secrets.delete(account: widgetToken)
        if let fileURL = fileURL() {
            try? FileManager.default.removeItem(at: fileURL)
            DurableFile.removeLeftovers(of: fileURL)
        }
    }

    private func loadNow() -> StoredVisitor? {
        guard let fileURL = fileURL() else { return .empty }
        DurableFile.removeLeftovers(of: fileURL)
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            forgetPreviousInstall()
            return .empty
        }
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            forgetPreviousInstall()
            return .empty
        } catch {
            // The marker exists but cannot be read now (a protected file on a
            // locked device): the bearer is not touched, nothing is known.
            Log.debug("visitor marker unreadable: \(error.localizedDescription)")
            return nil
        }
        let json = JSONValue.parse(data) ?? .object([:])
        let bearer = secrets.read(account: widgetToken)
        writtenBearer = .some(bearer)
        let pushSent = bearer != nil && (json["pushSent"]?.boolValue ?? false)
        writtenPushSent = pushSent
        return StoredVisitor(
            bearer: bearer,
            verifiedExternalId: json["verifiedExternalId"]?.text,
            lastReadAt: ISODate.parse(json["lastReadAt"]?.stringValue),
            lastConversationId: json["lastConversationId"]?.text,
            pushSent: pushSent
        )
    }

    /// No marker: whatever the Keychain holds is from a previous install.
    /// That visitor is forgotten; no flag says a registration was sent for
    /// them, so no removal record is kept.
    private func forgetPreviousInstall() {
        secrets.delete(account: widgetToken)
        writtenBearer = .some(nil)
        writtenPushSent = false
    }

    private func saveNow(_ visitor: StoredVisitor) {
        let old = bearerOnDisk()
        let oldSent = pushSentOnDisk()
        // The marker first: a bearer must never sit in the Keychain without it.
        writeMarker(visitor)
        writtenPushSent = visitor.pushSent
        guard writtenBearer != .some(visitor.bearer) else { return }
        // Another bearer takes the place of the stored one: the old one's
        // phone registration is removed later, if one was sent.
        if let old, old != visitor.bearer, oldSent { addRemoval(old) }
        writtenBearer = .some(visitor.bearer)
        if let bearer = visitor.bearer {
            secrets.write(bearer, account: widgetToken)
        } else {
            secrets.delete(account: widgetToken)
        }
    }

    private func writeMarker(_ visitor: StoredVisitor) {
        guard let directory = resolvedDirectory(), var fileURL = fileURL() else { return }
        let json: JSONValue = [
            "version": 1,
            "verifiedExternalId": .optional(visitor.verifiedExternalId),
            "lastReadAt": .date(visitor.lastReadAt),
            "lastConversationId": .optional(visitor.lastConversationId),
            "pushSent": .bool(visitor.pushSent),
        ]
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            // Readable after the first unlock, like the Keychain item, also in
            // an app whose default protection is "complete".
            try DurableFile.write(json.encoded(), to: fileURL, protection: .completeFileProtectionUntilFirstUserAuthentication)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try fileURL.setResourceValues(values)
        } catch {
            Log.debug("visitor marker not written: \(error.localizedDescription)")
        }
    }

    // MARK: - Every widget token

    /// `logout()`: every widget token's visitor but `except` (the one a
    /// running session wipes itself) goes at once, in one step of the
    /// store's queue (no later read can come between), leaving a removal
    /// record for each bearer a registration was sent for. Their sends wait
    /// for the next setup of any widget token or the next push token.
    /// `done` gets the widget tokens that had a visitor stored.
    static func wipeEveryToken(
        secrets: SecretStorage = KeychainSecretStorage(),
        directory: URL? = nil,
        cacheDirectory: URL? = nil,
        except: String? = nil,
        done: (@Sendable ([String]) -> Void)? = nil
    ) {
        queue.async {
            let tokens = storedWidgetTokens(secrets: secrets, directory: directory ?? defaultDirectory()).filter { $0 != except }
            for token in tokens {
                KeychainVisitorStore(widgetToken: token, secrets: secrets, directory: directory).clearNow(keeping: nil)
            }
            FileDiskCache.removeAllOnQueue(directory: cacheDirectory, except: except)
            done?(tokens)
        }
    }

    /// The widget tokens this app has a visitor stored for: a bearer in the
    /// Keychain or a marker file.
    static func storedWidgetTokens(secrets: SecretStorage, directory: URL?) -> [String] {
        var tokens = Set(secrets.accounts().filter { !$0.hasPrefix(removalsPrefix) })
        if let directory, let files = try? FileManager.default.contentsOfDirectory(atPath: directory.path) {
            for name in files where name.hasPrefix("visitor-") && name.hasSuffix(".json") {
                let hex = name.dropFirst("visitor-".count).dropLast(".json".count)
                if let token = unhex(String(hex)) { tokens.insert(token) }
            }
        }
        return tokens.sorted()
    }

    private static func unhex(_ hex: String) -> String? {
        guard hex.count % 2 == 0 else { return nil }
        var bytes: [UInt8] = []
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        return String(bytes: bytes, encoding: .utf8)
    }
}
