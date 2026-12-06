import Foundation
import Testing
@testable import Kudos

/// Wave-3 audit, browse-workdetail-comments: Jump Back In's ranking (1g.6, 1g.7),
/// the comment budget (1ba.2), the fandom list tally (1al.3) and Work Details'
/// figures (1a.5).
@MainActor
struct BrowseAndWorkDetailRulesTests {
    // MARK: Jump Back In

    /// Ranked by when you last read, across categories — not by date added, and
    /// not in category order.
    @Test func jumpBackInIsMostRecentlyReadFirst() {
        let early = Date(timeIntervalSince1970: 1_000)
        let late = Date(timeIntervalSince1970: 9_000)
        // Added later, read earlier, in category A.
        let addedLate = snapshot(["Fandom A"], added: late, read: early)
        // Added earlier, read later, in category B.
        let readLate = snapshot(["Fandom B"], added: early, read: late)
        // Read again: its fandom must not appear twice.
        let again = snapshot(["Fandom B"], added: early, read: early)

        let picks = MediaBrowserView.jumpBackInFandoms(
            works: [addedLate, readLate, again],
            categoryFor: { ["fandom a": "A", "fandom b": "B"][$0] },
            workCountFor: { _ in nil },
            limit: 3
        )
        #expect(picks.map(\.fandom) == ["Fandom B", "Fandom A"])
        #expect(picks.map(\.categoryID) == ["B", "A"])
    }

    @Test func jumpBackInSkipsUnreadAndUncategorisedAndStopsAtTheLimit() {
        let unread = MediaBrowserView.LibraryWorkSnapshot(
            fandomsLower: ["fandom a"], fandomsDisplay: ["Fandom A"],
            hasBeenRead: false, dateAdded: Date(timeIntervalSince1970: 5_000), lastReadDate: nil
        )
        let read = snapshot(["Unknown", "Fandom B", "Fandom C"], added: .distantPast, read: nil)
        let picks = MediaBrowserView.jumpBackInFandoms(
            works: [unread, read],
            categoryFor: { ["fandom a": "A", "fandom b": "B", "fandom c": "C"][$0] },
            workCountFor: { _ in nil },
            limit: 1
        )
        #expect(picks.map(\.fandom) == ["Fandom B"])
    }

    /// The count comes from the category's whole list, so a fandom outside the
    /// twelve cluster chips still has one (1g.7).
    @Test func jumpBackInCarriesTheWorkCount() {
        let picks = MediaBrowserView.jumpBackInFandoms(
            works: [snapshot(["Small Fandom"], added: .distantPast, read: .now)],
            categoryFor: { _ in "A" },
            workCountFor: { ["small fandom": 42][$0] },
            limit: 3
        )
        #expect(picks.first?.workCount == 42)
    }

    /// Owner, 2026-10-01: the most recently visited fandom leads, whether you
    /// visited it from Browse or read in it; a visit to a fandom you read keeps
    /// the library's spelling; a fandom you only visited still gets a card.
    @Test func jumpBackInRanksVisitsWithReads() {
        let read = snapshot(["Fandom A", "Fandom B"], added: .distantPast, read: Date(timeIntervalSince1970: 5_000))
        let picks = MediaBrowserView.jumpBackInFandoms(
            works: [read],
            visits: [
                .init(fandom: "fandom b", at: Date(timeIntervalSince1970: 9_000)),
                .init(fandom: "Fandom C", at: Date(timeIntervalSince1970: 7_000)),
                .init(fandom: "Fandom A", at: Date(timeIntervalSince1970: 1_000))
            ],
            categoryFor: { _ in "X" },
            workCountFor: { _ in nil },
            limit: 10
        )
        #expect(picks.map(\.fandom) == ["Fandom B", "Fandom C", "Fandom A"])
    }

    @Test func jumpBackInCarriesFavoriteAndVisitTime() {
        let visitDate = Date(timeIntervalSince1970: 8_000)
        let work = MediaBrowserView.LibraryWorkSnapshot(
            fandomsLower: ["fav fandom"],
            fandomsDisplay: ["Fav Fandom"],
            hasBeenRead: true,
            dateAdded: .distantPast,
            lastReadDate: Date(timeIntervalSince1970: 5_000),
            isOnDevice: true,
            isFavorite: true
        )
        let picks = MediaBrowserView.jumpBackInFandoms(
            works: [work],
            visits: [.init(fandom: "Fav Fandom", at: visitDate)],
            categoryFor: { _ in "Cat" },
            workCountFor: { _ in 50 },
            limit: 3
        )
        #expect(picks.count == 1)
        #expect(picks.first?.fandom == "Fav Fandom")
        #expect(picks.first?.isFavorite == true)
        #expect(picks.first?.lastVisitedAt == visitDate)
        #expect(picks.first?.workCount == 50)
    }

