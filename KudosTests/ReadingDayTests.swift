import Foundation
import SwiftData
import Testing
@testable import Kudos

/// One reading day, 4:00 to 4:00, for Home and Reading History as for Insights.
@MainActor
@Suite(.serialized)
struct ReadingDayTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        calendar.firstWeekday = 2
        calendar.locale = Locale(identifier: "en_US_POSIX")
        return calendar
    }

    /// August 2026: the 3rd and the 10th are Mondays.
    private func date(_ day: Int, _ hour: Int = 12, minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 8, day: day, hour: hour, minute: minute))
            ?? .distantPast
    }

    private func fact(_ start: Date, minutes: Double = 30) -> ReadingSessionFacts {
        ReadingSessionFacts(
            workID: UUID(), startedAt: start, durationSeconds: minutes * 60, wordCount: 1_000,
            didFinish: false, sessionID: UUID(), title: "A Work", endingProgress: 0.5, chapterCount: 4
        )
    }

    private func week(containing reference: Date, _ facts: [ReadingSessionFacts], now: Date)
        -> ReadingHistoryTimeline {
        ReadingHistoryTimeline.make(
            scope: .week, containing: reference, facts: facts, now: now, calendar: calendar
        )
    }

    @Test func aSittingAfterMidnightIsListedUnderTheEvening() {
        let timeline = week(containing: date(5), [fact(date(5, 1, minute: 30))], now: date(6))
        #expect(timeline.days.map(\.start) == [date(4, 0)])
        #expect(timeline.buckets.first { $0.start == date(4, 0) }?.seconds == 30 * 60.0)
        #expect(timeline.buckets.first { $0.start == date(5, 0) }?.seconds == 0)
    }

    @Test func theWeekTurnsAtFourOnItsFirstMorning() {
        let late = fact(date(10, 2))
        #expect(week(containing: date(9), [late], now: date(20)).totalSeconds == 30 * 60)
        #expect(week(containing: date(10), [late], now: date(20)).totalSeconds == 0)
        // At 2:30 on Monday it is still last week.
        #expect(week(containing: date(9), [late], now: date(10, 2, minute: 30)).isCurrent)
        #expect(!week(containing: date(10), [late], now: date(10, 2, minute: 30)).isCurrent)
    }

    @Test func aStreakFollowsTheReadingDay() {
        // 1:00 on the 6th is the 5th's evening, so the 4th, 5th and 6th are all read.
        let facts = [fact(date(4, 23)), fact(date(6, 1)), fact(date(6))]
        #expect(ReadingHistoryTimeline.streak(through: date(6, 13), isToday: true, facts: facts,
                                              calendar: calendar) == 3)
    }

    @Test func homeAndHistoryReadTheSameWeekFromTheStore() throws {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self,
            SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self, ReadingAnnotation.self,
            ReadingSession.self, ReadingFavorite.self, FandomReadWatermark.self
        ])
        let context = ModelContext(try ModelContainer(
            for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]
        ))
        let work = SavedWork(title: "Night Reading", author: "A")
        context.insert(work)
        // Monday 2:00 is last week's Sunday; Tuesday noon is this week's.
        for (start, seconds) in [(date(10, 2), 600.0), (date(11), 1_200.0)] {
            context.insert(ReadingSession(
                workID: work.id, startedAt: start, endedAt: start + seconds, durationSeconds: seconds
            ))
        }
        try context.save()

        let now = date(12)
        let home = try HomeReadingStats.calculate(in: context, now: now, calendar: calendar)
        let thisWeek = try ReadingHistoryTimeline.make(
            scope: .week, containing: now, works: [work], in: context, now: now, calendar: calendar
        )
        let lastWeek = try ReadingHistoryTimeline.make(
            scope: .week, containing: date(9), works: [work], in: context, now: now, calendar: calendar
        )
        #expect(home.durationSeconds == 1_200)
        #expect(thisWeek.totalSeconds == 1_200)
        #expect(lastWeek.totalSeconds == 600)
        #expect(lastWeek.days.map(\.start) == [date(9, 0)])
    }
}
