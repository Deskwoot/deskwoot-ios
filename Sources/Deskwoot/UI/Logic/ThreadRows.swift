import CoreGraphics
import Foundation

/// One row of the thread as the cells draw it. `id` is stable: a sent
/// message keeps the id of its pending copy (`u:<uuid>`), the bot's
/// placeholder and the answer it becomes share `m:<id>`, so updates
/// reconfigure a row in place instead of adding one.
struct ThreadItem: Sendable, Equatable, Identifiable {
    enum Content: Sendable, Equatable {
        case dayLine(String)
        case activity(String)
        /// Continuous chat: "New conversation" or "Conversation closed · date".
        case divider(String)
        case message(MessageItem)
        case buttons(ButtonsItem)
        case typing(TypingItem)
        /// The rating card, with the survey's state.
        case csat(CsatState)
        /// The offer to mail the conversation, with its state.
        case transcript(TranscriptState)
        /// Direkt's greeting block above the first message (design 2.10.13).
        case lead(LeadItem)
    }

    let id: String
    var content: Content
    /// Space above and below the row's own drawing (design 2.10.1, 2.10.3).
    var top: CGFloat
    var bottom: CGFloat
}

struct MessageItem: Sendable, Equatable {
    enum Side: Sendable, Equatable {
        case incoming
        case visitor
    }

    enum Delivery: Sendable, Equatable {
        case stored
        /// On its way since then: pale after 1.5 s (design 2.10.7).
        case sending(since: Date)
        /// The server took it; its row is on the way.
        case sent
        case failed
        case uploading(progress: Double)
        case uploaded
    }

    struct Quote: Sendable, Equatable {
        let author: String?
        let text: String
        /// The quoted row's thread id, when the thread holds it.
        let targetItemId: String?
    }

    struct Attachment: Sendable, Equatable {
        /// Cache key (the attachment id; the upload id while it goes out).
        let id: String
        /// Signed link, relative to the API base, or nil while uploading.
        let url: String?
        let name: String
        let isImage: Bool
        /// The upload whose local preview to show.
        let uploadId: String?
    }

    struct Tracking: Sendable, Equatable {
        let title: String
        let meta: String?
        let expected: String?
        let url: String
    }

    let side: Side
    /// The stored row's id (reply target).
    let messageId: String?
    let pendingUuid: String?
    let uploadId: String?
    /// Markdown source of the bubble's text; nil: no text.
    let text: String?
    let readback: ReadbackList?
    let quote: Quote?
    let attachments: [Attachment]
    let linkCard: MessageText.LinkCard?
    let tracking: Tracking?
    let helpArticle: HelpArticleRef?
    /// "Fynn · AI assistant · 9:42" above the first bubble of an incoming group.
    let who: String?
    let whoIsAIAgent: Bool
    /// The face beside the last bubble of an incoming group.
    let face: Face?
    /// The visitor's time under the last bubble of a group.
    let time: String?
    /// The last bubble of a group gets the 6 pt corner.
    let tail: Bool
    /// False for a reply that is only a link: the card alone.
    let hasBubble: Bool
    let delivery: Delivery
    /// Reply is offered (stored team and visitor rows while the visitor can write).
    let canReply: Bool
    let replyAuthor: String
    let replyText: String
    /// Who wrote it, for VoiceOver and the announcement of a new message.
    let authorName: String
    /// The text as one plain line, for VoiceOver.
    let plainText: String
    /// A failed send: why, in the visitor's language ("Not sent", a limit,
    /// a resolved conversation), and whether trying again can work
    /// (design 2.10.7).
    var failureText: String? = nil
    var canRetry = true
}

struct ButtonsItem: Sendable, Equatable {
    enum Kind: Sendable, Equatable {
        /// Fynn's choice buttons and the greeting's start buttons: a column.
        case choices
        /// Fynn's fixed buttons ("Question resolved", "Talk to the team"): a wrapping row.
        case fixed
    }

    struct Button: Sendable, Equatable {
        enum Icon: Sendable, Equatable {
            case none, check, person
        }

        let label: String
        let action: ChatButton
        let icon: Icon
    }

    let kind: Kind
    let buttons: [Button]
    /// A request runs (fixed buttons are disabled).
    let busy: Bool
    /// "Question resolved" failed: the send failed line under the buttons.
    let failed: Bool
}

