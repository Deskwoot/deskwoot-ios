import Foundation

/// Dates and times as the messenger shows them, in the widget's language
/// (`day-lines.ts`, `thread-compose.ts`). Calendar days are the device's
/// time zone; a delivery day is UTC so the zone never moves it.
///
/// Native decision (design 6.4): every time uses the widget's language,
/// also the visitor's own bubble times and the article date.
struct DateFormatting: Sendable {
    let strings: Strings
    let timeZone: TimeZone

    init(strings: Strings, timeZone: TimeZone = .current) {
        self.strings = strings
        self.timeZone = timeZone
    }

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    /// Epoch 0 (the greeting) and anything before 2000 has no time.
    private func readable(_ date: Date) -> Bool {
        date.timeIntervalSince1970 > 946_684_800
    }

    /// "9:14 PM" on a 12 hour clock, "09:14" on a 24 hour one.
    func clock(_ date: Date) -> String? {
        guard readable(date) else { return nil }
        return format(date, template: "jmm")
    }

    /// "Today", "Yesterday", else "14 October" (with the year when not this one).
    func dayLine(_ date: Date, now: Date) -> String? {
        guard readable(date) else { return nil }
        let cal = calendar
        if cal.isDate(date, inSameDayAs: now) { return strings(.today) }
        if let yesterday = cal.date(byAdding: .day, value: -1, to: now), cal.isDate(date, inSameDayAs: yesterday) {
            return strings(.yesterday)
        }
        let sameYear = cal.component(.year, from: date) == cal.component(.year, from: now)
        return format(date, template: sameYear ? "dMMMM" : "dMMMMy")
    }

    /// The calendar day of a time, for day lines.
    func dayKey(_ date: Date) -> String? {
        guard readable(date) else { return nil }
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return "\(parts.year ?? 0)-\(parts.month ?? 0)-\(parts.day ?? 0)"
    }

    /// The time of a conversation in the list: "just now", "5m ago", "9:42" today, "14 Oct" before.
    func listTime(_ date: Date?, now: Date) -> String {
        guard let date, readable(date) else { return "" }
        let seconds = max(0, Int(now.timeIntervalSince(date).rounded()))
        if seconds < 60 { return strings(.timeJustNow) }
        if seconds < 3600 { return strings(.timeMinutesAgo, String(seconds / 60)) }
        let cal = calendar
        if cal.isDate(date, inSameDayAs: now) { return format(date, template: "jmm") }
        let sameYear = cal.component(.year, from: date) == cal.component(.year, from: now)
        return format(date, template: sameYear ? "dMMM" : "dMMMy")
    }

    /// The "Conversation closed" line's date: day, short month and time
    /// ("Jan 15, 8:00 AM", the year only when not this one).
    func dividerDate(_ date: Date, now: Date) -> String {
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        let day = format(date, template: sameYear ? "dMMM" : "dMMMy")
        let time = format(date, template: "jmm")
        let cjk = strings.language == "ja" || strings.language == "zh-Hans"
        return cjk ? "\(day) \(time)" : "\(day), \(time)"
    }

    /// "Tue, Oct 27" for a "YYYY-MM-DD" day.
    func deliveryDay(_ day: String) -> String? {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC") ?? timeZone
        guard let date = utc.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) else { return nil }
        return format(date, template: "EEEdMMM", zone: utc.timeZone)
    }

    /// The age on a card above the app: "just now", "41m ago", "3h ago", "2d ago".
    func cardAge(_ date: Date, now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(date).rounded()))
        if seconds < 60 { return strings(.timeJustNow) }
        if seconds < 3600 { return strings(.timeMinutesAgo, String(seconds / 60)) }
        if seconds < 86400 { return strings(.timeHoursAgo, String(seconds / 3600)) }
        return strings(.timeDaysAgo, String(seconds / 86400))
    }

    /// An article's "Updated" age: relative up to 14 days, then the date.
    func updatedAge(_ date: Date, now: Date) -> String {
        let seconds = Double(Int(now.timeIntervalSince(date).rounded()))
        if seconds < 60 { return strings(.timeJustNow) }
        if seconds < 3600 { return strings(.timeMinutesAgo, String(Int((seconds / 60).rounded()))) }
        if seconds < 86400 { return strings(.timeHoursAgo, String(Int((seconds / 3600).rounded()))) }
        if seconds < 86400 * 14 { return strings(.timeDaysAgo, String(Int((seconds / 86400).rounded()))) }
        return format(date, template: "MMMdy")
    }

    /// Reading time: 230 words a minute, rounded up, at least 1.
    static func readingMinutes(html: String) -> Int {
        let text = MessageText.replace(html, "<[^>]+>", " ")
        let words = text.split(whereSeparator: { $0.isWhitespace }).count
        return max(1, Int((Double(words) / 230).rounded(.up)))
    }

    private func format(_ date: Date, template: String, zone: TimeZone? = nil) -> String {
        FormatterCache.shared.formatter(locale: strings.localeIdentifier, template: template, timeZone: zone ?? timeZone).string(from: date)
    }
}

/// Date formatters are costly to make: one per locale, template and zone.
private final class FormatterCache: @unchecked Sendable {
    static let shared = FormatterCache()
    private let lock = NSLock()
    private var cache: [String: DateFormatter] = [:]

    func formatter(locale identifier: String, template: String, timeZone: TimeZone) -> DateFormatter {
        let key = "\(identifier)|\(template)|\(timeZone.identifier)"
        lock.lock()
        defer { lock.unlock() }
        if let hit = cache[key] { return hit }
        let formatter = DateFormatter()
        let locale = Locale(identifier: identifier)
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.dateFormat = DateFormatter.dateFormat(fromTemplate: template, options: 0, locale: locale) ?? template
        cache[key] = formatter
        return formatter
    }
}
