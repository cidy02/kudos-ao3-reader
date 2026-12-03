import Foundation
import SwiftData
import Testing
@testable import Kudos

struct MailPersistenceTests {
    private let when = Date(timeIntervalSince1970: 1_762_000_000)

    @Test func credentialVaultRoundTripsAndDeletes() throws {
        let credentials = MailCredentials(address: "reader@example.invalid", appPassword: "app-password")
        let memory = MemoryMailCredentialsVault()
        try memory.save(credentials)
        #expect(try memory.load() == credentials)
        try memory.delete()
        #expect(try memory.load() == nil)

        let keychain = KeychainMailCredentialsVault(
            service: "KudosTests.mail.\(UUID().uuidString)"
        )
        defer { try? keychain.delete() }
        do {
            try keychain.save(credentials)
            #expect(try keychain.load() == credentials)
            try keychain.delete()
            #expect(try keychain.load() == nil)
        } catch let error as MailCredentialsVaultError where error.isMissingEntitlement {
            // Unsigned test hosts use the protocol-backed in-memory round trip above.
        }
    }

    @Test func updateStoreRoundTripsCapsAndDeletes() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kudos-mail-store-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = FileSubscriptionUpdateStore(directoryURL: directory)
        let updates = (0 ..< 501).map { offset in
            makeUpdate(uid: UInt32(offset + 1), at: when.addingTimeInterval(Double(offset)))
        }
        let state = SubscriptionUpdateState(
            updates: updates,
            counts: MailImportCounts(refused: 1, otherAO3Mail: 2, tooLarge: 3, swiftRefused: 4),
            since: when,
            lastRefreshAt: when
        )
        let cursor = MailCursor(uidValidity: 7, lastUID: 501)

        try store.saveState(state)
        try store.saveCursor(cursor)

        let loaded = try store.loadState()
        #expect(loaded.updates.count == 500)
        #expect(loaded.updates.first?.uid == 501)
        #expect(loaded.counts == state.counts)
        #expect(try store.loadCursor() == cursor)

        try store.delete()
        #expect(try store.loadState() == .init())
        #expect(try store.loadCursor() == nil)
    }

    @Test func decisionsSurviveReloadAndAreCapped() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kudos-mail-decisions-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = FileSubscriptionUpdateStore(directoryURL: directory)
        let decisions = (1 ... 501).map {
            SubscriptionDecision(workID: UInt64($0), action: .notForMe)
        }
        try store.saveState(SubscriptionUpdateState(decisions: decisions))

        let reloaded = FileSubscriptionUpdateStore(directoryURL: directory)
        let loaded = try reloaded.loadState()
        #expect(loaded.decisions.count == 500)
        #expect(loaded.decisions.map(\.workID) == (2 ... 501).map(UInt64.init))
        #expect(loaded.decisions.last == SubscriptionDecision(workID: 501, action: .notForMe))
    }

    @Test func oldStoreFileDecodesWithoutNewKeys() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kudos-mail-old-store-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = FileSubscriptionUpdateStore(directoryURL: directory)
        let update = SubscriptionUpdate(
            uid: 4,
            workID: 42,
            chapterID: 7,
            chapterNumber: 2,
            isNewWork: false,
            isContested: false,
            isAnchoredToWork: true,
            workTitle: "Honest Work",
            author: "skydarius11",
            at: when,
            source: .author("marrowlight"),
            rating: "General Audiences",
            fandoms: ["Original Work"],
            words: 20,
            summary: "A summary"
        )
        try store.saveState(SubscriptionUpdateState(
            updates: [update],
            since: when,
            decisions: [SubscriptionDecision(workID: 42, action: .saved)]
        ))

        let url = directory.appendingPathComponent("updates.json")
        let raw = try JSONSerialization.jsonObject(with: Data(contentsOf: url))
        var object = try #require(raw as? [String: Any])
        object.removeValue(forKey: "decisions")
        if var updates = object["updates"] as? [[String: Any]] {
            for index in updates.indices {
                for key in [
                    "rating", "warnings", "fandoms", "relationships", "characters",
                    "additionalTags", "words", "chaptersPosted", "chaptersTotal", "series", "summary"
                ] {
                    updates[index].removeValue(forKey: key)
                }
            }
            object["updates"] = updates
        }
        try JSONSerialization.data(withJSONObject: object).write(to: url)

        let loaded = try FileSubscriptionUpdateStore(directoryURL: directory).loadState()
        let decoded = try #require(loaded.updates.first)
        #expect(decoded.workTitle == "Honest Work")
        #expect(decoded.author == "skydarius11")
        #expect(decoded.workID == 42)
        #expect(decoded.source == .author("marrowlight"))
        #expect(decoded.rating == nil)
        #expect(decoded.fandoms.isEmpty)
        #expect(decoded.words == nil)
        #expect(decoded.summary == nil)
        #expect(loaded.decisions.isEmpty)
    }

    private func makeUpdate(uid: UInt32, at: Date) -> SubscriptionUpdate {
        SubscriptionUpdate(
            uid: uid,
            workID: UInt64(uid),
            chapterID: UInt64(uid),
            chapterNumber: Int(uid),
            isNewWork: false,
            isContested: false,
            isAnchoredToWork: true,
            workTitle: "Work \(uid)",
            author: "Author",
            at: at,
            source: .work
        )
    }
}

