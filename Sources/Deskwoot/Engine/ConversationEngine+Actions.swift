import Foundation

/// A button in the thread the visitor tapped.
enum ChatButton: Sendable, Equatable {
    /// One of Fynn's choice buttons (`contentAttributes.buttons`): the label
    /// goes out as a normal message (spec C2.2).
    case choice(label: String)
    /// A start button under the greeting (`config.greetingButtons`): the
    /// label is the visitor's first message (spec C2.4).
    case greeting(label: String)
    /// Fynn's team button: its label goes out with `fynnAction: "team"`.
    case fynnTeam(label: String)
    /// Fynn's "question resolved" button (spec C2.11).
    case fynnResolved
}

/// The outcome of "question resolved".
enum ResolveResult: Sendable, Equatable {
    case resolved
    /// A person answered meanwhile (409 `not_fynn_last`): no error, their
    /// reply comes with the poll.
    case notFynnLast
    case failed
}

/// Everything else the visitor does in a thread.
extension ConversationEngine {
    // MARK: - Buttons

    /// Answers at once, like `send`. "Question
    /// resolved" shows the visitor's choice as a pending row at once and
    /// asks the server in the background.
    @discardableResult
    func pressButton(_ button: ChatButton) -> SendOutcome {
        switch button {
        case .choice(let label), .greeting(let label):
            return send(label)
        case .fynnTeam(let label):
            return send(label, action: .team)
        case .fynnResolved:
            guard let (uuid, _) = startMarkResolved() else { return .refused(.notReady) }
            return .queued(uuid: uuid)
        }
    }

    // MARK: - Switching conversations

    /// A notification tap or the in app card asks for a conversation. It
    /// opens once the visitor has settled (the store read, an identify of
    /// this launch answered, the conversations loaded) and only when it is
    /// this visitor's own; else the messenger shows the start page and
    /// nothing is stored. The newest request wins; a logout drops it.
    ///
    /// A tap's visitor key decides whose it is: the current visitor's
    /// opens; the stored user who waits for `identify` waits for it, at most
    /// 10 s from the tap; any other key, or none, never opens. The in
    /// app card asks for the current visitor: the restore, the list or the
    /// thread must show the conversation.
    func requestOpen(_ id: String, source: OpenRequest = .card) {
        guard !stopped, !id.isEmpty else { return }
        pendingOpen = id
        pendingOpenSource = source
        pendingOpenAt = clock.uptime()
        tapWaitRanOut = nil
        pendingOpenTimer?.cancel()
        pendingOpenTimer = nil
        if case .push = source {
            pendingOpenTimer = Task { [weak self, clock] in
                do { try await clock.sleep(seconds: Self.dormantTapWait) } catch { return }
                self?.commit()
            }
        }
        commit()
    }

    /// The app asked for something else (another entry of the messenger):
    /// a request still waiting is dropped.
    func cancelOpen() {
        guard pendingOpen != nil else { return }
        pendingOpen = nil
        commit()
    }

    /// The visitor in memory has settled: the store read, the config there,
    /// no identify of this launch on its way, no verify running or blocked,
    /// their conversations loaded.
    var identitySettled: Bool {
        localLoaded && state.config != nil && identifyRunning == 0 && verifyTask == nil
            && identityBlocked == nil && state.visitorLoaded
    }

    /// Settled, and no stored user waits for `identify`.
    var visitorSettled: Bool { identitySettled && dormant == nil }

    enum OpenDecision { case wait, open, drop }

    /// What becomes of the pending request now.
    func pendingOpenDecision() -> OpenDecision {
        guard let id = pendingOpen, !stopped else { return .wait }
        switch pendingOpenSource {
        case .push(let key):
            switch pushOwner(visitorKey: key) {
            case .unknown: return .wait
            case .forgotten: return .drop
            case .dormant: return clock.uptime() - pendingOpenAt >= Self.dormantTapWait ? .drop : .wait
            // The key says it is theirs; the server still refuses one that is not.
            case .current: return identitySettled ? .open : .wait
            }
        case .card:
            guard let owned = ownsConversation(id) else { return .wait }
            return owned ? .open : .drop
        }
    }

