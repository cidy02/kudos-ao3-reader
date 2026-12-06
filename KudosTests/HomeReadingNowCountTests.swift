import Testing
@testable import Kudos

/// The single-column shelf counts the cards under its header (T-551). The
/// split Reading Now header counts the whole section, including Resume (T-611).
@MainActor
struct HomeReadingNowCountTests {
    @Test func readingNowCountExcludesHeroCard() {
        let threeInProgress = HomeReadingNowCount.shelfCounts(total: 3)
        #expect(threeInProgress.sectionCount == 2)
        #expect(threeInProgress.visibleCount == 2)

        let fittingDecision = SectionSeeAllDecision(
            totalCount: threeInProgress.sectionCount,
            visibleCount: threeInProgress.visibleCount
        )
        #expect(fittingDecision.hiddenCount == 0)
        #expect(fittingDecision.headerLinkLabel == nil)
        #expect(fittingDecision.showsCarouselMoreTile == false)
    }

    @Test func readingNowOverflowLeavesHeroOutOfHeaderAndMoreTile() {
        let sixInProgress = HomeReadingNowCount.shelfCounts(total: 6)
        #expect(sixInProgress.sectionCount == 5)
        #expect(sixInProgress.visibleCount == 3)

        let overflowDecision = SectionSeeAllDecision(
            totalCount: sixInProgress.sectionCount,
            visibleCount: sixInProgress.visibleCount
        )
        #expect(overflowDecision.hiddenCount == 2)
        #expect(overflowDecision.headerLinkLabel == "See All")
        #expect(overflowDecision.showsCarouselMoreTile == true)
    }

    @Test func singleInProgressWorkHasZeroUnderHeader() {
        let oneInProgress = HomeReadingNowCount.shelfCounts(total: 1)
        #expect(oneInProgress.sectionCount == 0)
        #expect(oneInProgress.visibleCount == 0)

        let empty = HomeReadingNowCount.shelfCounts(total: 0)
        #expect(empty.sectionCount == 0)
        #expect(empty.visibleCount == 0)
    }

    @Test func duoReadingNowCountsResumeWithoutAddingAnOverflowCard() {
        let works = ["Resume", "First", "Second", "Third"].map { SavedWork(title: $0, author: "Author") }
        let gate = PrivacyGate()
        let counts = HomeReadingNowCount.shelfCounts(total: works.count)
        let decision = SectionSeeAllDecision(totalCount: counts.sectionCount, visibleCount: counts.visibleCount)

        #expect(HomeReadingNowCount.duoHeaderCount(works, gate: gate, hideMature: true, mode: .obscure) == 4)
        #expect(decision.hiddenCount == 0)
    }

    @Test func duoReadingNowCountsBlurredWorksAndExcludesHiddenWorks() {
        let resume = SavedWork(title: "Resume", author: "Author")
        resume.rating = "Explicit"
        let mature = SavedWork(title: "Second Mature", author: "Author")
        mature.rating = "Mature"
        let unknown = SavedWork(title: "Sparse AO3 work", author: "Author")
        unknown.ao3WorkID = 1234
        let local = SavedWork(title: "Local EPUB", author: "Author")
        let works = [resume, unknown, local]
        let gate = PrivacyGate()

        // Blur mode keeps blurred cards on the shelf, so they count (never "0" above blurred cards).
        #expect(HomeReadingNowCount.duoHeaderCount(works, gate: gate, hideMature: true, mode: .obscure) == 3)
        #expect(HomeReadingNowCount.duoHeaderCount([resume, mature], gate: gate, hideMature: true, mode: .obscure) == 2)
        // Hide mode omits adult works (not on the shelf); an undetermined-rating AO3 work still draws blurred.
        #expect(HomeReadingNowCount.duoHeaderCount(works, gate: gate, hideMature: true, mode: .hide) == 2)
        #expect(HomeReadingNowCount.duoHeaderCount([resume, mature], gate: gate, hideMature: true, mode: .hide) == 0)
        // Privacy off shows and counts everything in either mode.
        #expect(HomeReadingNowCount.duoHeaderCount(works, gate: gate, hideMature: false, mode: .obscure) == 3)
        #expect(HomeReadingNowCount.duoHeaderCount(works, gate: gate, hideMature: false, mode: .hide) == 3)
    }
}