#if os(iOS)
@MainActor
struct MailSubscriptionDriverTests {
    private let when = Date(timeIntervalSince1970: 1_762_000_000)
    private let credentials = MailCredentials(
        address: "reader@example.invalid",
        appPassword: "app-password"
    )

    @Test func deduplicatesByUIDAndSavesCursorAfterUpdates() async {
        let vault = MemoryMailCredentialsVault(credentials: credentials)
        let store = MemorySubscriptionUpdateStore()
        let mailbox = FakeMailbox(harvests: [
            harvest(readings: [reading(uid: 1)], lastUID: 1, moreWaiting: true),
            harvest(readings: [reading(uid: 1)], lastUID: 1)
        ])
        let driver = makeDriver(vault: vault, store: store, mailbox: mailbox)

        await driver.refresh()

        #expect(driver.updates.count == 1)
        #expect(driver.updates.first?.uid == 1)
        #expect(store.events.starts(with: [.state, .cursor]))
        let readCount = await mailbox.readCount
        #expect(readCount == 2)
    }

    @Test func capsMoreWaitingBatchesPerRefresh() async {
        let vault = MemoryMailCredentialsVault(credentials: credentials)
        let store = MemorySubscriptionUpdateStore()
        let mailbox = FakeMailbox(harvests: [
            harvest(readings: [reading(uid: 1)], lastUID: 1, moreWaiting: true),
            harvest(readings: [reading(uid: 2)], lastUID: 2, moreWaiting: true),
            harvest(readings: [reading(uid: 3)], lastUID: 3, moreWaiting: true)
        ])
        let driver = makeDriver(vault: vault, store: store, mailbox: mailbox, batchLimit: 2)

        await driver.refresh()

        let readCount = await mailbox.readCount
        #expect(readCount == 2)
        #expect(driver.updates.map(\.uid).sorted() == [1, 2])
        #expect(driver.hasMoreWaiting)
    }

    @Test func closesMailboxWhenReadThrows() async {
        let vault = MemoryMailCredentialsVault(credentials: credentials)
        let store = MemorySubscriptionUpdateStore()
        let mailbox = FakeMailbox(throwsOnRead: true)
        let driver = makeDriver(vault: vault, store: store, mailbox: mailbox)

        await driver.refresh()

        let closeCount = await mailbox.closeCount
        #expect(closeCount == 1)
        #expect(driver.errorMessage != nil)
    }

    @Test func countsEveryRefusalAndNeverShowsSenderOnlyMail() async {
        let vault = MemoryMailCredentialsVault(credentials: credentials)
        let store = MemorySubscriptionUpdateStore()
        let mailbox = FakeMailbox(harvests: [
            harvest(
                readings: [reading(uid: 1), reading(uid: 2, verdict: .senderOnly)],
                lastUID: 2,
                refused: 2,
                otherAO3Mail: 3,
                tooLarge: 4
            )
        ])
        let driver = makeDriver(vault: vault, store: store, mailbox: mailbox)

        await driver.refresh()

        #expect(driver.updates.map(\.uid) == [1])
        #expect(driver.state.counts.refused == 2)
        #expect(driver.state.counts.otherAO3Mail == 3)
        #expect(driver.state.counts.tooLarge == 4)
        #expect(driver.state.counts.swiftRefused == 1)
        #expect(driver.unverifiedCount == 10)
    }

