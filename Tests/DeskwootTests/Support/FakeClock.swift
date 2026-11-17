import Foundation
import XCTest
@testable import Deskwoot

/// A clock the test moves by hand. Sleepers wake in deadline order as time
/// passes, and every wake gets a moment to run before the next one.
final class FakeClock: SessionClock, @unchecked Sendable {
    private struct Sleeper {
        let id: Int
        let deadline: Date
        let continuation: CheckedContinuation<Void, Error>
    }

    private let lock = NSLock()
    private let start: Date
    private var current: Date
    private var skew: TimeInterval = 0
    private var sleepers: [Sleeper] = []
    private var cancelled: Set<Int> = []
    private var nextId = 0

    init(start: Date = Date(timeIntervalSince1970: 1_800_000_000)) {
        self.start = start
        current = start
    }

    /// The device's wall clock: the fake time plus the skew a test set.
    func now() -> Date {
        lock.lock()
        defer { lock.unlock() }
        return current.addingTimeInterval(skew)
    }

    /// Seconds since the clock was made; moves only with `advance`.
    func uptime() -> TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        return current.timeIntervalSince(start)
    }

    /// Sets the device's wall clock off by `seconds` (or jumps it), as a
    /// user or the network can; monotonic time and the sleepers stay.
    func setWallClockSkew(_ seconds: TimeInterval) {
        lock.lock()
        skew = seconds
        lock.unlock()
    }

    /// Sleepers waiting right now.
    var sleeperCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return sleepers.count
    }

    func sleep(seconds: TimeInterval) async throws {
        guard seconds > 0 else {
            try Task.checkCancellation()
            return
        }
        let id: Int = lock.sync {
            nextId += 1
            return nextId
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let wasCancelled: Bool = lock.sync {
                    if cancelled.remove(id) != nil { return true }
                    sleepers.append(Sleeper(id: id, deadline: current.addingTimeInterval(seconds), continuation: continuation))
                    return false
                }
                if wasCancelled { continuation.resume(throwing: CancellationError()) }
            }
        } onCancel: {
            let sleeper: Sleeper? = lock.sync {
                if let index = sleepers.firstIndex(where: { $0.id == id }) { return sleepers.remove(at: index) }
                cancelled.insert(id)
                return nil
            }
            sleeper?.continuation.resume(throwing: CancellationError())
        }
    }

    /// Moves time forward, waking every sleeper whose deadline passes.
    @MainActor
    func advance(by seconds: TimeInterval) async {
        await settle()
        let target = lock.sync { current }.addingTimeInterval(seconds)
        while true {
            let woken: Sleeper? = lock.sync {
                let due = sleepers.enumerated()
                    .filter { $0.element.deadline <= target }
                    .min { $0.element.deadline < $1.element.deadline }
                guard let due else { return nil }
                current = max(current, due.element.deadline)
                return sleepers.remove(at: due.offset)
            }
            guard let woken else { break }
            woken.continuation.resume()
            await settle()
        }
        lock.sync { current = max(current, target) }
        await settle()
    }
}

/// Lets main actor work and fake network answers run for a moment.
@MainActor
func settle() async {
    for _ in 0..<4 {
        for _ in 0..<25 { await Task.yield() }
        try? await Task.sleep(nanoseconds: 1_000_000)
    }
}

/// Waits (in real time, at most `timeout`) until `condition` holds.
@MainActor
func waitUntil(
    _ timeout: TimeInterval = 3,
    file: StaticString = #filePath,
    line: UInt = #line,
    _ condition: () -> Bool
) async {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
        if Date() > deadline {
            XCTFail("condition not met in time", file: file, line: line)
            return
        }
        await Task.yield()
        try? await Task.sleep(nanoseconds: 1_000_000)
    }
}
