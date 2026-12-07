import Foundation

extension AO3Client {
    /// Rolling-window request budget. `recentStarts` are earlier request start times (any order, may include old ones).
    /// `plannedStart` is when the next request would start under the 0.6 s spacing rule.
    /// Returns the start time that also respects "at most `limit` starts in any `window` seconds",
    /// and the start list to keep (only starts newer than `start - window`, plus `start` itself, oldest first).
    static func budgetedStart(
        plannedStart: Date,
        recentStarts: [Date],
        limit: Int,
        window: TimeInterval
    ) -> (start: Date, keep: [Date]) {
        // Budget off: no crash, just return planned time and a sorted list.
        if limit <= 0 || window <= 0 {
            return (plannedStart, recentStarts.sorted())
        }

        let sorted = recentStarts.sorted()
        // A start counts while it is strictly newer than `plannedStart - window`.
        let countFrom = plannedStart.addingTimeInterval(-window)
        let counting = sorted.filter { $0 > countFrom }

        var start = plannedStart
        // If we already have `limit` starts in the window, push to when the oldest counting one leaves it.
        if counting.count >= limit {
            let pushed = counting[counting.count - limit].addingTimeInterval(window)
            if pushed > start {
                start = pushed
            }
        }

        // Keep only starts that survive the new start's window, oldest first, plus the new start.
        let keepFrom = start.addingTimeInterval(-window)
        let keep = (sorted.filter { $0 > keepFrom } + [start]).sorted()
        return (start, keep)
    }
}
