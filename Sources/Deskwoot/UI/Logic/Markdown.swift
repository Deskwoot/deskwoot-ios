import Foundation

/// The text a bubble shows, from a row's content (design 2.10.4, spec C1.8).
enum MessageText {
    // MARK: - HTML of team replies to text (`bubble-text.ts`)

    /// Team replies arrive as HTML: links become markdown links, block ends
    /// and line breaks become newlines, list items keep a marker, then every
    /// tag goes and entities are decoded. Plain text and markdown pass.
    static func bubbleText(_ raw: String) -> String {
        guard raw.contains("<") else { return collapse(decodeEntities(raw)) }
        var text = replace(raw, "<a\\b([^>]*)>([\\s\\S]*?)</a>", options: [.caseInsensitive]) { groups in
            markdownLink(attrs: groups[1], inner: groups[2])
        }
        text = replace(text, "<br\\s*/?>", "\n")
        text = replace(text, "<li[^>]*>", "- ")
        text = replace(text, "</li>", "\n")
        text = replace(text, "</(td|th)>", " ")
        text = replace(text, "</(p|div|h[1-6]|blockquote|tr)>", "\n\n")
        text = replace(text, "</?(ul|ol|table)[^>]*>", "\n")
        // Every other tag goes, comments and scripts' text too.
        text = replace(text, "<(script|style)[^>]*>[\\s\\S]*?</\\1>", "")
        text = replace(text, "<!--[\\s\\S]*?-->", "")
        text = replace(text, "</?[a-zA-Z][^>]*>", "")
        return collapse(decodeEntities(text))
    }

    private static func collapse(_ text: String) -> String {
        var out = replace(text, "[ \\t]+\\n", "\n")
        out = replace(out, "\\n{3,}", "\n\n")
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func markdownLink(attrs: String, inner: String) -> String {
        let href = firstMatch(attrs, "\\bhref\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s>]+))", options: [.caseInsensitive])
            .flatMap { groups in groups.dropFirst().first { !$0.isEmpty } }?
            .trimmingCharacters(in: .whitespaces) ?? ""
        guard href.range(of: "^(?:https?://|mailto:)", options: [.regularExpression, .caseInsensitive]) != nil else { return inner }
        var label = replace(inner, "<br\\s*/?>", " ")
        label = label.replacingOccurrences(of: "[", with: "\\[").replacingOccurrences(of: "]", with: "\\]")
        var target = ""
        for scalar in href.unicodeScalars {
            switch scalar {
            case " ", "\t", "\n", "\r", "(", ")", "<", ">":
                target += String(format: "%%%02X", scalar.value)
            default:
                target.unicodeScalars.append(scalar)
            }
        }
        return "[\(label)](\(target))"
    }

    // MARK: - Entities

    private static let named: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{00A0}",
        "hellip": "…", "mdash": "\u{2014}", "ndash": "\u{2013}", "laquo": "«", "raquo": "»",
        "bdquo": "„", "ldquo": "“", "rdquo": "”", "lsquo": "‘", "rsquo": "’", "euro": "€", "copy": "©",
    ]

