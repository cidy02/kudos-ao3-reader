import Foundation

/// Coalesces concurrent identical requests: while an operation for a given key is in
/// flight, callers asking for the same key await that single operation instead of
/// starting a duplicate. This is the "coalesce duplicate requests" politeness rule —
/// two screens asking for the same AO3 page at once make one network call, not two.
///
/// The in-flight entry is cleared once the operation finishes (success or failure),
/// so a later call re-runs (it's a de-duplicator, not a cache — caching is separate).
///
/// **Cancellation is reference-counted.** The shared work has to run in an
/// unstructured `Task` so it can outlive any single caller — that is the whole
/// point — but unstructured tasks don't inherit cancellation, so without the
/// bookkeeping below a cancelled caller would leave the fetch running to
/// completion. Cancelling the shared task on the *first* caller's cancellation
/// would be worse still: one screen going away would break every other screen
/// waiting on the same page. So each waiter is counted, and the task is
/// cancelled only when the last one leaves.
actor RequestCoalescer<Key: Hashable & Sendable, Value: Sendable> {
    private struct Entry {
        let task: Task<Value, Error>
        /// Waiter *identities*, not a count. A cancelled waiter reaches `release`
        /// twice — once from `onCancel`, once from its own `defer` as the await
        /// unwinds — so a plain counter would drop by two for one waiter.
        ///
        /// That double-decrement is in fact harmless, and it's worth writing down
        /// why rather than implying a bug that can't happen: the `defer` fires
        /// only after `try await task.value` returns, i.e. only once the shared
        /// task has already finished, and `Task.value` is not resumed by the
        /// *waiter's* cancellation. So the second release can never evict an
        /// entry whose work is still in flight — by then the entry is spent, and
        /// a new caller starting a fresh fetch is the correct outcome anyway
        /// (this is a de-duplicator, not a cache).
        ///
        /// The set is kept because it is correct *by construction* — removing
        /// from a set is idempotent — rather than correct-given-that-argument.
        /// On the one piece of concurrency in this file, not having to make the
        /// argument is worth the extra few lines.
        var waiters: Set<UUID>
    }

    private var inFlight: [Key: Entry] = [:]

    /// Runs `operation` for `key`, or — if one for `key` is already running — awaits
    /// that one and returns its result. Throws `CancellationError` if the calling
    /// task is cancelled; the underlying work is cancelled too, but only once no
    /// other caller is still waiting on it.
    ///
    /// `onCancelled` runs as soon as this caller is cancelled. The call itself does
    /// not return then while someone else keeps the work alive, so a `defer` in the
    /// caller is too late for anything that must stop with the caller.
    func shared(
        _ key: Key,
        onCancelled: @Sendable @escaping () -> Void = {},
        _ operation: @Sendable @escaping () async throws -> Value
    ) async throws -> Value {
        // Checked here, in the caller's own task, because nothing downstream can:
        // the unstructured Task below runs its body even if `onCancel` cancels it
        // an actor hop later, and that body claims a pacer slot it never returns
        // (T-255 — a cancelled sweep spun through the whole library that way).
        try Task.checkCancellation()
        let id = UUID()
        let task: Task<Value, Error>
        if var existing = inFlight[key] {
            existing.waiters.insert(id)
            inFlight[key] = existing
            task = existing.task
        } else {
            let created = Task { try await operation() }
            inFlight[key] = Entry(task: created, waiters: [id])
            task = created
        }

        return try await withTaskCancellationHandler {
            defer { Task { await self.release(key, id: id, task: task) } }
            return try await task.value
        } onCancel: {
            onCancelled()
            Task { await self.release(key, id: id, task: task, cancelled: true) }
        }
    }

    /// Drops one waiter. The entry is removed once nobody is left; if the last
    /// waiter left because it was *cancelled*, the shared work is cancelled with
    /// it rather than running on with no one to receive the result.
    ///
    /// Two guards, both load-bearing: task identity, so a late release from a
    /// finished round can't evict a newer entry that reused the same key; and
    /// set membership, so the same waiter releasing twice (see `Entry.waiters`)
    /// only counts once.
    private func release(_ key: Key, id: UUID, task: Task<Value, Error>, cancelled: Bool = false) {
        guard var entry = inFlight[key], entry.task == task else { return }
        guard entry.waiters.remove(id) != nil else { return }
        if entry.waiters.isEmpty {
            inFlight[key] = nil
            if cancelled { entry.task.cancel() }
        } else {
            inFlight[key] = entry
        }
    }
}
