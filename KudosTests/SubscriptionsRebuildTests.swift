import Foundation
import SwiftUI
import Testing
@testable import Kudos

/// T-597: Subscriptions rebuilt to the Subs boards. What each row says has to be
/// true: where the reader is, what is new, and colours that stay legible.
@MainActor
struct SubscriptionsRebuildTests {
    private let now = Date(timeIntervalSince1970: 1_790_000_000)

    private func facts(
        read: Double?, known: Int = 0, started: Bool = true, finished: Bool = false
    ) -> SubscriptionLibraryFacts {
        SubscriptionLibraryFacts(hasStarted: started, isFinished: finished, readFraction: read, knownChapters: known)
    }

    private func update(_ source: SubscriptionUpdate.Source, _ id: UInt64 = 1) -> SubscriptionUpdate {
        SubscriptionUpdate(
            uid: UInt32(id), workID: id, chapterID: nil, chapterNumber: 3, isNewWork: false,
            isContested: false, isAnchoredToWork: true, workTitle: "Paper Boats", author: "wrenfield",
            at: now, source: source
        )
    }

    // MARK: - The gutter and the line

    /// Reviews 1–4: the rows say only what is recorded.
    @Test func gutterClaimsOnlyWhatIsRecorded() {
        #expect(facts(read: 0.74).gutter(posted: 20) == "74%")
        // Started, but only an older chapter-level position survives.
        #expect(facts(read: nil).gutter(posted: 20) == "—")
        #expect(facts(read: 0, started: false).gutter(posted: 11) == "0/11")
        #expect(facts(read: 0, started: false).gutter(posted: nil) == "—")
        #expect(facts(read: 1, finished: true).gutter(posted: 8) == "✓")
        #expect(facts(read: 0.4).railProgress == 0.4)
        #expect(facts(read: nil).railProgress == 0)
    }