    /// T-630: in Blur mode, covered works (Explicit, Not Rated, and AO3-backed
    /// blank ratings) contribute nothing to Jump Back In, favourites, or download
    /// counts; revealing restores them, relocking drops them, and General / local
    /// unrated works are unaffected.
    /// Revert lines: `gate.worksExposingMetadata(in: works, enabled: hideMature)`
    /// in `MediaBrowserView.librarySnapshots` and `FandomListView.libraryIndex`.
    @Test func browseBlurExcludesCoveredWorkFromJumpBackInFavouritesAndCounts() {
        let key = "requireBiometricToReveal"
        let previousBiometric = UserDefaults.standard.object(forKey: key)
        UserDefaults.standard.set(false, forKey: key)
        defer { UserDefaults.standard.set(previousBiometric, forKey: key) }

        let gate = PrivacyGate()
        let explicit = browseWork(
            title: "Explicit Read",
            fandom: "Explicit Fandom",
            rating: "Explicit",
            ao3WorkID: 1001,
            readAt: Date(timeIntervalSince1970: 9_000)
        )
        let undetermined = browseWork(
            title: "Sparse AO3 Read",
            fandom: "Undetermined Fandom",
            rating: "   ",
            ao3WorkID: 1002,
            readAt: Date(timeIntervalSince1970: 8_000)
        )
        let notRated = browseWork(
            title: "Not Rated Read",
            fandom: "Not Rated Fandom",
            rating: "Not Rated",
            ao3WorkID: 1003,
            readAt: Date(timeIntervalSince1970: 7_000)
        )
        let general = browseWork(
            title: "General Read",
            fandom: "General Fandom",
            rating: "General Audiences",
            ao3WorkID: 1004,
            readAt: Date(timeIntervalSince1970: 6_000)
        )
        let localUnrated = browseWork(
            title: "Imported Local EPUB",
            fandom: "Local Unrated Fandom",
            rating: "",
            ao3WorkID: nil,
            readAt: Date(timeIntervalSince1970: 5_000)
        )
        let all = [explicit, undetermined, notRated, general, localUnrated]

        func picks(hideMature: Bool) -> [MediaBrowserView.JumpBackInPick] {
            let snapshots = MediaBrowserView.librarySnapshots(from: all, gate: gate, hideMature: hideMature)
            return MediaBrowserView.jumpBackInFandoms(
                works: snapshots,
                categoryFor: { _ in "TV Shows" },
                workCountFor: { _ in 100 },
                limit: 10
            )
        }

        // Covered in Blur: Explicit, undetermined AO3 rating, and Not Rated are excluded.
        let coveredPicks = picks(hideMature: true)
        #expect(coveredPicks.map(\.fandom) == ["General Fandom", "Local Unrated Fandom"])
        let coveredIndex = FandomListView.libraryIndex(for: all, gate: gate, hideMature: true)
        #expect(coveredIndex.isFavourited("General Fandom"))
        #expect(coveredIndex.entry(for: "General Fandom").downloadedWorkCount == 1)
        #expect(coveredIndex.isFavourited("Local Unrated Fandom"))
        #expect(coveredIndex.entry(for: "Local Unrated Fandom").downloadedWorkCount == 1)
        for hidden in ["Explicit Fandom", "Undetermined Fandom", "Not Rated Fandom"] {
            #expect(!coveredIndex.isFavourited(hidden))
            #expect(coveredIndex.entry(for: hidden).downloadedWorkCount == 0)
        }

        // Revealed Explicit work is restored; still-covered works stay excluded.
        gate.reveal(explicit)
        let revealedPicks = picks(hideMature: true)
        #expect(revealedPicks.map(\.fandom) == ["Explicit Fandom", "General Fandom", "Local Unrated Fandom"])
        #expect(revealedPicks.first?.isFavorite == true)
        let revealedIndex = FandomListView.libraryIndex(for: all, gate: gate, hideMature: true)
        #expect(revealedIndex.isFavourited("Explicit Fandom"))
        #expect(revealedIndex.entry(for: "Explicit Fandom").downloadedWorkCount == 1)
        #expect(!revealedIndex.isFavourited("Undetermined Fandom"))
        #expect(revealedIndex.entry(for: "Undetermined Fandom").downloadedWorkCount == 0)

        // Relock drops the Explicit work again while General stays intact.
        gate.clearReveals()
        #expect(picks(hideMature: true).map(\.fandom) == ["General Fandom", "Local Unrated Fandom"])
        let relockedIndex = FandomListView.libraryIndex(for: all, gate: gate, hideMature: true)
        #expect(!relockedIndex.isFavourited("Explicit Fandom"))
        #expect(relockedIndex.entry(for: "Explicit Fandom").downloadedWorkCount == 0)
        #expect(relockedIndex.isFavourited("General Fandom"))
        #expect(relockedIndex.entry(for: "General Fandom").downloadedWorkCount == 1)

        // Privacy off: every work contributes.
        #expect(picks(hideMature: false).count == all.count)
        let openIndex = FandomListView.libraryIndex(for: all, gate: gate, hideMature: false)
        #expect(openIndex.isFavourited("Explicit Fandom"))
        #expect(openIndex.isFavourited("Undetermined Fandom"))
        #expect(openIndex.entry(for: "Explicit Fandom").downloadedWorkCount == 1)
    }

