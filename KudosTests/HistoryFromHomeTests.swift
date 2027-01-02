import Foundation
import Testing
@testable import Kudos

/// Home's weekly line opens Reading History on Week; the streak is Reading
/// Insights' alone, and 'Hide Reading Time' hides the hours in both places.
@MainActor
struct HistoryFromHomeTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        calendar.firstWeekday = 2
        calendar.locale = Locale(identifier: "en_US_POSIX")
        return calendar
    }

    private func date(_ day: Int, _ hour: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 8, day: day, hour: hour)) ?? .distantPast
    }

    private func week() -> ReadingHistoryTimeline {
        let facts = [3, 4].map {
            ReadingSessionFacts(
                workID: UUID(), startedAt: date($0), durationSeconds: 1_800, wordCount: 1_000,
                didFinish: false, sessionID: UUID(), title: "A Work", endingProgress: 0.5, chapterCount: 4
            )
        }
        return ReadingHistoryTimeline.make(
            scope: .week, containing: date(5), facts: facts, now: date(5), calendar: calendar
        )
    }

    @Test func theWeekLineLeavesTheStreakOut() {
        let line = week().summaryLine(locale: Locale(identifier: "en_US"))
        #expect(line == "2 works · 0 finished")
    }

    @Test func homeSpeaksNoStreakAndNoHoursWhenTimeIsHidden() {
        let stats = HomeReadingStats(durationSeconds: 5_400, finishedCount: 2, streakDays: 9)
        #expect(stats.accessibilityLabel(hidingTime: false) == "1 hour 30 minutes this week, 2 finished")
        #expect(stats.accessibilityLabel(hidingTime: true) == "2 finished this week")
    }

    @Test func aSittingAndTheChartLeaveTheTimeOutWhenHidden() throws {
        let timeline = week()
        let sitting = try #require(timeline.days.first?.sittings.first)
        #expect(sitting.detailLine(hidingTime: false).contains("30 min"))
        #expect(!sitting.detailLine(hidingTime: true).contains("min"))
        let spoken = timeline.chartSummary(periodName: "This week", calendar: calendar, hidingTime: true)
        #expect(spoken == "This week: reading time hidden, most on Monday")
    }

    @Test func homeOpensOnWeekAndTheLibraryDoesNot() {
        #expect(!LibrarySectionRoute(kind: .history, originKicker: "Library").opensOnWeek)
        #expect(LibrarySectionRoute(kind: .history, originKicker: "Home", opensOnWeek: true).opensOnWeek)
    }
}