    /// `&amp;`, `&#39;`, `&#x27;` and the common named entities.
    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        return replace(text, "&(#[0-9]{1,7}|#[xX][0-9a-fA-F]{1,6}|[a-zA-Z]{2,8});") { groups in
            let body = groups[1]
            if body.hasPrefix("#x") || body.hasPrefix("#X") {
                if let value = UInt32(body.dropFirst(2), radix: 16), let scalar = Unicode.Scalar(value) { return String(Character(scalar)) }
            } else if body.hasPrefix("#") {
                if let value = UInt32(body.dropFirst()), let scalar = Unicode.Scalar(value) { return String(Character(scalar)) }
            } else if let char = named[body.lowercased()] {
                return char
            }
            return groups[0]
        }
    }

    // MARK: - Previews

    /// One clean line for the conversation list and the in app card
    /// (`recentPreviewText`): markdown marks out, whitespace collapsed,
    /// at most 80 characters; a file without text is named by its file.
    static func preview(_ message: Message, strings: Strings) -> String {
        var text = bubbleText(message.content ?? "")
        text = replace(text, "!?\\[([^\\]]*)\\]\\([^)]*\\)", "$1")
        text = replace(text, "[*_~`]+", "")
        text = replace(text, "(?m)^#{1,6}\\s+", "")
        text = replace(text, "(?m)^>\\s?", "")
        text = replace(text, "\\s+", " ").trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { return String(text.prefix(80)) }
        guard let file = message.attachments.first else { return "" }
        let name = file.fileName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return String((name.isEmpty ? strings(.fileSentPreview) : strings(.filePreview, name)).prefix(80))
    }

    static let quotedTextMax = 200

    /// A quote's text: cut to 200 characters like the stored quote.
    static func quoted(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > quotedTextMax else { return trimmed }
        return String(trimmed.prefix(quotedTextMax - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }

    /// A row as a quote shows it; a file without text shows its name.
    static func quotePreview(_ message: Message, fileLabel: String) -> String {
        let text = quoted(bubbleText(message.content ?? ""))
        if !text.isEmpty { return text }
        guard let file = message.attachments.first else { return "" }
        let name = file.fileName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? fileLabel : name
    }

    // MARK: - Link cards (`link-card.ts`)

    struct LinkCard: Sendable, Equatable {
        let title: String
        /// The host without "www.", hidden when it equals the title.
        let host: String
        let url: String
    }

    /// The link of a line that is nothing but an https link.
    static func linkOfLine(_ line: String) -> LinkCard? {
        let text = line.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
        if let named = firstMatch(text, "^\\[((?:\\\\.|[^\\]\\\\\\n]){1,120})\\]\\((https://[^\\s()<>]{1,2000})\\)$") {
            guard let url = httpsURL(named[2]) else { return nil }
            let title = replace(named[1], "\\\\([\\[\\]])", "$1").trimmingCharacters(in: .whitespaces)
            return title.isEmpty ? nil : LinkCard(title: title, host: host(of: url), url: url.absoluteString)
        }
        let stripped = replace(text, "[.,;:!?]+$", "")
        if let bare = firstMatch(stripped, "^<?(https://[^\\s()<>]{1,2000})>?$") {
            guard let url = httpsURL(bare[1]) else { return nil }
            var path = url.path
            while path.hasSuffix("/") { path.removeLast() }
            return LinkCard(title: host(of: url) + path, host: host(of: url), url: url.absoluteString)
        }
        return nil
    }

    /// The text without its last link only line, and that link as a card.
    static func splitLinkCard(_ text: String) -> (text: String, card: LinkCard?) {
        let lines = text.components(separatedBy: "\n")
        for index in stride(from: lines.count - 1, through: 0, by: -1) {
            guard let card = linkOfLine(lines[index]) else { continue }
            var rest = lines
            rest.remove(at: index)
            let joined = replace(rest.joined(separator: "\n"), "\\n{3,}", "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
            return (joined, card)
        }
        return (text, nil)
    }

    private static func httpsURL(_ text: String) -> URL? {
        guard let url = URL(string: text), url.scheme?.lowercased() == "https", let host = url.host, host.contains(".") else { return nil }
        return url
    }

    private static func host(of url: URL) -> String {
        let host = url.host ?? ""
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    // MARK: - Regex helpers

    static func replace(_ text: String, _ pattern: String, _ template: String, options: NSRegularExpression.Options = [.caseInsensitive]) -> String {
        guard let regex = RegexCache.shared.regex(pattern, options: options) else { return text }
        return regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
    }

    static func replace(_ text: String, _ pattern: String, options: NSRegularExpression.Options = [.caseInsensitive], _ transform: ([String]) -> String) -> String {
        guard let regex = RegexCache.shared.regex(pattern, options: options) else { return text }
        let ns = text as NSString
        var out = ""
        var last = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: match.range.location - last))
            var groups: [String] = []
            for index in 0..<match.numberOfRanges {
                let range = match.range(at: index)
                groups.append(range.location == NSNotFound ? "" : ns.substring(with: range))
            }
            out += transform(groups)
            last = match.range.location + match.range.length
        }
        out += ns.substring(from: last)
        return out
    }

    static func firstMatch(_ text: String, _ pattern: String, options: NSRegularExpression.Options = []) -> [String]? {
        guard let regex = RegexCache.shared.regex(pattern, options: options) else { return nil }
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (0..<match.numberOfRanges).map { index in
            let range = match.range(at: index)
            return range.location == NSNotFound ? "" : ns.substring(with: range)
        }
    }
}

