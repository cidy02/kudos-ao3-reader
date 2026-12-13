import Foundation

/// Value-type in-memory TTL cache that inherits the isolation of whichever
/// actor or `@MainActor` owner stores it.
///
/// Every entry records the authentication scope, optional session generation
/// (`nil` is its own distinct value, never a wildcard), and timestamp it was
/// stored under. Lookups with any other scope or generation return `nil`.
nonisolated struct ScopedTTLCache<Key: Hashable, Value> {
    fileprivate struct Entry {
        var value: Value
        let scope: String
        let generation: Int?
        var storedAt: Date
        var order: UInt64
    }

    private let ttl: TimeInterval
    private let staleWindow: TimeInterval
    private let maxEntries: Int?
    private var buckets: [Key: [Entry]] = [:]
    private var entryCount = 0
    private var nextOrder: UInt64 = 0

    init(
        ttl: TimeInterval,
        staleWindow: TimeInterval? = nil,
        maxEntries: Int? = nil
    ) {
        self.ttl = ttl
        self.staleWindow = max(ttl, staleWindow ?? ttl)
        self.maxEntries = maxEntries.map { max(1, $0) }
    }

    func fresh(
        _ key: Key,
        scope: String,
        generation: Int? = nil,
        now: Date
    ) -> Value? {
        value(for: key, scope: scope, generation: generation, within: ttl, now: now)
    }

    func stale(
        _ key: Key,
        scope: String,
        generation: Int? = nil,
        now: Date
    ) -> Value? {
        value(for: key, scope: scope, generation: generation, within: staleWindow, now: now)
    }

    mutating func insert(
        _ value: Value,
        for key: Key,
        scope: String,
        generation: Int? = nil,
        now: Date
    ) {
        purgeExpired(at: now)
        nextOrder &+= 1
        let order = nextOrder
        if var entries = buckets[key],
           let index = entries.firstIndex(where: {
               $0.scope == scope && $0.generation == generation
           }) {
            entries[index] = Entry(
                value: value,
                scope: scope,
                generation: generation,
                storedAt: now,
                order: order
            )
            buckets[key] = entries
            return
        }

        if let maxEntries {
            while entryCount >= maxEntries {
                evictOldest()
            }
        }

        buckets[key, default: []].append(Entry(
            value: value,
            scope: scope,
            generation: generation,
            storedAt: now,
            order: order
        ))
        entryCount += 1
    }

    mutating func removeValue(
        for key: Key,
        scope: String,
        generation: Int? = nil
    ) {
        guard var entries = buckets[key] else { return }
        let before = entries.count
        entries.removeAll { $0.scope == scope && $0.generation == generation }
        entryCount -= before - entries.count
        buckets[key] = entries.isEmpty ? nil : entries
    }

    mutating func removeAll(scope: String) {
        removeAll { _, entryScope in entryScope == scope }
    }

    mutating func removeAll(where shouldBeRemoved: (Key, String) -> Bool) {
        removeAllEntries { key, entry in shouldBeRemoved(key, entry.scope) }
    }

    mutating func removeAll() {
        buckets.removeAll()
        entryCount = 0
    }

    /// Drops every entry not stored under exactly this scope and generation.
    /// For an owner that only ever serves the current session: a sign-out,
    /// account switch or generation bump then frees the old session's values
    /// even when the TTL is infinite and expiry would never purge them.
    mutating func retainOnly(scope: String, generation: Int? = nil) {
        removeAllEntries { _, entry in
            entry.scope != scope || entry.generation != generation
        }
    }

    /// Keeps only the entries whose scope and generation `shouldBeKept` accepts.
    /// For an owner shared by several live sessions (one per Mac window): when
    /// one ends, the others' entries stay and every other one goes.
    mutating func retainOnly(where shouldBeKept: (_ scope: String, _ generation: Int?) -> Bool) {
        removeAllEntries { _, entry in !shouldBeKept(entry.scope, entry.generation) }
    }

    private func value(
        for key: Key,
        scope: String,
        generation: Int?,
        within window: TimeInterval,
        now: Date
    ) -> Value? {
        guard let entries = buckets[key],
              let entry = entries.first(where: {
                  $0.scope == scope && $0.generation == generation
              }),
              now.timeIntervalSince(entry.storedAt) < window
        else { return nil }
        return entry.value
    }

    private mutating func purgeExpired(at now: Date) {
        let window = staleWindow
        guard window.isFinite else { return }
        removeAllEntries { _, entry in
            now.timeIntervalSince(entry.storedAt) >= window
        }
    }

    private struct EvictionCandidate {
        let key: Key
        let index: Int
        let storedAt: Date
        let order: UInt64
    }

    private mutating func evictOldest() {
        var oldest: EvictionCandidate?
        for (key, entries) in buckets {
            for (index, entry) in entries.enumerated() {
                if let current = oldest,
                   (entry.storedAt, entry.order) >= (current.storedAt, current.order) {
                    continue
                }
                oldest = EvictionCandidate(
                    key: key,
                    index: index,
                    storedAt: entry.storedAt,
                    order: entry.order
                )
            }
        }
        guard let victim = oldest, var entries = buckets[victim.key] else {
            entryCount = 0
            return
        }
        entries.remove(at: victim.index)
        buckets[victim.key] = entries.isEmpty ? nil : entries
        entryCount -= 1
    }

    private mutating func removeAllEntries(where shouldBeRemoved: (Key, Entry) -> Bool) {
        var remainingCount = 0
        for (key, entries) in buckets {
            let kept = entries.filter { !shouldBeRemoved(key, $0) }
            if kept.isEmpty {
                buckets[key] = nil
            } else {
                buckets[key] = kept
                remainingCount += kept.count
            }
        }
        entryCount = remainingCount
    }
}

extension ScopedTTLCache: Sendable where Key: Sendable, Value: Sendable {}
// The stored entries are Sendable exactly when their value is, which the cache's own
// conditional conformance above relies on (T-659).
extension ScopedTTLCache.Entry: Sendable where Value: Sendable {}
