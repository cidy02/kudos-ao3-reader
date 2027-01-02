import Testing
@testable import Kudos

@MainActor struct WorkPageExplainsTests {
    private func key(_ chapters: String, progress: Double?) -> Set<ChapterBarLayout.KeyPart> {
        ChapterBarModel.layout(chapters: chapters, progress: progress, weights: nil, scale: .card).keyParts
    }

    @Test func theKeyNamesOnlyWhatTheBarsDraw() {
        #expect(key("3/3", progress: nil) == [.posted])
        #expect(key("3/3", progress: 1).contains(.read))
        #expect(key("3/10", progress: nil) == [.posted, .notPosted])
        #expect(key("3/?", progress: nil) == [.posted, .moreToCome])
        #expect(key("3/10", progress: 0.5).isSuperset(of: [.read, .posted, .notPosted]))
        #expect(key("1/1", progress: nil).isEmpty)
    }

    @Test func aWorkNeverOpenedSaysHowLongItTakes() {
        let work = SavedWork(title: "The Long Frost", author: "fogandlamplight")
        work.chapters = "3/3"
        work.wordCount = 165_000
        let line = ResumeCardModel(work: work).unopenedLine
        #expect(line?.hasPrefix("About ") == true)
        #expect(line?.hasSuffix(" to read") == true)
        work.isFinished = true
        #expect(ResumeCardModel(work: work).unopenedLine == nil)
    }

    @Test func anImportedFileLeavesOutFiguresItCanNeverHave() {
        let cells = WorkDetailStats.cells(
            words: 900, chapters: "1/1", kudos: nil, kudosGiven: false, hits: nil, comments: nil,
            bookmarks: nil, published: "", updated: "", language: "English"
        )
        #expect(cells.count == 9)
        #expect(WorkDetailStats.possibleCells(cells, isImported: false).count == 9)
        #expect(WorkDetailStats.possibleCells(cells, isImported: true).map(\.label)
            == ["Words", "Chapters", "Language"])
    }
}
