import Foundation

// Read-only "is this screen's request asleep in AO3Client.pace()?" signal.
// A background fetch has no token, so it cannot light this screen's line.
// The flag is a side table: pace() still claims its slot and sleeps exactly
// as long as it did before. Nothing here retries, backs off, or reads 429s.

/// The task-local id `pace()` reads. Unset for every request a screen did not scope.
nonisolated enum AO3PacingWaitScope {
    @TaskLocal static var tokenID: UInt64?
}

/// Synchronous hold counts. `pace()` updates this on the client actor with no
/// extra suspension, and the screen reads it on its own tick (`AO3PacingWaitToken.refresh`).
nonisolated final class AO3PacingWaitHub: @unchecked Sendable {
    static let shared = AO3PacingWaitHub()

    private let lock = NSLock()
    private var nextID: UInt64 = 0
    private var holdCounts: [UInt64: Int] = [:]

    func allocate() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        nextID &+= 1
        return nextID
    }

    /// `nil` is every unscoped request: no write, no hold.
    func beginHold(_ id: UInt64?) {
        guard let id else { return }
        lock.lock()
        holdCounts[id] = (holdCounts[id] ?? 0) + 1
        lock.unlock()
    }

    func endHold(_ id: UInt64?) {
        guard let id else { return }
        lock.lock()
        let next = (holdCounts[id] ?? 1) - 1
        if next <= 0 {
            holdCounts[id] = nil
        } else {
            holdCounts[id] = next
        }
        lock.unlock()
    }

    func isWaiting(_ id: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return (holdCounts[id] ?? 0) > 0
    }
}

/// One screen's in-flight read. `isWaiting` is true only while a task scoped to
/// this token is inside `AO3Client.pace()`'s sleep.
@MainActor
@Observable
final class AO3PacingWaitToken {
    private(set) var isWaiting = false
    let id: UInt64

    init() {
        id = AO3PacingWaitHub.shared.allocate()
    }

    /// Copies the hub into observable state. The handoff clock calls this; `pace()`
    /// does not hop to the main actor to push.
    func refresh() {
        let waiting = AO3PacingWaitHub.shared.isWaiting(id)
        if waiting != isWaiting { isWaiting = waiting }
    }

    /// Binds `operation` and the AO3 calls it awaits to this token.
    func scoped<T>(_ operation: () async throws -> T) async rethrows -> T {
        try await AO3PacingWaitScope.$tokenID.withValue(id, operation: operation)
    }
}