struct TypingItem: Sendable, Equatable {
    let face: Face
    let name: String
    /// "Checking your order…" while Fynn runs a known tool; nil: the dots.
    let toolLine: String?
}

/// Builds the thread's rows from the session state, by the web's rules
/// (`composeThread`, `MessageList.tsx`, design 2.10).
struct ThreadRowBuilder {
    struct Input {
        var thread: ThreadState
        var config: WidgetConfig
        var strings: Strings
        var formatting: DateFormatting
        var now: Date
        /// Direkt draws the greeting above the list instead (design 2.10.13).
        var greetingInList = true
        /// Direkt's greeting block: the first row, the greeting's start
        /// buttons follow it.
        var lead: LeadItem?
        /// "Question resolved" runs or failed (UI state).
        var fixedBusy = false
        var fixedFailed = false
        /// Stored messages that came from the visitor's uploads in this view
        /// (message id to upload id): they keep the upload's row and preview.
        var uploadMessages: [String: String] = [:]
    }

    static let groupWindow: TimeInterval = 180
    static let greetingId = "greeting"

    /// A row of the thread before it becomes an item.
    private struct Row {
        enum Kind {
            case server(Message)
            case pending(PendingSend)
            case upload(UploadState)
            case greeting(String)
        }

        let key: String
        let kind: Kind
        let createdAt: Date
        let role: MessageRole
        let conversationId: String?
        /// The writer's name for grouping; nil for the visitor.
        var authorName: String?
        var aiAgent: String?
        var author: Author?
        /// The label of a "question resolved" row.
        var resolvedLabel: String?
        var isGreeting: Bool { if case .greeting = kind { return true } else { return false } }
        var isSystem: Bool { role == .system }
    }

