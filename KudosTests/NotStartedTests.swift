import Testing
@testable import Kudos

@MainActor struct NotStartedTests {
    private func layout(_ chapters: String, progress: Double?, new: Int = 0) -> ChapterBarLayout {
        ChapterBarModel.layout(
            chapters: chapters, progress: progress, weights: nil, newChapterCount: new, scale: .row
        )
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
}
