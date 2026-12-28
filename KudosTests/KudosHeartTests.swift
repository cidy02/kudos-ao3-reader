import Foundation
@testable import Kudos
import SwiftData
import Testing

/// The kudos heart's states, through the model every kudos button calls. The write itself is
/// stubbed: nothing here reaches AO3.
@MainActor
struct KudosHeartTests {
    /// Holds a stubbed write open until the test answers it.
    @MainActor
    private final class HeldWrite {
        private(set) var sent = 0
        private var answers: [CheckedContinuation<String, Error>] = []

        func send() async throws -> String {
            sent += 1
            return try await withCheckedThrowingContinuation { answers.append($0) }
        }

        func waitUntilSent(_ count: Int = 1) async {
            for _ in 0 ..< 1_000 where sent < count { await Task.yield() }
        }

        func answer(_ result: Result<String, Error>) {
            guard !answers.isEmpty else { return }
            answers.removeFirst().resume(with: result)
        }
    }

    private func signedInAuth(as username: String = "alice") async -> AO3AuthService {
        let auth = AO3AuthService(
            vault: MemoryAO3SessionVault(),
            validator: InboxTestSessionValidator(),
            loginPerformer: DynamicInboxTestLoginPerformer(),
            cookieManager: MockAO3CookieManager(),
            removalTracker: MemoryAO3SessionRemovalTracker()
        )
        await auth.login(username: username, password: "pw")
        return auth
    }

    private func model(_ write: HeldWrite, _ ledger: KudosLedger) -> AO3WorkActionsModel {
        AO3WorkActionsModel(kudosHandler: { _, _ in try await write.send() }, kudosLedger: ledger)
    }

    @Test func theHeartFillsAtOnceButNothingIsSavedUntilAO3Confirms() async {
        let auth = await signedInAuth()
        let write = HeldWrite(), ledger = KudosLedger()
        let workDetail = model(write, ledger), reader = model(write, ledger)
        ledger.noteShownCount(10, workID: 42)
        var saves = 0

        workDetail.giveKudos(workID: 42, auth: auth) { saves += 1 }
        #expect(workDetail.kudosPhase(workID: 42, auth: auth, saved: false) == .pending)
        #expect(workDetail.kudosTaps == 1)
        #expect(workDetail.writeSuccesses == 0)
        await write.waitUntilSent()
        #expect(saves == 0)
        #expect(ledger.count(fetched: 10, workID: 42) == 10)

        // A second tap sends nothing, from this screen or from the reader opened over it.
        workDetail.giveKudos(workID: 42, auth: auth) { saves += 1 }
        reader.giveKudos(workID: 42, auth: auth) { saves += 1 }
        #expect(reader.kudosPhase(workID: 42, auth: auth, saved: false) == .pending)
        #expect(workDetail.kudosTaps == 1)
        #expect(reader.kudosTaps == 0)

        write.answer(.success("Kudos left."))
        await workDetail.waitForCurrentTask()
        #expect(write.sent == 1)
        #expect(saves == 1)
        #expect(workDetail.writeSuccesses == 1)
        #expect(reader.kudosPhase(workID: 42, auth: auth, saved: false) == .given)
        #expect(ledger.count(fetched: 10, workID: 42) == 11)
    }