    @Test func changedUIDValidityReplacesRowsFromTheOldGeneration() async {
        let vault = MemoryMailCredentialsVault(credentials: credentials)
        let old = update(uid: 90, workID: 90)
        let store = MemorySubscriptionUpdateStore(
            state: SubscriptionUpdateState(updates: [old], since: when),
            cursor: MailCursor(uidValidity: 7, lastUID: 90)
        )
        let mailbox = FakeMailbox(harvests: [
            harvest(readings: [reading(uid: 1)], uidValidity: 8, lastUID: 1)
        ])
        let driver = makeDriver(vault: vault, store: store, mailbox: mailbox)

        await driver.refresh()

        #expect(driver.updates.map(\.uid) == [1])
        #expect(store.cursor == MailCursor(uidValidity: 8, lastUID: 1))
    }

    @Test func refreshOnAppearIsThrottledForFiveMinutes() async {
        let vault = MemoryMailCredentialsVault(credentials: credentials)
        let now = when.addingTimeInterval(299)
        let store = MemorySubscriptionUpdateStore(
            state: SubscriptionUpdateState(lastRefreshAt: when)
        )
        let mailbox = FakeMailbox(harvests: [harvest()])
        let driver = makeDriver(vault: vault, store: store, mailbox: mailbox, now: { now })

        await driver.refreshIfNeeded()

        let readCount = await mailbox.readCount
        #expect(readCount == 0)
    }

    @Test func failedConnectStoresNoCredentialsOrUpdatesAndCloses() async {
        let vault = MemoryMailCredentialsVault()
        let store = MemorySubscriptionUpdateStore()
        let mailbox = FakeMailbox(throwsOnRead: true)
        let driver = makeDriver(vault: vault, store: store, mailbox: mailbox)

        await #expect(throws: MailSubscriptionDriverError.self) {
            try await driver.connect(address: credentials.address, appPassword: credentials.appPassword)
        }

