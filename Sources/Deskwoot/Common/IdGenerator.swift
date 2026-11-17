import Foundation

/// Makes the ids the server needs in lower case: a new visitor's
/// placeholder and every message's `client_assigned_uuid`.
protocol IdGenerator: Sendable {
    /// A random UUID v4 in lower case 8-4-4-4-12 form.
    func makeUUID() -> String
}

struct RandomIdGenerator: IdGenerator {
    // spec 2.2 and 14.1.1: `UUID().uuidString` is upper case, and the server
    // derives a new visitor's bearer only from a lower case placeholder; an
    // upper case one makes a retried first send create a second contact.
    func makeUUID() -> String { UUID().uuidString.lowercased() }
}
