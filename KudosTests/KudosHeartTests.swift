import Foundation
@testable import Kudos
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

    private func signedInAuth() async -> AO3AuthService {
        let auth = AO3AuthService(
            vault: MemoryAO3SessionVault(),
            validator: InboxTestSessionValidator(),
            loginPerformer: DynamicInboxTestLoginPerformer(),
            cookieManager: MockAO3CookieManager(),
            removalTracker: MemoryAO3SessionRemovalTracker()
        )
        await auth.login(username: "alice", password: "pw")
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
        var saves = 0, workDetailSaves = 0
        func card() -> WorkDetailStatsCard {
            WorkDetailKudosStatsCard(
                workID: 42, kudos: 10, actions: workDetail, onKudosSuccess: { workDetailSaves += 1 }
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
        #expect(workDetailSaves == 0)
        write.answer(.success("Kudos left."))
        await workDetail.waitForCurrentTask()
        #expect(write.sent == 2)
        #expect(model.kudosPhase(workID: 42, auth: auth, saved: false) == .given)
        #expect(workDetailSaves == 1)
        #expect(saves == 0)
    }

    /// The saved copy said 100; AO3's own page says 21.
    @Test(arguments: [false, true]) func aNewerCountReplacesAStaleOne(beforeTheAnswer: Bool) async {
        let auth = await signedInAuth()
        let write = HeldWrite(), ledger = KudosLedger()
        let model = model(write, ledger)
        ledger.noteShownCount(100, workID: 42)
        model.giveKudos(workID: 42, auth: auth)
        await write.waitUntilSent()
        if beforeTheAnswer { ledger.noteRefreshedCount(20, workID: 42) }
        write.answer(.success("Kudos left."))
        await model.waitForCurrentTask()
        #expect(ledger.count(fetched: beforeTheAnswer ? 20 : 100, workID: 42) == (beforeTheAnswer ? 21 : 101))
        ledger.noteRefreshedCount(21, workID: 42)
        #expect(ledger.count(fetched: 21, workID: 42) == 21)
        #expect(model.kudosPhase(workID: 42, auth: auth, saved: false) == .given)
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