    @Test func theReadingLineClaimsOnlyWhatTheCopyKnows() {
        #expect(WaitingRowBoardCopy.readingLine(library: nil, posted: 20) == nil)
        #expect(WaitingRowBoardCopy.readingLine(library: facts(read: 0, started: false), posted: 11)
            == "Not started · 11 posted")
        // New chapters as Home counts them: AO3's count past the one already shown.
        #expect(WaitingRowBoardCopy.readingLine(library: facts(read: 0.8, known: 16), posted: 20) == "4 new chapters")
        #expect(WaitingRowBoardCopy.readingLine(library: facts(read: 0.8, known: 19), posted: 20) == "1 new chapter")
        #expect(WaitingRowBoardCopy.readingLine(library: facts(read: 0.1, known: 20), posted: 20) == nil)
        // Never baselined, or no AO3 count: nothing to say.
        #expect(WaitingRowBoardCopy.readingLine(library: facts(read: 0.5), posted: 9) == nil)
        #expect(WaitingRowBoardCopy.readingLine(library: facts(read: 0.5, known: 3), posted: nil) == nil)
    }

    @Test func spokenChaptersSayNothingAboutTheReaderWithoutACopy() {
        #expect(SubscriptionLibraryFacts.spokenChapters(library: nil, posted: 16) == "16 chapters posted")
        #expect(SubscriptionLibraryFacts.spokenChapters(library: nil, posted: nil) == "Chapters not known")
        #expect(SubscriptionLibraryFacts.spokenChapters(library: facts(read: 0, started: false), posted: 3)
            == "Not started, 3 chapters posted")
        #expect(SubscriptionLibraryFacts.spokenChapters(library: facts(read: 0.58), posted: 20)
            == "58% read, 20 chapters posted")
        #expect(SubscriptionLibraryFacts.spokenChapters(library: facts(read: nil), posted: nil) == "Started")
        #expect(SubscriptionLibraryFacts.spokenChapters(library: facts(read: 1, finished: true), posted: 8)
            == "Finished, 8 chapters posted")
    }

    /// Review 3: a check reads only a count; the new chapter need not be the last.
    @Test func aCheckedWorksMarkerNeverNamesAChapter() {
        let copy = facts(read: 1, known: 3)
        #expect(WaitingRowBoardCopy.scanBadge(posted: 4, library: copy) == "+1 · 4 posted")
        #expect(WaitingRowBoardCopy.scanBadge(posted: 16, library: nil) == "16 posted")
        #expect(WaitingRowBoardCopy.scanBadge(posted: 3, library: copy) == "3 posted")
    }

    /// Review: Hide judges a row by the saved copy's rating when it shows the copy's symbols.
    @Test func privacyUsesTheSavedCopysRating() {
        var copy = facts(read: 0.1)
        copy.rating = "Explicit"
        let mail = SubscriptionUpdate(
            uid: 9, workID: 9, chapterID: nil, chapterNumber: nil, isNewWork: true, isContested: false,
            isAnchoredToWork: true, workTitle: "T", author: "a", at: now, source: .work, rating: "General Audiences"
        )
        #expect(WaitingRow.privacyRating(mail, library: copy) == "Explicit")
        #expect(WaitingRow.privacyRating(mail, library: nil) == "General Audiences")
        // Review 2: the other way round too — an Explicit mail beats a General copy.
        let explicitMail = SubscriptionUpdate(
            uid: 10, workID: 9, chapterID: nil, chapterNumber: nil, isNewWork: true, isContested: false,
            isAnchoredToWork: true, workTitle: "T", author: "a", at: now, source: .work, rating: "Explicit"
        )
        var general = copy
        general.rating = "General Audiences"
        #expect(WaitingRow.privacyRating(explicitMail, library: general) == "Explicit")
        general.rating = ""
        #expect(WaitingRow.privacyRating(mail, library: general) == "General Audiences")
        // Review 3: a copy's General never clears an update that carries no rating (a scan).
        let scan = SubscriptionUpdate(
            uid: 11, workID: 9, chapterID: nil, chapterNumber: 2, isNewWork: false, isContested: false,
            isAnchoredToWork: true, workTitle: "T", author: "a", at: now, source: .work
        )
        general.rating = "General Audiences"
        #expect(WaitingRow.privacyRating(scan, library: general) == nil)
    }

    // MARK: - Following's wording

    @Test func aFollowGoesQuietOnlyAfterAYearOfAO3sOwnDate() {
        let calendar = Calendar(identifier: .gregorian)
        let elevenMonths = calendar.date(byAdding: .month, value: -11, to: now)
        let twoYears = calendar.date(byAdding: .year, value: -2, to: now)
        #expect(FollowingBoardCopy.dormantLine(updatedAt: nil, now: now, calendar: calendar) == nil)
        #expect(FollowingBoardCopy.dormantLine(updatedAt: elevenMonths, now: now, calendar: calendar) == nil)
        #expect(FollowingBoardCopy.dormantLine(updatedAt: twoYears, now: now, calendar: calendar)
            == "AO3's last update: 2 years ago")
    }

    @Test func aFinishedRowSaysWhatTheReaderDid() {
        #expect(FollowingBoardCopy.finishedLine(author: "saltwindow", library: facts(read: 1, finished: true))
            == "saltwindow · you finished it")
        #expect(FollowingBoardCopy.finishedLine(author: "Avery", library: facts(read: 0, started: false))
            == "Avery · complete, never opened")
        #expect(FollowingBoardCopy.finishedLine(author: "Avery", library: facts(read: 0.4))
            == "Avery · complete · 40% read")
        #expect(FollowingBoardCopy.finishedLine(author: "Avery", library: facts(read: nil))
            == "Avery · complete · started")
        // Without a copy, nothing is claimed about the reader.
        #expect(FollowingBoardCopy.finishedLine(author: "Avery", library: nil) == "Avery · complete")
        #expect(FollowingBoardCopy.finishedLine(author: "", library: nil) == "Complete")
    }

    @Test func theFinishedNoteKeepsItsSentence() {
        #expect(FollowingBoardCopy.cannotNotifySentence(finished: 4, deleted: 1)
            == "4 works reached 100% complete and 1 was deleted from AO3. None of them can notify you again.")
        #expect(FollowingBoardCopy.cannotNotifySentence(finished: 1, deleted: 0)
            == "1 work reached 100% complete. It can't notify you again.")
    }

    // MARK: - The mix bar

    @Test func theMixCountsKindsInTheBoardsOrder() {
        let updates = [update(.tag(.init(
            tagID: 1, name: "Persuasion", category: "fandom", tagURLString: nil,
            count: 2, isBusy: false, showOnHome: true
        )), 1), update(.work, 2), update(.author("fog"), 3), update(.work, 4)]
        let mix = SubscriptionMix.counts(updates)
        #expect(mix.map(\.kind) == [.work, .author, .tag])
        #expect(mix.map(\.count) == [2, 1, 1])
        #expect(SubscriptionMix.spokenLabel(mix) == "What is waiting: 2 works, 1 author, 1 tag.")
        #expect(SubscriptionKind.series.counted(3) == "3 series")
    }

    // MARK: - Colour

    @Test func everyKindReadsAtFourAndAHalfOnEveryPage() {
        for theme in ReaderTheme.allCases {
            let page = theme.contentBackdrop
            for kind in SubscriptionKind.allCases where kind != .work {
                let ink = kind.ink(accentInk: .red, on: page)
                #expect(ink.contrastRatio(on: page) >= 4.5, "\(kind) on \(theme)")
            }
        }
    }

    /// `readable(on:)` lifts toward white, which turned the amber line white on the
    /// Light page (seen on the simulator).
    @Test func theAmberAndGreenStayVisibleOnEveryPage() {
        for theme in ReaderTheme.allCases {
            let page = theme.contentBackdrop
            for colour in [FollowingBoardCopy.dormantInk, AO3TagPalette.general] {
                #expect(colour.legible(on: page).contrastRatio(on: page) >= 4.5, "\(theme)")
            }
        }
        #expect(FollowingBoardCopy.dormantInk.legible(on: .white).relativeLuminance < 0.3)
    }

    /// Review 5: only a saved copy's adult rating may hide or blur a row with none of its own.
    @Test func onlyAnAdultCopyRatingCounts() {
        var copy = facts(read: 0.2)
        copy.rating = "Mature"
        #expect(WaitingListView.adultRating(copy) == "Mature")
        copy.rating = "General Audiences"
        #expect(WaitingListView.adultRating(copy) == nil)
        copy.rating = ""
        #expect(WaitingListView.adultRating(copy) == nil)
        #expect(WaitingListView.adultRating(nil) == nil)
    }

    @Test func aWorkTakesTheAppsOwnAccentHeldToTheSameLine() {
        let accent = Color(red: 0.2, green: 0.4, blue: 0.6)
        #expect(SubscriptionKind.work.ink(accentInk: accent, on: .white) == accent)
        // Review: a custom white accent must not vanish on the Light page.
        #expect(SubscriptionKind.work.ink(accentInk: .white, on: .white).contrastRatio(on: .white) >= 4.5)
    }
}
