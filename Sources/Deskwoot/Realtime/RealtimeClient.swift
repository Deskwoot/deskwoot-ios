import Foundation

/// Fetches a fresh answer of the token route for every (re)connect: an Ably
/// TokenRequest's nonce is single use (spec 1.7). Throws `RealtimeAuthError`.
typealias RealtimeTokenProvider = @Sendable () async throws -> JSONValue

/// One conversation's realtime channel. Realtime only makes things faster;
/// the poll is the floor and always runs (spec 5.1), so a dropped or
/// refused connection is never an error the UI shows.
@MainActor
protocol RealtimeClient: AnyObject {
    /// Subscribes to `channel` and keeps the connection up until `close()`.
    func connect(channel: String, onMessage: @escaping @MainActor (RealtimeMessage) -> Void)
    /// Stops the stream and every timer for good.
    func close()
}

/// Makes the client for one connection with its token provider.
typealias RealtimeClientFactory = @MainActor (_ tokenProvider: @escaping RealtimeTokenProvider) -> RealtimeClient
