import Foundation

/// One published realtime event: its name (`message:created`,
/// `typing:start`, ...), decoded data and Ably's message id (spec 5.3).
struct RealtimeMessage: Sendable, Equatable {
    let name: String
    let data: JSONValue?
    let id: String?
}

/// An enveloped Ably message of the SSE stream: `{ id, channel, name, data,
/// encoding, timestamp }`. JSON data published by the server arrives as a
/// string with `encoding` json.
struct AblyEnvelope: Sendable, Equatable {
    let channel: String
    let message: RealtimeMessage

    static func parse(_ text: String) -> AblyEnvelope? {
        guard let json = JSONValue.parse(Data(text.utf8)), var channel = json["channel"]?.stringValue else { return nil }
        // A qualified name ("[?rewind=2m]widget-conversation:c1") names the
        // channel after the qualifier.
        if channel.hasPrefix("["), let end = channel.firstIndex(of: "]") {
            channel = String(channel[channel.index(after: end)...])
        }
        var data = json["data"]
        if let encoded = data?.stringValue, let encoding = json["encoding"]?.stringValue,
           encoding.split(separator: "/").last == "json"
        {
            data = JSONValue.parse(Data(encoded.utf8)) ?? data
        }
        return AblyEnvelope(
            channel: channel,
            message: RealtimeMessage(name: json["name"]?.stringValue ?? "", data: data, id: json["id"]?.text)
        )
    }
}

/// The token route refused (`status` 0: no answer). A 4xx other than 408
/// and 429 stops realtime until the next connect; anything else is retried.
struct RealtimeAuthError: Error, Sendable, Equatable {
    let status: Int
}
