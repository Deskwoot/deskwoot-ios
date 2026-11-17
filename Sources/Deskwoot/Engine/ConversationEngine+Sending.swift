import Foundation

/// What a send asks the server for besides the text.
enum SendAction: String, Sendable {
    /// Fynn's team button: the visitor wants a person (spec C2.3).
    case team
}

/// Visitor messages (spec 1.4, 2.2, 4.9) and the gate before the first one
/// (spec 7.1, C4).
extension ConversationEngine {
    // MARK: - Send

    /// The longest message the server takes (spec 1.4: 20,000 characters,
    /// counted as JavaScript does, in UTF-16 units).
    static let maxMessageLength = 20_000

    /// Sends a message. Answers at once and never waits
    /// for the delivery, which runs in the background:
    /// - `.queued(uuid)`: a pending row carries the text; its state tells
    ///   how the delivery goes (and it waits for a first identity check).
    /// - `.held`: the text waits in `thread.heldMessages` for the step
    ///   before the chat.
    /// - `.refused(reason)`: nothing was taken; the text stays with the
    ///   caller.
    @discardableResult
    func send(_ text: String, action: SendAction? = nil, replyTo: MessageQuote? = nil, article: HelpArticleRef? = nil) -> SendOutcome {
        let outcome = queueMessage(text, action: action, replyTo: replyTo, article: article, gateApplies: true)
        if case .queued(let uuid) = outcome { launchDelivery(uuid) }
        return outcome
    }