    /// Decides a pending request once it can be decided. Commits.
    func applyPendingOpen() {
        guard let id = pendingOpen else { return }
        let decision = pendingOpenDecision()
        guard decision != .wait else { return }
        let source = pendingOpenSource
        pendingOpen = nil
        if decision == .open {
            // Continuous chat shows every conversation in its one thread.
            if thread.conversationId != id, !continuous {
                // A tap opens on its visitor key; the server's first answer
                // still decides whether it is theirs.
                if case .push = source {
                    openConversation(id, tapped: true)
                } else {
                    openConversation(id)
                }
                return
            }
        } else {
            if case .push(let key) = source {
                switch pushOwner(visitorKey: key) {
                case .forgotten: forgottenPushArrived(visitorKey: key)
                // A stored user's tap is dropped only when its 10 s ran out.
                case .dormant: tapWaitRanOut = id
                case .current, .unknown: break
                }
            }
            Log.debug("a tap named a conversation that does not open for this visitor")
        }
        commit()
    }

    /// Whether conversation `id` is this visitor's, as the server told this
    /// visitor (the restore, the list, a write): nil while the visitor has
    /// not settled, then true or false. A tap waits for the answer and
    /// never guesses.
    func ownsConversation(_ id: String) -> Bool? {
        guard visitorSettled else { return nil }
        guard realBearer != nil else { return false }
        return id == restoredConversationId || id == thread.conversationId
            || state.conversations.contains { $0.id == id } || thread.segments.contains { $0.id == id }
    }

    /// The server showed no row of a tapped conversation: it is not this
    /// visitor's. The thread lets go of it, the messenger shows its start
    /// page, and a refresh brings the visitor's own conversation back.
    func refuseTap(_ id: String) {
        clearThread()
        refusedTap = id
        Log.debug("a tapped conversation is not this visitor's: the start page shows")
        commit()
        Task { [weak self] in await self?.refresh() }
    }

    /// Opens one of the visitor's conversations from the list (spec 3.7):
    /// the thread switches at once and the next poll fills it. `tapped`: a
    /// notification's conversation, opened because its visitor key names
    /// this visitor; until the server shows a row of it, it is not stored
    /// as the last conversation.
    func openConversation(_ id: String, tapped: Bool = false) {
        guard !stopped, id != thread.conversationId, realBearer != nil else { return }
        let unconfirmed = tapped && ownsConversation(id) != true
        let status = state.conversations.first { $0.id == id }?.status
        typing.stop()
        forceNew = false
        releaseBotHold()
        resetConversationMarkers()
        conversationEpoch += 1
        updateThread { thread in
            thread.conversationId = id
            thread.status = status
            thread.messages = []
            thread.segments = []
            thread.uploads = []
            thread.agentTyping = false
            thread.resolved = status == .resolved
            thread.continuesAfterResolve = false
            thread.showCsat = false
            thread.endedLocally = false
            thread.queuePosition = nil
            thread.waitingForTeam = false
            thread.csatState = .idle
            thread.transcriptState = .idle
        }
        // Pending sends belong to their conversation;
        // a failed id is no longer reused.
        showPending(of: id)
        applyAnswersOfLeftConversations()
        lastFailedSend = nil
        tappedUnconfirmed = unconfirmed ? id : nil
        refusedTap = nil
        if !unconfirmed { rememberConversation(id) }
        commit()
    }

