import Foundation
import Testing
@testable import Kudos

struct AO3ClientBudgetTests {
    @Test func underLimitReturnsPlannedStartUnchanged() {
        let planned = Date()
        // One start 1 s ago, limit 2: only 1 counts, under limit.
        let result = AO3Client.budgetedStart(
            plannedStart: planned,
            recentStarts: [planned.addingTimeInterval(-1)],
            limit: 2,
            window: 60
        )
        #expect(result.start == planned)
        #expect(result.keep.count == 2)
        #expect(result.keep.last == planned)
    }

    @Test func exactlyLimitStartsPushesToOldestPlusWindow() {
        let planned = Date()
        // 3 starts at -1, -2, -3 s ago; limit 3, window 60.
        // The oldest counting start (-3) leaves the window at -3 + 60 = 57 s from now.
        let result = AO3Client.budgetedStart(
            plannedStart: planned,
            recentStarts: [
                planned.addingTimeInterval(-1),
                planned.addingTimeInterval(-2),
                planned.addingTimeInterval(-3)
            ],
            limit: 3,
            window: 60
        )
        let expected = planned.addingTimeInterval(-3 + 60)
        #expect(abs(result.start.timeIntervalSince(expected)) < 0.0001)
        #expect(result.start > planned)
    }

    @Test func startExactlyWindowOldDoesNotCount() {
        let planned = Date()
        // One start exactly 60 s ago with window 60: it no longer counts.
        let result = AO3Client.budgetedStart(
            plannedStart: planned,
            recentStarts: [planned.addingTimeInterval(-60)],
            limit: 1,
            window: 60
        )
        #expect(result.start == planned)
        #expect(result.keep == [planned])
    }

    @Test func unsortedInputWorks() {
        let planned = Date()
        // Feed in an unsorted list of 40 starts spread over the last 60 s.
        var starts: [Date] = []
        for i in 1...40 {
            starts.append(planned.addingTimeInterval(-Double(i) * 1.4))
        }
        starts.shuffle()
        let result = AO3Client.budgetedStart(
            plannedStart: planned,
            recentStarts: starts,
            limit: 40,
            window: 60
        )
        // The 40th oldest (-56 s) leaves at 4 s from now.
        let expected = planned.addingTimeInterval(-56 + 60)
        #expect(abs(result.start.timeIntervalSince(expected)) < 0.0001)
        #expect(result.keep.sorted() == result.keep) // oldest first
    }

    @Test func keepDropsOldStartsAndEndsWithNewStart() {
        let planned = Date()
        // A start 100 s ago (window 60) must be dropped from `keep`.
        let result = AO3Client.budgetedStart(
            plannedStart: planned,
            recentStarts: [
                planned.addingTimeInterval(-100),
                planned.addingTimeInterval(-5)
            ],
            limit: 10,
            window: 60
        )
        #expect(result.start == planned)
        #expect(!result.keep.contains { abs($0.timeIntervalSince(planned.addingTimeInterval(-100))) < 0.0001 })
        #expect(result.keep.last == planned)
    }

    @Test func hundredBackToBackStartsNeverExceedLimitInWindow() {
        let t0 = Date()
        var keep: [Date] = []
        let limit = 40
        let window: TimeInterval = 60

        for _ in 0..<100 {
            let planned = t0.addingTimeInterval(0) // simulate 0.6 s spacing by feeding keep back
            let result = AO3Client.budgetedStart(
                plannedStart: planned,
                recentStarts: keep,
                limit: limit,
                window: window
            )
            // Every 60 s window must contain at most `limit` starts.
            let slice = result.keep.filter { $0 > result.start.addingTimeInterval(-window) }
            #expect(slice.count <= limit)
            keep = result.keep
        }
    }
    /// Through the real pacer: 40 back-to-back requests only pay the 0.6 s gap; the 41st waits for the
    /// first start to leave the 60 s window. paceSleep records instead of sleeping, so time doesn't pass.
    @Test func pacerMakesTheFortyFirstRequestInABurstWaitForTheWindow() async throws {
        let waits = WaitRecorder()
        let client = AO3Client(session: URLSession(configuration: .ephemeral), paceSleep: { await waits.add($0) })
        for _ in 0..<41 { try await client.pace() }
        let recorded = await waits.values
        // The first request doesn't wait; the next 39 wait the 0.6 s gap (cumulative, since time is frozen).
        #expect(recorded.count == 40)
        #expect(abs(recorded[38] - 39 * 0.6) < 0.5)
        // The 41st is pushed to the first start + 60 s, not just 40 * 0.6 = 24 s.
        let last = try #require(recorded.last)
        #expect(last > 59 && last < 61)
    }
}

private actor WaitRecorder {
    var values: [TimeInterval] = []
    func add(_ wait: TimeInterval) { values.append(wait) }
}