    static func build(_ input: Input) -> [ThreadItem] {
        let thread = input.thread
        let config = input.config
        let strings = input.strings
        let people = People(config: config, fallbackName: strings(.support))

        // 1. The rows: server rows without empty placeholders, pending sends, uploads, the greeting.
        var rows: [Row] = []
        let placeholder = thread.messages.last { $0.role != .visitor && $0.role != .system }
            .flatMap { $0.isTyping && !$0.hasText ? $0 : nil }
        var lastFynnEnd: Message?
        // Ids rest on server rules the client does not enforce (one resolve
        // line per answer, one row per client uuid): the first row keeps the
        // id, a later one falls back to its own `m:<id>`.
        var usedKeys = Set<String>()
        for message in thread.messages {
            if message.isTyping && !message.hasText { continue }
            if message.contentOmitted { continue }
            if message.role != .system && !message.questionResolved && !message.hasText && message.attachments.isEmpty { continue }
            if message.fynnEnd != nil { lastFynnEnd = message }
            var rowKey = input.uploadMessages[message.id].map { "up:" + $0 } ?? key(for: message, answer: lastFynnEnd)
            if usedKeys.contains(rowKey) { rowKey = "m:" + message.id }
            if usedKeys.contains(rowKey) { continue }
            usedKeys.insert(rowKey)
            var row = Row(
                key: rowKey,
                kind: .server(message),
                createdAt: message.createdAt,
                role: message.role,
                conversationId: message.conversationId
            )
            if message.role == .bot || message.role == .agent {
                let author = people.author(of: message)
                row.author = author
                row.authorName = author.name
                row.aiAgent = message.sender.kind == .aiAgent ? message.sender.name : nil
            }
            if message.questionResolved { row.resolvedLabel = lastFynnEnd?.fynnEnd?.resolved }
            rows.append(row)
        }
        let serverKeys = Set(rows.map(\.key))
        for send in thread.pending where thread.owns(send) {
            var answer: Message?
            if send.questionResolved {
                answer = thread.messages.last { $0.fynnEnd != nil && $0.createdAt < send.createdAt }
            }
            let key = send.questionResolved ? "qr:" + (answer?.id ?? send.uuid) : "u:" + send.uuid
            // The server's line for the same tap wins.
            if serverKeys.contains(key) { continue }
            rows.append(Row(key: key, kind: .pending(send), createdAt: send.createdAt, role: .visitor, conversationId: nil))
        }
        let storedUploads = Set(rows.map(\.key))
        for upload in thread.uploads where upload.phase != .failed && !storedUploads.contains("up:" + upload.id) {
            rows.append(Row(key: "up:" + upload.id, kind: .upload(upload), createdAt: upload.startedAt ?? input.now, role: .visitor, conversationId: nil))
        }
        rows.sort { a, b in a.createdAt == b.createdAt ? a.key < b.key : a.createdAt < b.createdAt }
        let greeting = config.greeting?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !greeting.isEmpty && input.greetingInList {
            let author = people.firstAnswerer
            var row = Row(key: greetingId, kind: .greeting(greeting), createdAt: Date(timeIntervalSince1970: 0),
                          role: people.botActive ? .bot : .agent, conversationId: nil)
            row.author = author
            row.authorName = author.name
            rows.insert(row, at: 0)
        }

        // 2. Continuous chat: where conversations start and end.
        var dividersBefore: [Int: String] = [:]
        var dividersAfter: [Int: String] = [:]
        if config.continuousChat {
            var lastIndex: [String: Int] = [:]
            for (index, row) in rows.enumerated() { if let id = row.conversationId { lastIndex[id] = index } }
            var started = Set<String>()
            let segments = Dictionary(thread.segments.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
            for (index, row) in rows.enumerated() {
                guard let id = row.conversationId else { continue }
                if !started.contains(id) {
                    if !started.isEmpty { dividersBefore[index] = strings(.newConversation) }
                    started.insert(id)
                }
                if lastIndex[id] == index, let segment = segments[id], segment.status == .resolved {
                    let date = segment.resolvedAt.map { input.formatting.dividerDate($0, now: input.now) }
                    dividersAfter[index] = date.map { "\(strings(.chatClosed)) · \($0)" } ?? strings(.chatClosed)
                }
            }
        }

        // 3. Who may press buttons, and which rows carry them.
        let canWrite = thread.canSend
        let visitorWrote = rows.contains { $0.role == .visitor }
        let firstReal = rows.first { !$0.isGreeting }
        let firstRealDay = firstReal.flatMap { input.formatting.dayKey($0.createdAt) }

        func sameGroup(_ a: Row, _ b: Row) -> Bool {
            if a.isSystem || b.isSystem || a.role != b.role || a.aiAgent != b.aiAgent { return false }
            if a.role != .visitor && a.authorName != b.authorName { return false }
            if a.isGreeting || b.isGreeting { return false }
            return abs(b.createdAt.timeIntervalSince(a.createdAt)) <= groupWindow
        }

        var items: [ThreadItem] = []
        if let lead = input.lead, !input.greetingInList {
            items.append(ThreadItem(id: "lead", content: .lead(lead), top: 0, bottom: 14))
            if !greeting.isEmpty, canWrite, !visitorWrote, !config.greetingButtons.isEmpty {
                let buttons = config.greetingButtons.map { ButtonsItem.Button(label: $0, action: .greeting(label: $0), icon: .none) }
                items.append(ThreadItem(id: "start:greeting", content: .buttons(ButtonsItem(kind: .choices, buttons: buttons, busy: false, failed: false)), top: 0, bottom: 14))
            }
        }
        var previousDay: String?
        let byId = Dictionary(thread.messages.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        let keysById: [String: String] = Dictionary(rows.compactMap { row -> (String, String)? in
            if case .server(let message) = row.kind { return (message.id, row.key) }
            return nil
        }, uniquingKeysWith: { _, last in last })

        for (index, row) in rows.enumerated() {
            if let divider = dividersBefore[index] {
                items.append(ThreadItem(id: "div-new:" + (row.conversationId ?? "\(index)"), content: .divider(divider), top: 2, bottom: 14))
            }
            // The day line.
            let day = row.isGreeting ? firstRealDay : input.formatting.dayKey(row.createdAt)
            // A divider right before the row stands in for its day line (`MessageList.tsx`).
            let dividerAbove = dividersBefore[index] != nil || (index > 0 && dividersAfter[index - 1] != nil)
            if let day, day != previousDay, firstReal != nil, !dividerAbove || previousDay == nil {
                let date = row.isGreeting ? (firstReal?.createdAt ?? input.now) : row.createdAt
                if let label = input.formatting.dayLine(date, now: input.now) {
                    items.append(ThreadItem(id: "day:" + day, content: .dayLine(label), top: 2, bottom: 14))
                }
            }
            if let day { previousDay = day }

            if row.isSystem, case .server(let message) = row.kind {
                items.append(ThreadItem(id: row.key, content: .activity(activityText(message, strings: strings)), top: 2, bottom: 14))
                if let divider = dividersAfter[index] {
                    items.append(ThreadItem(id: "div-closed:" + (row.conversationId ?? row.key), content: .divider(divider), top: 2, bottom: 14))
                }
                continue
            }

            let previous = index > 0 && dividersBefore[index] == nil ? rows[index - 1] : nil
            let next = index + 1 < rows.count && dividersAfter[index] == nil && dividersBefore[index + 1] == nil ? rows[index + 1] : nil
            let groupStart = !(previous.map { sameGroup($0, row) } ?? false)
            let groupEnd = !(next.map { sameGroup(row, $0) } ?? false)
            let incoming = row.role != .visitor

            var who: String?
            var whoIsAI = false
            if incoming && groupStart, let author = row.author {
                var last = row
                var cursor = index + 1
                while cursor < rows.count, dividersBefore[cursor] == nil, sameGroup(last, rows[cursor]) {
                    last = rows[cursor]
                    cursor += 1
                }
                let label: String
                switch author.role {
                case .ai:
                    label = strings(.aiAgentBadge, author.name)
                    whoIsAI = true
                case .bot:
                    label = "\(author.name) · \(strings(.aiAssistant))"
                default:
                    label = author.name
                }
                let time = last.isGreeting ? nil : input.formatting.clock(last.createdAt)
                who = time.map { "\(label) · \($0)" } ?? label
            }

            let message = makeMessage(
                row: row, input: input, people: people, byId: byId, keysById: keysById,
                incoming: incoming, groupEnd: groupEnd, who: who, whoIsAI: whoIsAI, canWrite: canWrite
            )

            // Buttons under this row: Fynn's choices, then his fixed buttons, or the greeting's start buttons.
            var buttonRows: [(id: String, item: ButtonsItem)] = []
            if case .server(let server) = row.kind {
                if server.id == thread.choicesMessageId, !server.buttons.isEmpty {
                    buttonRows.append(("choices:" + server.id, ButtonsItem(kind: .choices, buttons: server.buttons.map { .init(label: $0, action: .choice(label: $0), icon: .none) }, busy: false, failed: false)))
                }
                if server.id == thread.fynnEndMessageId, let end = server.fynnEnd {
                    let team = config.available ? end.team : (end.teamAway ?? end.team)
                    var list: [ButtonsItem.Button] = []
                    if let resolved = end.resolved { list.append(.init(label: resolved, action: .fynnResolved, icon: .check)) }
                    if let team { list.append(.init(label: team, action: .fynnTeam(label: team), icon: .person)) }
                    if !list.isEmpty {
                        buttonRows.append(("fynn:" + server.id, ButtonsItem(kind: .fixed, buttons: list, busy: input.fixedBusy, failed: input.fixedFailed)))
                    }
                }
            } else if row.isGreeting, canWrite, !visitorWrote, !config.greetingButtons.isEmpty {
                buttonRows.append(("start:greeting", ButtonsItem(kind: .choices, buttons: config.greetingButtons.map { .init(label: $0, action: .greeting(label: $0), icon: .none) }, busy: false, failed: false)))
            }

            let tight = !groupEnd && buttonRows.isEmpty
            items.append(ThreadItem(id: row.key, content: .message(message), top: 0, bottom: tight ? 4 : 14))
            for (index, entry) in buttonRows.enumerated() {
                // Rows of buttons under one message stand 8 apart (design 2.10.10).
                items.append(ThreadItem(id: entry.id, content: .buttons(entry.item), top: 0, bottom: index < buttonRows.count - 1 ? 8 : 14))
            }
            if let divider = dividersAfter[index] {
                items.append(ThreadItem(id: "div-closed:" + (row.conversationId ?? row.key), content: .divider(divider), top: 2, bottom: 14))
            }
        }

        // 4. The typing row: the bot thinking or running a tool, or a person typing.
        if thread.botThinking || thread.agentTyping {
            let author = people.typingAuthor(botThinking: thread.botThinking, messages: thread.messages)
            let tool = thread.botThinking ? toolLine(thread.botTool, strings: strings) : nil
            let id = thread.botThinking ? (placeholder.map { "m:" + $0.id } ?? "typing") : "typing-agent"
            items.append(ThreadItem(id: id, content: .typing(TypingItem(face: author.face, name: author.name, toolLine: tool)), top: 0, bottom: 12))
        }

        // 5. After the conversation: the rating card and the transcript offer.
        if thread.csatDue {
            items.append(ThreadItem(id: "csat:" + (thread.conversationId ?? ""), content: .csat(thread.csatState), top: 4, bottom: 14))
        }
        if thread.transcriptOffered {
            items.append(ThreadItem(id: "transcript:" + (thread.conversationId ?? ""), content: .transcript(thread.transcriptState), top: 0, bottom: 14))
        }
        // A list with one id twice would make the diffable snapshot throw in
        // the host app: the first row wins.
        var seen = Set<String>()
        let unique = items.filter { seen.insert($0.id).inserted }
        assert(unique.count == items.count, "thread rows with the same id")
        return unique
    }

    /// The thread key of a server row.
    private static func key(for message: Message, answer: Message?) -> String {
        if message.questionResolved { return "qr:" + (answer?.id ?? message.id) }
        if let uuid = message.clientAssignedUuid, message.role == .visitor { return "u:" + uuid }
        return "m:" + message.id
    }

    private static func makeMessage(
        row: Row, input: Input, people: People, byId: [String: Message], keysById: [String: String],
        incoming: Bool, groupEnd: Bool, who: String?, whoIsAI: Bool, canWrite: Bool
    ) -> MessageItem {
        let strings = input.strings
        var raw: String?
        var attachments: [MessageItem.Attachment] = []
        var quoteSource: MessageQuote?
        var readback: ReadbackList?
        var tracking: MessageItem.Tracking?
        var helpArticle: HelpArticleRef?
        var delivery = MessageItem.Delivery.stored
        var messageId: String?
        var pendingUuid: String?
        var uploadId: String?
        var conversationStored = false
        var failure: SendFailure?

        switch row.kind {
        case .server(let message):
            messageId = message.id
            conversationStored = message.conversationId != nil
            raw = message.questionResolved ? (row.resolvedLabel ?? strings(.questionResolved)) : message.content
            raw = raw.map { DerivedText.shared.bubble($0, html: message.contentType == "HTML") }
            let fromUpload = input.uploadMessages[message.id]
            attachments = message.attachments.map { file in
                let name = file.fileName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return MessageItem.Attachment(id: file.id, url: file.fileUrl, name: name.isEmpty ? strings(.fileLabel) : name, isImage: file.isImage, uploadId: fromUpload)
            }
            quoteSource = message.replyTo
            readback = message.readback
            helpArticle = message.helpArticle
            if let card = message.trackingCard, row.role != .visitor {
                let title: String
                switch card.status {
                case .outForDelivery: title = strings(.trackingOutForDelivery)
                case .shipped: title = strings(.trackingOnItsWay)
                case nil: title = strings(.trackingParcel)
                }
                let meta = [card.orderNumber.map { strings(.trackingOrder, $0) }, card.carrier].compactMap { $0 }.joined(separator: " · ")
                let expected = card.expectedDay.flatMap { input.formatting.deliveryDay($0) }.map { strings(.trackingExpected, $0) }
                tracking = .init(title: title, meta: meta.isEmpty ? nil : meta, expected: expected, url: card.url)
            }
        case .pending(let send):
            pendingUuid = send.uuid
            failure = send.state == .failed ? send.error : nil
            raw = send.text
            quoteSource = send.replyTo
            helpArticle = send.helpArticle
            switch send.state {
            case .sending: delivery = .sending(since: send.createdAt)
            case .sent: delivery = .sent
            case .failed: delivery = .failed
            }
        case .upload(let upload):
            uploadId = upload.id
            let isImage = upload.mimeType?.lowercased().hasPrefix("image/") ?? false
            attachments = [.init(id: "up:" + upload.id, url: nil, name: upload.fileName.isEmpty ? strings(.fileLabel) : upload.fileName, isImage: isImage, uploadId: upload.id)]
            delivery = upload.phase == .uploading ? .uploading(progress: upload.progress) : .uploaded
        case .greeting(let text):
            raw = text
        }

        // The link card: incoming rows without a readback.
        var text = raw?.trimmingCharacters(in: .whitespacesAndNewlines)
        var linkCard: MessageText.LinkCard?
        if incoming, readback == nil, let current = text, !current.isEmpty {
            let split = DerivedText.shared.linkCard(current)
            linkCard = split.card
            text = split.text
        }
        if text?.isEmpty ?? false { text = nil }

        // The quote above the text.
        var quote: MessageItem.Quote?
        if let source = quoteSource {
            let quoted = byId[source.messageId]
            let author: String? = quoted.map { $0.role == .visitor ? strings(.you) : people.businessName }
            let fallback = quoted.map { MessageText.quotePreview($0, fileLabel: strings(.fileLabel)) } ?? ""
            let shown = !source.text.isEmpty ? source.text : (fallback.isEmpty ? strings(.fileLabel) : fallback)
            quote = .init(author: author, text: shown, targetItemId: quoted.flatMap { keysById[$0.id] })
        }

        let hasBubble = text != nil || readback != nil || !attachments.isEmpty
        let isVisitor = !incoming
        let author = row.author
        let face = incoming && groupEnd ? (author?.face ?? people.business.face) : nil
        let time = isVisitor && groupEnd ? input.formatting.clock(row.createdAt) : nil

        // Reply: stored team and visitor rows while the visitor can write (`canReplyTo`).
        var canReply = false
        if case .server(let message) = row.kind {
            canReply = canWrite && message.role != .system && !message.isTyping && !message.questionResolved && conversationStored
        }
        let replyText: String
        if case .server(let message) = row.kind {
            replyText = DerivedText.shared.quotePreview(message, fileLabel: strings(.fileLabel))
        } else {
            replyText = text ?? ""
        }

        var plain = readback.map { list in ([list.intro] + list.rows.map { "\($0.label) \($0.value)" } + [list.ask]).joined(separator: "\n") }
            ?? text.map { DerivedText.shared.plain($0) } ?? ""
        if plain.isEmpty, let card = linkCard { plain = card.title }
        if plain.isEmpty { plain = attachments.map(\.name).joined(separator: ", ") }

        return MessageItem(
            side: incoming ? .incoming : .visitor,
            messageId: messageId,
            pendingUuid: pendingUuid,
            uploadId: uploadId,
            text: text,
            readback: readback,
            quote: quote,
            attachments: attachments,
            linkCard: linkCard,
            tracking: tracking,
            helpArticle: isVisitor ? helpArticle : nil,
            who: who,
            whoIsAIAgent: whoIsAI,
            face: face,
            time: time,
            tail: groupEnd,
            hasBubble: hasBubble,
            delivery: delivery,
            canReply: canReply,
            replyAuthor: isVisitor ? strings(.you) : people.businessName,
            replyText: replyText,
            authorName: isVisitor ? strings(.you) : (author?.name ?? people.businessName),
            plainText: plain,
            failureText: failure.map { failureText($0, strings: strings) } ?? (delivery == .failed ? strings(.notSent) : nil),
            canRetry: failure.map(retryWorks) ?? true
        )
    }

    /// The reason under a message that was not sent.
    static func failureText(_ failure: SendFailure, strings: Strings) -> String {
        switch failure {
        case .notSent, .rejected: return strings(.notSent)
        case .rateLimited: return strings(.sendRateLimited)
        case .messageTooLong: return strings(.messageTooLong)
        case .newConversationLimit: return strings(.sendNewConversationLimit)
        case .monthlyConversationLimit: return strings(.sendMonthlyLimit)
        case .conversationResolved: return strings(.sendConversationResolved)
        }
    }

    /// Trying again can work after no answer, a rate limit or an unknown
    /// refusal; never for the limits, a resolved conversation or a text that
    /// is too long.
    static func retryWorks(_ failure: SendFailure) -> Bool {
        switch failure {
        case .notSent, .rateLimited, .rejected: return true
        case .messageTooLong, .newConversationLimit, .monthlyConversationLimit, .conversationResolved: return false
        }
    }

    /// The widget's own wording of an activity line (`activityLabelKey`);
    /// unknown kinds keep the server's text.
    static func activityText(_ message: Message, strings: Strings) -> String {
        let name = message.agentName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        switch message.activityKind {
        case "agent_joined": return name.isEmpty ? strings(.teamMemberJoined) : strings(.agentJoined, name)
        case "agent_left": return name.isEmpty ? strings(.teamMemberLeft) : strings(.agentLeft, name)
        case "bot_handoff":
            switch message.handoff {
            case "assigned": return name.isEmpty ? strings(.botHandoffAssigned) : strings(.botHandoffAiAgent, name)
            case "queued": return strings(.botHandoffQueued)
            case "waiting": return strings(.botHandoffWaiting)
            default: return message.content ?? ""
            }
        case "continued_via_email":
            if let email = message.activityEmail, !email.isEmpty { return strings(.continuedByEmail, email) }
            return message.content ?? ""
        case "resolved_by_contact": return strings(.resolvedByYou)
        case "resolved", "auto_resolved": return strings(.conversationResolved)
        case "reopened_by_customer", "reopened_by_agent": return strings(.conversationReopened)
        case "status_changed":
            return VisitorRules.isResolveLine(message.content) ? strings(.conversationResolved) : (message.content ?? "")
        default:
            return message.content ?? ""
        }
    }

    /// The tool line while Fynn runs a known tool (design 2.10.9).
    static func toolLine(_ tool: String?, strings: Strings) -> String? {
        switch tool {
        case "order": return strings(.toolOrder)
        case "lookup": return strings(.toolLookup)
        case "times": return strings(.toolTimes)
        case "appointments": return strings(.toolAppointments)
        case "details": return strings(.toolDetails)
        case "products": return strings(.toolProducts)
        case "checking": return strings(.toolChecking)
        default: return nil
        }
    }
}

extension ThreadState {
    /// Text the visitor wrote that waits for the step before the chat.
    var hasHeldMessages: Bool { !heldMessages.isEmpty }

    /// Whether a pending send belongs to the conversation on screen: it
    /// shows only there (one written before the first message created the
    /// conversation has none yet).
    func owns(_ send: PendingSend) -> Bool {
        send.conversationId == nil || send.conversationId == conversationId
    }
}

/// The text a row derives from its message (HTML to markdown, entities, the
/// link card, the plain line VoiceOver reads), kept per content: when the
/// rows are built again (a new reply, the bot's typing row) no message is
/// parsed a second time. NSCache is safe from any thread.
final class DerivedText: @unchecked Sendable {
    static let shared = DerivedText()

    private let countLock = NSLock()
    private var parsed = 0

    /// How many texts were derived, not found (tests).
    var misses: Int {
        countLock.lock()
        defer { countLock.unlock() }
        return parsed
    }

    private func missed() {
        countLock.lock()
        parsed += 1
        countLock.unlock()
    }

    private final class Box<T>: NSObject {
        let value: T
        init(_ value: T) { self.value = value }
    }

    private let bubbles = NSCache<NSString, Box<String>>()
    private let cards = NSCache<NSString, Box<(card: MessageText.LinkCard?, text: String)>>()
    private let plains = NSCache<NSString, Box<String>>()
    private let previews = NSCache<NSString, Box<String>>()

    init() {
        for cache in [bubbles, plains, previews] as [NSCache<NSString, Box<String>>] { cache.countLimit = 4000 }
        cards.countLimit = 4000
    }

    /// The bubble's markdown from the row's content.
    func bubble(_ content: String, html: Bool) -> String {
        let key = ((html ? "h|" : "t|") + content) as NSString
        if let hit = bubbles.object(forKey: key) { return hit.value }
        missed()
        let value: String
        if html || content.contains("<") {
            value = MessageText.bubbleText(content)
        } else {
            value = MessageText.decodeEntities(content).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        bubbles.setObject(Box(value), forKey: key)
        return value
    }

    func linkCard(_ text: String) -> (card: MessageText.LinkCard?, text: String) {
        if let hit = cards.object(forKey: text as NSString) { return hit.value }
        missed()
        let split = MessageText.splitLinkCard(text)
        let value = (card: split.card, text: split.text)
        cards.setObject(Box(value), forKey: text as NSString)
        return value
    }

    func plain(_ text: String) -> String {
        if let hit = plains.object(forKey: text as NSString) { return hit.value }
        missed()
        let value = Markdown.parse(text).plainText
        plains.setObject(Box(value), forKey: text as NSString)
        return value
    }

    func quotePreview(_ message: Message, fileLabel: String) -> String {
        let key = "\(message.id)|\(message.content ?? "")|\(message.attachments.count)|\(fileLabel)" as NSString
        if let hit = previews.object(forKey: key) { return hit.value }
        missed()
        let value = MessageText.quotePreview(message, fileLabel: fileLabel)
        previews.setObject(Box(value), forKey: key)
        return value
    }
}
