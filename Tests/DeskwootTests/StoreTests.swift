import XCTest
@testable import Deskwoot

/// The visitor store's Keychain rule and the disk cache.
@MainActor
final class StoreTests: XCTestCase {
    /// Records whether the Keychain is ever touched on the main thread.
    final class FakeSecrets: SecretStorage, @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [String: String] = [:]
        private var mainThreadCalls = 0
        private var writeCount = 0

        func read(account: String) -> String? {
            lock.sync {
                if Thread.isMainThread { mainThreadCalls += 1 }
                return stored[account]
            }
        }

        func write(_ value: String, account: String) {
            lock.sync {
                if Thread.isMainThread { mainThreadCalls += 1 }
                writeCount += 1
                stored[account] = value
            }
        }

        func delete(account: String) {
            lock.sync {
                if Thread.isMainThread { mainThreadCalls += 1 }
                stored[account] = nil
            }
        }

        func accounts() -> [String] {
            lock.sync { Array(stored.keys) }
        }

        subscript(account: String) -> String? {
            get { lock.sync { stored[account] } }
            set { lock.sync { stored[account] = newValue } }
        }

        var onMainThread: Int { lock.sync { mainThreadCalls } }
        var writes: Int { lock.sync { writeCount } }
    }

    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("deskwoot-tests-\(UUID().uuidString)")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testRoundTripKeepsTheBearerInTheSecretStorageOnly() async throws {
        let secrets = FakeSecrets()
        let store = KeychainVisitorStore(widgetToken: "wt/1", secrets: secrets, directory: directory)
        let date = Date(timeIntervalSince1970: 1_800_000_000.5)
        store.save(StoredVisitor(bearer: Fixtures.bearer, verifiedExternalId: "u_42", lastReadAt: date, lastConversationId: "c1"))
        let read = await store.load()
        let loaded = try XCTUnwrap(read)
        XCTAssertEqual(secrets["wt/1"], Fixtures.bearer)

        let file = directory.appendingPathComponent(KeychainVisitorStore.fileName(widgetToken: "wt/1"))
        let text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertFalse(text.contains(Fixtures.bearer), "the marker file never holds the bearer")
        XCTAssertFalse(text.contains("language"), "the language override is never stored")
        XCTAssertTrue(file.lastPathComponent.hasPrefix("visitor-77742f31"), "hex of the token")
        let excluded = try file.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
        XCTAssertEqual(excluded, true)

        XCTAssertEqual(loaded.bearer, Fixtures.bearer)
        XCTAssertEqual(loaded.verifiedExternalId, "u_42")
        XCTAssertEqual(loaded.lastConversationId, "c1")
        XCTAssertEqual(loaded.lastReadAt?.timeIntervalSince1970 ?? 0, date.timeIntervalSince1970, accuracy: 0.001)
        XCTAssertEqual(secrets.onMainThread, 0, "the Keychain is never touched on the main thread")
    }

    func testOlderMarkerWithALanguageIsRead() async throws {
        let secrets = FakeSecrets()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent(KeychainVisitorStore.fileName(widgetToken: "wt"))
        try Data(#"{"version":1,"verifiedExternalId":null,"lastReadAt":null,"lastConversationId":"c3","language":"fr"}"#.utf8).write(to: file)
        secrets["wt"] = Fixtures.bearer
        let loaded = await KeychainVisitorStore(widgetToken: "wt", secrets: secrets, directory: directory).load()
        XCTAssertEqual(loaded, StoredVisitor(bearer: Fixtures.bearer, lastConversationId: "c3"))
    }

    func testKeychainEntryWithoutMarkerBelongsToAPreviousInstall() async {
        let secrets = FakeSecrets()
        secrets["wt"] = Fixtures.bearer
        let store = KeychainVisitorStore(widgetToken: "wt", secrets: secrets, directory: directory)
        let loaded = await store.load()
        XCTAssertEqual(loaded, .empty)
        XCTAssertNil(secrets["wt"], "deleted, so a reinstall starts as a new visitor")
    }

    func testClearRemovesBoth() async {
        let secrets = FakeSecrets()
        let store = KeychainVisitorStore(widgetToken: "wt", secrets: secrets, directory: directory)
        store.save(StoredVisitor(bearer: Fixtures.bearer))
        store.clear()
        let loaded = await store.load()
        XCTAssertNil(secrets["wt"])
        XCTAssertEqual(loaded, .empty)
    }

    func testSavingWithoutABearerDeletesTheSecretAndRepeatsSkipTheKeychain() async {
        let secrets = FakeSecrets()
        let store = KeychainVisitorStore(widgetToken: "wt", secrets: secrets, directory: directory)
        store.save(StoredVisitor(bearer: Fixtures.bearer))
        store.save(StoredVisitor(bearer: Fixtures.bearer, lastConversationId: "c1"))
        store.save(StoredVisitor(bearer: Fixtures.bearer, lastConversationId: "c2"))
        _ = await store.load()
        XCTAssertEqual(secrets.writes, 1, "an unchanged bearer is not written again")
        store.save(StoredVisitor(bearer: nil, lastConversationId: "c4"))
        let loaded = await store.load()
        XCTAssertNil(secrets["wt"])
        XCTAssertEqual(loaded?.lastConversationId, "c4")
    }

    func testDiskCacheRoundTrip() async throws {
        let cache = FileDiskCache(widgetToken: "wt", directory: directory)
        let empty = await cache.load()
        XCTAssertNil(empty)
        let snapshot = CachedSession(
            widgetToken: "wt", verifiedExternalId: "u_42", config: Fixtures.config(),
            conversations: [["id": "c1", "status": "OPEN", "unread": 1]],
            thread: .init(conversationId: "c1", status: "OPEN", resolved: false, continuesAfterResolve: true,
                          messages: [Fixtures.agentRow("m1")], segments: [["id": "c0", "status": "RESOLVED"]])
        )
        cache.save(snapshot)
        let loaded = await cache.load()
        XCTAssertEqual(loaded, snapshot)
        XCTAssertEqual(snapshot.json["thread"]?["segments"]?.arrayValue?.count, 1)
        cache.clear()
        let cleared = await cache.load()
        XCTAssertNil(cleared)
    }

    func testCacheOfAnotherVersionIsIgnored() {
        XCTAssertNil(CachedSession(json: ["version": 2, "widgetToken": "wt"]))
        XCTAssertNotNil(CachedSession(json: ["version": 1, "widgetToken": "wt"]))
    }

    func testEngineWritesTheCacheAfterAPoll() async {
        let h = Harness.returning()
        h.restoreOpen()
        h.http.on(.get, "/api/widget/messages", .ok(Fixtures.poll([Fixtures.agentRow("m1"), Fixtures.botTyping("t1", at: 1)])))
        await h.start()
        await waitUntil { h.cache.snapshot?.thread?.messages.count == 1 }
        XCTAssertEqual(h.cache.snapshot?.thread?.conversationId, "c1")
        XCTAssertEqual(h.cache.snapshot?.config, Fixtures.config())
        XCTAssertEqual(h.cache.snapshot?.thread?.messages.first?["id"], "m1", "empty typing rows are not kept")
    }

    // MARK: The end of a visitor

    /// A removal record only for a bearer a registration was sent for; a
    /// bearer found without its marker after a reinstall leaves none.
    func testARemovalRecordOnlyForABearerARegistrationWasSentFor() async {
        let secrets = FakeSecrets()
        let store = KeychainVisitorStore(widgetToken: "wt", secrets: secrets, directory: directory)
        store.save(StoredVisitor(bearer: "wb_never_registered"))
        store.clear()
        var pending = await store.pendingRemovals()
        XCTAssertEqual(pending, [], "an app without push keeps nothing of a visitor who logged out")
        store.save(StoredVisitor(bearer: "wb_registered", pushSent: true))
        store.save(StoredVisitor(bearer: "wb_next"))
        pending = await store.pendingRemovals()
        XCTAssertEqual(pending, ["wb_registered"], "a replaced bearer with a registration is recorded")
        store.clear()
        pending = await store.pendingRemovals()
        XCTAssertEqual(pending, ["wb_registered"], "the next one had none")
        let loaded = await store.load()
        XCTAssertEqual(loaded?.pushSent, false)
        store.save(StoredVisitor(bearer: "wb_flagged", pushSent: true))
        let flagged = await KeychainVisitorStore(widgetToken: "wt", secrets: secrets, directory: directory).load()
        XCTAssertEqual(flagged?.pushSent, true, "the flag is on disk")

        let other = FakeSecrets()
        other["wt"] = "wb_previous_install"
        let reinstalled = KeychainVisitorStore(widgetToken: "wt", secrets: other, directory: directory.appendingPathComponent("fresh"))
        _ = await reinstalled.load()
        let none = await reinstalled.pendingRemovals()
        XCTAssertEqual(none, [])
        XCTAssertNil(other["wt"])
    }

    /// A record older than 30 days is deleted unsent.
    func testARemovalRecordExpiresAfterThirtyDays() async {
        let secrets = FakeSecrets()
        let clock = FacadeTests.Recorder()
        clock.append(1_800_000_000)
        let now: @Sendable () -> Date = { Date(timeIntervalSince1970: TimeInterval(clock.values.last ?? 0)) }
        let store = KeychainVisitorStore(widgetToken: "wt", secrets: secrets, directory: directory, now: now)
        store.recordRemoval("wb_old")
        await store.flush()
        clock.append(1_800_000_000 + 29 * 86_400)
        store.recordRemoval("wb_new")
        await store.flush()
        var pending = await store.pendingRemovals()
        XCTAssertEqual(pending, ["wb_old", "wb_new"])
        clock.append(1_800_000_000 + 31 * 86_400)
        pending = await store.pendingRemovals()
        XCTAssertEqual(pending, ["wb_new"])
        XCTAssertFalse(secrets[store.removalsAccount]?.contains("wb_old") ?? true, "deleted, not only hidden")
    }

    /// The disk steps of an end run on one queue for every widget token:
    /// the next session's read, of the same or another token, comes after
    /// them, also when it starts at once.
    func testAWipeIsNeverOvertakenByTheNextSessionsRead() async {
        let secrets = FakeSecrets()
        for round in 0..<20 {
            let ending = KeychainVisitorStore(widgetToken: "wt", secrets: secrets, directory: directory)
            let cache = FileDiskCache(widgetToken: "wt", directory: directory)
            ending.save(StoredVisitor(bearer: "wb_\(round)", pushSent: true))
            cache.save(CachedSession(widgetToken: "wt", verifiedExternalId: nil, config: Fixtures.config(), conversations: [], thread: nil))
            ending.clear()
            cache.clear()
            let next = await KeychainVisitorStore(widgetToken: "wt", secrets: secrets, directory: directory).load()
            XCTAssertNil(next?.bearer, "round \(round)")
            let nextCache = await FileDiskCache(widgetToken: "wt", directory: directory).load()
            XCTAssertNil(nextCache, "round \(round)")
        }
    }

    /// `logout()` before `setup`: every widget token's visitor and cache go
    /// in one step, with the records their registrations leave, and a store of any token
    /// sees the other tokens' records.
    func testALogoutBeforeSetupWipesEveryWidgetToken() async throws {
        let secrets = FakeSecrets()
        let caches = directory.appendingPathComponent("caches")
        KeychainVisitorStore(widgetToken: "wt_a", secrets: secrets, directory: directory).save(StoredVisitor(bearer: "wb_a", pushSent: true))
        KeychainVisitorStore(widgetToken: "wt_b", secrets: secrets, directory: directory).save(StoredVisitor(bearer: "wb_b"))
        FileDiskCache(widgetToken: "wt_a", directory: caches).save(CachedSession(widgetToken: "wt_a", verifiedExternalId: nil, config: Fixtures.config(), conversations: [], thread: nil))
        let done = FacadeTests.Recorder()
        KeychainVisitorStore.wipeEveryToken(secrets: secrets, directory: directory, cacheDirectory: caches) { _ in done.append(1) }
        let a = await KeychainVisitorStore(widgetToken: "wt_a", secrets: secrets, directory: directory).load()
        XCTAssertEqual(done.values, [1], "done before any later read")
        XCTAssertNil(a?.bearer)
        let b = await KeychainVisitorStore(widgetToken: "wt_b", secrets: secrets, directory: directory).load()
        XCTAssertNil(b?.bearer)
        XCTAssertNil(secrets["wt_a"])
        XCTAssertNil(secrets["wt_b"])
        let cached = await FileDiskCache(widgetToken: "wt_a", directory: caches).load()
        XCTAssertNil(cached)
        let others = await KeychainVisitorStore(widgetToken: "wt_c", secrets: secrets, directory: directory).pendingRemovalsOfOtherTokens()
        XCTAssertEqual(others, ["wt_a": ["wb_a"]], "only the registered bearer has a record")
    }

    /// `logout()` and at once `setup` with another widget token: the
    /// stopped session's wipe still runs to its end, with its record.
    func testALogoutRightBeforeASetupOfAnotherTokenStillWipes() async {
        let secrets = FakeSecrets()
        let anna = KeychainVisitorStore(widgetToken: Fixtures.widgetToken, secrets: secrets, directory: directory)
        anna.save(StoredVisitor(bearer: Fixtures.bearer, pushSent: true))
        let h = Harness.returning(registered: true)
        h.restoreOpen()
        var deps = h.engine.deps
        deps.store = anna
        let other = Harness()
        Deskwoot.resetForTesting()
        Deskwoot.makeSession = { token, base in
            ChatSession(baseURL: base, dependencies: token == Fixtures.widgetToken ? deps : other.engine.deps)
        }
        let appWipe = Deskwoot.wipeStoredVisitors
        let directory = directory
        Deskwoot.wipeStoredVisitors = { except, _ in
            KeychainVisitorStore.wipeEveryToken(secrets: secrets, directory: directory, cacheDirectory: directory, except: except)
        }
        defer {
            Deskwoot.resetForTesting()
            Deskwoot.makeSession = { token, base in ChatSession.live(widgetToken: token, baseURL: base) }
            Deskwoot.wipeStoredVisitors = appWipe
        }
        Deskwoot.setup(widgetToken: Fixtures.widgetToken)
        await waitUntil { Deskwoot.session?.state.phase == .ready }
        Deskwoot.logout()
        Deskwoot.setup(widgetToken: "wt_other")
        let after = await KeychainVisitorStore(widgetToken: Fixtures.widgetToken, secrets: secrets, directory: directory).load()
        XCTAssertNil(after?.bearer, "the wipe ran to its end")
        XCTAssertNil(secrets[Fixtures.widgetToken])
        let pending = await KeychainVisitorStore(widgetToken: "wt_other", secrets: secrets, directory: directory).pendingRemovalsOfOtherTokens()
        XCTAssertEqual(pending, [Fixtures.widgetToken: [Fixtures.bearer]], "its record waits for the next setup or token")
    }

    /// `logout()` with a running session: the stored visitors of the app's
    /// other widget tokens go too, with a removal record only where a
    /// registration was sent, and their caches.
    func testALogoutWithASessionAlsoEndsTheOtherWidgetTokensVisitors() async {
        let secrets = FakeSecrets()
        let caches = directory.appendingPathComponent("caches")
        KeychainVisitorStore(widgetToken: "wt_b", secrets: secrets, directory: directory).save(StoredVisitor(bearer: "wb_b", pushSent: true))
        KeychainVisitorStore(widgetToken: "wt_c", secrets: secrets, directory: directory).save(StoredVisitor(bearer: "wb_c"))
        FileDiskCache(widgetToken: "wt_b", directory: caches).save(CachedSession(widgetToken: "wt_b", verifiedExternalId: nil, config: Fixtures.config(), conversations: [], thread: nil))
        let h = Harness.returning(registered: true)
        h.restoreOpen()
        Deskwoot.resetForTesting()
        Deskwoot.makeSession = { _, base in ChatSession(baseURL: base, dependencies: h.engine.deps) }
        let appWipe = Deskwoot.wipeStoredVisitors
        let directory = directory
        Deskwoot.wipeStoredVisitors = { except, _ in
            KeychainVisitorStore.wipeEveryToken(secrets: secrets, directory: directory, cacheDirectory: caches, except: except)
        }
        defer {
            Deskwoot.resetForTesting()
            Deskwoot.makeSession = { token, base in ChatSession.live(widgetToken: token, baseURL: base) }
            Deskwoot.wipeStoredVisitors = appWipe
        }
        Deskwoot.setup(widgetToken: Fixtures.widgetToken)
        await waitUntil { Deskwoot.session?.state.phase == .ready }
        Deskwoot.logout()
        XCTAssertNil(h.store.current.bearer, "the session's own visitor")
        let b = await KeychainVisitorStore(widgetToken: "wt_b", secrets: secrets, directory: directory).load()
        XCTAssertNil(b?.bearer, "another inbox's visitor")
        let c = await KeychainVisitorStore(widgetToken: "wt_c", secrets: secrets, directory: directory).load()
        XCTAssertNil(c?.bearer)
        XCTAssertNil(secrets["wt_b"])
        XCTAssertNil(secrets["wt_c"])
        let cached = await FileDiskCache(widgetToken: "wt_b", directory: caches).load()
        XCTAssertNil(cached)
        let pending = await KeychainVisitorStore(widgetToken: Fixtures.widgetToken, secrets: secrets, directory: directory).pendingRemovalsOfOtherTokens()
        XCTAssertEqual(pending, ["wt_b": ["wb_b"]], "a record only where a registration was sent")
    }
}

