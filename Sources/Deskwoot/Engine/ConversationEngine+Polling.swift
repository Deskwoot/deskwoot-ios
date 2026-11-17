import Foundation

/// The poll: the reliable floor that always runs, with or without realtime
/// (spec 5.1, 5.4).
extension ConversationEngine {
    /// Poll at once; a poll asked for while one runs follows right after it,
    /// as the running one may have been answered before the change.
    func pollNow() {
        guard canPoll else { return }
        if polling {
            pollAgain = true
            return
        }
        restartPollLoop(immediate: true)
    }

    var canPoll: Bool {
        !stopped && foreground && realBearer != nil && thread.conversationId != nil
    }

    /// The loop restarts with an immediate poll whenever the conversation,
    /// the visibility or the bot's state changes (the web's effect deps), so
    /// a send that raises the bot's typing polls at once.
    func syncPollLoop() {
        let key = canPoll
            ? "\(thread.conversationId ?? "")|\(visible)|\(thread.botThinking)|\(realBearer ?? "")"
            : nil
        guard key != pollLoopKey else { return }
        pollLoopKey = key
        if key == nil {
            pollLoop?.cancel()
            pollLoop = nil
            polling = false
            pollAgain = false
        } else {
            restartPollLoop(immediate: true)
        }
    }

    func restartPollLoop(immediate: Bool) {
        pollLoop?.cancel()
        pollGeneration += 1
        polling = false
        pollLoop = Task { [weak self, clock] in
            var delay: TimeInterval? = immediate ? nil : self?.nextPollDelay()
            while !Task.isCancelled {
                if let wait = delay, wait > 0 {
                    do { try await clock.sleep(seconds: wait) } catch { return }
                }
                guard let self, !Task.isCancelled else { return }
                await self.pollOnce()
                guard !Task.isCancelled else { return }
                guard let next = self.nextPollDelay() else { return }
                delay = next
            }
        }
    }

    /// 0.8 s while the bot composes, 5 s with the thread on screen, 30 s
    /// otherwise (for the unread count); nil when there is nothing to poll.
    func nextPollDelay() -> TimeInterval? {
        guard canPoll else { return nil }
        if pollAgain {
            pollAgain = false
            return 0
        }
        if !visible { return Self.pollHidden }
        return thread.botThinking || placeholderComposing ? Self.pollThinking : Self.pollVisible
    }

    /// One `GET /api/widget/messages` of the current conversation.
    func pollOnce() async {
        guard canPoll, let bearer = realBearer, let conversationId = thread.conversationId else { return }
        let generation = pollGeneration
        polling = true
        defer { if generation == pollGeneration { polling = false } }
        let epoch = identityEpoch
        let shown = conversationEpoch
        let requestedAt = clock.uptime()
        // seen=1 only while the visitor really looks at the thread: it marks
        // replies read and stops the continuity email (spec 5.6, 14.1.12).
        let seen = visible
        let result = await api.poll(bearer: bearer, conversationId: conversationId, seen: seen)
        guard !Task.isCancelled else { return }
        noteReachability(result)
        guard epoch == identityEpoch, shown == conversationEpoch, !stopped,
              conversationId == thread.conversationId
        else { return }
        guard case .success(let answer) = result else { return }
        apply(answer, requestedAt: requestedAt)
    }

    // MARK: - The list loop

    /// In the foreground with the thread not on screen, the list is read
    /// every 30 s for the unread replies of the other conversations.
    /// Not in continuous chat or cookieless mode.
    func syncListLoop() {
        let key = foreground && !visible && listReadable ? (realBearer ?? "") : nil
        guard key != listLoopKey else { return }
        listLoopKey = key
        listLoop?.cancel()
        listLoop = nil
        guard key != nil else { return }
        listLoop = Task { [weak self, clock] in
            while !Task.isCancelled {
                do { try await clock.sleep(seconds: Self.listInterval) } catch { return }
                guard let self, !Task.isCancelled else { return }
                await self.refreshList()
                guard !Task.isCancelled else { return }
                self.commit()
            }
        }
    }