    /// The kudos fails in the reader; the Work Detail under it, with its own model, says why and
    /// sends the retry.
    @Test func aFailureInTheReaderCanBeRetriedFromWorkDetail() async throws {
        let auth = await signedInAuth()
        let write = HeldWrite(), ledger = KudosLedger()
        let model = model(write, ledger), workDetail = self.model(write, ledger)
        var saves = 0
        func card() -> WorkDetailStatsCard {
            WorkDetailKudosStatsCard(
                workID: 42, kudos: 10, actions: workDetail, savedWork: { nil }
            ) { kudos, phase in
                WorkDetailStats.cells(
                    words: 1, chapters: "1/1", kudos: kudos, kudosGiven: false, kudosPhase: phase, hits: 1,
                    comments: 1, bookmarks: 1, published: "", updated: "", language: ""
                )
            }.card(workID: 42, auth: auth)
        }
        #expect(card().kudosFailure == nil)

        model.giveKudos(workID: 42, auth: auth) { saves += 1 }
        await write.waitUntilSent()
        write.answer(.failure(AO3WriteError.rejected("AO3 is busy.")))
        await model.waitForCurrentTask()
        let failed = model.kudosPhase(workID: 42, auth: auth, saved: false)
        #expect(!failed.isFilled)
        #expect(failed.failureMessage?.isEmpty == false)
        #expect(model.kudosEnabled(failed))
        #expect(model.banner == nil)
        #expect(model.writeFailures == 0)
        #expect(saves == 0)

        #expect(card().kudosFailure == failed.failureMessage)
        let retry = try #require(card().onRetryKudos)
        retry()
        retry()
        #expect(model.kudosPhase(workID: 42, auth: auth, saved: false) == .pending)
        #expect(card().kudosFailure == nil)
        await write.waitUntilSent(2)
        write.answer(.success("Kudos left."))
        await workDetail.waitForCurrentTask()
        #expect(write.sent == 2)
        #expect(model.kudosPhase(workID: 42, auth: auth, saved: false) == .given)
        #expect(saves == 0)
    }

    /// The reader's fan and menus close on the tap: with no place for the reason, a failure is
    /// said in the host's alert. The heart still says so where one shows it.
    @Test func aFailureWithNoPlaceOnScreenIsSaidInTheAlert() async {
        let auth = await signedInAuth()
        let write = HeldWrite()
        let model = model(write, KudosLedger())
        // The end card is up at the tap and gone when AO3 answers: only then does it matter.
        var showsReason = true
        model.giveKudos(workID: 42, auth: auth, failureShowsInPlace: { showsReason })
        await write.waitUntilSent()
        showsReason = false
        write.answer(.failure(AO3WriteError.rejected("AO3 is busy.")))
        await model.waitForCurrentTask()
        let reason = model.kudosPhase(workID: 42, auth: auth, saved: false).failureMessage
        #expect(reason?.isEmpty == false)
        #expect(model.banner == reason.map { "Kudos not sent. " + $0 })
        #expect(model.writeFailures == 1)
    }

    /// Two windows, each with an auth service of its own at the same generation. The same account
    /// sees one heart in both; another account sees its own, and no answer meant for the first.
    @Test func eachAccountsHeartIsItsOwnAcrossWindows() async {
        let alice = await signedInAuth(), aliceToo = await signedInAuth(), bob = await signedInAuth(as: "bob")
        #expect(alice.sessionGeneration == bob.sessionGeneration)
        let aliceWrite = HeldWrite(), bobWrite = HeldWrite(), ledger = KudosLedger()
        let aliceModel = model(aliceWrite, ledger), bobModel = model(bobWrite, ledger)
        func phase(_ auth: AO3AuthService) -> KudosPhase {
            aliceModel.kudosPhase(workID: 42, auth: auth, saved: false)
        }

        aliceModel.giveKudos(workID: 42, auth: alice)
        #expect(phase(alice) == .pending)
        #expect(phase(aliceToo) == .pending)
        #expect(phase(bob) == .notGiven)
        await aliceWrite.waitUntilSent()

        bobModel.giveKudos(workID: 42, auth: bob)
        await bobWrite.waitUntilSent()
        aliceWrite.answer(.success("Kudos left."))
        await aliceModel.waitForCurrentTask()
        #expect(phase(bob) == .pending)
        bobWrite.answer(.failure(AO3WriteError.rejected("AO3 is busy.")))
        await bobModel.waitForCurrentTask()
        #expect(phase(bob).failureMessage != nil)
        #expect(phase(aliceToo) == .notGiven)
    }