        #expect(vault.credentials == nil)
        #expect(store.state.updates.isEmpty)
        let closeCount = await mailbox.closeCount
        #expect(closeCount == 1)
    }

    /// The sheet's Cancel lands while the IMAP await is suspended, and that
    /// await still returns; nothing may be saved after it, and the store goes
    /// back to what it held before.
    @Test func cancelledConnectStoresNoCredentialsAndRestoresTheStore() async {
        let vault = MemoryMailCredentialsVault()
        let previous = SubscriptionUpdateState(updates: [update(uid: 1, workID: 1)], since: when)
        let store = MemorySubscriptionUpdateStore(state: previous, cursor: MailCursor(uidValidity: 7, lastUID: 1))
        let mailbox = FakeMailbox(harvests: [harvest(readings: [reading(uid: 2)], lastUID: 2)])
        let driver = makeDriver(vault: vault, store: store, mailbox: mailbox)

        let task = Task {
            try await driver.connect(address: credentials.address, appPassword: credentials.appPassword)
        }
        mailbox.onRead = { task.cancel() }
        await #expect(throws: CancellationError.self) { try await task.value }

        #expect(vault.credentials == nil)
        #expect(!driver.isConnected)
        #expect(store.cursor == MailCursor(uidValidity: 7, lastUID: 1))
        #expect(store.state.updates == previous.updates)
        #expect(driver.updates == previous.updates)
    }

    @Test func recordedDecisionSurvivesANewDriver() throws {
        let vault = MemoryMailCredentialsVault(credentials: credentials)
        let store = MemorySubscriptionUpdateStore()
        let mailbox = FakeMailbox(harvests: [])
        let driver = makeDriver(vault: vault, store: store, mailbox: mailbox)
        try driver.recordDecision(.notForMe, workID: 42)

        let reloaded = makeDriver(vault: vault, store: store, mailbox: mailbox)
        // T-541: a choice records when it was made, on the driver's clock.
        #expect(reloaded.decisions == [SubscriptionDecision(
            workID: 42, action: .notForMe, decidedAt: Date(timeIntervalSince1970: 1_762_000_000)
        )])
    }

    @Test func mailboxGenerationChangeKeepsDecisions() async {
        let vault = MemoryMailCredentialsVault(credentials: credentials)
        let store = MemorySubscriptionUpdateStore(
            state: SubscriptionUpdateState(
                updates: [update(uid: 90, workID: 90)],
                since: when,
                decisions: [SubscriptionDecision(workID: 42, action: .saved)]
            ),
            cursor: MailCursor(uidValidity: 7, lastUID: 90)
        )
        let mailbox = FakeMailbox(harvests: [
            harvest(readings: [reading(uid: 1)], uidValidity: 8, lastUID: 1)
        ])
        let driver = makeDriver(vault: vault, store: store, mailbox: mailbox)

        await driver.refresh()

        #expect(driver.updates.map(\.uid) == [1])
        #expect(driver.decisions == [SubscriptionDecision(workID: 42, action: .saved)])
    }

    @Test func disconnectDeletesCredentialsAndStoredUpdates() throws {
        let vault = MemoryMailCredentialsVault(credentials: credentials)
        let store = MemorySubscriptionUpdateStore(
            state: SubscriptionUpdateState(updates: [update(uid: 1, workID: 1)], since: when),
            cursor: MailCursor(uidValidity: 7, lastUID: 1)
        )
        let mailbox = FakeMailbox(harvests: [])
        let driver = makeDriver(vault: vault, store: store, mailbox: mailbox)

        try driver.disconnect()

        #expect(vault.credentials == nil)
        #expect(store.state == .init())
        #expect(store.cursor == nil)
        #expect(!driver.isConnected)
        #expect(driver.updates.isEmpty)
    }

    /// Codex's fourth T-541 review: a choice merged into the file from another device after the
    /// driver loaded must survive this device's next choice.
    @Test func aChoiceMergedFromAnotherDeviceSurvivesTheNextChoiceHere() throws {
        let store = MemorySubscriptionUpdateStore(state: SubscriptionUpdateState(decisions: [
            SubscriptionDecision(workID: 1, action: .saved, decidedAt: Date(timeIntervalSince1970: 100))
        ]))
        let driver = makeDriver(vault: MemoryMailCredentialsVault(), store: store, mailbox: FakeMailbox(harvests: []))
        // A sync merges another device's later choice into the file behind the driver's back.
        store.state = SubscriptionUpdateState.merged(local: store.state, incoming: SubscriptionUpdateState(decisions: [
            SubscriptionDecision(workID: 2, action: .notForMe, decidedAt: Date(timeIntervalSince1970: 200))
        ]))
        try driver.recordDecision(.saved, workID: 3)
        let actions = Dictionary(uniqueKeysWithValues: store.state.decisions.map { ($0.workID, $0.action) })
        #expect(actions == [1: .saved, 2: .notForMe, 3: .saved])
    }

    @Test func harvestRecordsTrustedNewChapters() async throws {
        let vault = MemoryMailCredentialsVault()
        try vault.save(credentials)
        let store = MemorySubscriptionUpdateStore()
        let mailbox = FakeMailbox(harvests: [
            harvest(readings: [reading(uid: 42, chapter: 4), reading(uid: 43, verdict: .senderOnly, chapter: 5)],
                    lastUID: 43)
        ])
        let driver = makeDriver(vault: vault, store: store, mailbox: mailbox)
        let container = try ModelContainer(
            for: ChapterUpdateEvent.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        driver.insightsModelContainer = container

        await driver.refresh()

        let events = try ModelContext(container).fetch(FetchDescriptor<ChapterUpdateEvent>())
        #expect(events.count == 1)
        let event = try #require(events.first)
        #expect(event.ao3WorkID == 42)
        #expect(event.chapterCount == 4)
        #expect(event.postedDate == nil)
        #expect(try store.loadCursor()?.lastUID == 43)
    }

    @Test func harvestKeepsItsUpdatesAndCursorWhenTheInsightsSaveFails() async throws {
        let vault = MemoryMailCredentialsVault()
        try vault.save(credentials)
        let store = MemorySubscriptionUpdateStore()
        let mailbox = FakeMailbox(harvests: [
            harvest(readings: [reading(uid: 42, chapter: 4)], lastUID: 42, moreWaiting: true),
            harvest(readings: [reading(uid: 43, chapter: 5)], lastUID: 43)
        ])
        let driver = makeDriver(vault: vault, store: store, mailbox: mailbox)
        let container = try ModelContainer(
            for: ChapterUpdateEvent.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        driver.insightsModelContainer = container

        await SaveBestEffortTesting.$budget.withValue(SaveBestEffortTesting.SaveBudget(0)) { await driver.refresh() }

        #expect(driver.errorMessage == nil)
        #expect(Set(try store.loadState().updates.map(\.workID)) == [42, 43])
        #expect(try store.loadCursor()?.lastUID == 43)
        #expect(try ModelContext(container).fetchCount(FetchDescriptor<ChapterUpdateEvent>()) == 0)
    }

    private func makeDriver(
        vault: MemoryMailCredentialsVault,
        store: MemorySubscriptionUpdateStore,
        mailbox: FakeMailbox,
        now: @escaping () -> Date = { Date(timeIntervalSince1970: 1_762_000_000) },
        batchLimit: Int = MailSubscriptionDriver.defaultBatchLimit
    ) -> MailSubscriptionDriver {
        MailSubscriptionDriver(
            credentialsVault: vault,
            store: store,
            connector: { _ in mailbox },
            now: now,
            batchLimit: batchLimit
        )
    }

    private func harvest(
        readings: [Reading] = [],
        uidValidity: UInt32 = 7,
        lastUID: UInt32 = 0,
        refused: UInt64 = 0,
        otherAO3Mail: UInt64 = 0,
        tooLarge: UInt64 = 0,
        moreWaiting: Bool = false
    ) -> Harvest {
        Harvest(
            readings: readings,
            cursor: Cursor(uidValidity: uidValidity, lastUid: lastUID),
            otherAo3Mail: otherAO3Mail,
            refused: refused,
            tooLarge: tooLarge,
            moreWaiting: moreWaiting
        )
    }

    private func reading(uid: UInt32, verdict: Verdict = .trusted, chapter: UInt32 = 1) -> Reading {
        Reading(
            uid: uid,
            event: Ao3Event(
                identity: .work,
                kind: .newChapter(number: chapter),
                at: Int64(when.timeIntervalSince1970) + Int64(uid),
                workId: UInt64(uid),
                chapterId: UInt64(uid),
                workTitle: "Work \(uid)",
                author: "Author",
                via: .work(id: UInt64(uid), name: nil),
                chaptersPosted: chapter,
                chaptersTotal: nil,
                words: nil,
                chapterTitle: nil,
                chapterWords: nil,
                rating: nil,
                warnings: [],
                fandoms: [],
                relationships: [],
                characters: [],
                additionalTags: [],
                series: nil,
                summary: nil,
                extraCreations: 0
            ),
            verdict: verdict
        )
    }

    private func update(uid: UInt32, workID: UInt64) -> SubscriptionUpdate {
        SubscriptionUpdate(
            uid: uid,
            workID: workID,
            chapterID: workID,
            chapterNumber: 1,
            isNewWork: false,
            isContested: false,
            isAnchoredToWork: true,
            workTitle: "Old work",
            author: "Author",
            at: when,
            source: .work
        )
    }
}

private final class FakeMailbox: MailboxProtocol {
    private var harvests: [Harvest]
    private let throwsOnRead: Bool
    private(set) var readCount = 0
    private(set) var closeCount = 0

    init(harvests: [Harvest] = [], throwsOnRead: Bool = false) {
        self.harvests = harvests
        self.throwsOnRead = throwsOnRead
    }

    /// Runs inside the read, as if Cancel arrived during the IMAP await.
    var onRead: (() -> Void)?

    func readNew(cursor: Cursor?, authservId: String?) async throws -> Harvest {
        readCount += 1
        onRead?()
        if throwsOnRead { throw FakeMailboxError.read }
        guard !harvests.isEmpty else { throw FakeMailboxError.read }
        return harvests.removeFirst()
    }

    func close() async throws {
        closeCount += 1
    }
}

private enum FakeMailboxError: Error {
    case read
}
#endif

private final class MemoryMailCredentialsVault: MailCredentialsPersisting {
    var credentials: MailCredentials?

    init(credentials: MailCredentials? = nil) {
        self.credentials = credentials
    }

    func load() throws -> MailCredentials? { credentials }
    func save(_ credentials: MailCredentials) throws { self.credentials = credentials }
    func delete() throws { credentials = nil }
}

private final class MemorySubscriptionUpdateStore: SubscriptionUpdateStoring {
    enum Event: Equatable {
        case state
        case cursor
    }

    var state: SubscriptionUpdateState
    var cursor: MailCursor?
    var events: [Event] = []

    init(
        state: SubscriptionUpdateState = .init(),
        cursor: MailCursor? = nil
    ) {
        self.state = state
        self.cursor = cursor
    }

    func loadState() throws -> SubscriptionUpdateState { state }

    func saveState(_ state: SubscriptionUpdateState) throws {
        events.append(.state)
        self.state = state.capped()
    }

    func loadCursor() throws -> MailCursor? { cursor }

    func saveCursor(_ cursor: MailCursor?) throws {
        events.append(.cursor)
        self.cursor = cursor
    }

    func delete() throws {
        state = .init()
        cursor = nil
    }
}
