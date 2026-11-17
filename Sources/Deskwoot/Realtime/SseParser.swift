import Foundation

/// One server sent event.
struct SseEvent: Sendable, Equatable {
    var event: String?
    var id: String?
    var data: String
}

/// The `text/event-stream` parser (WHATWG): `event:`, `id:` and `data:`
/// lines (several data lines join with a newline), a blank line ends an
/// event, lines starting with `:` are comments (Ably's heartbeats). A line
/// ends at CR LF, LF or a lone CR, also when the CR and the LF arrive in
/// different chunks. An event without a data line is not dispatched. Text
/// arrives in chunks of any size; a line split across chunks waits for its
/// end, up to `maxLineBytes`: a longer line, or an event whose data lines
/// add up to more than `maxEventBytes`, sets `overflowed` and the caller
/// drops the stream. Nothing a server sends grows the memory without end.
struct SseParser {
    static let maxLineBytes = 1 << 20
    static let maxEventBytes = 1 << 20

    private var line = String.UnicodeScalarView()
    private var lineBytes = 0
    private var afterCR = false
    private var event: String?
    private var id: String?
    private var data: [String] = []
    private var dataBytes = 0
    /// A line or an event grew past its limit; nothing more is parsed.
    private(set) var overflowed = false

    mutating func add(_ chunk: String) -> [SseEvent] {
        guard !overflowed else { return [] }
        var out: [SseEvent] = []
        for scalar in chunk.unicodeScalars {
            if afterCR {
                afterCR = false
                if scalar == "\n" { continue }
            }
            if scalar == "\r" || scalar == "\n" {
                afterCR = scalar == "\r"
                let finished = consume(String(line))
                line.removeAll(keepingCapacity: true)
                lineBytes = 0
                if let finished { out.append(finished) }
                if overflowed { return out }
                continue
            }
            lineBytes += UTF8.width(scalar)
            guard lineBytes <= Self.maxLineBytes else {
                overflowed = true
                line = String.UnicodeScalarView()
                return out
            }
            line.append(scalar)
        }
        return out
    }

    private mutating func consume(_ line: String) -> SseEvent? {
        if line.isEmpty {
            defer {
                event = nil
                data = []
                dataBytes = 0
            }
            guard !data.isEmpty else { return nil }
            return SseEvent(event: event, id: id, data: data.joined(separator: "\n"))
        }
        if line.hasPrefix(":") { return nil }
        let field: Substring
        var value: Substring
        if let colon = line.firstIndex(of: ":") {
            field = line[line.startIndex..<colon]
            value = line[line.index(after: colon)...]
            if value.hasPrefix(" ") { value = value.dropFirst() }
        } else {
            field = Substring(line)
            value = ""
        }
        switch field {
        case "event": event = String(value)
        case "data":
            dataBytes += value.utf8.count + 1
            guard dataBytes <= Self.maxEventBytes else {
                overflowed = true
                data = []
                return nil
            }
            data.append(String(value))
        case "id" where !value.contains("\0"): id = String(value)
        default: break
        }
        return nil
    }
}