    /// Applies one poll answer (the web's poll tick). `requestedAt` is the
    /// monotonic time the poll was asked.
    func apply(_ answer: PollResult, requestedAt: TimeInterval) {
        if answer.closed {
            setClosed(true)
            commit()
            return
        }
        // An empty answer changes nothing: it is the same for "not yours",
        // "unknown" and "no rows yet" (spec 4.10, 14.1.6). A conversation the
        // visitor wrote into always has their own row. A tapped one the
        // server has not shown a row of yet is not the visitor's.
        guard !answer.messages.isEmpty else {
            if let id = thread.conversationId, id == tappedUnconfirmed { refuseTap(id) }
            return
        }
        if let id = thread.conversationId, id == tappedUnconfirmed {
            // The server showed its rows: it is the visitor's own.
            tappedUnconfirmed = nil
            rememberConversation(id)
        }
        // Open again (the team lifted it), unless the chat was closed after
        // this poll was requested.
        if requestedAt >= closedAt { setClosed(false) }
        let statusStale = requestedAt < localStatusAt
        let now = clock.uptime()
        updateThread { thread in
            if let list = answer.conversations, !statusStale { thread.segments = list }
            if now - queuePushAt > Self.queuePushWins { thread.queuePosition = answer.queuePosition }
            let waitEndHolds = now - waitEndPushAt <= Self.queuePushWins
            if requestedAt >= waitingPushAt, !(answer.waiting && waitEndHolds) { thread.waitingForTeam = answer.waiting }
            thread.uploads.removeAll { upload in
                upload.phase == .sent && (uploadSentAt[upload.id].map { requestedAt >= $0 } ?? true)
            }
        }
        serverAgentReplied = answer.hasAgentReply
        updateThread { thread in
            thread.messages = MessageMerge.applySnapshot(answer.messages, to: thread.messages)
            thread.pending = MessageMerge.dropConfirmed(thread.pending, messages: thread.messages)
            if !statusStale {
                thread.resolved = answer.resolved
                thread.continuesAfterResolve = answer.resolved && answer.continuesAfterResolve
                thread.showCsat = answer.showCsatSurvey
                if answer.resolved {
                    thread.status = .resolved
                } else if thread.status == .resolved || thread.status == nil {
                    thread.status = .open
                }
            }
        }
        deriveBotState(answer.messages, requestedAt: requestedAt)
        markRead()
        persistCache()
        commit()
    }

    /// The bot's typing state after a snapshot: its placeholder as the
    /// newest bot or team row keeps it (or the tool line); a send a bot will
    /// answer whose reply is not there yet keeps it; else it ends (spec 5.4).
    func deriveBotState(_ rows: [Message], requestedAt: TimeInterval) {
        let sorted = MessageMerge.sorted(rows)
        let lastNonVisitor = sorted.last { $0.role != .visitor && $0.role != .system }
        var hold = false
        if let pending = pendingReply {
            let expired = clock.uptime() - pending.since >= Self.pendingReplyMax
            var replyAfter = false
            if let sentIndex = sorted.firstIndex(where: { $0.clientAssignedUuid == pending.uuid }) {
                replyAfter = sorted[(sentIndex + 1)...].contains(where: VisitorRules.endsBotTurn)
            }
            if replyAfter || expired {
                pendingReply = nil
                botHoldTask?.cancel()
            }
            hold = !expired && !replyAfter
        }
        // A snapshot requested before `bot.turn_ended` may still hold the
        // placeholder, which is gone by now.
        let composing = (lastNonVisitor?.isTyping ?? false) && requestedAt >= botTurnEndedAt
        placeholderComposing = composing
        updateThread { thread in
            thread.botThinking = (composing || hold) && !thread.closed
            thread.botTool = composing ? lastNonVisitor?.botTool : nil
        }
    }

    // MARK: - The bot hold

    /// After a send, when a bot answers the inbox, the typing indicator
    /// shows until the bot's reply, a handoff line or `bot.turn_ended`
    /// arrives, at most 35 s (spec 4.8).
    func holdForBot(uuid: String) {
        guard state.config?.botActive == true else { return }
        pendingReply = (uuid, clock.uptime(), thread.messages.map(\.createdAt).max())
        updateThread { thread in
            thread.botThinking = true
            thread.botTool = nil
        }
        botHoldTask?.cancel()
        botHoldTask = Task { [weak self, clock] in
            do { try await clock.sleep(seconds: Self.pendingReplyMax) } catch { return }
            guard let self, !Task.isCancelled, self.pendingReply?.uuid == uuid else { return }
            self.pendingReply = nil
            self.updateThread { thread in
                thread.botThinking = self.placeholderComposing && !thread.closed
                if !thread.botThinking { thread.botTool = nil }
            }
            self.commit()
        }
    }

    /// The server said no bot turn follows (or the send failed).
    func releaseBotHold() {
        pendingReply = nil
        botHoldTask?.cancel()
        placeholderComposing = false
        updateThread { thread in
            thread.botThinking = false
            thread.botTool = nil
        }
    }
}
