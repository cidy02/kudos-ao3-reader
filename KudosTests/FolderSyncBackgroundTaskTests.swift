#if os(iOS)
import Foundation
import os
import SwiftData
import Testing
@testable import Kudos

@Suite(.serialized)
struct FolderSyncBackgroundTaskTests {
    @MainActor
    @Test func scheduleRequiresConnectedFolderAndAutoSyncEnabled() {
        #expect(FolderSyncBackgroundTask.shouldSchedule(snapshot: snapshot(isConnected: true, autoSyncEnabled: true)))
        #expect(!FolderSyncBackgroundTask.shouldSchedule(snapshot: snapshot(isConnected: false, autoSyncEnabled: true)))
        #expect(!FolderSyncBackgroundTask.shouldSchedule(snapshot: snapshot(isConnected: true, autoSyncEnabled: false)))
        #expect(!FolderSyncBackgroundTask.shouldSchedule(snapshot: snapshot(isConnected: false, autoSyncEnabled: false)))
    }

    /// Asked before the library is open. Schedules only once it is, and before the sync.
    @MainActor
    @Test func refreshWaitsForTheLibraryThenSchedulesBeforeTheSync() async throws {
        let log = RefreshLog()
        let (launch, release) = slowLaunch(.opened(try memoryContainer()))
        let expire = refresh(launch, log)
        try await Task.sleep(for: .milliseconds(40))
        #expect(log.lines().isEmpty)
        release.signal()
        await log.wait(for: 3)
        #expect(log.lines() == ["schedule", "sync", "ok"])
        expire()
        #expect(log.lines() == ["schedule", "sync", "ok"])
    }

    /// A library that stayed closed ends the task unsuccessful and schedules nothing.
    @MainActor
    @Test func refreshEndsUnsuccessfulWhenTheLibraryStaysClosed() async {
        let log = RefreshLog()
        _ = refresh(LibraryLaunch { .notOpened }, log)
        await log.wait(for: 1)
        #expect(log.lines() == ["fail"])
    }

    /// Expiry while the library is still opening asks for the next refresh and then
    /// completes the task, each once, whatever the open finds later. As in the app,
    /// cancelling the task does not end the open.
    @MainActor
    @Test(arguments: [true, false])
    func refreshExpiryWhileWaitingSchedulesAndCompletesOnce(opens: Bool) async throws {
        let log = RefreshLog()
        let (launch, release) = slowLaunch(opens ? .opened(try memoryContainer()) : .notOpened)
        let expire = refresh(launch, log)
        try await Task.sleep(for: .milliseconds(40))
        expire()
        expire()
        #expect(log.lines() == ["schedule", "fail"])
        release.signal()
        _ = await launch.start().value
        try await Task.sleep(for: .milliseconds(40))
        #expect(log.lines() == ["schedule", "fail"])
    }

    /// The open ends with a closed library, and the task expires before the main thread,
    /// which is busy, gets to it. The next refresh is still asked for, before the task
    /// completes, and without the main thread.
    @MainActor
    @Test func refreshExpiryAfterAClosedResultStillSchedulesFirst() async throws {
        let log = RefreshLog()
        var closed: CheckedContinuation<ModelContainer?, Never>?
        let expire = FolderSyncBackgroundTask.handleRefresh(
            library: { await withCheckedContinuation { closed = $0 } },
            scheduleNext: { log.note("schedule") },
            sync: { _ in log.note("sync") },
            complete: { log.note($0 ? "ok" : "fail") }
        )
        let deadline = ContinuousClock.now + .seconds(10)
        while closed == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(closed != nil, "nobody asked for the library")
        closed?.resume(returning: nil)
        #expect(expireElsewhere(expire), "expiry waited for the main thread")
        #expect(log.lines() == ["schedule", "fail"])
        try await Task.sleep(for: .milliseconds(40))
        #expect(log.lines() == ["schedule", "fail"])
    }

    /// Expires on another thread, as the system does, and blocks this one meanwhile.
    @MainActor
    private func expireElsewhere(_ expire: @escaping @Sendable () -> Void) -> Bool {
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            expire()
            done.signal()
        }
        return done.wait(timeout: .now() + 10) == .success
    }

    /// Expiry during the sync: the next refresh was already asked for.
    @MainActor
    @Test func refreshExpiryDuringTheSyncDoesNotScheduleAgain() async throws {
        let log = RefreshLog()
        let container = try memoryContainer()
        let expire = refresh(LibraryLaunch { .opened(container) }, log) {
            try? await Task.sleep(for: .seconds(10))
            log.note("stopped")
        }
        await log.wait(for: 2)
        expire()
        await log.wait(for: 4)
        #expect(log.lines() == ["schedule", "sync", "fail", "stopped"])
    }

    @MainActor
    private func refresh(
        _ launch: LibraryLaunch, _ log: RefreshLog, during: @escaping @MainActor () async -> Void = {}
    ) -> @Sendable () -> Void {
        FolderSyncBackgroundTask.handleRefresh(
            library: { await launch.container() },
            scheduleNext: { log.note("schedule") },
            sync: { _ in
                log.note("sync")
                await during()
            },
            complete: { log.note($0 ? "ok" : "fail") }
        )
    }

    /// An open that ends when the semaphore is signalled, or after ten seconds.
    @MainActor
    private func slowLaunch(_ outcome: LibraryStoreOpenOutcome) -> (LibraryLaunch, DispatchSemaphore) {
        let release = DispatchSemaphore(value: 0)
        let launch = LibraryLaunch {
            _ = release.wait(timeout: .now() + 10)
            return outcome
        }
        return (launch, release)
    }

    private func memoryContainer() throws -> ModelContainer {
        let configuration = ModelConfiguration(
            schema: LibraryStoreOpener.schema, isStoredInMemoryOnly: true
        )
        return try ModelContainer(for: LibraryStoreOpener.schema, configurations: [configuration])
    }

    private func snapshot(isConnected: Bool, autoSyncEnabled: Bool) -> FolderSyncSnapshot {
        FolderSyncSnapshot(
            isConnected: isConnected,
            folderDisplayName: "Test Folder",
            folderPath: "/tmp/test",
            lastSyncAt: nil,
            lastError: "",
            isDirty: false,
            autoSyncEnabled: autoSyncEnabled
        )
    }
}

private nonisolated final class RefreshLog: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: [String]())

    func note(_ line: String) {
        lock.withLock { $0.append(line) }
    }

    func lines() -> [String] {
        lock.withLock { $0 }
    }

    /// Until `count` lines are there, or ten seconds have passed. By the clock: on a
    /// busy simulator a sleep of a few milliseconds can take half a second.
    func wait(for count: Int) async {
        let deadline = ContinuousClock.now + .seconds(10)
        while lines().count < count, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }
}
#endif
