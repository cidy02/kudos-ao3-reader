import Testing
@testable import Kudos

struct ReaderChapterTitlesTests {
    private let lampAndStep = ReaderChapterTitles(["Chapter 1: The Lamp", "Chapter 2: The Step"])

    @Test func aTitleSaysWhatItNames() {
        #expect(ReaderChapterTitles.meaning(of: " Preface ") == .preface)
        #expect(ReaderChapterTitles.meaning(of: "Summary") == .preface)
        #expect(ReaderChapterTitles.meaning(of: "Afterword") == .afterword)
        #expect(ReaderChapterTitles.meaning(of: "Chapter 3") == .numbered(3, name: nil))
        #expect(ReaderChapterTitles.meaning(of: "Chapter 3:  The\nLamp") == .numbered(3, name: "the lamp"))
        #expect(ReaderChapterTitles.meaning(of: "Chapter 3 and after") == .onlyChapter)
        #expect(ReaderChapterTitles.meaning(of: "The Ch 3 Incident") == .onlyChapter)
        #expect(ReaderChapterTitles.meaning(of: "Section 4") == .unknown)
        #expect(ReaderChapterTitles.meaning(of: "") == .unknown)
    }

    @Test func aChapterIsFoundByNameThenNumber() {
        #expect(lampAndStep.number(for: "Chapter 2: The Step") == 2)
        #expect(lampAndStep.number(for: "Chapter 2: An Older Name") == 2)
        #expect(lampAndStep.number(for: "Chapter 2") == 2)
        #expect(lampAndStep.number(for: "Chapter 9") == nil)
        #expect(lampAndStep.number(for: "", was: 2) == 2)
        #expect(lampAndStep.number(for: "", was: 3) == nil)
    }

    @Test func aNamedChapterIsFollowedWhenAnotherGoesInBeforeIt() {
        let now = ReaderChapterTitles(["Chapter 1: The Lamp", "Chapter 2: The Letter", "Chapter 3: The Step"])
        #expect(now.number(for: "Chapter 2: The Step", was: 2) == 3)
        #expect(now.number(for: "Chapter 1: The Lamp", was: 1) == 1)
    }

    @Test func ofTwoChaptersWithOneNameItIsTheNearest() {
        let now = ReaderChapterTitles([
            "Chapter 1: Interlude", "Chapter 2: The Lamp", "Chapter 3: The Step", "Chapter 4: Interlude"
        ])
        #expect(now.number(for: "Chapter 3: Interlude", was: 3) == 4)
        #expect(now.number(for: "Chapter 1: Interlude", was: 1) == 1)
    }

    @Test func aOneChapterWorksChapterIsItsFirstOnceItGrows() {
        #expect(ReaderChapterTitles(["Two Nights"]).number(for: "Two Nights") == 1)
        let grown = ["Chapter 1", "Chapter 2: Two Nights"]
        #expect(ReaderChapterTitles(grown, workTitle: "Two Nights").number(for: "Two Nights") == 1)
        // A work can be called "Chapter 22". Its page's own name says it was chapter 1.
        #expect(ReaderChapterTitles(["Chapter 22"]).number(for: "Chapter 22") == 1)
        #expect(ReaderChapterTitles(["Chapter 1", "Chapter 2"]).number(for: "Chapter 22", was: 1) == 1)
    }

    @Test func aTitleThatIsNoHeadingIsLookedForByNameAndNotGuessedAt() {
        let titles = ReaderChapterTitles(["Chapter 1: The Lamp", "Chapter 2: The Step"], workTitle: "Two Nights")
        #expect(titles.number(for: "The Step") == 2)
        #expect(titles.number(for: "5. The Storm") == nil)
        #expect(titles.number(for: "Two Nights") == 1)
        #expect(titles.lacksName(in: "Chapter 2: The Letter"))
        #expect(!titles.lacksName(in: "Chapter 9: The Step") && !titles.lacksName(in: "Chapter 9"))
    }
}
