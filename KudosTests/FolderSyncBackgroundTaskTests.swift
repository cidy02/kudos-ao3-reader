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
        let container = try memoryContainer()
        let log = RefreshLog()
        let ready = OSAllocatedUnfairLock(initialState: false)
        let started = OSAllocatedUnfairLock(initialState: false)
        _ = FolderSyncBackgroundTask.handleRefresh(
            library: {
                started.withLock { $0 = true }
                while !ready.withLock({ $0 }) { await Task.yield() }
                return container
            },
            scheduleNext: { log.note("schedule") },
            sync: { _ in log.note("sync") },
            complete: { log.note($0 ? "ok" : "fail") }
        )
        for _ in 0 ..< 1000 where !started.withLock({ $0 }) { await Task.yield() }
        #expect(log.lines().isEmpty)
        ready.withLock { $0 = true }
        for _ in 0 ..< 1000 where log.lines().count < 3 { await Task.yield() }
        #expect(log.lines() == ["schedule", "sync", "ok"])
    }

    /// A library that stayed closed ends the task unsuccessful and schedules nothing.
    @MainActor
    @Test func refreshEndsUnsuccessfulWhenTheLibraryStaysClosed() async {
        let log = RefreshLog()
        _ = FolderSyncBackgroundTask.handleRefresh(
            library: { nil },
            scheduleNext: { log.note("schedule") },
            sync: { _ in log.note("sync") },
            complete: { log.note($0 ? "ok" : "fail") }
        )
        for _ in 0 ..< 1000 where log.lines().isEmpty { await Task.yield() }
        #expect(log.lines() == ["fail"])
    }

    /// Expiry while the library is still opening completes the task once and does not schedule.
    @MainActor
    @Test func refreshExpiryWhileWaitingCompletesOnce() async throws {
        let container = try memoryContainer()
        let log = RefreshLog()
        let started = OSAllocatedUnfairLock(initialState: false)
        let resumed = OSAllocatedUnfairLock(initialState: false)
        let expire = FolderSyncBackgroundTask.handleRefresh(
            library: {
                started.withLock { $0 = true }
                try? await Task.sleep(for: .seconds(30))
                resumed.withLock { $0 = true }
                return container
            },
            scheduleNext: { log.note("schedule") },
            sync: { _ in log.note("sync") },
            complete: { log.note($0 ? "ok" : "fail") }
        )
        for _ in 0 ..< 1000 where !started.withLock({ $0 }) { await Task.yield() }
        expire()
        expire()
        #expect(log.lines() == ["fail"])
        for _ in 0 ..< 1000 where !resumed.withLock({ $0 }) { await Task.yield() }
        #expect(log.lines() == ["fail"])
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

private final class RefreshLog: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: [String]())

    func note(_ line: String) {
        lock.withLock { $0.append(line) }
    }

    func lines() -> [String] {
        lock.withLock { $0 }
    }
}
#endif