/// Compiled patterns, shared.
final class RegexCache: @unchecked Sendable {
    static let shared = RegexCache()
    private let lock = NSLock()
    private var cache: [String: NSRegularExpression] = [:]

    func regex(_ pattern: String, options: NSRegularExpression.Options) -> NSRegularExpression? {
        let key = "\(options.rawValue)|\(pattern)"
        lock.lock()
        defer { lock.unlock() }
        if let hit = cache[key] { return hit }
        let regex = try? NSRegularExpression(pattern: pattern, options: options)
        cache[key] = regex
        return regex
    }
}

// MARK: - Markdown

/// A block of a message's markdown (GitHub flavour, the subset a chat needs).
indirect enum MDBlock: Sendable, Equatable {
    case paragraph([MDInline])
    case heading(level: Int, [MDInline])
    case list(ordered: Bool, start: Int, items: [MDListItem])
    case quote([MDBlock])
    case code(String)
    case rule
    case table(header: [[MDInline]], rows: [[[MDInline]]])
}

struct MDListItem: Sendable, Equatable {
    /// A task list item's box; nil for a plain item.
    var checked: Bool?
    var blocks: [MDBlock]
}

indirect enum MDInline: Sendable, Equatable {
    case text(String)
    case strong([MDInline])
    case emphasis([MDInline])
    case strike([MDInline])
    case code(String)
    case link(url: String, [MDInline])
    case image(alt: String, url: String)
    /// A single newline inside a paragraph: kept as a line break (design 6.1).
    case lineBreak
}

/// Parses markdown into blocks. Never fails: anything it does not know is text.
enum Markdown {
    static func parse(_ source: String) -> [MDBlock] {
        let lines = source.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        return parseBlocks(lines[...], depth: 0)
    }

    private static let maxDepth = 8

