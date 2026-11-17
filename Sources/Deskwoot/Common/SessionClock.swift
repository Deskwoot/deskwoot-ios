import Foundation

/// The time source of the session. Every timer of the SDK (poll cadence,
/// the bot hold, typing throttles, send retry pauses, realtime backoff)
/// waits through it, so tests drive time by hand instead of waiting.
protocol SessionClock: Sendable {
    /// The device's wall clock. Only for values the server reads (and for
    /// rows the device makes itself); never for a duration, since the user
    /// or the network can move it at any time.
    func now() -> Date

    /// Seconds on a monotonic clock that keeps counting while the device
    /// sleeps and never jumps. Every duration, deadline
    /// and "how long ago" of the SDK is measured on it.
    func uptime() -> TimeInterval

    /// Waits `seconds`. Throws `CancellationError` when the waiting task is
    /// cancelled, which is how every timer stops.
    func sleep(seconds: TimeInterval) async throws
}

/// The real clock.
struct SystemSessionClock: SessionClock {
    func now() -> Date { Date() }

    /// `CLOCK_MONOTONIC` on Darwin counts on while the device sleeps (as
    /// Android's `elapsedRealtime`), unlike `systemUptime`.
    func uptime() -> TimeInterval {
        TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1_000_000_000
    }

    func sleep(seconds: TimeInterval) async throws {
        guard seconds > 0 else {
            try Task.checkCancellation()
            return
        }
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }
}
