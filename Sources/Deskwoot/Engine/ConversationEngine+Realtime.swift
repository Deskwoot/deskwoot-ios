import Foundation

/// The conversation's realtime channel `widget-conversation:<id>` (spec
/// 5.2, 5.3). It runs while the app is in front and a conversation runs
/// (not closed, not in its end state), also with the messenger closed, so a
/// reply reaches the unread count within seconds. The poll
/// covers everything else.
extension ConversationEngine {
    func syncRealtime() {
        let key: String?
        if let conversationId = thread.conversationId, let bearer = realBearer,
           foreground, !thread.closed, !thread.inEndState, !stopped, deps.realtime != nil
        {
            key = "\(conversationId)|\(bearer)"
        } else {
            key = nil
        }
        guard key != realtimeKey else { return }
        closeRealtime()
        realtimeKey = key
        guard key != nil, let factory = deps.realtime,
              let conversationId = thread.conversationId, let bearer = realBearer
        else { return }

        let api = self.api
        // A fresh token request for every (re)connect: its nonce is single
        // use (spec 1.7). A 404 means a stranger's or an emailed chat, or a
        // blocked contact: realtime stops, polling goes on (spec 5.2).
        let client = factory { [weak self] in
            let answer = await api.realtimeToken(bearer: bearer, conversationId: conversationId)
            await self?.noteReachability(answer)
            switch answer {
            case .success(let request): return request
            case .failure(let error): throw RealtimeAuthError(status: error.status)
            case .networkFailure: throw RealtimeAuthError(status: 0)
            }
        }
        realtime = client
        client.connect(channel: "widget-conversation:\(conversationId)") { [weak self] message in
            self?.handleRealtime(message, conversationId: conversationId)
        }
    }

    func closeRealtime() {
        realtime?.close()
        realtime = nil
        realtimeKey = nil
        agentTypingTask?.cancel()
        if thread.agentTyping { updateThread { $0.agentTyping = false } }
    }

    /// One event of the channel (the web's handlers, spec 5.3). Every event
    /// names its conversation; one about another conversation is ignored.
    func handleRealtime(_ message: RealtimeMessage, conversationId: String) {
        guard !stopped, conversationId == thread.conversationId else { return }
        let data = message.data ?? .null
        let about = data["conversationId"]?.stringValue == conversationId
        switch message.name {
        case "message:created":
            guard let raw = data["message"], raw.objectValue != nil else { return }
            handlePushedRow(raw, conversationId: conversationId)
        case "typing:start", "typing:stop":
            // The bot's typing shows through its placeholder row.
            guard about, data["userId"]?.stringValue != "bot" else { return }
            agentTypingTask?.cancel()
            let typing = message.name == "typing:start"
            updateThread { $0.agentTyping = typing }
            if typing {
                agentTypingTask = Task { [weak self, clock] in
                    do { try await clock.sleep(seconds: Self.agentTypingMax) } catch { return }
                    guard let self, !Task.isCancelled else { return }
                    self.updateThread { $0.agentTyping = false }
                    self.commit()
                }
            }
        case "queue:position":
            guard about else { return }
            // A pushed place wins over polls for 6 s.
            queuePushAt = clock.uptime()
            updateThread { $0.queuePosition = data["position"]?.intValue }
        case "handover:waiting":
            guard about else { return }
            waitingPushAt = clock.uptime()
            let waiting = data["waiting"]?.isTrue ?? false
            // A new wait (another handover) is the server's word now.
            if waiting { waitEndPushAt = -.infinity }
            updateThread { $0.waitingForTeam = waiting }
        case "conversation:closed":
            guard about else { return }
            markClosed()
        case "bot.turn_ended":
            guard about, data["replied"]?.boolValue == false else { return }
            botTurnEndedAt = clock.uptime()
            releaseBotHold()
        case "realtime:resync":
            // Events were dropped: the poll reads everything, and an older
            // pushed queue place no longer outranks it.
            queuePushAt = -.infinity
            pollNow()
            return
        default:
            return
        }
        persistCache()
        commit()
    }

    private func handlePushedRow(_ raw: JSONValue, conversationId: String) {
        // Defense in depth: notes, tool traces and internal activity never
        // paint, even if the server let one through (spec C1.2).
        guard !VisitorRules.isHiddenRow(raw), VisitorRules.isVisibleActivity(raw),
              let row = Message.parse(raw, conversationId: conversationId)
        else { return }
        if row.role == .agent || row.role == .bot {
            agentTypingTask?.cancel()
            updateThread { $0.agentTyping = false }
        }
        // Too large for realtime: never painted as empty, the poll reads it.
        if row.contentOmitted {
            pollNow()
            return
        }
        if VisitorRules.endsHandoverWait(row) {
            waitingPushAt = clock.uptime()
            waitEndPushAt = waitingPushAt
        }
        updateThread { thread in
            if let merged = MessageMerge.applyPush(row, to: thread.messages) {
                thread.messages = merged
            }
            thread.pending = MessageMerge.dropConfirmed(thread.pending, messages: thread.messages)
            if thread.waitingForTeam && VisitorRules.endsHandoverWait(row) { thread.waitingForTeam = false }
        }
        if VisitorRules.endsBotTurn(row) {
            // Only a reply that follows the pending send in row order is THE
            // reply; a late re-push of an earlier turn must not drop the new
            // hold. Server times are compared only with server times (shared
            // decision 9).
            if let pending = pendingReply, !follows(row, pending: pending) {
                // keep holding
            } else {
                releaseBotHold()
            }
        } else if row.role == .bot && row.isTyping {
            // The bot's placeholder: it composes now (spec 13.1 step 9), and
            // the poll reads its tool line at once.
            placeholderComposing = true
            updateThread { thread in
                thread.botThinking = !thread.closed
                thread.botTool = row.botTool
            }
            pollNow()
            markRead()
            return
        }
        // A reply the visitor sees arrives while the thread is on screen: a
        // poll with seen=1 at once marks it read on the server, so no push
        // notification follows 12 s later (push contract, "When the server
        // sends").
        if visible, row.role == .agent || row.role == .bot, !row.isTyping {
            pollNow()
        }
        markRead()
    }

    /// The row comes after the message that raised the hold: after its own
    /// row when the thread has it, else after the newest row the thread had
    /// when the hold began.
    private func follows(_ row: Message, pending: (uuid: String, since: TimeInterval, after: Date?)) -> Bool {
        if let own = thread.messages.first(where: { $0.clientAssignedUuid == pending.uuid }) {
            return row.id != own.id && row.createdAt >= own.createdAt
        }
        guard let after = pending.after else { return true }
        return row.createdAt > after
    }
}
