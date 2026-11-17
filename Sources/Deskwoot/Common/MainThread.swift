import Foundation

/// The public entry points belong on the main thread. Swift callers are
/// checked by the compiler; a caller built with loose concurrency checks
/// (or reaching the SDK through a wrapper) is not, and would race the
/// session's state. Each entry point asks `check` first: off the main
/// thread it names the call in the developer log and the caller hops to
/// the main thread instead of running there.
enum MainThread {
    /// True on the main thread; otherwise logs which call came from where.
    static func check(_ call: String) -> Bool {
        if Thread.isMainThread { return true }
        Log.error("Deskwoot.\(call) was called off the main thread. Call it on the main thread; it runs there now, a moment later.")
        return false
    }
}
