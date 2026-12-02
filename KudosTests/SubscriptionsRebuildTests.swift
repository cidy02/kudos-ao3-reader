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
        chapter: Int?, progress: Double, copy: Int, posted: Int? = nil,
        started: Bool = true, finished: Bool = false
    ) -> SubscriptionLibraryFacts {
        SubscriptionLibraryFacts(
            hasStarted: started, readingChapter: chapter, progress: progress, isFinished: finished,
            copyChapters: copy, postedChapters: posted
        )
    }

    private func update(_ source: SubscriptionUpdate.Source, _ id: UInt64 = 1) -> SubscriptionUpdate {
        SubscriptionUpdate(
            uid: UInt32(id), workID: id, chapterID: nil, chapterNumber: 3, isNewWork: false,
            isContested: false, isAnchoredToWork: true, workTitle: "Paper Boats", author: "wrenfield",
            at: now, source: source
        )
    }

    // MARK: - The gutter and the line

    @Test func gutterIsTheChapterTheReaderIsInOverAO3sNewerCount() {
        let reading = facts(chapter: 15, progress: 0.74, copy: 19)
        #expect(reading.gutter(posted: 20) == "15/20")
        #expect(reading.gutter(posted: nil) == "15/19")
        // Review 2: the row's own AO3 count wins, even when lower (chapters deleted).
        #expect(reading.gutter(posted: 12) == "12/12")
        #expect(reading.railProgress(posted: 12) == 1)
        // Where the reader is in chapters is not known: no numerator.
        #expect(facts(chapter: nil, progress: 0.4, copy: 0, posted: 0).gutter(posted: 8) == "—/8")
        #expect(facts(chapter: 0, progress: 0, copy: 0).gutter(posted: nil) == "—")
    }

    /// Review: a finished copy of five, refreshed to eight on AO3, must not read 8/8 or a full line.
    @Test func aCopyBehindAO3ShowsTheNewPartAsUnread() {
        let finished = facts(chapter: 5, progress: 1, copy: 5, posted: 8, finished: true)
        #expect(finished.gutter(posted: 8) == "5/8")
        #expect(finished.railProgress(posted: 8) == 5.0 / 8.0)
        // A caught-up work in progress, not marked finished, too.
        #expect(facts(chapter: 3, progress: 1, copy: 3).railProgress(posted: 4) == 0.75)
        #expect(facts(chapter: 3, progress: 0.3, copy: 10).railProgress(posted: 10) == 0.3)
    }

    @Test func theReadingLineClaimsOnlyWhatTheCopyKnows() {
        #expect(WaitingRowBoardCopy.readingLine(library: nil, posted: 20) == nil)
        #expect(WaitingRowBoardCopy.readingLine(library: facts(chapter: 15, progress: 0.7, copy: 19), posted: nil) == nil)
        #expect(WaitingRowBoardCopy.readingLine(
            library: facts(chapter: 0, progress: 0, copy: 11, started: false), posted: 11
        ) == "Not started · 11 posted")
        // New since the download: chapters AO3 has that the book does not.
        #expect(WaitingRowBoardCopy.readingLine(library: facts(chapter: 16, progress: 0.8, copy: 16), posted: 20)
            == "4 new since your download")
        // Review: chapters already there when the reader stopped are "ahead", not "new".
        #expect(WaitingRowBoardCopy.readingLine(library: facts(chapter: 3, progress: 0.1, copy: 20), posted: 20)
            == "17 chapters ahead")
        #expect(WaitingRowBoardCopy.readingLine(library: facts(chapter: 20, progress: 1, copy: 20), posted: 20) == nil)
        // A started copy whose chapter count is unknown says nothing about chapters.
        #expect(WaitingRowBoardCopy.readingLine(library: facts(chapter: nil, progress: 0.5, copy: 0), posted: 9) == nil)
    }

    @Test func spokenChaptersSayNothingAboutTheReaderWithoutACopy() {
        #expect(SubscriptionLibraryFacts.spokenChapters(library: nil, posted: 16) == "16 chapters posted")
        #expect(SubscriptionLibraryFacts.spokenChapters(library: nil, posted: nil) == "Chapters not known")
        #expect(SubscriptionLibraryFacts.spokenChapters(
            library: facts(chapter: 0, progress: 0, copy: 3, started: false), posted: 3
        ) == "Not started, 3 posted")
        #expect(SubscriptionLibraryFacts.spokenChapters(library: facts(chapter: 15, progress: 0.7, copy: 19), posted: 20)
            == "Chapter 15 of 20")
        #expect(SubscriptionLibraryFacts.spokenChapters(library: facts(chapter: nil, progress: 0.5, copy: 0), posted: 9)
            == "9 chapters posted")
    }

    /// Review: a scan that jumped several chapters leaves the number unset; the marker
    /// must not name one.
    @Test func aCheckedWorksMarkerNamesAChapterOnlyWhenTheCheckDid() {
        let copy = facts(chapter: 3, progress: 1, copy: 3)
        #expect(WaitingRowBoardCopy.scanBadge(posted: 4, chapter: 4, library: copy) == "+1 · Ch. 4")
        #expect(WaitingRowBoardCopy.scanBadge(posted: 16, chapter: nil, library: nil) == "16 posted")
        #expect(WaitingRowBoardCopy.scanBadge(posted: 16, chapter: 16, library: nil) == "Ch. 16")
        #expect(WaitingRowBoardCopy.scanBadge(posted: 7, chapter: nil, library: copy) == "+4 · 7 posted")
    }

    /// Review: Hide judges a row by the saved copy's rating when it shows the copy's symbols.
    @Test func privacyUsesTheSavedCopysRating() {
        var copy = facts(chapter: 1, progress: 0.1, copy: 3)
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
    }

    // MARK: - Following's wording

    @Test func aFollowGoesQuietOnlyAfterAYearOfAO3sOwnDate() {
        let calendar = Calendar(identifier: .gregorian)
        let elevenMonths = calendar.date(byAdding: .month, value: -11, to: now)
        let twoYears = calendar.date(byAdding: .year, value: -2, to: now)
        #expect(FollowingBoardCopy.dormantLine(updatedAt: nil, now: now, calendar: calendar) == nil)
        #expect(FollowingBoardCopy.dormantLine(updatedAt: elevenMonths, now: now, calendar: calendar) == nil)
        #expect(FollowingBoardCopy.dormantLine(updatedAt: twoYears, now: now, calendar: calendar)
            == "No new chapter in 2 years")
    }

    @Test func aFinishedRowSaysWhatTheReaderDid() {
        #expect(FollowingBoardCopy.finishedLine(author: "saltwindow", library: facts(chapter: 5, progress: 1, copy: 5, finished: true))
            == "saltwindow · you finished it")
        #expect(FollowingBoardCopy.finishedLine(author: "Avery", library: facts(chapter: 0, progress: 0, copy: 3, started: false))
            == "Avery · complete, never opened")
        #expect(FollowingBoardCopy.finishedLine(author: "Avery", library: facts(chapter: 2, progress: 0.4, copy: 3))
            == "Avery · complete · you're in chapter 2")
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

    @Test func aWorkTakesTheAppsOwnAccentHeldToTheSameLine() {
        let accent = Color(red: 0.2, green: 0.4, blue: 0.6)
        #expect(SubscriptionKind.work.ink(accentInk: accent, on: .white) == accent)
        // Review: a custom white accent must not vanish on the Light page.
        #expect(SubscriptionKind.work.ink(accentInk: .white, on: .white).contrastRatio(on: .white) >= 4.5)
    }
}
