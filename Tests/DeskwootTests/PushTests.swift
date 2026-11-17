import XCTest
@testable import Deskwoot

/// Push registration and the payload, as the server's push routes expect:
/// register whenever a token and a bearer the server knows exist, again
/// after a bearer change and a token change, remove before a logout wipes
/// the bearer, a cookieless inbox registers too, failures wait for the next
/// start or foreground.
@MainActor
final class PushTests: XCTestCase {
    private let token = String(repeating: "ab", count: 32)
    private let otherToken = String(repeating: "cd", count: 32)
    private let devices = "/api/widget/push/devices"
    private let remove = "/api/widget/push/devices/remove"

    private func harness(_ h: Harness) -> Harness {
        h.http.on(.post, devices, .ok(["ok": true]))
        h.http.on(.post, remove, .ok(["ok": true]))
        return h
    }

    private func registrations(_ h: Harness) -> [JSONValue] {
        h.http.requests(.post, devices).compactMap(\.jsonBody)
    }

    /// The bearers whose phone registration was removed, in order.
    private func removed(_ h: Harness) -> [String] {
        h.http.requests(.post, remove).compactMap { $0.jsonBody?["contactIdentifier"]?.stringValue }
    }

    func testAReturningVisitorRegistersWithEveryField() async throws {
        let h = harness(.returning())
        h.restoreOpen()
        await h.start()
        XCTAssertTrue(registrations(h).isEmpty, "no token yet")
        h.engine.setPushToken(token)
        await waitUntil { self.registrations(h).count == 1 }
        let body = try XCTUnwrap(registrations(h).first)
        XCTAssertEqual(body, [
            "widgetToken": .string(Fixtures.widgetToken),
            "contactIdentifier": .string(Fixtures.bearer),
            "platform": "ios",
            "token": .string(token),
            "appId": .string(h.engine.deps.appId),
            "environment": .string(h.engine.deps.pushEnvironment()),
            "locale": .string(h.state.locale ?? ""),
        ])
        h.engine.commit()
        h.engine.pollNow()
        await h.clock.advance(by: 60)
        XCTAssertEqual(registrations(h).count, 1, "the same token and bearer register once")
    }