    /// "Start a new conversation" after the end (spec 3.6, A5.3): local
    /// only; the next send carries `forceNewConversation`. Continuous chat
    /// has no end state, so nothing happens there.
    func startNewConversation() {
        guard !stopped, !continuous else { return }
        if thread.conversationId == nil, !thread.messages.contains(where: { $0.role == .visitor }), thread.pending.isEmpty {
            // Nothing to clear, but still a new one: a restore on its way
            // must not bring the old conversation back (a
            // `presentNewConversation` at a cold start, before the restore
            // answered), and a refresh does not ask again.
            guard !forceNew else { return }
            forceNew = true
            commit()
            return
        }
        typing.stop()
        releaseBotHold()
        // Messages still on their way in a thread without a conversation
        // belong to that thread, not to the new one.
        for row in thread.pending + parkedPending where row.conversationId == nil && leftFreshRows[row.uuid] == nil {
            leftFreshRows[row.uuid] = freshThread
        }
        freshThread += 1
        clearThread()
        // Messages of the left conversation finish there, parked.
        showPending(of: nil)
        lastFailedSend = nil
        updateThread { $0.uploads = [] }
        forceNew = true
        persistCache()
        commit()
    }

    // MARK: - Uploads

    /// Sends a file into the conversation (spec 6, A1.1). Returns nil on
    /// success, else why it was refused; the thread's `uploads` shows the
    /// same. A 403 `conversation_closed` closes the chat and shows no line.
    /// `id` lets the UI name the upload (lower case UUID) to draw its own
    /// preview of the file while it goes out; the engine makes one otherwise.
    @discardableResult
    func upload(_ source: UploadSource, fileName: String, mimeType: String, id requestedId: String? = nil) async -> UploadErrorCode? {
        let id = requestedId?.lowercased() ?? deps.ids.makeUUID()
        // An upload the engine owns: logout and stop cancel it.
        let task = Task { [weak self] () -> UploadErrorCode? in
            guard let self else { return .failed }
            return await self.runUpload(id: id, source: source, fileName: fileName, mimeType: mimeType)
        }
        uploadTasks[id] = task
        let result = await task.value
        uploadTasks[id] = nil
        return result
    }

    private func runUpload(id: String, source: UploadSource, fileName: String, mimeType: String) async -> UploadErrorCode? {
        guard let config = state.config, !stopped, !thread.closed else { return .failed }
        let name = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        let startedAt = clock.now()
        let typeHint = mimeType.trimmingCharacters(in: .whitespaces).lowercased()

        func refuse(_ code: UploadErrorCode) -> UploadErrorCode {
            putUpload(UploadState(id: id, fileName: name, phase: .failed, error: code, mimeType: typeHint, startedAt: startedAt))
            commit()
            return code
        }

        guard config.featureFilePicker else { return refuse(.uploadsDisabled) }
        // An upload never starts a conversation: send a message first.
        guard let conversationId = thread.conversationId, let bearer = realBearer else {
            return refuse(.conversationNotStarted)
        }
        // No composer, no paperclip: the end state, or a user whose verify
        // has not gone through (the file would go out as someone else).
        guard !thread.inEndState, identityBlocked == nil else { return refuse(.failed) }
        // Size and type against the config before any request.
        // A file that cannot be read is no "too large".
        guard let size = await Self.size(of: source) else { return refuse(.failed) }
        guard size <= config.maxUploadBytes else { return refuse(.fileTooLarge) }
        let trimmedType = mimeType.trimmingCharacters(in: .whitespaces)
        let mime = trimmedType.isEmpty ? "application/octet-stream" : trimmedType
        guard config.accepts(mimeType: mime) else { return refuse(.fileTypeNotAllowed) }
        // The server takes only names with an allowed extension.
        guard let uploadName = UploadNaming.name(for: name, mimeType: mime) else { return refuse(.fileTypeNotAllowed) }
        guard !stopped, conversationId == thread.conversationId else { return refuse(.failed) }

        putUpload(UploadState(id: id, fileName: uploadName, phase: .uploading, error: nil, mimeType: mime, startedAt: startedAt))
        commit()
        let epoch = identityEpoch
        // The HTTP layer reports from its own queue; every 5 % reaches the state.
        let progress: @Sendable (Double) -> Void = { [weak self] fraction in
            Task { @MainActor in self?.uploadProgressed(id: id, fraction: fraction) }
        }
        let result = await api.upload(bearer: bearer, conversationId: conversationId, fileName: uploadName, mimeType: mime, source: source, bytes: size, progress: progress)
        noteReachability(result)
        guard epoch == identityEpoch, !stopped else { return .failed }

        func update(_ change: (inout UploadState) -> Void) {
            updateThread { thread in
                guard let index = thread.uploads.firstIndex(where: { $0.id == id }) else { return }
                change(&thread.uploads[index])
            }
        }

        switch result {
        case .success(let answer):
            update { $0.phase = .sent; $0.progress = 1; $0.messageId = answer.messageId }
            uploadSentAt[id] = clock.uptime()
            // Only while the thread still shows the conversation the file
            // went into.
            if thread.conversationId == conversationId {
                followWrite(conversationId: answer.conversationId, reopened: answer.reopened, keepPendingReply: false)
                pollNow()
            }
            commit()
            return nil
        case .failure(let error):
            if error.isConversationClosed {
                updateThread { $0.uploads.removeAll { $0.id == id } }
                markClosed()
                commit()
                return .conversationClosed
            }
            let code = UploadErrorCode.from(error)
            update { $0.phase = .failed; $0.error = code }
            commit()
            return code
        case .networkFailure:
            update { $0.phase = .failed; $0.error = .failed }
            commit()
            return .failed
        }
    }

