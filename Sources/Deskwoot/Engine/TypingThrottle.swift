import Foundation

/// The visitor's typing signal to the dashboard (the web's `notifyTyping`,
/// spec A1.3, 5.5): `true` at most once per 3 s while keys come, `false`
/// 4 s after the last key, a stop for the previous conversation when keys
/// go to another one, and no throttle right after a sent message.
@MainActor
final class TypingThrottle {
    typealias Post = @MainActor (_ conversationId: String, _ isTyping: Bool) -> Void

    static let startInterval: TimeInterval = 3
    static let stopDelay: TimeInterval = 4

    private let clock: SessionClock
    private let post: Post
    /// The last start, on the monotonic clock.
    private var lastStart: TimeInterval?
    private var conversationId: String?
    private var stopTask: Task<Void, Never>?

    init(clock: SessionClock, post: @escaping Post) {
        self.clock = clock
        self.post = post
    }

    /// A key in the composer of `conversationId`.
    func keyTyped(in conversationId: String) {
        if conversationId != self.conversationId {
            if let left = self.conversationId, stopTask != nil { post(left, false) }
            self.conversationId = conversationId
            lastStart = nil
        }
        let now = clock.uptime()
        if lastStart.map({ now - $0 > Self.startInterval }) ?? true {
            lastStart = now
            post(conversationId, true)
        }
        stopTask?.cancel()
        stopTask = Task { [weak self, clock] in
            do { try await clock.sleep(seconds: Self.stopDelay) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.stopTask = nil
            self.lastStart = nil
            self.post(conversationId, false)
        }
    }

    /// The visitor cleared the field or left: stop now if a start went out.
    func stop() {
        guard let stopTask, let conversationId else { return }
        stopTask.cancel()
        self.stopTask = nil
        lastStart = nil
        post(conversationId, false)
    }

    /// A message went out: the dashboard drops its line when the message
    /// lands, so the next key signals at once (spec A1.3).
    func messageSent() {
        lastStart = nil
    }

    /// Ends every timer without a signal (logout, session end).
    func cancel() {
        stopTask?.cancel()
        stopTask = nil
        lastStart = nil
        conversationId = nil
    }
}
