import Foundation

/// How rows from the poll and the push come together (spec 4.10, the web
/// reducer's `replace-messages` and `append-message`). Pure functions.
enum MessageMerge {
    /// Display order: `createdAt`, then id (spec C1.3).
    static func sorted(_ messages: [Message]) -> [Message] {
        messages.sorted { a, b in
            a.createdAt == b.createdAt ? a.id < b.id : a.createdAt < b.createdAt
        }
    }

    /// A poll snapshot over what the thread holds. The snapshot wins, except:
    /// - a row that is still typing, or has no content, never replaces the
    ///   local copy of the same id that is finished or has content (a poll
    ///   requested before the bot's reply was committed);
    /// - a local row missing from the snapshot but not older than its newest
    ///   row stays (pushed while the poll was in flight). Server times on
    ///   both sides, so the client clock does not matter.
    /// Callers never pass an empty snapshot: an empty answer replaces
    /// nothing (spec 4.10, 14.1.6).
    static func applySnapshot(_ incoming: [Message], to local: [Message]) -> [Message] {
        let existing = Dictionary(local.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        let merged = incoming.map { row -> Message in
            guard let had = existing[row.id] else { return row }
            let staler = (row.isTyping && !had.isTyping) || (!hasContent(row) && hasContent(had))
            return staler ? had : row
        }
        let ids = Set(incoming.map(\.id))
        let newest = incoming.map(\.createdAt).max() ?? Date(timeIntervalSince1970: 0)
        let kept = local.filter { !ids.contains($0.id) && $0.createdAt >= newest }
        return sorted(dedupe(merged + kept))
    }

    /// A pushed row: the same id replaces in place (the bot's placeholder
    /// becoming its reply); an identical re-push changes nothing; anything
    /// else is added. Returns nil when nothing changed.
    static func applyPush(_ row: Message, to local: [Message]) -> [Message]? {
        if let index = local.firstIndex(where: { $0.id == row.id }) {
            let had = local[index]
            if had == row { return nil }
            var next = local
            next[index] = row
            return sorted(next)
        }
        return sorted(local + [row])
    }

    /// Pending sends whose row has arrived leave the list: matched by
    /// `clientAssignedUuid`, or by the resolve line's id for a "question
    /// resolved" tap.
    static func dropConfirmed(_ pending: [PendingSend], messages: [Message]) -> [PendingSend] {
        guard !pending.isEmpty else { return pending }
        let uuids = Set(messages.compactMap(\.clientAssignedUuid))
        let ids = Set(messages.map(\.id))
        return pending.filter { send in
            !uuids.contains(send.uuid) && !(send.lineId.map(ids.contains) ?? false)
        }
    }

    private static func hasContent(_ message: Message) -> Bool {
        !(message.content ?? "").isEmpty
    }

    private static func dedupe(_ messages: [Message]) -> [Message] {
        var seen = Set<String>()
        return messages.filter { seen.insert($0.id).inserted }
    }
}