    /// T-630: Hide mode behavior stays unchanged for known-adult and General works,
    /// while undetermined AO3 ratings also fail closed.
    @Test func browseHideModeKeepsGeneralAndExcludesCoveredWorks() {
        let gate = PrivacyGate()
        let explicit = browseWork(
            title: "Explicit Hide",
            fandom: "Explicit Fandom",
            rating: "Explicit",
            ao3WorkID: 2001,
            readAt: Date(timeIntervalSince1970: 9_000)
        )
        let general = browseWork(
            title: "General Hide",
            fandom: "General Fandom",
            rating: "General Audiences",
            ao3WorkID: 2002,
            readAt: Date(timeIntervalSince1970: 6_000)
        )
        #expect(gate.isHidden(explicit, enabled: true, mode: .hide))
        #expect(!gate.isHidden(general, enabled: true, mode: .hide))

        let snapshots = MediaBrowserView.librarySnapshots(from: [explicit, general], gate: gate, hideMature: true)
        let picks = MediaBrowserView.jumpBackInFandoms(
            works: snapshots,
            categoryFor: { _ in "TV Shows" },
            workCountFor: { _ in 50 },
            limit: 10
        )
        #expect(picks.map(\.fandom) == ["General Fandom"])
        let index = FandomListView.libraryIndex(for: [explicit, general], gate: gate, hideMature: true)
        #expect(!index.isFavourited("Explicit Fandom"))
        #expect(index.entry(for: "Explicit Fandom").downloadedWorkCount == 0)
        #expect(index.isFavourited("General Fandom"))
        #expect(index.entry(for: "General Fandom").downloadedWorkCount == 1)
    }

    // MARK: Comment budget

    /// AO3 counts code points (Ruby `String#length`), not graphemes.
    @Test func commentBudgetCountsCodePoints() {
        let family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}" // one Character, five scalars
        #expect(family.count == 1)
        #expect(CommentComposerSheet.remainingCharacters(for: "a" + family) == 10_000 - 6)
        #expect(CommentComposerSheet.remainingCharacters(for: String(repeating: "x", count: 10_000)) == 0)
        #expect(CommentComposerSheet.remainingCharacters(for: "") == 10_000)
    }

    // MARK: Work Details figures

    #if os(iOS)
    @Test func wideDetailGroupsKeepEveryBlockOnceAndInOrder() {
        let leading = WorkDetailPresentation.leadingBlocks
        let trailing = WorkDetailPresentation.trailingBlocks
        #expect(leading == [.identity, .status, .stats])
        #expect(trailing == [.summary, .tags, .series, .myCopy, .comments])
        let all = leading + trailing
        #expect(Set(all).count == all.count)
        #expect(Set(all) == Set(WorkDetailPresentation.singleColumnBlocks))
    }

    @Test func narrowDetailKeepsTheExistingContinuousPageOrder() {
        #expect(WorkDetailPresentation.singleColumnBlocks == [
            .identity, .status, .stats, .summary, .tags, .series, .myCopy, .comments
        ])
    }
    #endif

    @Test func workDetailPrefersTheFresherRemoteFigure() {
        #expect(WorkDetailFigures.preferred(local: 412, remote: 500) == 500)
        #expect(WorkDetailFigures.preferred(local: 412, remote: nil) == 412)
        #expect(WorkDetailFigures.preferred(local: 0, remote: nil) == nil)
        #expect(WorkDetailFigures.preferred(local: nil, remote: nil) == nil)
        // A printed zero from AO3 is a fact, not an absence.
        #expect(WorkDetailFigures.preferred(local: 0, remote: 0) == 0)
    }

    // MARK: Helpers

    private func snapshot(_ fandoms: [String], added: Date, read: Date?) -> MediaBrowserView.LibraryWorkSnapshot {
        MediaBrowserView.LibraryWorkSnapshot(
            fandomsLower: fandoms.map { $0.lowercased() },
            fandomsDisplay: fandoms,
            hasBeenRead: true,
            dateAdded: added,
            lastReadDate: read
        )
    }

    private func browseWork(
        title: String,
        fandom: String,
        rating: String,
        ao3WorkID: Int?,
        readAt: Date
    ) -> SavedWork {
        let work = SavedWork(title: title, author: "Test Author")
        work.rating = rating
        work.ao3WorkID = ao3WorkID
        work.workFandoms = [fandom]
        work.isFavorite = true
        work.isSaved = true
        work.hasEPUB = true
        work.isFinished = true
        work.lastReadDate = readAt
        return work
    }
}