    /// Adds an upload's row, or replaces the row of the same id in place (a
    /// retry named with its earlier id): no second bubble, and the row
    /// keeps its place in the thread.
    private func putUpload(_ upload: UploadState) {
        uploadSentAt[upload.id] = nil
        updateThread { thread in
            guard let index = thread.uploads.firstIndex(where: { $0.id == upload.id }) else {
                thread.uploads.append(upload)
                return
            }
            var replaced = upload
            replaced.startedAt = thread.uploads[index].startedAt ?? upload.startedAt
            thread.uploads[index] = replaced
        }
    }

    /// An upload's progress, published in steps of 5 % so a fast network
    /// does not flood the UI.
    func uploadProgressed(id: String, fraction: Double) {
        guard let index = thread.uploads.firstIndex(where: { $0.id == id }), thread.uploads[index].phase == .uploading else { return }
        let step = (min(1, max(0, fraction)) * 20).rounded(.down) / 20
        guard step > thread.uploads[index].progress else { return }
        updateThread { $0.uploads[index].progress = step }
        commit()
    }

    /// A conversation the visitor left was resolved: its list row says so.
    private func markListEntryResolved(_ id: String) {
        guard let index = state.conversations.firstIndex(where: { $0.id == id }) else { return }
        state.conversations[index].status = .resolved
    }

    /// The UI showed a refused upload's line: it goes.
    func dismissUpload(id: String) {
        updateThread { $0.uploads.removeAll { $0.id == id && $0.phase == .failed } }
        commit()
    }