    /// The reader opened straight from the library: no screen has shown the count yet, so the
    /// library's own is what one is added to.
    @Test func aKudosGivenBeforeAnyCountWasShownStillAddsOne() async {
        let auth = await signedInAuth()
        let write = HeldWrite(), ledger = KudosLedger()
        let model = model(write, ledger)
        model.giveKudos(workID: 42, auth: auth, savedCount: 20)
        await write.waitUntilSent()
        write.answer(.success("Kudos left."))
        await model.waitForCurrentTask()
        #expect(ledger.count(fetched: 20, workID: 42) == 21)
        #expect(ledger.count(fetched: 21, workID: 42) == 21)
    }

    /// A failed kudos stops saying so after a while, but its timer never ends the retry that
    /// replaced it: the retry fails before the first deadline, so only the entry's id tells them apart.
    @Test func aFailureClearsItselfButNotTheRetryAfterIt() async {
        let lifetime = Duration.milliseconds(400), clock = ContinuousClock()
        let auth = await signedInAuth()
        let write = HeldWrite(), ledger = KudosLedger(failureLifetime: lifetime)
        let model = model(write, ledger)
        func phase() -> KudosPhase { model.kudosPhase(workID: 42, auth: auth, saved: false) }
        func fail(_ count: Int) async {
            await write.waitUntilSent(count)
            write.answer(.failure(AO3WriteError.rejected("AO3 is busy.")))
            await model.waitForCurrentTask()
        }

        model.giveKudos(workID: 42, auth: auth)
        await fail(1)
        // The first timer started by now (give or take a turn of the main actor).
        let firstDue = clock.now + lifetime
        #expect(phase().failureMessage != nil)
        model.giveKudos(workID: 42, auth: auth)
        #expect(phase() == .pending)
        try? await Task.sleep(for: .milliseconds(250))
        // The second timer starts only after this.
        let secondDue = clock.now + lifetime
        await fail(2)
        #expect(phase().failureMessage != nil)

        try? await Task.sleep(until: firstDue + .milliseconds(100), clock: clock)
        // A slow run that overslept past the second deadline can't tell; it skips this check.
        if clock.now < secondDue {
            #expect(phase().failureMessage != nil)
        }
        for _ in 0 ..< 300 where phase() != .notGiven { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(phase() == .notGiven)
    }

    private func savedWork(id: Int) throws -> (work: SavedWork, container: ModelContainer) {
        let schema = Schema([SavedWork.self, Tag.self, WorkCollection.self, ChapterUpdateEvent.self])
        let container = try ModelContainer(
            for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]
        )
        let work = SavedWork(title: "Work", author: "Author", sourceURL: "https://archiveofourown.org/works/\(id)")
        container.mainContext.insert(work)
        try container.mainContext.save()
        return (work, container)
    }

    /// The real refresh with a stubbed page. The page's number stands as it is: the same number
    /// after the confirmation, one that already holds the pending kudos, or a lower one.
    @Test(arguments: [(id: 990_001, pending: false, shown: 20, page: 20),
                      (id: 990_002, pending: true, shown: 20, page: 21),
                      (id: 990_003, pending: false, shown: 100, page: 21)])
    func aRefreshEndsThePlusOne(id: Int, pending: Bool, shown: Int, page: Int) async throws {
        let auth = await signedInAuth()
        let write = HeldWrite(), ledger = KudosLedger.shared
        let model = model(write, ledger)
        let (work, container) = try savedWork(id: id)
        func refresh() async throws {
            _ = try await WorkMetadataRefresh.refresh(work, in: container.mainContext, auth: auth) { id, _, _ in
                AO3WorkMetadata(id: id, title: "Work", kudos: page)
            }
        }
        ledger.noteShownCount(shown, workID: id)
        model.giveKudos(workID: id, auth: auth)
        await write.waitUntilSent()
        if pending { try await refresh() }
        write.answer(.success("Kudos left."))
        await model.waitForCurrentTask()
        if !pending {
            #expect(ledger.count(fetched: shown, workID: id) == shown + 1)
            try await refresh()
        }
        #expect(work.kudos == page)
        #expect(ledger.count(fetched: work.kudos, workID: id) == page)
        // Another open Work Detail of the same work, still on its listing's count.
        #expect(ledger.count(fetched: page - 1, workID: id) == page)
        #expect(model.kudosPhase(workID: id, auth: auth, saved: false) == .given)
    }

