import Foundation

/// ISO 8601 dates as the server writes them (`toISOString()`, UTC, with or
/// without milliseconds, spec 0.0).
enum ISODate {
    static func parse(_ text: String?) -> Date? {
        guard let text, !text.isEmpty else { return nil }
        return Formatters.shared.parse(text)
    }

    static func format(_ date: Date) -> String {
        Formatters.shared.format(date)
    }
}

/// Every poll parses a few hundred dates, so the formatters are made once.
/// `ISO8601DateFormatter` is not marked Sendable; the lock makes the shared
/// use safe.
private final class Formatters: @unchecked Sendable {
    static let shared = Formatters()

    private let lock = NSLock()
    private let withFraction: ISO8601DateFormatter
    private let plain: ISO8601DateFormatter

    private init() {
        withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
    }

    func parse(_ text: String) -> Date? {
        lock.lock()
        defer { lock.unlock() }
        return withFraction.date(from: text) ?? plain.date(from: text)
    }

    func format(_ date: Date) -> String {
        lock.lock()
        defer { lock.unlock() }
        return withFraction.string(from: date)
    }
}