    /// The file's size; a file on disk is measured off the main thread.
    private static func size(of source: UploadSource) async -> Int? {
        switch source {
        case .data(let data):
            return data.count
        case .fileURL(let url):
            return await Task.detached(priority: .userInitiated) {
                guard FileManager.default.isReadableFile(atPath: url.path) else { return nil }
                return (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
            }.value
        }
    }

    // MARK: - Typing

    /// The visitor typed (true on every key with text) or cleared the field
    /// (false). Only with a conversation: nothing before the first message.
    func setTyping(_ isTyping: Bool) {
        guard !stopped, realBearer != nil, let conversationId = thread.conversationId else { return }
        if isTyping {
            guard thread.canSend else { return }
            typing.keyTyped(in: conversationId)
        } else {
            typing.stop()
        }
    }

    /// Fire and forget; errors are ignored (spec A1.3).
    func postTyping(conversationId: String, isTyping: Bool) {
        guard let bearer = realBearer else { return }
        let api = self.api
        Task { [weak self] in
            let result = await api.typing(bearer: bearer, conversationId: conversationId, isTyping: isTyping)
            self?.noteReachability(result)
        }
    }

    // MARK: - Ending

    /// "End conversation" (spec A1.6, A5.3): the server resolves it first;
    /// only then the end state (or, in continuous chat, the closed divider).
    /// Without a conversation on the server, a classic chat only ends here.
    @discardableResult
    func endConversation() async -> Bool {
        guard let config = state.config, !stopped, !thread.closed, config.featureEndConversation, !thread.ending else {
            return false
        }
        guard let conversationId = thread.conversationId, let bearer = realBearer else {
            if !continuous {
                updateThread { $0.endedLocally = true }
                commit()
            }
            return true
        }
        guard !thread.resolved, !thread.endedLocally else { return false }
        updateThread { $0.ending = true }
        commit()
        let epoch = identityEpoch
        let result = await api.end(bearer: bearer, conversationId: conversationId)
        noteReachability(result)
        guard epoch == identityEpoch, !stopped else { return false }
        updateThread { $0.ending = false }
        // The visitor opened another conversation meanwhile: the end belongs
        // to the one they left, not to the thread on screen.
        guard thread.conversationId == conversationId else {
            if case .success = result { markListEntryResolved(conversationId) }
            commit()
            if case .success = result { return true }
            return false
        }
        switch result {
        case .success:
            typing.stop()
            if continuous {
                patchStatus(.resolved)
            } else {
                localStatusAt = clock.uptime()
                updateThread { thread in
                    thread.resolved = true
                    thread.endedLocally = true
                    thread.status = .resolved
                }
            }
            persistCache()
            commit()
            pollNow()
            return true
        case .failure(let error):
            // A blocked contact gets a 403 without a code here; the poll's
            // `closed` is the reliable signal (spec 14.2.2).
            if error.status == 403 { pollNow() }
            commit()
            return false
        case .networkFailure:
            commit()
            return false
        }
    }

    /// Fynn's "question resolved" (spec C2.11, A5.3): the visitor's choice
    /// shows at once, the server resolves and answers with its line.
    func markResolved() async -> ResolveResult {
        guard let (_, task) = startMarkResolved() else { return .failed }
        return await task.value
    }

    /// The choice row at once, the request in a task the engine owns.
    private func startMarkResolved() -> (String, Task<ResolveResult, Never>)? {
        guard !stopped, thread.canSend, !thread.resolved,
              let answerId = thread.fynnEndMessageId,
              let answer = thread.messages.first(where: { $0.id == answerId }),
              let label = answer.fynnEnd?.resolved,
              let conversationId = thread.conversationId, let bearer = realBearer
        else { return nil }
        let uuid = deps.ids.makeUUID()
        // Right after the answer it settles, also on a phone whose clock is behind.
        let at = max(clock.now(), answer.createdAt.addingTimeInterval(0.001))
        let choice = PendingSend(
            uuid: uuid, text: label, state: .sending, error: nil, createdAt: at, replyTo: nil,
            fynnAction: nil, questionResolved: true, lineId: nil, conversationId: conversationId
        )
        updateThread { $0.pending.append(choice) }
        commit()
        let task = Task { [weak self] () -> ResolveResult in
            guard let self else { return .failed }
            let result = await self.finishMarkResolved(uuid: uuid, conversationId: conversationId, bearer: bearer)
            self.sendTasks[uuid] = nil
            return result
        }
        // Owned like a delivery: logout and stop cancel it.
        sendTasks[uuid] = Task {
            await withTaskCancellationHandler {
                _ = await task.value
            } onCancel: {
                task.cancel()
            }
        }
        return (uuid, task)
    }

    private func finishMarkResolved(uuid: String, conversationId: String, bearer: String) async -> ResolveResult {
        let epoch = identityEpoch
        let result = await api.resolved(bearer: bearer, conversationId: conversationId)
        noteReachability(result)
        guard epoch == identityEpoch, !stopped else { return .failed }
        guard thread.conversationId == conversationId else {
            // Another conversation is on screen now.
            removePending(uuid)
            if case .success = result { markListEntryResolved(conversationId) }
            commit()
            if case .success = result { return .resolved }
            return .failed
        }

        switch result {
        case .success(let line):
            if let lineId = line.lineId {
                updatePending(uuid) { $0.state = .sent; $0.lineId = lineId }
            } else {
                // Resolved already: the thread shows the server's own line.
                removePending(uuid)
            }
            typing.stop()
            if continuous {
                patchStatus(.resolved)
            } else {
                localStatusAt = clock.uptime()
                updateThread { thread in
                    thread.resolved = true
                    thread.endedLocally = true
                    thread.status = .resolved
                }
            }
            updateThread { $0.pending = MessageMerge.dropConfirmed($0.pending, messages: $0.messages) }
            persistCache()
            commit()
            // Fynn's thanks and the survey are there now.
            pollNow()
            return .resolved
        case .failure(let error):
            removePending(uuid)
            if error.isConversationClosed { markClosed() }
            // 409: a person answered meanwhile; 403: perhaps closed. The poll says.
            if error.status == 409 || error.status == 403 { pollNow() }
            commit()
            return error.status == 409 && error.code == "not_fynn_last" ? .notFynnLast : .failed
        case .networkFailure:
            removePending(uuid)
            commit()
            return .failed
        }
    }

    // MARK: - CSAT and transcript

    /// The rating after the resolve: an integer 1 to 5 for every style, an
    /// optional comment (spec A1.9, A3).
    @discardableResult
    func submitCsat(rating: Int, comment: String?) async -> Bool {
        guard !stopped, (1...5).contains(rating), thread.csatState != .sending, thread.csatState != .submitted,
              let conversationId = thread.conversationId, let bearer = realBearer
        else { return false }
        updateThread { $0.csatState = .sending }
        commit()
        let epoch = identityEpoch
        let feedback = comment?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let result = await api.csat(bearer: bearer, conversationId: conversationId, rating: rating, feedback: feedback)
        noteReachability(result)
        guard epoch == identityEpoch, !stopped else { return false }
        let ok: Bool
        if case .success = result { ok = true } else { ok = false }
        guard conversationId == thread.conversationId else {
            // The visitor opened another conversation meanwhile: the rating
            // belongs to the one they left and shows when it opens again.
            if ok { ratedConversations.insert(conversationId) }
            return ok
        }
        if case .failure(let error) = result, error.status == 403 { pollNow() }
        updateThread { $0.csatState = ok ? .submitted : .failed }
        commit()
        return ok
    }

    /// Mails the conversation to the visitor (spec A1.10, A4). The first
    /// request goes without an address; when the server keeps none, the
    /// state asks for one (`needsEmail`) and the next request carries it.
    func requestTranscript(email: String?) async {
        guard !stopped, thread.transcriptState != .sending,
              let conversationId = thread.conversationId, let bearer = realBearer
        else { return }
        let address = email?.trimmingCharacters(in: .whitespacesAndNewlines)
        updateThread { $0.transcriptState = .sending }
        commit()
        let epoch = identityEpoch
        let result = await api.transcript(
            bearer: bearer, conversationId: conversationId,
            email: (address?.isEmpty ?? true) ? nil : address
        )
        noteReachability(result)
        guard epoch == identityEpoch, !stopped else { return }
        guard conversationId == thread.conversationId else {
            if case .success = result { transcriptsSent.insert(conversationId) }
            return
        }
        let next: TranscriptState
        switch result {
        case .success: next = .sent
        case .failure(let error) where error.status == 400 && error.needsEmail: next = .needsEmail
        case .failure, .networkFailure: next = .failed
        }
        updateThread { $0.transcriptState = next }
        commit()
    }
}
