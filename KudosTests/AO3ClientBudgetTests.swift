import Foundation
import Synchronization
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
        var allStarts: [Date] = []
        let limit = 40
        let window: TimeInterval = 60

        for _ in 0..<100 {
            let planned = allStarts.last?.addingTimeInterval(0.6) ?? t0
            let result = AO3Client.budgetedStart(
                plannedStart: planned,
                recentStarts: keep,
                limit: limit,
                window: window
            )
            #expect(result.start >= planned)
            #expect(result.keep.count <= limit)
            allStarts.append(result.start)
            // Every rolling 60 s window over the full emitted history must hold at most `limit` starts.
            let inWindow = allStarts.filter {
                $0 > result.start.addingTimeInterval(-window) && $0 <= result.start
            }
            #expect(inWindow.count <= limit)
            keep = result.keep
        }
        // 100 starts at ≤ 40 per 60 s must span at least two full 60 s windows.
        #expect(allStarts.count == 100)
        #expect(allStarts[99].timeIntervalSince(allStarts[0]) >= 2 * window)
    }

    /// Through the real pacer: 40 back-to-back requests only pay the 0.6 s gap, the 41st waits for the
    /// first start to leave the 60 s window, and the 42nd still keeps the 0.6 s gap after that wait.
    @Test func pacerMakesTheFortyFirstRequestInABurstWaitForTheWindow() async throws {
        let t0 = Date()
        let waits = WaitRecorder()
        let client = AO3Client(
            session: URLSession(configuration: .ephemeral),
            paceSleep: { await waits.add($0) },
            clock: { t0 }
        )
        for _ in 0..<42 { try await client.pace() }
        let recorded = await waits.values
        // Request 1 doesn't wait; requests 2..42 record 41 waits (cumulative under a frozen clock).
        #expect(recorded.count == 41)
        #expect(abs(recorded[38] - 39 * 0.6) < 0.001)
        // Request 41 is pushed to the first start + 60 s, not 40 * 0.6 = 24 s.
        #expect(abs(recorded[39] - 60) < 0.001)
        // Request 42 must keep the 0.6 s gap after the budget-pushed 41st start (~60.6 s).
        #expect(recorded[40] - recorded[39] >= 0.599)
        #expect(abs(recorded[40] - 60.6) < 0.001)
    }

    @Test func concurrentPacerCallersClaimDistinctSlotsUnderBudget() async throws {
        let t0 = Date()
        let waits = WaitRecorder()
        let client = AO3Client(
            session: URLSession(configuration: .ephemeral),
            paceSleep: { wait in
                await waits.add(wait)
                await Task.yield()
            },
            clock: { t0 }
        )

        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<45 {
                group.addTask { try await client.pace() }
            }
            try await group.waitForAll()
        }

        let sortedWaits = await waits.values.sorted()
        #expect(sortedWaits.count == 44)
        let allOffsets = [0.0] + sortedWaits
        for idx in 1..<allOffsets.count {
            #expect(allOffsets[idx] - allOffsets[idx - 1] >= 0.599)
        }
        // Request 41 jumps to 60 s; 42..45 sit 0.6 s apart after it.
        #expect(abs(allOffsets[40] - 60.0) < 0.001)
        #expect(abs(allOffsets[44] - 62.4) < 0.001)
        // No 60 s window across all 45 concurrent callers holds more than 40 starts.
        for offset in allOffsets {
            let count = allOffsets.filter { $0 > offset - 60 && $0 <= offset }.count
            #expect(count <= AO3Client.requestBudgetLimit)
        }
    }

    @Test func cancelledWaitRollsBackSlotAndPreservesInWindowBudget() async throws {
        let t0 = Date()
        let clock = ControlledClock(t0)
        let shouldCancel = Mutex(false)
        let waits = WaitRecorder()
        let client = AO3Client(
            session: URLSession(configuration: .ephemeral),
            paceSleep: { wait in
                await waits.add(wait)
                if shouldCancel.withLock({ $0 }) {
                    await Task.yield()
                    throw CancellationError()
                }
            },
            clock: { clock.current }
        )

        // Part 1: 20 real starts (t+0 ... t+11.4), then 20 concurrent cancelled waits must not
        // burn budget slots or push nextAllowedRequestAt.
        for _ in 0..<20 { try await client.pace() }
        shouldCancel.withLock { $0 = true }
        await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<20 {
                group.addTask {
                    do {
                        try await client.pace()
                        return false
                    } catch is CancellationError {
                        return true
                    } catch {
                        return false
                    }
                }
            }
            for await didCancel in group {
                #expect(didCancel)
            }
        }
        shouldCancel.withLock { $0 = false }
        await waits.reset()
        // 0.5 s past the 20 * 0.6 = 12.0 s boundary so accumulated Double rounding on Date never trips wait > 0.
        clock.set(t0.addingTimeInterval(12.5))
        try await client.pace()
        // Real request #21 at t+12.5 s must not stall waiting on phantom cancelled starts.
        #expect(await waits.values.isEmpty)

        // Part 2: fill the remaining 19 slots (40 real starts total in [0, 23.9]), then cancel #41 mid-budget-wait.
        for _ in 0..<19 { try await client.pace() }
        await waits.reset()
        clock.set(t0.addingTimeInterval(25.0))
        shouldCancel.withLock { $0 = true }
        await #expect(throws: CancellationError.self) {
            try await client.pace()
        }
        let cancelledWait = try #require(await waits.values.last)
        #expect(abs(cancelledWait - 35.0) < 0.001)

        // At t+26 s, a real request must still wait until t+60 s (34 s: first start at t0 was not forgotten),
        // and must NOT wait 34.6 s (cancelled #41's ghost 60.0 s slot was rolled back).
        shouldCancel.withLock { $0 = false }
        await waits.reset()
        clock.set(t0.addingTimeInterval(26.0))
        try await client.pace()
        let nextWait = try #require(await waits.values.last)
        #expect(abs(nextWait - 34.0) < 0.001)
    }

    @Test func maintenanceHoldDuringSleepRollsBackUnspentSlot() async throws {
        let t0 = Date()
        let clock = ControlledClock(t0)
        let triggerHold = Mutex(false)
        let waits = WaitRecorder()
        let clientBox = Mutex<AO3Client?>(nil)
        let maintenanceURL = try #require(URL(string: "https://archiveofourown.org/works/1"))
        let maintenanceResponse = try #require(
            HTTPURLResponse(url: maintenanceURL, statusCode: 418, httpVersion: "HTTP/1.1", headerFields: nil)
        )

        let client = AO3Client(
            session: URLSession(configuration: .ephemeral),
            paceSleep: { wait in
                await waits.add(wait)
                if triggerHold.withLock({ $0 }), let activeClient = clientBox.withLock({ $0 }) {
                    _ = try? await activeClient.checkStatus(maintenanceResponse, body: { nil })
                }
            },
            clock: { clock.current }
        )
        clientBox.withLock { $0 = client }

        // 39 real starts at t+0 ... t+22.8.
        for _ in 0..<39 { try await client.pace() }

        // Request #40 meets a maintenance hold during its sleep and must roll back its unspent slot.
        triggerHold.withLock { $0 = true }
        await #expect(throws: AO3Error.maintenance) {
            try await client.pace()
        }
        triggerHold.withLock { $0 = false }

        // Pull-to-refresh lifts the hold for a probe at t+24 s: it is the 40th real start, so no 36 s budget wait.
        await client.invalidateCachedResponses()
        await waits.reset()
        clock.set(t0.addingTimeInterval(24.0))
        try await client.pace()
        #expect(await waits.values.isEmpty)

        // The 41st real start right after it must still hit the 60 s budget (36 s wait to t+60 s).
        try await client.pace()
        let budgetWait = try #require(await waits.values.last)
        #expect(abs(budgetWait - 36.0) < 0.001)
    }

    @Test func budgetNoticeLogsOncePerWindowUnderSustainedTraffic() async throws {
        let t0 = Date()
        let clock = ControlledClock(t0)
        let client = AO3Client(
            session: URLSession(configuration: .ephemeral),
            paceSleep: { _ in },
            clock: { clock.current }
        )

        // 40 starts spaced 1.0 s apart (t = 0...39 s): under budget, zero notices.
        for second in 0..<40 {
            clock.set(t0.addingTimeInterval(Double(second)))
            try await client.pace()
        }
        #expect(await client.budgetNoticeCount == 0)

        // Request 41 at t = 40 s hits the budget (pushed to 60 s) -> logs once.
        clock.set(t0.addingTimeInterval(40))
        try await client.pace()
        #expect(await client.budgetNoticeCount == 1)

        // Requests 42..80 at t = 60...98 s each have budget.start > plannedStart (61 > 60.6, ..., 99 > 98.6),
        // yet all fall within the same 60 s episode and must not spam additional notices.
        for second in 60...98 {
            clock.set(t0.addingTimeInterval(Double(second)))
            try await client.pace()
        }
        #expect(await client.budgetNoticeCount == 1)

        // At t = 100 s (60 s after the first notice), a new budget wait logs once for the next window.
        clock.set(t0.addingTimeInterval(100))
        try await client.pace()
        #expect(await client.budgetNoticeCount == 2)
    }
}

private final class ControlledClock: Sendable {
    private let value: Mutex<Date>
    init(_ initial: Date) { self.value = Mutex(initial) }
    var current: Date { value.withLock { $0 } }
    func set(_ date: Date) { value.withLock { $0 = date } }
}

private actor WaitRecorder {
    var values: [TimeInterval] = []
    func add(_ wait: TimeInterval) { values.append(wait) }
    func reset() { values = [] }
}
