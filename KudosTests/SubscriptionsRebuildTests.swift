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
        chapter: Int, progress: Double, posted: Int, finished: Bool = false, lastRead: Date? = nil
    ) -> SubscriptionLibraryFacts {
        SubscriptionLibraryFacts(
            readingChapter: chapter, progress: progress, isFinished: finished,
            postedChapters: posted, lastReadDate: lastRead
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
        let reading = facts(chapter: 15, progress: 0.74, posted: 19)
        #expect(reading.gutter(posted: 20) == "15/20")
        #expect(reading.gutter(posted: nil) == "15/19")
        // A count older than the copy's never shrinks it.
        #expect(reading.gutter(posted: 12) == "15/19")
        #expect(facts(chapter: 0, progress: 0, posted: 0).gutter(posted: nil) == "—")
    }

    @Test func aFinishedWorkWithNewChaptersShowsTheNewPartAsUnread() {
        let finished = facts(chapter: 5, progress: 1, posted: 5, finished: true)
        #expect(finished.railProgress(posted: 5) == 1)
        #expect(finished.railProgress(posted: 10) == 0.5)
        #expect(facts(chapter: 3, progress: 0.3, posted: 10).railProgress(posted: 12) == 0.3)
    }

    @Test func theReadingLineClaimsOnlyWhatTheCopyKnows() {
        #expect(WaitingRowBoardCopy.readingLine(library: nil, posted: 20) == nil)
        #expect(WaitingRowBoardCopy.readingLine(library: facts(chapter: 15, progress: 0.7, posted: 19), posted: nil) == nil)
        #expect(WaitingRowBoardCopy.readingLine(library: facts(chapter: 0, progress: 0, posted: 11), posted: 11)
            == "Not started · 11 posted")
        #expect(WaitingRowBoardCopy.readingLine(library: facts(chapter: 16, progress: 0.8, posted: 19), posted: 20)
            == "4 new since you looked")
        #expect(WaitingRowBoardCopy.readingLine(library: facts(chapter: 20, progress: 1, posted: 20), posted: 20) == nil)
    }

    @Test func spokenChaptersSayNothingAboutTheReaderWithoutACopy() {
        #expect(SubscriptionLibraryFacts.spokenChapters(library: nil, posted: 16) == "16 chapters posted")
        #expect(SubscriptionLibraryFacts.spokenChapters(library: nil, posted: nil) == "Chapters not known")
        #expect(SubscriptionLibraryFacts.spokenChapters(library: facts(chapter: 0, progress: 0, posted: 3), posted: 3)
            == "Not started, 3 posted")
        #expect(SubscriptionLibraryFacts.spokenChapters(library: facts(chapter: 15, progress: 0.7, posted: 19), posted: 20)
            == "Chapter 15 of 20")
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
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let july = calendar.date(from: DateComponents(year: 2026, month: 7, day: 4))!
        let thisYear = calendar.date(from: DateComponents(year: 2026, month: 11, day: 1))!
        let finished = facts(chapter: 5, progress: 1, posted: 5, finished: true, lastRead: july)
        #expect(FollowingBoardCopy.finishedLine(author: "saltwindow", library: finished, now: thisYear, calendar: calendar)
            .hasPrefix("saltwindow · you finished it in "))
        #expect(FollowingBoardCopy.finishedLine(author: "Avery", library: facts(chapter: 0, progress: 0, posted: 3))
            == "Avery · complete, never opened")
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

    @Test func aCheckedWorksMarkerNamesOnlyAO3sCount() {
        #expect(WaitingRowBoardCopy.scanBadge(posted: 4, library: facts(chapter: 3, progress: 1, posted: 3)) == "+1 · Ch. 4")
        #expect(WaitingRowBoardCopy.scanBadge(posted: 16, library: nil) == "Ch. 16")
        #expect(WaitingRowBoardCopy.scanBadge(posted: 3, library: facts(chapter: 3, progress: 1, posted: 3)) == "Ch. 3")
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

    @Test func aWorkTakesTheAppsOwnLegibleAccent() {
        let accent = Color(red: 0.2, green: 0.4, blue: 0.6)
        #expect(SubscriptionKind.work.ink(accentInk: accent, on: .white) == accent)
    }
}
