import Foundation

/// When a message goes out again on its own (the web's `send-retry.ts`,
/// spec 4.9): after a 5xx, a network error or a try without an answer in
/// time, with the same id on every try, so the server stores it once. Any
/// 2xx or 4xx (429 included) ends it at once.
struct SendRetryPolicy: Sendable {
    /// A database restart takes up to about a minute.
    var budget: TimeInterval = 120
    /// A try without an answer in this time counts as lost, once the
    /// visitor's bearer is confirmed. A new visitor's first message gets the
    /// whole budget: its contact creation may take longer (spec 2.2).
    var attemptTimeout: TimeInterval = 30
    var firstPause: TimeInterval = 1
    var maxPause: TimeInterval = 15
    /// A longer `Retry-After` is not waited for in one go.
    var maxRetryAfter: TimeInterval = 30

    /// The pause after `tries` tries: the server's `Retry-After` when it sent
    /// one (at most 30 s), else 1, 2, 4, 8, then 15 s, each up to a quarter
    /// shorter at random so many waiting visitors do not come back at once.
    func pause(afterTries tries: Int, retryAfter: TimeInterval?, random: Double) -> TimeInterval {
        if let retryAfter, retryAfter >= 0 { return min(retryAfter, maxRetryAfter) }
        let full = min(firstPause * pow(2, Double(max(0, tries - 1))), maxPause)
        let jitter = min(max(random, 0), 1) * 0.25
        return (full * (1 - jitter) * 1000).rounded() / 1000
    }

    /// Whether this outcome is worth another try.
    static func shouldRetry(_ result: HttpResult) -> Bool {
        switch result {
        case .success: return false
        case .failure(let error): return error.status >= 500
        case .networkFailure(let failure): return failure != .cancelled
        }
    }
}