    /// The checks of `send` and the row, without starting the delivery.
    private func queueMessage(_ text: String, action: SendAction?, replyTo: MessageQuote?, article: HelpArticleRef? = nil, gateApplies: Bool) -> SendOutcome {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .refused(.empty) }
        guard trimmed.utf16.count <= Self.maxMessageLength else { return .refused(.tooLong) }
        guard !stopped, localLoaded, state.config != nil, identityBlocked == nil, state.phase != .failed else { return .refused(.notReady) }
        guard !thread.closed, !thread.inEndState else { return .refused(.closed) }
        // During a first identity check the gate is not known yet: the row
        // waits and the delivery decides.
        let checking = verifyTask != nil
        if gateApplies && !checking && thread.gate != .none {
            updateThread { $0.heldMessages.append(trimmed) }
            commit()
            return .held
        }
        // The same text resent right after it failed, into the same
        // conversation: the same id, so a copy the server stored after all
        // comes back instead of a second one.
        if let last = lastFailedSend, last.text == trimmed, last.conversationId == thread.conversationId,
           !discardedUuids.contains(last.uuid),
           let row = thread.pending.first(where: { $0.uuid == last.uuid }), row.state == .failed,
           row.fynnAction == action?.rawValue
        {
            lastFailedSend = nil
            updatePending(row.uuid) { $0.state = .sending; $0.error = nil }
            commit()
            return .queued(uuid: row.uuid)
        }
        let row = PendingSend(
            uuid: deps.ids.makeUUID(),
            text: trimmed,
            state: .sending,
            error: nil,
            createdAt: clock.now(),
            replyTo: replyTo,
            fynnAction: action?.rawValue,
            questionResolved: false,
            lineId: nil,
            conversationId: thread.conversationId,
            helpArticle: article
        )
        updateThread { $0.pending.append(row) }
        if checking { waitingForVerify.insert(row.uuid) }
        commit()
        return .queued(uuid: row.uuid)
    }

    /// Sends a failed message again with its own id, in the background.
    func retry(pendingUuid: String) {
        guard !stopped, !thread.closed, !thread.inEndState, identityBlocked == nil, !discardedUuids.contains(pendingUuid),
              let send = thread.pending.first(where: { $0.uuid == pendingUuid }),
              send.state == .failed, !send.questionResolved
        else { return }
        if lastFailedSend?.uuid == pendingUuid { lastFailedSend = nil }
        updatePending(pendingUuid) { $0.state = .sending; $0.error = nil }
        commit()
        launchDelivery(pendingUuid)
    }

    /// Drops a failed message. Its id is remembered so it never goes out
    /// again.
    func discard(pendingUuid: String) {
        guard let send = thread.pending.first(where: { $0.uuid == pendingUuid }), send.state == .failed else { return }
        discardedUuids.insert(pendingUuid)
        if lastFailedSend?.uuid == pendingUuid { lastFailedSend = nil }
        updateThread { $0.pending.removeAll { $0.uuid == pendingUuid } }
        commit()
    }

    // MARK: - Pending rows: on screen, or parked with their conversation

    /// A pending row, shown (`thread.pending`) or parked with a conversation
    /// that is not on screen.
    func pendingRow(_ uuid: String) -> PendingSend? {
        thread.pending.first { $0.uuid == uuid } ?? parkedPending.first { $0.uuid == uuid }
    }

    func updatePending(_ uuid: String, _ change: (inout PendingSend) -> Void) {
        if let index = thread.pending.firstIndex(where: { $0.uuid == uuid }) {
            updateThread { change(&$0.pending[index]) }
        } else if let index = parkedPending.firstIndex(where: { $0.uuid == uuid }) {
            change(&parkedPending[index])
        }
    }

    func removePending(_ uuid: String) {
        updateThread { $0.pending.removeAll { $0.uuid == uuid } }
        parkedPending.removeAll { $0.uuid == uuid }
    }

    /// The thread now shows `conversationId`: its own rows show, the others
    /// wait parked (their deliveries go on). `keepingUnassigned`: rows
    /// written before any conversation stay too (they become the visitor's
    /// next messages in the conversation a restore found).
    func showPending(of conversationId: String?, keepingUnassigned: Bool = false) {
        let all = thread.pending + parkedPending
        let left = leftFreshRows
        let shows = { (row: PendingSend) -> Bool in
            // A row of a thread without a conversation the visitor left shows nowhere.
            if row.conversationId == nil, left[row.uuid] != nil { return false }
            return row.conversationId == conversationId || (keepingUnassigned && row.conversationId == nil)
        }
        updateThread { $0.pending = all.filter(shows) }
        parkedPending = all.filter { !shows($0) }
    }

    /// Runs one delivery as a task the engine owns, so logout cancels it.
    private func launchDelivery(_ uuid: String) {
        let task = Task { [weak self] in
            await self?.deliverWhenReady(uuid)
            self?.sendTasks[uuid] = nil
        }
        sendTasks[uuid] = task
    }

    /// Delivers rows one after the other (the held messages after the step
    /// before the chat: in the order written, into one conversation).
    private func launchDeliveries(inOrder uuids: [String]) {
        guard let first = uuids.first else { return }
        let key = "held-\(first)"
        let task = Task { [weak self] in
            for uuid in uuids {
                guard let self, !Task.isCancelled else { return }
                await self.deliverWhenReady(uuid)
            }
            self?.sendTasks[key] = nil
        }
        sendTasks[key] = task
    }

    /// Waits until every delivery started so far has ended (tests, and a
    /// caller that wants to know).
    func waitForDeliveries() async {
        while let (key, task) = sendTasks.first {
            await task.value
            sendTasks[key] = nil
        }
    }

    /// A row written while a first identity check ran waits for it, then
    /// goes out as the identity it settled: the verified user, or, after a
    /// refusal, the anonymous visitor (the step before the chat may then
    /// take the text). No answer fails the row; it is never dropped.
    private func deliverWhenReady(_ uuid: String) async {
        if waitingForVerify.contains(uuid) {
            if let verifyTask { await verifyTask.value }
            waitingForVerify.remove(uuid)
            guard !stopped, let row = pendingRow(uuid) else { return }
            if identityBlocked != nil || thread.closed || thread.inEndState {
                // A row of the user whose verify got no answer stays theirs:
                // once the verify goes through it can be sent again.
                if let blocked = identityBlocked {
                    if rowsOfBlockedIdentityUser != blocked.trimmedIdentifier { rowsOfBlockedIdentity = [] }
                    rowsOfBlockedIdentityUser = blocked.trimmedIdentifier
                    rowsOfBlockedIdentity.insert(uuid)
                }
                failSend(uuid, .notSent)
                return
            }
            if thread.gate != .none {
                removePending(uuid)
                updateThread { $0.heldMessages.append(row.text) }
                commit()
                return
            }
            // It goes into the conversation the settled identity shows.
            updatePending(uuid) { $0.conversationId = self.thread.conversationId }
        }
        holdForBot(uuid: uuid)
        commit()
        await runDelivery(uuid)
    }

    private func runDelivery(_ uuid: String) async {
        let epoch = identityEpoch
        // spec 2.2: until the server confirmed the bearer, one send at a
        // time; the next goes out with the bearer the first brought back,
        // so one visitor never becomes two contacts. The same while the
        // message has no conversation yet: the next goes into the one the
        // first created, so only the first carries `forceNewConversation`.
        let holdsSlot = await acquireLeadSlot(for: uuid)
        defer { if holdsSlot { releaseLeadSlot() } }
        guard epoch == identityEpoch, !stopped, !Task.isCancelled, !discardedUuids.contains(uuid),
              let send = pendingRow(uuid), let sendAs = bearer
        else {
            // A row that is still there never stays "sending" for good.
            if !stopped, pendingRow(uuid)?.state == .sending {
                if pendingReply?.uuid == uuid { releaseBotHold() }
                failSend(uuid, .notSent)
            }
            return
        }
        // The conversation the message was written in, never the one on
        // screen now.
        let into = send.conversationId

        // "Start a new conversation" and the step's answers go out with the
        // first send that leaves after them, and only that send's success
        // clears them: an answer for the conversation the visitor left
        // changes neither (its retry carries them again).
        let carriesNew = into == nil && forceNew && (forceNewCarrier == nil || forceNewCarrier == uuid)
        if carriesNew { forceNewCarrier = uuid }
        let carriesValues = collectedValues != nil && (collectedCarrier == nil || collectedCarrier == uuid)
        if carriesValues { collectedCarrier = uuid }
        var body: [String: JSONValue] = [
            "contactIdentifier": .string(sendAs),
            "content": .string(send.text),
            "conversationId": .optional(into),
            "forceNewConversation": .bool(carriesNew),
        ]
        if let locale = Language.widgetLocale(effectiveLocale) { body["widgetLocale"] = .string(locale) }
        if let quote = send.replyTo { body["replyToMessageId"] = .string(quote.messageId) }
        if let action = send.fynnAction { body["fynnAction"] = .string(action) }
        // The article the question comes from, in the shape the help
        // center's chat sends (the server looks the title up itself).
        if let article = send.helpArticle {
            body["context"] = [
                "hc_source": "help_center",
                "hc_article_url": .string(article.url),
                "hc_article_title": .string(article.title),
            ]
        }
        if carriesValues, let values = collectedValues {
            body.merge(values.bodyFields) { _, new in new }
        }
        // A new visitor's first message gets the whole budget for one try:
        // its contact creation may take longer than the usual 30 s.
        let policy = deps.retryPolicy
        let timeout = isBearerConfirmed ? policy.attemptTimeout : policy.budget
        let result = await sendWithRetry(body: body, uuid: uuid, timeout: timeout)
        // Whatever the answer, this send no longer holds them: a success
        // clears them below, a failure lets the next send carry them.
        if forceNewCarrier == uuid { forceNewCarrier = nil }
        if collectedCarrier == uuid { collectedCarrier = nil }
        guard epoch == identityEpoch, !stopped else { return }

        switch result {
        case .success(let response):
            // `sendMessage` let only a complete answer through.
            guard let answer = SendMessageResult(json: response.body) else {
                if pendingReply?.uuid == uuid { releaseBotHold() }
                failSend(uuid, .notSent)
                return
            }
            updatePending(uuid) { $0.state = .sent; $0.error = nil }
            typing.messageSent()
            // Any later successful send ends the reuse of a failed id.
            lastFailedSend = nil
            // An answer for an identity the chat has left is not adopted.
            let sameIdentity = sendAs == bearer
            if sameIdentity {
                if let minted = answer.contactIdentifier { adoptBearer(minted) }
                if answer.emailKnown { updateThread { $0.emailKnown = true } }
                contactExists = true
                // Only while the thread still shows the conversation the
                // message went into: a visitor who opened another one, or
                // left a thread without a conversation for a new one, is
                // never pulled back.
                if let left = leftFreshRows[uuid] {
                    bindLeftRows(of: left, to: answer.conversationId)
                    if pendingReply?.uuid == uuid { releaseBotHold() }
                } else if thread.conversationId == into {
                    followWrite(conversationId: answer.conversationId, reopened: answer.reopened, keepPendingReply: true)
                } else if pendingReply?.uuid == uuid {
                    releaseBotHold()
                }
            }
            // The hold stays only for a send the server says a bot answers.
            if !sameIdentity || !answer.botWillReply {
                if pendingReply?.uuid == uuid { releaseBotHold() }
            }
            // Only a send of the thread on screen ends its "new conversation".
            if carriesNew && leftFreshRows[uuid] == nil { forceNew = false }
            if carriesValues { collectedValues = nil }
            serverAskedGate = false
            updateThread { thread in
                thread.missingFields = []
                thread.pending = MessageMerge.dropConfirmed(thread.pending, messages: thread.messages)
            }
            persistCache()
            commit()
            pollNow()
        case .failure(let error):
            if pendingReply?.uuid == uuid { releaseBotHold() }
            if error.isConversationClosed {
                // Read only now; the text is not offered again.
                removePending(uuid)
                markClosed()
                commit()
                return
            }
            if error.status == 400 && error.code == "email_required" {
                // The server needs an email first.
                recoverGate(uuid: uuid, missing: [], emailStep: true)
                return
            }
            let preChat = error.code == "pre_chat_required" || error.missingFields != nil
            if error.status == 400, preChat, let config = state.config, !config.botCollectsFields {
                // The server wants the form, but the config in hand has none:
                // it may predate the owner's change (the edge keeps it a
                // minute). Asked once past every cache, so the visitor gets
                // the form; without an answer the config in hand decides.
                if !(config.preChatFormEnabled && !config.preChatFields.isEmpty) {
                    if await loadConfig(retrying: false, fresh: true) { persistCache() }
                    guard epoch == identityEpoch, !stopped, pendingRow(uuid) != nil else { return }
                }
                recoverGate(uuid: uuid, missing: error.missingFields ?? [], emailStep: false)
                return
            }
            failSend(uuid, SendFailureMapping.failure(for: error))
        case .networkFailure:
            if pendingReply?.uuid == uuid { releaseBotHold() }
            failSend(uuid, .notSent)
        }
    }

    /// The rows of a thread without a conversation the visitor left wait
    /// parked with the conversation their first send made.
    private func bindLeftRows(of left: Int, to conversationId: String?) {
        guard let conversationId else { return }
        let rows = Set(leftFreshRows.filter { $0.value == left }.keys)
        for index in parkedPending.indices where rows.contains(parkedPending[index].uuid) && parkedPending[index].conversationId == nil {
            parkedPending[index].conversationId = conversationId
        }
        for uuid in rows { leftFreshRows[uuid] = nil }
    }

    private func failSend(_ uuid: String, _ failure: SendFailure) {
        updatePending(uuid) { $0.state = .failed; $0.error = failure }
        if let row = pendingRow(uuid), !row.questionResolved {
            lastFailedSend = (uuid, row.text, row.conversationId)
        }
        commit()
    }

    /// Tries until an answer that is not a 5xx, within the budget (the
    /// web's `sendWithRetry`); the same `Idempotency-Key` every time.
    private func sendWithRetry(body: [String: JSONValue], uuid: String, timeout: TimeInterval) async -> HttpResult {
        let policy = deps.retryPolicy
        let started = clock.uptime()
        var tries = 0
        while true {
            tries += 1
            let result = await api.sendMessage(body: body, uuid: uuid, timeout: timeout)
            noteReachability(result)
            guard !Task.isCancelled, !stopped, SendRetryPolicy.shouldRetry(result) else { return result }
            var retryAfter: TimeInterval?
            if case .failure(let error) = result { retryAfter = error.retryAfter }
            let pause = policy.pause(afterTries: tries, retryAfter: retryAfter, random: deps.random())
            if clock.uptime() - started + pause > policy.budget { return result }
            do { try await clock.sleep(seconds: pause) } catch { return result }
        }
    }

    /// The bearer a send came back with. On the first send it replaces the
    /// placeholder and is stored (spec 2.3). A dormant verified identity
    /// goes when the anonymous bearer takes its place.
    private func adoptBearer(_ minted: String) {
        confirmedBearer = minted
        if minted != bearer || bearerIsPlaceholder {
            bearer = minted
            bearerIsPlaceholder = false
            bearerFromStorage = false
        }
        if state.identity == .anonymousNew {
            // A new visitor's first send: nothing of theirs came before it.
            state.identity = .anonymousKnown
            state.visitorLoaded = true
        }
        // A stored verified user the app never named is not this visitor.
        if dormant != nil && !state.identity.isVerified { wipeDormant() }
        if stored.bearer != minted {
            stored.bearer = minted
            persistVisitor()
        }
    }

    /// Follows the server after a write (`followUpAfterWrite`, spec 3.5):
    /// into the conversation it wrote into, or the conversation is open
    /// again. A text send keeps the bot hold (the reply comes in the new
    /// conversation); an upload drops it.
    func followWrite(conversationId: String?, reopened: Bool, keepPendingReply: Bool) {
        if let id = conversationId, id != thread.conversationId {
            let had = thread.conversationId != nil
            if !keepPendingReply { releaseBotHold() }
            lastFailedSend = nil
            conversationEpoch += 1
            updateThread { thread in
                // The thread's own messages follow it into the conversation
                // the server wrote into (written before there was one, or
                // moved by the server).
                let previous = thread.conversationId
                for index in thread.pending.indices where thread.pending[index].conversationId == previous {
                    thread.pending[index].conversationId = id
                }
                thread.conversationId = id
                thread.status = .open
                if had {
                    // Its own view state starts from scratch until its poll.
                    thread.resolved = false
                    thread.continuesAfterResolve = false
                    thread.showCsat = false
                    thread.endedLocally = false
                    thread.queuePosition = nil
                    thread.waitingForTeam = false
                    thread.csatState = .idle
                    thread.transcriptState = .idle
                }
            }
            if had { serverAgentReplied = nil }
            rememberConversation(id)
            return
        }
        if reopened, thread.conversationId != nil { patchStatus(.open) }
    }

    // MARK: - One send at a time while the bearer or the conversation is new

    /// True when this send holds the lead slot; false when the bearer is
    /// confirmed and its message has a conversation, so no slot is needed.
    func acquireLeadSlot(for uuid: String) async -> Bool {
        while !isBearerConfirmed || (pendingRow(uuid).map { $0.conversationId == nil } ?? false) {
            if !leadSendBusy {
                leadSendBusy = true
                return true
            }
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                leadSendWaiters.append(continuation)
            }
            if stopped || Task.isCancelled { return false }
        }
        return false
    }

    func releaseLeadSlot() {
        leadSendBusy = false
        let waiters = leadSendWaiters
        leadSendWaiters = []
        for waiter in waiters { waiter.resume() }
    }

    // MARK: - The gate before the first message

    /// Answers of the pre chat form. Returns the errors per field at once;
    /// when there are none, the held messages go out with the answers in
    /// the background.
    @discardableResult
    func submitPreChat(_ answers: [String: String]) -> [String: PreChatGate.FieldError] {
        guard case .preChatForm(let fields) = thread.gate else { return [:] }
        let errors = PreChatGate.validate(answers, fields: fields)
        guard errors.isEmpty else { return errors }
        collectedValues = PreChatGate.values(fromForm: answers)
        sendHeldMessages()
        return [:]
    }

    /// The email step's address. Returns the check at once; when valid, the
    /// held messages go out with it in the background.
    @discardableResult
    func submitEmail(_ email: String) -> EmailCheck {
        guard thread.gate == .emailCollect else { return .valid }
        let check = EmailCheck.check(email)
        guard check == .valid else { return check }
        collectedValues = PreChatGate.Values(email: email.trimmingCharacters(in: .whitespacesAndNewlines))
        sendHeldMessages()
        return .valid
    }

    /// The visitor left the gate: the held texts go back to them.
    func cancelGate() {
        updateThread { $0.heldMessages = [] }
        commit()
    }

    /// The held messages go out in the order written, one conversation.
    /// One the session cannot take now stays held.
    func sendHeldMessages() {
        serverAskedGate = false
        serverAskedEmail = false
        let held = thread.heldMessages
        updateThread { thread in
            thread.heldMessages = []
            thread.missingFields = []
        }
        var queued: [String] = []
        var kept: [String] = []
        for text in held {
            if case .queued(let uuid) = queueMessage(text, action: nil, replyTo: nil, gateApplies: false) {
                queued.append(uuid)
            } else {
                kept.append(text)
            }
        }
        if !kept.isEmpty { updateThread { $0.heldMessages = kept } }
        commit()
        launchDeliveries(inOrder: queued)
    }

    /// The server asks for what the steps before a chat collect: 400 with
    /// `pre_chat_required` and/or `missingFields` ("Pre-chat form fields
    /// required", spec C4.6) or 400 `email_required`.
    /// The presented bearer names no contact (a new visitor,
    /// or a stored bearer whose contact is gone): a fresh visitor takes
    /// over, every unsent message moves into `heldMessages` in the order
    /// written, and the form or the email step shows; after it they go out.
    /// Nothing stays "sending".
    private func recoverGate(uuid: String, missing: [String], emailStep: Bool) {
        // No bot answers a message that waits for the step, also not one
        // that queued behind this one and raised the hold.
        releaseBotHold()
        let unsent = thread.pending
            .filter { ($0.uuid == uuid || $0.state != .sent) && !$0.questionResolved }
            .sorted { $0.createdAt < $1.createdAt }
        let dropped = Set(unsent.map(\.uuid))
        updateThread { thread in
            thread.pending.removeAll { dropped.contains($0.uuid) }
            thread.heldMessages.append(contentsOf: unsent.map(\.text))
        }
        lastFailedSend = nil
        identityEpoch += 1
        // A new visitor: nothing of theirs to load (a tap meanwhile may open).
        state.visitorLoaded = true
        newPlaceholder()
        if state.identity != .anonymousNew {
            stored = .empty
            persistVisitor()
        }
        state.identity = .anonymousNew
        verifiedPayload = nil
        collectedValues = nil
        serverAskedGate = !emailStep
        serverAskedEmail = emailStep
        updateThread { thread in
            thread.missingFields = missing
            // The new visitor has no email on the server yet: the form asks
            // for it again (else the server refuses again, in a loop).
            thread.emailKnown = false
        }
        commit()
        if thread.gate == .none {
            // The config knows no step to ask with: the messages did not go.
            serverAskedGate = false
            serverAskedEmail = false
            let rows = thread.heldMessages.map { text in
                PendingSend(
                    uuid: deps.ids.makeUUID(), text: text, state: .failed, error: .rejected, createdAt: clock.now(),
                    replyTo: nil, fynnAction: nil, questionResolved: false, lineId: nil, conversationId: thread.conversationId
                )
            }
            updateThread { thread in
                thread.heldMessages = []
                thread.pending.append(contentsOf: rows)
            }
            commit()
        }
    }
}

/// From a refusal of `POST /api/widget/messages` to what the UI says.
enum SendFailureMapping {
    static func failure(for error: ApiError) -> SendFailure {
        switch (error.status, error.code) {
        case (let status, _) where status >= 500: return .notSent
        case (413, _): return .messageTooLong
        case (429, "new_conversation_limit"): return .newConversationLimit
        case (429, _): return .rateLimited
        case (403, "monthly_conversation_limit"): return .monthlyConversationLimit
        case (409, _): return .conversationResolved
        default: return .rejected
        }
    }
}
