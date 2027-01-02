import Testing
@testable import Kudos

@MainActor struct NotStartedTests {
    private func layout(_ chapters: String, progress: Double?, new: Int = 0) -> ChapterBarLayout {
        ChapterBarModel.layout(chapters: chapters, progress: progress, newChapterCount: new, scale: .row)
    }

    @Test func aBarWithNothingFilledIsUnread() {
        #expect(layout("3/10", progress: nil).isUnread)
        #expect(layout("1/1", progress: nil).isUnread)
        #expect(layout("200/200", progress: nil).isUnread)
    }

    @Test func aStartedOrRenewedWorkKeepsItsBar() {
        #expect(!layout("3/10", progress: 0.4).isUnread)
        #expect(!layout("1/1", progress: 1).isUnread)
        #expect(!layout("3/10", progress: nil, new: 1).isUnread)
    }

    @Test func aRowThatSaysReadingOrFinishedDoesNotSayNotStarted() {
        #expect(AO3WorkRow.saysStarted("Reading · Ch 3"))
        #expect(AO3WorkRow.saysStarted("Finished"))
        #expect(!AO3WorkRow.saysStarted("In Library"))
        #expect(!AO3WorkRow.saysStarted(nil))
    }
}
