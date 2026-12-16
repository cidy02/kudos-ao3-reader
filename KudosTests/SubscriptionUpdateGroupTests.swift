import Foundation
import Testing
@testable import Kudos

/// Home's Subscriptions section merges a work's new chapters into one row
/// (owner, Kudos Next screenshot 2026-12-15: one work filled three of four rows).
/// All titles and names here are invented.
@MainActor
struct SubscriptionUpdateGroupTests {
    private let base = Date(timeIntervalSince1970: 1_765_900_000)

    private func chapter(
        _ number: Int?,
        work: UInt64 = 7_001,
        uid: UInt32,
        minutesAgo: Double,
        source: SubscriptionUpdate.Source = .work,
        contested: Bool = false,
        anchored: Bool = true,
        isNewWork: Bool = false,
        words: UInt64? = nil,
        extras: UInt64 = 0
    ) -> SubscriptionUpdate {
        SubscriptionUpdate(
            uid: uid,
            workID: work,
            chapterID: number.map { UInt64(90_000 + $0) },
            chapterNumber: number,
            isNewWork: isNewWork,
            isContested: contested,
            isAnchoredToWork: anchored,
            workTitle: "The Lantern Ferry",
            author: "saltwindow",
            at: base.addingTimeInterval(-minutesAgo * 60),
            source: source,
            extraCreations: extras,
            words: words
        )
    }

    @Test func threeChaptersOfOneWorkBecomeOneRowAtTheNewestPlace() throws {
        let updates = [
            chapter(632, uid: 3, minutesAgo: 0, words: 2_400_000),
            chapter(631, uid: 2, minutesAgo: 5),
            chapter(630, uid: 1, minutesAgo: 6),
            chapter(59, work: 7_002, uid: 4, minutesAgo: 1_000)
        ]
        let groups = SubscriptionUpdateGroup.grouped(updates)
        #expect(groups.count == 2)
        let first = try #require(groups.first)
        #expect(first.latest.uid == 3)
        #expect(first.members.map(\.uid) == [3, 2, 1])
        let summary = try #require(first.summary)
        #expect(summary.chapters == [630, 631, 632])
        #expect(WaitingRowBoardCopy.groupBadge(summary) == "+3 · Ch. 630\u{2013}632")
        #expect(WaitingRowBoardCopy.groupWhatChanged(summary, words: first.latest.words)
            == "Chapters 630\u{2013}632 · \(UInt64(2_400_000).formatted()) words total")
        #expect(WaitingRowBoardCopy.groupAlsoInNotifications(summary) == nil)
        // The other work keeps its own, unmerged row.
        #expect(groups[1].summary == nil)
        #expect(groups[1].latest.workID == 7_002)
    }

    @Test func sameWorkMergesEvenWithAnotherWorkBetween() throws {
        let updates = [
            chapter(12, uid: 3, minutesAgo: 0),
            chapter(4, work: 7_009, uid: 2, minutesAgo: 30),
            chapter(11, uid: 1, minutesAgo: 60)
        ]
        let groups = SubscriptionUpdateGroup.grouped(updates)
        #expect(groups.map(\.latest.uid) == [3, 2])
        #expect(try #require(groups.first?.summary).chapters == [11, 12])
    }

    @Test func gappedChaptersNeverReadAsARange() throws {
        let two = try #require(SubscriptionUpdateGroup.grouped([
            chapter(9, uid: 2, minutesAgo: 0), chapter(7, uid: 1, minutesAgo: 9)
        ]).first?.summary)
        #expect(WaitingRowBoardCopy.groupBadge(two) == "+2 · Ch. 7, 9")
        #expect(WaitingRowBoardCopy.groupWhatChanged(two, words: nil) == "Chapters 7, 9 posted")

        let three = try #require(SubscriptionUpdateGroup.grouped([
            chapter(10, uid: 3, minutesAgo: 0), chapter(8, uid: 2, minutesAgo: 1), chapter(5, uid: 1, minutesAgo: 2)
        ]).first?.summary)
        #expect(WaitingRowBoardCopy.groupBadge(three) == "+3 · to Ch. 10")
        #expect(WaitingRowBoardCopy.groupWhatChanged(three, words: nil) == "3 new chapters, up to Chapter 10 posted")
    }

    @Test func theSameChapterTwiceCountsOnce() {
        let groups = SubscriptionUpdateGroup.grouped([
            chapter(5, uid: 2, minutesAgo: 0), chapter(5, uid: 1, minutesAgo: 1)
        ])
        #expect(groups.count == 1)
        #expect(groups[0].members.count == 2)
        // One distinct chapter: the row reads as an ordinary "+1 · Ch. 5" row.
        #expect(groups[0].summary == nil)
    }

    @Test func hedgedUpdatesKeepTheirOwnRows() {
        let updates = [
            chapter(20, uid: 6, minutesAgo: 0),
            chapter(nil, uid: 5, minutesAgo: 1, contested: true),
            chapter(19, uid: 4, minutesAgo: 2, source: .author("saltwindow"), anchored: false),
            chapter(18, uid: 3, minutesAgo: 3, source: .series("Series #12"), anchored: false),
            chapter(nil, uid: 2, minutesAgo: 4, isNewWork: true),
            chapter(17, uid: 1, minutesAgo: 5)
        ]
        let groups = SubscriptionUpdateGroup.grouped(updates)
        // 20 and 17 merge; the four hedged updates stay separate, in order.
        #expect(groups.map(\.latest.uid) == [6, 5, 4, 3, 2])
        #expect(groups[0].summary?.chapters == [17, 20])
        #expect(groups.dropFirst().allSatisfy { $0.members.count == 1 })
    }

    @Test func batchMailExtrasStayVisibleOnTheMergedRow() throws {
        let summary = try #require(SubscriptionUpdateGroup.grouped([
            chapter(3, uid: 2, minutesAgo: 0, extras: 1), chapter(2, uid: 1, minutesAgo: 1, extras: 1)
        ]).first?.summary)
        #expect(WaitingRowBoardCopy.groupAlsoInNotifications(summary)
            == "and 2 more updates in the same notifications")
    }

    @Test func emptyAndSingleInputs() {
        #expect(SubscriptionUpdateGroup.grouped([]).isEmpty)
        let one = SubscriptionUpdateGroup.grouped([chapter(1, uid: 1, minutesAgo: 0)])
        #expect(one.count == 1)
        #expect(one[0].summary == nil)
        #expect(one[0].id == one[0].latest.id)
    }
}
