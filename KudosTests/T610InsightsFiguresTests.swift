import Foundation
import Testing
@testable import Kudos

/// T-610: the Insights figures the live boards correct (finish order, distinct fandoms,
/// elapsed-day average, current streak, median chapters each, merged sittings) and the
/// drill-down ids behind Library's rows. Pure values and in-memory works only: no container,
/// no launch route.
@MainActor
struct T610InsightsFiguresTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    private func day(_ dayOfMonth: Int, month: Int = 10, year: Int = 2026, hour: Int = 12, minute: Int = 0) -> Date {
        let components = DateComponents(year: year, month: month, day: dayOfMonth, hour: hour, minute: minute)
        return calendar.date(from: components) ?? Date(timeIntervalSince1970: 0)
    }

    private func fact(
        work: UUID = UUID(),
        at start: Date,
        minutes: Double = 30,
        words: Int = 1_000,
        didFinish: Bool = false,
        fandom: String = ""
    ) -> ReadingSessionFacts {
        ReadingSessionFacts(
            workID: work,
            startedAt: start,
            durationSeconds: minutes * 60,
            wordCount: words,
            didFinish: didFinish,
            fandom: fandom,
            wordsRead: words,
            sessionID: UUID()
        )
    }

    // MARK: Finished: newest finish first

    @Test func finishedIsOrderedByTheLatestFinishNotBySaving() {
        let early = UUID()
        let reread = UUID()
        let late = UUID()
        let facts = [
            fact(work: early, at: day(3), didFinish: true),
            fact(work: reread, at: day(5), didFinish: true),
            fact(work: late, at: day(20), didFinish: true),
            fact(work: reread, at: day(24), didFinish: true),
            fact(work: late, at: day(26))  // a sitting that did not finish moves nothing
        ]
        let finishes = ReadingInsights.finishesNewestFirst(facts, calendar: calendar)
        #expect(finishes.map(\.workID) == [reread, late, early])
        // A reread shows its latest finish's reading day.
        #expect(finishes.first?.finishedOn == calendar.startOfDay(for: day(24)))
    }

    @Test func aFinishAfterMidnightBelongsToTheReadingDayBefore() {
        let work = UUID()
        let finishes = ReadingInsights.finishesNewestFirst(
            [fact(work: work, at: day(25, hour: 2), didFinish: true)], calendar: calendar
        )
        #expect(finishes.first?.finishedOn == calendar.startOfDay(for: day(24)))
    }

    @Test func finishedRowDetailCarriesTheFinishDay() {
        let meta = InsightsBoardCopy.finishedWorkMeta(
            wordCount: 21_880, finishCount: 2, finishedOn: day(24),
            calendar: calendar, locale: Locale(identifier: "en_US")
        )
        #expect(meta == "\(21_880.formatted()) words · Oct 24 · Read ×2")
    }

    // MARK: Where the Words Went: distinct fandoms

    @Test func theHeaderCountsEveryFandomNotTheFoldedRows() {
        let names = ["A", "B", "C", "D", "E", "F", "G", "H"]
        var facts = names.enumerated().map { index, name in
            fact(at: day(index + 1), words: 1_000 * (index + 1), fandom: name)
        }
        facts.append(fact(at: day(10), fandom: ""))           // unattributed: not a fandom
        facts.append(fact(at: day(11), fandom: "A"))          // a second work in A: still one fandom
        let insights = ReadingInsights.make(facts: facts, calendar: calendar)
        #expect(insights.fandomWordsShares.count == 5)        // four named and the rest
        #expect(insights.distinctFandomCount == 8)
        #expect(ReadingInsights.distinctWordFandomCount(from: facts) == 8)
        #expect(InsightsBoardCopy.otherFandomsLabel(count: 8 - 4) == "4 other fandoms")
        #expect(InsightsBoardCopy.otherFandomsLabel(count: 1) == "1 other fandom")
        #expect(InsightsBoardCopy.otherFandomsLabel(count: 0) == ReadingInsights.remainderName)
    }

    // MARK: Words per Day: elapsed-day average

    @Test func theAverageDividesByDaysElapsedNotDaysRead() {
        // A Year draws only its reading days: three days, 9,000 words, 300 days elapsed.
        let days = [3_000, 4_000, 2_000].enumerated().map { index, words in
            ReadingInsights.DailyWordsBucket(date: day(index + 1), dayNumber: index + 1, words: words)
        }
        #expect(ReadingInsights.averageWordsPerDay(days, elapsedDays: 300) == 30)
        // A month draws every day, so elapsed and drawn agree.
        #expect(ReadingInsights.averageWordsPerDay(days, elapsedDays: 3) == 3_000)
        #expect(ReadingInsights.averageWordsPerDay([], elapsedDays: 0) == 0)
    }

    // MARK: Reading Days: current streak

    @Test func theCurrentStreakEndsTodayOrYesterday() {
        let facts = [day(20), day(21), day(22), day(25), day(26)].map { fact(at: $0) }
        // Read today (the 26th) and yesterday: two.
        #expect(ReadingInsights.currentStreak(of: facts, now: day(26, hour: 22), calendar: calendar) == 2)
        // Nothing yet on the 27th: the run up to yesterday still counts.
        #expect(ReadingInsights.currentStreak(of: facts, now: day(27, hour: 9), calendar: calendar) == 2)
        // Two days without reading: no streak.
        #expect(ReadingInsights.currentStreak(of: facts, now: day(28, hour: 9), calendar: calendar) == 0)
        // 3:00 on the 27th is still the 26th's reading day.
        #expect(ReadingInsights.currentStreak(of: facts, now: day(27, hour: 3), calendar: calendar) == 2)
        #expect(InsightsBoardCopy.streakFooter(longest: 11, current: 1) == "Longest streak 11 days · now 1 day")
        #expect(InsightsBoardCopy.streakFooter(longest: 11, current: nil) == "Longest streak 11 days")
        #expect(InsightsBoardCopy.streakFooter(longest: 11, current: 0) == "Longest streak 11 days")
    }

    // MARK: Sittings: median and merged count

    @Test func chaptersEachIsTheMedianSoOneLongSittingCannotMoveIt() {
        var figure = InsightsProvenance.ChapterTimingFigure()
        figure.chaptersPerSpan = [1, 1, 2, 10]
        figure.chaptersEntered = 14
        figure.chapterSpansMeasured = 4
        #expect(figure.averageChaptersEach == 3.5)
        #expect(figure.medianChaptersEach == 1.5)
        #expect(InsightsProvenance.ChapterTimingFigure().medianChaptersEach == nil)
    }

    @Test func typicalSittingCountsJoinedVisitsAsOneSitting() {
        // 12:00–12:10 and 12:14–12:24 are one sitting; the next day's is another.
        let facts = [
            fact(at: day(1, hour: 12), minutes: 10),
            fact(at: day(1, hour: 12, minute: 14), minutes: 10),
            fact(at: day(2), minutes: 30)
        ]
        let insights = ReadingInsights.make(facts: facts, calendar: calendar)
        #expect(insights.sittingsCount == 2)
        #expect(InsightsBoardCopy.paceDetail(isCharacters: false) == "words an hour")
    }

    // MARK: Fandom Timeline: new this year

    @Test func aFandomFirstReadThisYearIsNamedWithItsMonth() {
        let facts = [
            fact(at: day(10, month: 12, year: 2025), fandom: "Persuasion"),
            fact(at: day(3, month: 2, year: 2026), fandom: "Persuasion"),
            fact(at: day(8, month: 7, year: 2026), fandom: "Jane Eyre"),
            fact(at: day(9, month: 9, year: 2026), fandom: "Jane Eyre")
        ]
        let new = ReadingHabitsInsights.newThisYear(
            lanes: ["Persuasion", "Jane Eyre"], allFacts: facts, year: 2026, calendar: calendar
        )
        #expect(new == ReadingHabitsInsights.NewFandom(name: "Jane Eyre", month: 7))
        #expect(InsightsBoardCopy.newThisYearLine(
            fandom: "Jane Eyre", month: 7, isCurrentYear: true, year: 2026,
            calendar: calendar, locale: Locale(identifier: "en_US")
        ) == "New this year: Jane Eyre, from July")
        // A log that starts this year would call every fandom new: nothing is named.
        #expect(ReadingHabitsInsights.newThisYear(
            lanes: ["Jane Eyre"], allFacts: Array(facts.dropFirst()), year: 2026, calendar: calendar
        ) == nil)
    }

    // MARK: Library: not checked and drill-downs

    @Test func aWIPWithNoAO3DatesIsNotCheckedNotDatedByItsLastEdit() {
        let fresh = SavedWork(title: "Fresh", author: "A")
        fresh.isComplete = false
        fresh.dateUpdated = "2026-10-01"
        let unchecked = SavedWork(title: "Never refreshed", author: "A")
        unchecked.isComplete = false
        let freshness = ReadingInsights.wipFreshness(works: [fresh, unchecked], now: day(27), calendar: calendar)
        #expect(freshness.active == 1)
        #expect(freshness.notChecked == 1)
        #expect(freshness.total == 2)
    }

    @Test func eachStatusRowOpensTheWorksItCounts() {
        let finished = SavedWork(title: "F", author: "A")
        finished.isFinished = true
        let later = SavedWork(title: "L", author: "A")
        later.isQueuedForLater = true
        let library = ReadingLibraryInsights.make(
            works: [finished, later], facts: [],
            periodInterval: DateInterval(start: day(1), end: day(28)), calendar: calendar, now: day(27)
        )
        #expect(library.drillDowns[.finished] == [finished.id])
        #expect(library.drillDowns[.finished]?.count == library.statuses.finishedCount)
        #expect((library.drillDowns[.savedForLater] ?? []).count == library.statuses.savedForLaterCount)
    }

    // MARK: Stopped sheet

    @Test func whichTagIsAskedOnlyForATagDealbreaker() {
        #expect(InsightsStoppedSheet.Draft.asksForTag(reason: "tagDealbreaker"))
        #expect(!InsightsStoppedSheet.Draft.asksForTag(reason: "lostInterest"))
        #expect(!InsightsStoppedSheet.Draft.asksForTag(reason: ""))
    }
}