    func testANewVisitorRegistersOnlyOnceTheFirstMessageMintedTheBearer() async throws {
        let h = harness(Harness())
        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer()))
        await h.start()
        h.engine.setPushToken(token)
        await settle()
        XCTAssertTrue(registrations(h).isEmpty, "a placeholder is no visitor the server knows")
        await h.send("Hello")
        await waitUntil { self.registrations(h).count == 1 }
        XCTAssertEqual(registrations(h).first?["contactIdentifier"], .string(Fixtures.bearer), "the minted bearer")
    }

    func testATokenChangeRegistersAgain() async {
        let h = harness(.returning())
        h.restoreOpen()
        await h.start()
        h.engine.setPushToken(token)
        await waitUntil { self.registrations(h).count == 1 }
        h.engine.setPushToken(otherToken)
        await waitUntil { self.registrations(h).count == 2 }
        XCTAssertEqual(registrations(h).last?["token"], .string(otherToken))
    }

    /// The app took its token back (an empty token, after it unregistered
    /// from APNs): the current visitor's registration goes with the old
    /// token, nothing is recorded for a later launch, and a new token
    /// registers again.
    func testAnEmptyTokenRemovesTheCurrentRegistration() async throws {
        let h = harness(.returning())
        h.restoreOpen()
        await h.start()
        h.engine.setPushToken(token)
        await waitUntil { self.registrations(h).count == 1 }
        XCTAssertEqual(PushPayload.hex(Data()), "", "the facade hands an empty token on as nil")
        h.engine.setPushToken(nil)
        await waitUntil { self.removed(h) == [Fixtures.bearer] }
        XCTAssertEqual(h.http.requests(.post, remove).last?.jsonBody?["token"], .string(token))
        XCTAssertTrue(h.store.removalList.isEmpty, "not recorded: no later removal could name this phone")
        h.engine.setPushToken(nil)
        await h.engine.setForeground(false)
        await h.engine.setForeground(true)
        await settle()
        XCTAssertEqual(removed(h).count, 1, "once")
        XCTAssertEqual(registrations(h).count, 1, "no registration without a token")
        h.engine.setPushToken(otherToken)
        await waitUntil { self.registrations(h).count == 2 }
        XCTAssertEqual(registrations(h).last?["token"], .string(otherToken))
    }

    func testABearerChangeRegistersAgain() async {
        let h = harness(.returning())
        h.restoreOpen()
        h.http.on(.post, "/api/widget/identity/verify", .ok(["contactIdentifier": .string(Fixtures.otherBearer), "name": "Anna", "email": nil]))
        await h.start()
        h.engine.setPushToken(token)
        await waitUntil { self.registrations(h).count == 1 }
        await h.engine.identify(DeskwootUser(identifier: "u_42", identifierHash: Fixtures.hash))
        await waitUntil { self.registrations(h).count == 2 }
        XCTAssertEqual(registrations(h).last?["contactIdentifier"], .string(Fixtures.otherBearer), "the verified bearer")
        XCTAssertEqual(registrations(h).last?["token"], .string(token))
    }

    func testLogoutRemovesThePhoneWithTheOldBearerBeforeTheWipe() async throws {
        let h = harness(.returning())
        h.restoreOpen()
        await h.start()
        h.engine.setPushToken(token)
        await waitUntil { self.registrations(h).count == 1 }
        h.engine.logout()
        await waitUntil { h.http.count(.post, self.remove) == 1 }
        let body = try XCTUnwrap(h.http.requests(.post, remove).first?.jsonBody)
        XCTAssertEqual(body, [
            "widgetToken": .string(Fixtures.widgetToken),
            "contactIdentifier": .string(Fixtures.bearer),
            "token": .string(token),
        ])
        await settle()
        XCTAssertEqual(registrations(h).count, 1, "the new anonymous visitor is no one the server knows yet")
        XCTAssertNil(h.store.current.bearer, "the bearer is gone")
    }

    func testASwitchOfUserRemovesTheFirstUsersPhoneToo() async {
        let h = harness(.returning())
        h.restoreOpen()
        h.http.on(.post, "/api/widget/identity/verify", .ok(["contactIdentifier": .string(Fixtures.otherBearer), "name": "Anna", "email": nil]))
        await h.start()
        await h.engine.identify(DeskwootUser(identifier: "u_42", identifierHash: Fixtures.hash))
        h.engine.setPushToken(token)
        await waitUntil { self.registrations(h).last?["contactIdentifier"] == .string(Fixtures.otherBearer) }
        let ben = "wb_" + String(repeating: "c", count: 43)
        h.http.on(.post, "/api/widget/identity/verify", .ok(["contactIdentifier": .string(ben), "name": "Ben", "email": nil]))
        await h.engine.identify(DeskwootUser(identifier: "u_7", identifierHash: Fixtures.hash))
        await waitUntil { self.removed(h).contains(Fixtures.otherBearer) }
        await waitUntil { self.registrations(h).last?["contactIdentifier"] == .string(ben) }
        XCTAssertFalse(removed(h).contains(ben), "the new user's phone stays")
    }

    // MARK: A forgotten visitor's phone is removed when it was registered

    /// A user an earlier launch registered the phone for.
    private var dormantUser: StoredVisitor { StoredVisitor(bearer: Fixtures.bearer, verifiedExternalId: "u_42", pushSent: true) }

    func testLogoutWhileTheStoredUserIsDormantRemovesThePhone() async {
        let h = harness(Harness(stored: dormantUser))
        await h.start()
        h.engine.setPushToken(token)
        await settle()
        // The app found its own session expired: logout before identify.
        h.engine.logout()
        await waitUntil { self.removed(h) == [Fixtures.bearer] }
        await waitUntil { h.store.removalList.isEmpty }
    }

    func testLogoutBeforeTheTokenArrivesStillRemovesThePhone() async {
        let h = harness(.returning(registered: true))
        h.restoreOpen()
        await h.start()
        h.engine.logout()
        XCTAssertEqual(h.store.removalList, [Fixtures.bearer], "recorded before the wipe, without a token")
        XCTAssertNil(h.store.current.bearer)
        // didRegisterForRemoteNotifications answers later.
        h.engine.setPushToken(token)
        await waitUntil { self.removed(h) == [Fixtures.bearer] }
        await waitUntil { h.store.removalList.isEmpty }
    }

    func testLogoutBeforeTheStoreWasReadRemovesThePhone() async {
        let h = harness(.returning(registered: true))
        h.engine.setPushToken(token)
        h.engine.logout()
        await h.start()
        await waitUntil { self.removed(h) == [Fixtures.bearer] }
        XCTAssertNil(h.store.current.bearer)
    }

    func testARemovalWithoutAnAnswerIsSentAgainOnTheNextForeground() async {
        let h = harness(.returning())
        h.restoreOpen()
        h.http.on(.post, remove, .offline)
        await h.start()
        h.engine.setPushToken(token)
        await waitUntil { self.registrations(h).count == 1 }
        h.engine.logout()
        await waitUntil { self.removed(h).count >= 1 }
        await settle()
        XCTAssertEqual(h.store.removalList, [Fixtures.bearer], "kept until the server confirmed it")
        let tries = removed(h).count
        h.http.on(.post, remove, .ok(["ok": true]))
        await h.engine.setForeground(false)
        await h.engine.setForeground(true)
        await waitUntil { self.removed(h).count > tries }
        await waitUntil { h.store.removalList.isEmpty }
    }

    func testAPendingRemovalIsSentByTheNextLaunch() async {
        let first = harness(.returning(registered: true))
        first.restoreOpen()
        await first.start()
        first.engine.logout()
        first.engine.stop()
        XCTAssertTrue(removed(first).isEmpty, "no token in this launch")
        // The next launch shares the device's store.
        let store = first.store
        let next = harness(Harness(sharedStore: store))
        await next.start()
        next.engine.setPushToken(token)
        await waitUntil { self.removed(next) == [Fixtures.bearer] }
        await waitUntil { store.removalList.isEmpty }
    }

    func testAnotherUserOverADormantOneRemovesItsPhone() async {
        let h = harness(Harness(stored: dormantUser))
        h.http.on(.post, "/api/widget/identity/verify", .ok(["contactIdentifier": .string(Fixtures.otherBearer), "name": "Ben", "email": nil]))
        await h.start()
        h.engine.setPushToken(token)
        await h.engine.identify(DeskwootUser(identifier: "u_7", identifierHash: Fixtures.hash))
        await waitUntil { self.removed(h).contains(Fixtures.bearer) }
        await waitUntil { self.registrations(h).last?["contactIdentifier"] == .string(Fixtures.otherBearer) }
    }

    func testAnAnonymousFirstMessageOverADormantUserRemovesItsPhone() async {
        let h = harness(Harness(stored: dormantUser))
        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer(bearer: Fixtures.otherBearer)))
        await h.start()
        h.engine.setPushToken(token)
        await h.send("Hello")
        await waitUntil { self.removed(h) == [Fixtures.bearer] }
        await waitUntil { self.registrations(h).last?["contactIdentifier"] == .string(Fixtures.otherBearer) }
    }

    func testARefusedIdentityRemovesThePhone() async {
        let h = harness(Harness(stored: dormantUser))
        h.restoreOpen()
        h.http.on(.post, "/api/widget/identity/verify", .refused(401, code: "invalid_identifier_hash"))
        await h.start()
        h.engine.setPushToken(token)
        await h.engine.identify(DeskwootUser(identifier: "u_42", identifierHash: Fixtures.hash))
        await waitUntil { self.removed(h) == [Fixtures.bearer] }
        XCTAssertEqual(h.state.identity, .anonymousNew)
    }

    func testACookielessInboxRemovesTheStoredVisitorsPhone() async {
        let h = harness(Harness(config: Fixtures.config(["cookielessEnabled": true]), stored: StoredVisitor(bearer: Fixtures.bearer, pushSent: true)))
        h.engine.setPushToken(token)
        await h.start()
        await waitUntil { self.removed(h) == [Fixtures.bearer] }
        XCTAssertNil(h.store.current.bearer)
    }

    func testARegistrationOnItsWayIsFollowedByTheRemovalAndTheSameUserRegistersAgain() async throws {
        let h = harness(.returning())
        h.restoreOpen()
        let held = Gate()
        h.http.enqueue(.post, devices) { _ in
            await held.wait()
            return .ok(["ok": true])
        }
        await h.start()
        h.engine.setPushToken(token)
        await waitUntil { self.registrations(h).count == 1 }
        // The visitor ends while the registration is on its way.
        h.engine.logout()
        await settle()
        XCTAssertTrue(removed(h).isEmpty, "the removal waits for the registration")
        held.open()
        await waitUntil { self.removed(h) == [Fixtures.bearer] }
        XCTAssertNil(h.engine.pushRegisteredKey, "a registration of a visitor who ended is not remembered")
        // The same contact again (a verified user signing in again gets the same bearer).
        h.http.on(.post, "/api/widget/identity/verify", .ok(["contactIdentifier": .string(Fixtures.bearer), "name": "Anna", "email": nil]))
        await h.engine.identify(DeskwootUser(identifier: "u_42", identifierHash: Fixtures.hash))
        await waitUntil { self.registrations(h).count == 2 }
        let order = h.http.requests.filter { $0.path == devices || $0.path == remove }.map(\.path)
        XCTAssertEqual(order, [devices, remove, devices], "register, its removal, register again")
        await waitUntil { h.engine.pushRegisteredKey != nil }
    }

    func testASecondEndWhileTheFirstRemovalRunsStillRemovesThePhone() async {
        let h = harness(.returning())
        h.restoreOpen()
        let answer = Gate()
        h.http.enqueue(.post, remove) { _ in
            await answer.wait()
            return .ok(["ok": true])
        }
        h.http.on(.post, "/api/widget/identity/verify", .ok(["contactIdentifier": .string(Fixtures.bearer), "name": "Anna", "email": nil]))
        await h.start()
        h.engine.setPushToken(token)
        await waitUntil { self.registrations(h).count == 1 }
        h.engine.logout()
        await waitUntil { self.removed(h).count == 1 }
        // The same contact signs in again and out again while the first removal is on its way.
        await h.engine.identify(DeskwootUser(identifier: "u_42", identifierHash: Fixtures.hash))
        h.engine.logout()
        answer.open()
        await waitUntil { self.removed(h).count == 2 }
        await settle()
        let order = h.http.requests.filter { $0.path == devices || $0.path == remove }.map(\.path)
        XCTAssertEqual(order.last, remove, "the phone ends removed: \(order)")
        XCTAssertEqual(order.filter { $0 == remove }.count, 2)
        await waitUntil { h.store.removalList.isEmpty }
    }

    func testARecordOfABearerInUseAgainIsDroppedNotSent() async {
        // A reinstall or an offline logout left a record; the same user is back with the same bearer.
        let store = InMemoryVisitorStore(StoredVisitor(bearer: Fixtures.bearer), removals: [Fixtures.bearer])
        let h = harness(Harness(sharedStore: store))
        h.restoreOpen()
        await h.start()
        h.engine.setPushToken(token)
        await waitUntil { self.registrations(h).count == 1 }
        await settle()
        XCTAssertTrue(removed(h).isEmpty, "the visitor in use keeps the phone")
        XCTAssertTrue(store.removalList.isEmpty, "the obsolete record is gone")
    }

    func testAnAnonymousVisitorReplacedByAVerifiedUserLeavesThePhone() async {
        // A cookieless inbox keeps the anonymous bearer in memory only.
        let h = harness(Harness(config: Fixtures.config(["cookielessEnabled": true])))
        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer()))
        h.http.on(.post, "/api/widget/identity/verify", .ok(["contactIdentifier": .string(Fixtures.otherBearer), "name": "Anna", "email": nil]))
        await h.start()
        h.engine.setPushToken(token)
        await h.send("Hello")
        await waitUntil { self.registrations(h).count == 1 }
        await h.engine.identify(DeskwootUser(identifier: "u_42", identifierHash: Fixtures.hash))
        await waitUntil { self.removed(h) == [Fixtures.bearer] }
        await waitUntil { self.registrations(h).last?["contactIdentifier"] == .string(Fixtures.otherBearer) }
    }

    // MARK: Records only where a registration may exist

    /// An app that never hands over a push token keeps nothing of a visitor
    /// who logged out; with a token, the flag is on disk before the first
    /// registration leaves, and the end then leaves a record.
    func testOnlyABearerARegistrationWasSentForLeavesARecord() async {
        let h = harness(.returning())
        h.restoreOpen()
        await h.start()
        h.engine.logout()
        await settle()
        XCTAssertEqual(h.store.removalList, [], "no token, no registration, no record")

        let next = harness(.returning())
        next.restoreOpen()
        let flagged = FacadeTests.Recorder()
        next.http.on(.post, devices) { _ in
            // What the store holds when the request leaves.
            flagged.append(next.store.current.pushSent ? 1 : 0)
            return .ok(["ok": true])
        }
        await next.start()
        next.engine.setPushToken(token)
        await waitUntil { flagged.values.count == 1 }
        XCTAssertEqual(flagged.values, [1], "the flag is stored before the request leaves")
        next.engine.logout()
        await waitUntil { self.removed(next) == [Fixtures.bearer] }
    }

    /// A cookieless inbox keeps the flag and the record in memory only;
    /// its removal is sent while the process lives.
    func testACookielessInboxKeepsItsRemovalRecordInMemory() async {
        let h = harness(Harness(config: Fixtures.config(["cookielessEnabled": true])))
        h.http.on(.post, remove, .offline)
        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer(bearer: Fixtures.otherBearer)))
        await h.start()
        h.engine.setPushToken(token)
        await h.send("Hello")
        await waitUntil { self.registrations(h).count == 1 }
        h.engine.logout()
        await waitUntil { self.removed(h).first == Fixtures.otherBearer }
        await settle()
        XCTAssertEqual(h.store.removalList, [], "nothing on disk")
        XCTAssertEqual(h.engine.memoryRemovals, [Fixtures.otherBearer], "kept in memory until confirmed")
        h.http.on(.post, remove, .ok(["ok": true]))
        await h.engine.setForeground(false)
        await h.engine.setForeground(true)
        await waitUntil { h.engine.memoryRemovals.isEmpty }
    }

    /// Records of other widget tokens this app had (a logout before setup,
    /// a setup with another token since) are sent too, each with its own
    /// widget token.
    func testRemovalsOfOtherWidgetTokensAreSent() async {
        let store = InMemoryVisitorStore(otherTokens: ["wt_earlier": ["wb_earlier"]])
        let h = harness(Harness(sharedStore: store))
        await h.start()
        XCTAssertTrue(removed(h).isEmpty, "no token yet")
        h.engine.setPushToken(token)
        await waitUntil { self.removed(h) == ["wb_earlier"] }
        XCTAssertEqual(h.http.requests(.post, remove).first?.jsonBody?["widgetToken"], "wt_earlier")
        await waitUntil { store.otherTokens.isEmpty }
    }

    /// Each widget token keeps its own 8 newest records: one inbox's
    /// records never push out another's.
    func testTheKeychainStoreKeepsEightRecordsPerWidgetToken() async {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dw-push-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let secrets = StoreTests.FakeSecrets()
        let a = KeychainVisitorStore(widgetToken: "wt_a", secrets: secrets, directory: directory)
        let b = KeychainVisitorStore(widgetToken: "wt_b", secrets: secrets, directory: directory)
        b.recordRemoval("wb_b1")
        for index in 1...10 { a.recordRemoval("wb_a\(index)") }
        let listA = await a.pendingRemovals()
        XCTAssertEqual(listA, (3...10).map { "wb_a\($0)" })
        let others = await a.pendingRemovalsOfOtherTokens()
        XCTAssertEqual(others, ["wt_b": ["wb_b1"]])
    }

    func testPendingRemovalsKeepTheEightNewestOldestFirst() {
        var list: [String] = []
        for index in 1...10 { list = PushRemovals.adding("b\(index)", to: list) }
        XCTAssertEqual(list, (3...10).map { "b\($0)" })
        XCTAssertEqual(PushRemovals.adding("b5", to: list), list, "no repeats")
    }

    func testTheKeychainStoreKeepsPendingRemovalsAcrossLaunches() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dw-push-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let secrets = StoreTests.FakeSecrets()
        let store = KeychainVisitorStore(widgetToken: "wt", secrets: secrets, directory: directory)
        store.save(StoredVisitor(bearer: Fixtures.bearer, pushSent: true))
        _ = await store.load()
        store.clear()
        _ = await store.pendingRemovals()
        let next = KeychainVisitorStore(widgetToken: "wt", secrets: secrets, directory: directory)
        let pending = await next.pendingRemovals()
        XCTAssertEqual(pending, [Fixtures.bearer], "the record outlives the process")
        XCTAssertNil(secrets["wt"], "the bearer itself is gone")
        // Another bearer replaces a stored one: the old one is recorded.
        next.save(StoredVisitor(bearer: Fixtures.otherBearer, pushSent: true))
        next.save(StoredVisitor(bearer: "wb_" + String(repeating: "c", count: 43), pushSent: true))
        let both = await next.pendingRemovals()
        XCTAssertEqual(both, [Fixtures.bearer, Fixtures.otherBearer])
        next.removalDone(Fixtures.bearer)
        let left = await next.pendingRemovals()
        XCTAssertEqual(left, [Fixtures.otherBearer])
        // A visitor kept in memory is not removed.
        next.clear(keeping: "wb_" + String(repeating: "c", count: 43))
        let kept = await next.pendingRemovals()
        XCTAssertEqual(kept, [Fixtures.otherBearer])
    }

    /// No marker says a registration was sent for a bearer the Keychain
    /// kept from a previous install: it goes without a record.
    func testAReinstallForgetsThePreviousInstallsBearerWithoutARecord() async {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dw-push-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let secrets = StoreTests.FakeSecrets()
        // The Keychain survived the app's deletion; the marker file did not.
        secrets["wt"] = Fixtures.bearer
        let store = KeychainVisitorStore(widgetToken: "wt", secrets: secrets, directory: directory)
        let loaded = await store.load()
        XCTAssertNil(loaded?.bearer)
        let pending = await store.pendingRemovals()
        XCTAssertEqual(pending, [])
        XCTAssertNil(secrets["wt"])
    }

    func testPushJobsNeverPrintTheirSecrets() {
        let jobs: [PushJob] = [
            .register(key: "k", bearer: Fixtures.bearer, token: token, locale: "de"),
            .remove(bearer: Fixtures.bearer, token: token, recorded: true),
        ]
        for job in jobs {
            var dumped = ""
            dump(job, to: &dumped)
            let text = [String(describing: job), String(reflecting: job), dumped].joined(separator: "\n")
            XCTAssertFalse(text.contains(Fixtures.bearer))
            XCTAssertFalse(text.contains(token))
        }
    }

    func testACookielessInboxRegistersItsBearerInMemory() async {
        let h = harness(Harness(config: Fixtures.config(["cookielessEnabled": true])))
        h.http.on(.post, "/api/widget/messages", .ok(Fixtures.sendAnswer()))
        await h.start()
        h.engine.setPushToken(token)
        await h.send("Hello")
        await waitUntil { self.registrations(h).count == 1 }
        XCTAssertEqual(registrations(h).first?["contactIdentifier"], .string(Fixtures.bearer))
        XCTAssertEqual(h.store.saveCount, 0, "and nothing is stored")
    }

    func testAFailureWaitsForTheNextForegroundAndIsNeverShown() async {
        let h = harness(.returning())
        h.restoreOpen()
        h.http.on(.post, devices, .refused(500))
        await h.start()
        h.engine.setPushToken(token)
        await waitUntil { self.registrations(h).count == 1 }
        h.engine.commit()
        await h.clock.advance(by: 120)
        XCTAssertEqual(registrations(h).count, 1, "not tried again in a loop")
        XCTAssertNil(h.state.failure, "never shown")
        h.http.on(.post, devices, .ok(["ok": true]))
        await h.engine.setForeground(false)
        await h.engine.setForeground(true)
        await waitUntil { self.registrations(h).count == 2 }
    }

    /// A new visitor writes and leaves the app before the answer that
    /// brings their bearer: the phone is registered then, in the
    /// background, so the team's reply rings.
    func testARegistrationGoesOutInTheBackgroundToo() async {
        let h = harness(Harness())
        let answer = Gate()
        h.http.enqueue(.post, "/api/widget/messages") { _ in
            await answer.wait()
            return .ok(Fixtures.sendAnswer())
        }
        await h.start()
        h.engine.setPushToken(token)
        _ = h.engine.send("Where is my order?")
        await settle()
        await h.engine.setForeground(false)
        answer.open()
        await h.engine.waitForDeliveries()
        await waitUntil { self.registrations(h).count == 1 }
        XCTAssertEqual(registrations(h).first?["contactIdentifier"], .string(Fixtures.bearer))
    }

    func testOnScreenOnlyWhileThatThreadShows() async {
        let h = harness(.returning())
        h.restoreOpen()
        await h.start()
        XCTAssertFalse(h.engine.isOnScreen(conversationId: "c1"))
        h.engine.setVisible(true)
        XCTAssertTrue(h.engine.isOnScreen(conversationId: "c1"))
        XCTAssertFalse(h.engine.isOnScreen(conversationId: "c2"), "another conversation gets its banner")
        await h.engine.setForeground(false)
        XCTAssertFalse(h.engine.isOnScreen(conversationId: "c1"))
    }

    /// The provisioning profile is disk work: `setup` never reads it; the
    /// first registration reads it off the main thread.
    func testTheProvisioningProfileIsReadOffTheMainThreadAtTheFirstRegistration() async {
        let reads = ThreadRecorder()
        let h = harness(Harness(stored: StoredVisitor(bearer: Fixtures.bearer), pushEnvironment: {
            reads.note()
            return "sandbox"
        }))
        h.restoreOpen()
        await h.start()
        XCTAssertEqual(reads.calls, [], "not at the start")
        h.engine.setPushToken(token)
        await waitUntil { self.registrations(h).count == 1 }
        XCTAssertEqual(reads.calls, [false], "once, off the main thread")
        XCTAssertEqual(registrations(h).first?["environment"], "sandbox")
    }

    // MARK: Environment and payload

    func testEnvironmentFromTheProvisioningProfile() {
        func profile(_ environment: String?) -> Data {
            let entitlements = environment.map { "<key>aps-environment</key><string>\($0)</string>" } ?? ""
            let plist = """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0"><dict><key>Name</key><string>Dev</string><key>Entitlements</key><dict>\(entitlements)</dict></dict></plist>
            """
            // The plist sits inside the profile's CMS envelope.
            return Data([0x30, 0x82, 0x01]) + Data(plist.utf8) + Data([0x00, 0xA0])
        }
        XCTAssertEqual(PushEnvironment.read(profile: profile("development")), "sandbox")
        XCTAssertEqual(PushEnvironment.read(profile: profile("production")), "production")
        XCTAssertEqual(PushEnvironment.read(profile: profile(nil)), "production")
        XCTAssertEqual(PushEnvironment.read(profile: nil), "production", "App Store and TestFlight builds")
        XCTAssertEqual(PushEnvironment.read(profile: Data("garbage".utf8)), "production")
    }

    /// A simulator only ever gets tokens of Apple's sandbox: its build
    /// registers them as sandbox, so the server asks the right host first.
    /// A Mac test host has no profile, as an App Store build: production.
    func testASimulatorBuildRegistersForTheSandbox() {
        #if targetEnvironment(simulator)
        XCTAssertEqual(PushEnvironment.current, "sandbox")
        #else
        XCTAssertEqual(PushEnvironment.current, "production")
        #endif
    }

    func testPayloadAndToken() {
        let userInfo: [AnyHashable: Any] = [
            "aps": ["alert": ["title": "Priya", "body": "Yes, we ship to Austria."], "thread-id": "c1"],
            "deskwoot": ["conversationId": "c1", "widgetToken": "mkt_widget_x", "messageId": "m9"],
        ]
        XCTAssertEqual(PushPayload(userInfo: userInfo), PushPayload(conversationId: "c1", widgetToken: "mkt_widget_x", messageId: "m9"))
        XCTAssertNil(PushPayload(userInfo: ["aps": ["alert": "Hi"]]), "the app's own push")
        XCTAssertNil(PushPayload(userInfo: ["deskwoot": ["conversationId": "c1"]]), "no widget token")
        XCTAssertNil(PushPayload(userInfo: ["deskwoot": "1"]), "Android's data shape is not iOS's")
        XCTAssertEqual(PushPayload.hex(Data([0x00, 0xAB, 0x10, 0xFF])), "00ab10ff")
    }
}

extension PushPayload {
    init(conversationId: String, widgetToken: String, messageId: String?) {
        self.init(userInfo: ["deskwoot": ["conversationId": conversationId, "widgetToken": widgetToken, "messageId": messageId as Any]])!
    }
}

/// Records whether each call ran on the main thread.
final class ThreadRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Bool] = []

    func note() {
        let main = Thread.isMainThread
        lock.lock()
        values.append(main)
        lock.unlock()
    }

    var calls: [Bool] {
        lock.lock()
        defer { lock.unlock() }
        return values
    }
}
