import Foundation

/// The SDK's developer log, off by default (`Deskwoot.logLevel`).
///
/// - `error`: one clear line for each thing a developer must fix (an
///   unknown widget token, a refused identity verification and why).
/// - `debug`: everything else that helps when something does not work.
///
/// The visitor's bearer is a password, signatures prove a user, and
/// realtime URLs carry a token: none of them is ever interpolated, and every
/// line passes through `redacted` before it is printed.
enum Log {
    enum Level: Int, Sendable {
        case none = 0
        case errors = 1
        case debug = 2
    }

    static var level: Level {
        get { LogSwitch.shared.level }
        set { LogSwitch.shared.level = newValue }
    }

    static func error(_ message: @autoclosure () -> String) {
        guard level.rawValue >= Level.errors.rawValue else { return }
        print("[Deskwoot] \(redacted(message()))")
    }

    static func debug(_ message: @autoclosure () -> String) {
        guard level.rawValue >= Level.debug.rawValue else { return }
        print("[Deskwoot] \(redacted(message()))")
    }

    /// Masks anything shaped like a bearer (`wb_` + 43 characters, or a
    /// UUID), a 64 hex signature and any `accessToken=` value.
    static func redacted(_ text: String) -> String {
        var out = text
        for pattern in [
            "wb_[A-Za-z0-9_-]{20,}",
            "[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}",
            "\\b[0-9a-fA-F]{64}\\b",
            "(accessToken|contactIdentifier)=[^&\\s]+",
        ] {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(out.startIndex..., in: out)
            out = regex.stringByReplacingMatches(in: out, range: range, withTemplate: "[redacted]")
        }
        return out
    }
}

private final class LogSwitch: @unchecked Sendable {
    static let shared = LogSwitch()
    private let lock = NSLock()
    private var current = Log.Level.none

    var level: Log.Level {
        get {
            lock.lock()
            defer { lock.unlock() }
            return current
        }
        set {
            lock.lock()
            current = newValue
            lock.unlock()
        }
    }
}
