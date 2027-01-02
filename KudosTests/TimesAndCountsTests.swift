import Testing
@testable import Kudos

/// One way of writing a length of time and a large count.
struct TimesAndCountsTests {
    @Test func aDurationSaysMinAndH() {
        #expect(ReadingQueueFacts.durationText(minutes: 1) == "1 min")
        #expect(ReadingQueueFacts.durationText(minutes: 14) == "14 min")
        #expect(ReadingQueueFacts.durationText(minutes: 60) == "1 h")
        #expect(ReadingQueueFacts.durationText(minutes: 79) == "1 h 19 min")
        #expect(ReadingQueueFacts.durationText(minutes: 120) == "2 h")
    }

    @Test func anEstimateStartsWithAbout() {
        #expect(ReadingQueueFacts.readingTimeEstimate(minutes: 1) == "about 5 min")
        #expect(ReadingQueueFacts.readingTimeEstimate(minutes: 45) == "about 45 min")
        #expect(ReadingQueueFacts.readingTimeEstimate(minutes: 60) == "about 1 h")
        #expect(ReadingQueueFacts.readingTimeEstimate(minutes: 150) == "about 2 h 30 min")
    }

    @Test func aLargeCountTakesACapitalLetter() {
        #expect(1.compactCount == "1")
        #expect(999.compactCount == "999")
        #expect(1_000.compactCount == "1K")
        #expect(3_700.compactCount == "3.7K")
        #expect(636_000.compactCount == "636K")
        #expect(1_200_000.compactCount == "1.2M")
    }
}
