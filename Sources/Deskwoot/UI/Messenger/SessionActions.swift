#if canImport(UIKit)
import UIKit

/// The UI's one door to the session's actions. Every call returns at once
/// and never waits for delivery: the state the session publishes shows
/// what happened (a pending row, a failure, the gate). Keeping the calls in
/// one place keeps the UI independent of how the core answers them.
@MainActor
extension MessengerContext {
    /// Sends the visitor's text at once; delivery runs in the background
    /// and the pending row (or the step before the chat) shows the rest.
    /// A refusal comes back so the text is never lost.
    @discardableResult
    func sendMessage(_ text: String, replyTo: MessageQuote? = nil, article: HelpArticleRef? = nil) -> SendOutcome {
        session.send(text, replyTo: replyTo, article: article)
    }

    /// A choice, start or team button: sent at once like a message.
    @discardableResult
    func press(_ button: ChatButton) -> SendOutcome {
        session.pressButton(button)
    }

    /// "Question resolved": the answer says whether it went through.
    func markResolved(completion: @escaping @MainActor (ResolveResult) -> Void) {
        let session = self.session
        Task { completion(await session.markResolved()) }
    }

    /// The step before the chat was left without an answer (Cancel, back,
    /// a swipe back, closing the messenger): the held texts go back into
    /// the composer in front of what is there, joined by line breaks, and
    /// the gate shows again on the next send. No text
    /// is ever in a state the visitor cannot see.
    func leaveGate() {
        let thread = self.thread
        let held = thread.heldMessages
        if !held.isEmpty {
            // In the store before the change is published: the thread's
            // composer reads it on that change.
            let key = DraftStore.key(widgetToken: session.widgetToken, conversationId: thread.conversationId)
            let current = DraftStore.draft(key)
            DraftStore.save((held + (current.isEmpty ? [] : [current])).joined(separator: "\n"), for: key)
        }
        session.cancelGate()
    }

    func retry(_ uuid: String) {
        session.retry(pendingUuid: uuid)
    }

    func discard(_ uuid: String) {
        session.discard(pendingUuid: uuid)
    }

    /// What a refused send says above the field; nil when nothing needs saying.
    func refusalText(_ refusal: SendRefusal) -> String? {
        switch refusal {
        case .empty, .closed: return nil
        case .notReady: return strings(.sendFailed)
        case .tooLong: return strings(.messageTooLong)
        }
    }

    func upload(_ source: UploadSource, fileName: String, mimeType: String, id: String) {
        let session = self.session
        Task {
            await session.upload(source, fileName: fileName, mimeType: mimeType, id: id)
            // The document picker's copy in the app's temporary folder goes
            // once its upload finished or failed.
            if case .fileURL(let url) = source { UploadCopies.remove(url) }
        }
    }

    func endConversation(completion: @escaping @MainActor (Bool) -> Void) {
        let session = self.session
        Task { completion(await session.endConversation()) }
    }

    func submitCsat(rating: Int, comment: String?) {
        let session = self.session
        Task { await session.submitCsat(rating: rating, comment: comment) }
    }

    func requestTranscript(email: String?) {
        let session = self.session
        Task { await session.requestTranscript(email: email) }
    }

    /// The failed state's words, and whether trying again can help.
    func failure(_ state: SessionState) -> (text: String, retry: Bool) {
        switch state.failure {
        case .unknownWidget?: return (strings(.chatUnavailable), false)
        case .identityCheck?: return (strings(.identityCheckFailed), true)
        case .server?: return (strings(.serverError), true)
        case .noConnection?, nil: return (strings(.loadError), true)
        }
    }
}

/// Copies of picked files the SDK made (the document picker copies into the
/// app's temporary folder): deleted once their upload is done.
enum UploadCopies {
    static func remove(_ url: URL) {
        let temporary = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().standardizedFileURL.path
        let file = url.resolvingSymlinksInPath().standardizedFileURL.path
        guard file.hasPrefix(temporary + "/") else { return }
        Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: url) }
    }
}

#endif