    private static func parseBlocks(_ lines: ArraySlice<String>, depth: Int) -> [MDBlock] {
        var blocks: [MDBlock] = []
        var index = lines.startIndex
        var paragraph: [String] = []

        func flush() {
            if !paragraph.isEmpty {
                let text = paragraph.joined(separator: "\n").trimmingCharacters(in: .whitespaces)
                if !text.isEmpty { blocks.append(.paragraph(parseInlines(text))) }
                paragraph = []
            }
        }

        while index < lines.endIndex {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                flush()
                index += 1
                continue
            }
            // Fenced code.
            if let fence = fenceMarker(line) {
                flush()
                var body: [String] = []
                index += 1
                while index < lines.endIndex {
                    if lines[index].trimmingCharacters(in: .whitespaces).hasPrefix(fence) { index += 1; break }
                    body.append(lines[index])
                    index += 1
                }
                blocks.append(.code(body.joined(separator: "\n")))
                continue
            }
            // Heading.
            if let heading = MessageText.firstMatch(line, "^ {0,3}(#{1,6})(?:[ \\t]+(.*?))?[ \\t]*#*[ \\t]*$") {
                flush()
                blocks.append(.heading(level: heading[1].count, parseInlines(heading[2])))
                index += 1
                continue
            }
            // Thematic break.
            if isRule(line) {
                flush()
                blocks.append(.rule)
                index += 1
                continue
            }
            // Block quote.
            if trimmed.hasPrefix(">") && depth < maxDepth {
                flush()
                var body: [String] = []
                while index < lines.endIndex {
                    let candidate = lines[index].trimmingCharacters(in: .whitespaces)
                    guard candidate.hasPrefix(">") else { break }
                    var rest = candidate.dropFirst()
                    if rest.first == " " { rest = rest.dropFirst() }
                    body.append(String(rest))
                    index += 1
                }
                blocks.append(.quote(parseBlocks(body[...], depth: depth + 1)))
                continue
            }
            // List.
            if let marker = listMarker(line), depth < maxDepth, paragraph.isEmpty || !marker.ordered || marker.start == 1 {
                flush()
                let (list, next) = parseList(lines, from: index, first: marker, depth: depth)
                blocks.append(list)
                index = next
                continue
            }
            // Table: a row with pipes over a separator line.
            if paragraph.isEmpty, line.contains("|"), index + 1 < lines.endIndex, isTableSeparator(lines[index + 1]) {
                let header = tableCells(line)
                var rows: [[[MDInline]]] = []
                index += 2
                while index < lines.endIndex, lines[index].contains("|"), !lines[index].trimmingCharacters(in: .whitespaces).isEmpty {
                    rows.append(tableCells(lines[index]).map(parseInlines))
                    index += 1
                }
                blocks.append(.table(header: header.map(parseInlines), rows: rows))
                continue
            }
            paragraph.append(line)
            index += 1
        }
        flush()
        return blocks
    }

    private static func fenceMarker(_ line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("```") { return "```" }
        if trimmed.hasPrefix("~~~") { return "~~~" }
        return nil
    }

    private static func isRule(_ line: String) -> Bool {
        let compact = line.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "\t", with: "")
        guard compact.count >= 3, let first = compact.first, first == "-" || first == "*" || first == "_" else { return false }
        return compact.allSatisfy { $0 == first }
    }

    struct ListMarker {
        let indent: Int
        let ordered: Bool
        let start: Int
        /// Where the item's content starts.
        let contentIndent: Int
        let content: String
    }

    static func listMarker(_ line: String) -> ListMarker? {
        guard let match = MessageText.firstMatch(line, "^([ \\t]*)([-*+]|[0-9]{1,9}[.)])([ \\t]+(.*))?$") else { return nil }
        let indent = match[1].replacingOccurrences(of: "\t", with: "    ").count
        let marker = match[2]
        let ordered = marker.first?.isNumber ?? false
        let content = match[4]
        if match[3].isEmpty && !content.isEmpty { return nil }
        let start = ordered ? Int(marker.dropLast()) ?? 1 : 1
        let spacing = match[3].prefix { $0 == " " || $0 == "\t" }.count
        return ListMarker(indent: indent, ordered: ordered, start: start, contentIndent: indent + marker.count + max(1, min(spacing, 4)), content: content)
    }

    private static func parseList(_ lines: ArraySlice<String>, from begin: Int, first: ListMarker, depth: Int) -> (MDBlock, Int) {
        var items: [MDListItem] = []
        var index = begin
        while index < lines.endIndex {
            guard let marker = listMarker(lines[index]), marker.ordered == first.ordered, marker.indent <= first.indent + 1,
                  marker.indent + 1 >= first.indent
            else { break }
            var body = [marker.content]
            index += 1
            var blankPending = false
            while index < lines.endIndex {
                let line = lines[index]
                if line.trimmingCharacters(in: .whitespaces).isEmpty {
                    blankPending = true
                    index += 1
                    continue
                }
                let indent = line.prefix { $0 == " " || $0 == "\t" }.replacingOccurrences(of: "\t", with: "    ").count
                if let next = listMarker(line), next.indent <= first.indent + 1 {
                    _ = next
                    break
                }
                if indent >= marker.contentIndent || (indent > first.indent && listMarker(line) != nil) {
                    if blankPending { body.append("") }
                    body.append(String(line.dropFirst(min(indent, marker.contentIndent))))
                    blankPending = false
                    index += 1
                    continue
                }
                if blankPending { break }
                // A lazy continuation line of the item's paragraph.
                body.append(line.trimmingCharacters(in: .whitespaces))
                index += 1
            }
            var checked: Bool?
            if let task = MessageText.firstMatch(body[0], "^\\[([ xX])\\][ \\t]+(.*)$") {
                checked = task[1] != " "
                body[0] = task[2]
            }
            items.append(MDListItem(checked: checked, blocks: parseBlocks(body[...], depth: depth + 1)))
            // A blank line followed by anything but an item ends the list.
            if blankPending, index < lines.endIndex, listMarker(lines[index]) == nil { break }
        }
        return (.list(ordered: first.ordered, start: first.start, items: items), index)
    }

    private static func isTableSeparator(_ line: String) -> Bool {
        MessageText.firstMatch(line, "^[ \\t]*\\|?[ \\t]*:?-+:?[ \\t]*(\\|[ \\t]*:?-+:?[ \\t]*)*\\|?[ \\t]*$") != nil && line.contains("-")
    }

    private static func tableCells(_ line: String) -> [String] {
        var text = line.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("|") { text.removeFirst() }
        if text.hasSuffix("|") { text.removeLast() }
        return text.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
    }

    // MARK: - Inlines

    static func parseInlines(_ text: String) -> [MDInline] {
        var parser = InlineParser(Array(text))
        return merge(parser.parse(until: nil, depth: 0))
    }

    /// Joins neighbouring text runs.
    static func merge(_ inlines: [MDInline]) -> [MDInline] {
        var out: [MDInline] = []
        for inline in inlines {
            if case .text(let next) = inline, case .text(let previous)? = out.last {
                out[out.count - 1] = .text(previous + next)
            } else {
                out.append(inline)
            }
        }
        return out
    }

    private struct InlineParser {
        let chars: [Character]
        var index = 0
        var buffer = ""

        init(_ chars: [Character]) { self.chars = chars }

        mutating func parse(until closer: String?, depth: Int) -> [MDInline] {
            var out: [MDInline] = []
            func flushText() {
                if !buffer.isEmpty {
                    out.append(.text(MessageText.decodeEntities(buffer)))
                    buffer = ""
                }
            }
            while index < chars.count {
                if let closer, matches(closer), index > 0 {
                    flushText()
                    index += closer.count
                    return out
                }
                let c = chars[index]
                switch c {
                case "\\":
                    if index + 1 < chars.count, chars[index + 1].isPunctuation || chars[index + 1].isSymbol {
                        buffer.append(chars[index + 1])
                        index += 2
                    } else {
                        buffer.append(c)
                        index += 1
                    }
                case "\n":
                    flushText()
                    out.append(.lineBreak)
                    index += 1
                case "`":
                    if let code = codeSpan() {
                        flushText()
                        out.append(.code(code))
                    } else {
                        buffer.append(c)
                        index += 1
                    }
                case "!" where peek(1) == "[":
                    if let (alt, url) = linkParts(from: index + 1) {
                        flushText()
                        out.append(.image(alt: alt, url: url))
                    } else {
                        buffer.append(c)
                        index += 1
                    }
                case "[":
                    let start = index
                    if let (label, url) = linkParts(from: index), depth < 6 {
                        flushText()
                        var inner = InlineParser(Array(label))
                        out.append(.link(url: url, Markdown.merge(inner.parse(until: nil, depth: depth + 1))))
                    } else {
                        index = start
                        buffer.append(c)
                        index += 1
                    }
                case "<":
                    if let url = autolink() {
                        flushText()
                        out.append(.link(url: url, [.text(url.hasPrefix("mailto:") ? String(url.dropFirst(7)) : url)]))
                    } else {
                        buffer.append(c)
                        index += 1
                    }
                case "*", "_", "~":
                    if let styled = emphasis(depth: depth) {
                        flushText()
                        out.append(styled)
                    } else {
                        buffer.append(c)
                        index += 1
                    }
                case "h", "w":
                    if let url = bareLink() {
                        flushText()
                        let target = url.hasPrefix("www.") ? "http://" + url : url
                        out.append(.link(url: target, [.text(url)]))
                    } else if let address = bareEmail() {
                        flushText()
                        out.append(.link(url: "mailto:" + address, [.text(address)]))
                    } else {
                        buffer.append(c)
                        index += 1
                    }
                default:
                    if let address = bareEmail() {
                        flushText()
                        out.append(.link(url: "mailto:" + address, [.text(address)]))
                    } else {
                        buffer.append(c)
                        index += 1
                    }
                }
            }
            flushText()
            return out
        }

        func peek(_ offset: Int) -> Character? {
            index + offset < chars.count ? chars[index + offset] : nil
        }

        func matches(_ text: String) -> Bool {
            let needle = Array(text)
            guard index + needle.count <= chars.count else { return false }
            return Array(chars[index..<index + needle.count]) == needle
        }

        mutating func codeSpan() -> String? {
            var run = 0
            while index + run < chars.count, chars[index + run] == "`" { run += 1 }
            var search = index + run
            while search < chars.count {
                if chars[search] == "`" {
                    var closing = 0
                    while search + closing < chars.count, chars[search + closing] == "`" { closing += 1 }
                    if closing == run {
                        var code = String(chars[(index + run)..<search]).replacingOccurrences(of: "\n", with: " ")
                        if code.count >= 2, code.hasPrefix(" "), code.hasSuffix(" "), code.trimmingCharacters(in: .whitespaces).count > 0 {
                            code = String(code.dropFirst().dropLast())
                        }
                        index = search + closing
                        return code
                    }
                    search += closing
                } else {
                    search += 1
                }
            }
            return nil
        }

        /// `[label](url "title")` starting at a `[`; moves past it.
        mutating func linkParts(from open: Int) -> (String, String)? {
            guard open < chars.count, chars[open] == "[" else { return nil }
            var level = 0
            var close = open
            while close < chars.count {
                let c = chars[close]
                if c == "\\" { close += 2; continue }
                if c == "[" { level += 1 }
                if c == "]" {
                    level -= 1
                    if level == 0 { break }
                }
                close += 1
            }
            guard close + 1 < chars.count, chars[close] == "]", chars[close + 1] == "(" else { return nil }
            var end = close + 2
            var parens = 1
            while end < chars.count {
                if chars[end] == "(" { parens += 1 }
                if chars[end] == ")" {
                    parens -= 1
                    if parens == 0 { break }
                }
                if chars[end] == "\n" { return nil }
                end += 1
            }
            guard end < chars.count else { return nil }
            let label = String(chars[(open + 1)..<close])
            var target = String(chars[(close + 2)..<end]).trimmingCharacters(in: .whitespaces)
            if let titled = MessageText.firstMatch(target, "^(\\S+)\\s+[\"'(].*[\"')]$") { target = titled[1] }
            if target.hasPrefix("<") && target.hasSuffix(">") { target = String(target.dropFirst().dropLast()) }
            index = end + 1
            return (label, MessageText.decodeEntities(target))
        }

        mutating func autolink() -> String? {
            guard let match = MessageText.firstMatch(String(chars[index...].prefix(2100)), "^<((?:https?://|mailto:)[^\\s<>]+)>") else { return nil }
            index += match[0].count
            return match[1]
        }

        /// A bare `https://` or `www.` link (GFM autolink): trailing
        /// punctuation and an unmatched `)` stay out of it.
        mutating func bareLink() -> String? {
            if index > 0, let before = chars[index - 1].unicodeScalars.first, CharacterSet.alphanumerics.contains(before) { return nil }
            let rest = String(chars[index...].prefix(2100))
            guard let match = MessageText.firstMatch(rest, "^(?:https?://|www\\.)[^\\s<]+") else { return nil }
            var url = match[0]
            while let last = url.last, ".,;:!?*_~'\"".contains(last) { url.removeLast() }
            while url.hasSuffix(")"), url.filter({ $0 == "(" }).count < url.filter({ $0 == ")" }).count { url.removeLast() }
            guard url.count > (url.hasPrefix("www.") ? 5 : 8) else { return nil }
            index += url.count
            return url
        }

        /// A bare email address (GFM autolink) at the start of a word. Reads each word once, so a long text stays cheap.
        mutating func bareEmail() -> String? {
            func isPart(_ c: Character, _ more: String) -> Bool { c.isASCII && (c.isLetter || c.isNumber || more.contains(c)) }
            guard chars[index].isASCII, chars[index].isLetter || chars[index].isNumber else { return nil }
            if index > 0, isPart(chars[index - 1], "._+-@") { return nil }
            var at = index
            while at < chars.count, isPart(chars[at], "._+-") { at += 1 }
            guard at < chars.count, chars[at] == "@" else { return nil }
            var end = at + 1
            while end < chars.count, isPart(chars[end], "._-") { end += 1 }
            while end > at + 1, chars[end - 1] == "." { end -= 1 }
            let host = String(chars[(at + 1)..<end])
            guard let last = host.last, last != "-", last != "_", host.contains("."), !host.hasPrefix("."), !host.contains("..") else { return nil }
            let address = String(chars[index..<end])
            index = end
            return address
        }

        /// `***both***`, `**strong**`, `__strong__`, `*em*`, `_em_`, `~~strike~~`.
        mutating func emphasis(depth: Int) -> MDInline? {
            guard depth < 6 else { return nil }
            let c = chars[index]
            var run = 0
            while index + run < chars.count, chars[index + run] == c, run < 4 { run += 1 }
            if c == "~" && run < 2 { return nil }
            // 3 marks are bold and italic at once; when no 3 close them, 2 may still open.
            if c != "~", run == 3, let both = emphasis(width: 3, depth: depth) { return both }
            return emphasis(width: c == "~" ? 2 : min(run, 2), depth: depth)
        }

        private mutating func emphasis(width: Int, depth: Int) -> MDInline? {
            let c = chars[index]
            let marker = String(repeating: String(c), count: width)
            // An opener is followed by text, not a space.
            guard index + width < chars.count, !chars[index + width].isWhitespace else { return nil }
            // `_` inside a word is no emphasis (snake_case).
            if c == "_", index > 0, chars[index - 1].isLetter || chars[index - 1].isNumber { return nil }
            // Find a closer: the same marker after some text, not after a space.
            var search = index + width + 1
            while search + width <= chars.count {
                if chars[search] == "\\" { search += 2; continue }
                if chars[search] == "`" { search += 1; continue }
                // 2 in a row belong to something bold inside, also where that begins after a space.
                if width == 1, chars[search] == c, search + 1 < chars.count, chars[search + 1] == c { search += 2; continue }
                if Array(chars[search..<search + width]) == Array(marker), !chars[search - 1].isWhitespace {
                    let after = search + width
                    let nextSame = after < chars.count && chars[after] == c
                    // Of 3 marks in a row the first closes what is inside: `**Note: *read this***`.
                    if width == 2 && nextSame && c != "~" {
                        search += 1
                        continue
                    }
                    if c == "_", after < chars.count, chars[after].isLetter || chars[after].isNumber {
                        search += 1
                        continue
                    }
                    let inner = String(chars[(index + width)..<search])
                    var parser = InlineParser(Array(inner))
                    let content = Markdown.merge(parser.parse(until: nil, depth: depth + 1))
                    index = after
                    switch (c, width) {
                    case ("~", _): return .strike(content)
                    case (_, 3): return .emphasis([.strong(content)])
                    case (_, 2): return .strong(content)
                    default: return .emphasis(content)
                    }
                }
                if chars[search] == "\n" && search + 1 < chars.count && chars[search + 1] == "\n" { return nil }
                search += 1
            }
            return nil
        }
    }
}

extension Array where Element == MDBlock {
    /// The plain text of blocks, one per line (for accessibility and tests).
    var plainText: String {
        map { block -> String in
            switch block {
            case .paragraph(let inlines), .heading(_, let inlines): return inlines.plainText
            case .list(_, _, let items): return items.map { $0.blocks.plainText }.joined(separator: "\n")
            case .quote(let blocks): return blocks.plainText
            case .code(let code): return code
            case .rule: return ""
            case .table(let header, let rows):
                return ([header] + rows).map { $0.map(\.plainText).joined(separator: ", ") }.joined(separator: "\n")
            }
        }.filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

extension Array where Element == MDInline {
    /// The plain text of inlines (for accessibility and tests).
    var plainText: String {
        map { inline -> String in
            switch inline {
            case .text(let text): return text
            case .strong(let inner), .emphasis(let inner), .strike(let inner): return inner.plainText
            case .code(let code): return code
            case .link(_, let inner): return inner.plainText
            case .image(let alt, _): return alt
            case .lineBreak: return "\n"
            }
        }.joined()
    }
}