    /// Work Detail's own retry, down to the stored record.
    @Test func aRetryFromWorkDetailIsSavedOnlyOnceConfirmed() async throws {
        let auth = await signedInAuth()
        let write = HeldWrite(), ledger = KudosLedger()
        let model = model(write, ledger)
        let (work, container) = try savedWork(id: 42)
        func stored() throws -> Bool? {
            try ModelContext(container).fetch(FetchDescriptor<SavedWork>()).first?.hasGivenKudos
        }
        let card = WorkDetailKudosStatsCard(workID: 42, kudos: 10, actions: model, savedWork: { work }) { _, _ in [] }
        let retry = try #require(card.card(workID: 42, auth: auth).onRetryKudos)

        retry()
        await write.waitUntilSent()
        write.answer(.failure(AO3WriteError.rejected("AO3 is busy.")))
        await model.waitForCurrentTask()
        #expect(!work.hasGivenKudos)
        #expect(try stored() == false)

        retry()
        await write.waitUntilSent(2)
        #expect(!work.hasGivenKudos)
        write.answer(.success("Kudos left."))
        await model.waitForCurrentTask()
        #expect(work.hasGivenKudos)
        #expect(try stored() == true)
    }

    @Test func signingOutWhilePendingDropsTheHeartAndSavesNothing() async {
        let auth = await signedInAuth()
        let write = HeldWrite()
        let model = model(write, KudosLedger())
        var saves = 0

        model.giveKudos(workID: 42, auth: auth) { saves += 1 }
        await write.waitUntilSent()
        await auth.logout()
        #expect(model.kudosPhase(workID: 42, auth: auth, saved: false) == .notGiven)
        await auth.login(username: "bob", password: "pw")
        write.answer(.success("Kudos left."))
        await model.waitForCurrentTask()
        #expect(model.kudosPhase(workID: 42, auth: auth, saved: false) == .notGiven)
        #expect(saves == 0)
        #expect(model.writeSuccesses == 0)
        #expect(!model.isWorking)
    }

    @Test func signedOutSaysSoInsteadOfFillingTheHeart() async {
        let auth = await signedInAuth()
        await auth.logout()
        let write = HeldWrite()
        let model = model(write, KudosLedger())
        model.giveKudos(workID: 42, auth: auth)
        #expect(model.kudosPhase(workID: 42, auth: auth, saved: false) == .notGiven)
        #expect(model.kudosTaps == 0)
        #expect(model.banner != nil)
        #expect(write.sent == 0)
    }

    @Test func onlyAO3sAnswerBlooms() {
        #expect(KudosHeart.blooms(from: .pending, to: .given))
        #expect(!KudosHeart.blooms(from: .notGiven, to: .pending))
        #expect(!KudosHeart.blooms(from: .notGiven, to: .given))
        #expect(!KudosHeart.blooms(from: .pending, to: .failed("No")))
    }

    @Test func theStatsCardShowsAPendingHeartWithoutCallingItGiven() {
        func kudosCell(_ phase: KudosPhase, saved: Bool = false) -> WorkDetailStats.Cell {
            WorkDetailStats.cells(
                words: 1, chapters: "1/1", kudos: 10, kudosGiven: saved, kudosPhase: phase, hits: 1,
                comments: 1, bookmarks: 1, published: "", updated: "", language: ""
            )[2]
        }
        #expect(kudosCell(.pending).showsGivenHeart)
        #expect(!kudosCell(.pending).accessibilityText.contains("given"))
        #expect(kudosCell(.given).accessibilityText.hasSuffix("given by you"))
        #expect(!kudosCell(.failed("No")).showsGivenHeart)
        #expect(kudosCell(.failed("No"), saved: true).heart == .given)
        #expect(kudosCell(.notGiven).heart == nil)
    }
}
