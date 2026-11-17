import Foundation

extension NSLock {
    /// Runs `body` under the lock; usable from async code (the lock is never
    /// held across a suspension).
    func sync<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}
