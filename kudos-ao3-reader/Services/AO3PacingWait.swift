import Foundation

// Read-only "is this screen's request asleep in AO3Client.pace()?" signal.
// A background fetch has no token, so it cannot light this screen's line.
// The flag is a side table: pace() still claims its slot and sleeps exactly
// as long as it did before. Nothing here retries, backs off, or reads 429s.

/// The task-local id `pace()` reads. Unset for every request a screen did not scope.
nonisolated enum AO3PacingWaitScope {
    @TaskLocal static var tokenID: UInt64?
}

/// Coalescer key of the fetch running on this task. Set inside the shared task,
/// so `pace()` can hold screens that joined that fetch after it started. A joiner
/// does not inherit the first caller's task-local token.
enum AO3PacingFetchKey {
    @TaskLocal static var current: String?
}

/// Synchronous hold counts. `pace()` updates this on the client actor with no
/// extra suspension, and the screen reads it on its own tick (`AO3PacingWaitToken.refresh`).
nonisolated final class AO3PacingWaitHub: @unchecked Sendable {
    static let shared = AO3PacingWaitHub()

    private let lock = NSLock()
    private var nextID: UInt64 = 0
    private var holdCounts: [UInt64: Int] = [:]
    /// Screens waiting on a coalesced fetch, keyed by that fetch's coalescer key.
    private var watchers: [String: Set<UInt64>] = [:]
    /// Generation of the `pace()` sleep currently in progress for a key.
    private var activeSleep: [String: UInt64] = [:]
    /// Holds `beginJoinedHolds` took and will release. A watcher who leaves early
    /// is removed from here so the release does not run twice.
    private var paceOwned: [UInt64: Set<UInt64>] = [:]
    /// Watchers who arrived during the sleep and took their own hold.
    private var selfHeld: Set<WatchID> = []
    private var nextSleep: UInt64 = 0

    private struct WatchID: Hashable {
        var key: String
        var token: UInt64
    }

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
        beginHoldLocked(id)
        lock.unlock()
    }

    func endHold(_ id: UInt64?) {
        guard let id else { return }
        lock.lock()
        endHoldLocked(id)
        lock.unlock()
    }

    /// Registers `token` against an in-flight fetch. If that fetch is already
    /// inside `pace()`'s sleep, the hold starts now.
    func watch(_ key: String, token: UInt64) {
        lock.lock()
        defer { lock.unlock() }
        watchers[key, default: []].insert(token)
        let id = WatchID(key: key, token: token)
        if activeSleep[key] != nil, !selfHeld.contains(id) {
            beginHoldLocked(token)
            selfHeld.insert(id)
        }
    }

    func unwatch(_ key: String, token: UInt64) {
        lock.lock()
        defer { lock.unlock() }
        watchers[key]?.remove(token)
        if watchers[key]?.isEmpty == true { watchers[key] = nil }
        let id = WatchID(key: key, token: token)
        if selfHeld.remove(id) != nil {
            endHoldLocked(token)
            return
        }
        if let generation = activeSleep[key], paceOwned[generation]?.contains(token) == true {
            paceOwned[generation]?.remove(token)
            endHoldLocked(token)
        }
    }

    /// Holds every watcher of `key` except the task-local token `pace()` holds
    /// itself. Returns the generation `endJoinedHolds` releases. A nil key
    /// (a `pace()` that is not inside a keyed fetch) changes nothing.
    func beginJoinedHolds(key: String?, excluding: UInt64?) -> UInt64? {
        guard let key else { return nil }
        lock.lock()
        defer { lock.unlock() }
        nextSleep &+= 1
        let generation = nextSleep
        activeSleep[key] = generation
        var owned: Set<UInt64> = []
        for token in watchers[key] ?? [] {
            if token == excluding { continue }
            if selfHeld.contains(WatchID(key: key, token: token)) { continue }
            beginHoldLocked(token)
            owned.insert(token)
        }
        paceOwned[generation] = owned
        return generation
    }

    func endJoinedHolds(_ generation: UInt64?) {
        guard let generation else { return }
        lock.lock()
        defer { lock.unlock() }
        if let key = activeSleep.first(where: { $0.value == generation })?.key {
            activeSleep[key] = nil
            let heldHere = selfHeld.filter { $0.key == key }
            for id in heldHere {
                selfHeld.remove(id)
                endHoldLocked(id.token)
            }
        }
        for token in paceOwned.removeValue(forKey: generation) ?? [] {
            endHoldLocked(token)
        }
    }

    private func beginHoldLocked(_ id: UInt64) {
        holdCounts[id] = (holdCounts[id] ?? 0) + 1
    }

    private func endHoldLocked(_ id: UInt64) {
        let next = (holdCounts[id] ?? 1) - 1
        if next <= 0 {
            holdCounts[id] = nil
        } else {
            holdCounts[id] = next
        }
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
