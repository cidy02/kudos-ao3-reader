import Foundation
import Testing
@testable import Kudos

@MainActor
struct ReaderChapterEndFactsTests {
    private func section(_ index: Int, _ kind: ReaderSectionKind, story: Int? = nil) -> ReaderSection {
        ReaderSection(
            href: "s\(index).xhtml", title: "T\(index)", kind: kind,
            spineIndex: index, storyChapterIndex: story
        )
    }

    private var sections: [ReaderSection] {
        [section(0, .preface), section(1, .chapter, story: 1), section(2, .chapter, story: 2),
         section(3, .afterword)]
    }

    @Test func chapterEndNeedsAStoryChapterWithAnotherAfterIt() {
        let first = ReaderChapterEndFacts.chapterEnd(endingSpineIndex: 1, sections: sections)
        #expect(first == .init(spineIndex: 1, storyChapter: 1, nextSpineIndex: 2, nextStoryChapter: 2))
        // The last story chapter (an Afterword follows, not a chapter), front matter and
        // back matter never get the card.
        #expect(ReaderChapterEndFacts.chapterEnd(endingSpineIndex: 2, sections: sections) == nil)
        #expect(ReaderChapterEndFacts.chapterEnd(endingSpineIndex: 0, sections: sections) == nil)
        #expect(ReaderChapterEndFacts.chapterEnd(endingSpineIndex: 3, sections: sections) == nil)
        #expect(ReaderChapterEndFacts.chapterEnd(endingSpineIndex: nil, sections: sections) == nil)
        #expect(ReaderChapterEndFacts.chapterEnd(endingSpineIndex: 9, sections: sections) == nil)
    }

    /// A chapter split over three files: only the first is in the contents. The card used to
    /// open at the first file's end and turn straight to chapter 2, over the other two.
    @Test func aSplitChapterEndsWithItsLastFile() {
        let spine = [
            section(0, .preface), section(1, .chapter, story: 1), section(2, .other), section(3, .other),
            section(4, .chapter, story: 2), section(5, .other), section(6, .afterword)
        ]
        func end(_ index: Int) -> ReaderChapterEndFacts.ChapterEnd? {
            ReaderChapterEndFacts.chapterEnd(endingSpineIndex: index, sections: spine)
        }
        #expect(end(1) == nil)
        #expect(end(2) == nil)
        #expect(end(3) == .init(spineIndex: 3, storyChapter: 1, nextSpineIndex: 4, nextStoryChapter: 2))
        // The last chapter's own files, and a file that belongs to no chapter.
        #expect(end(4) == nil)
        #expect(end(5) == nil)
        let front = [section(0, .preface), section(1, .other), section(2, .chapter, story: 1)]
        #expect(ReaderChapterEndFacts.chapterEnd(endingSpineIndex: 1, sections: front) == nil)
    }

    /// Whatever the spine holds, a card's Continue turns to the very next file.
    @Test func theCardNeverSkipsAFile() {
        let kinds: [ReaderSectionKind] = [.preface, .summary, .chapter, .other, .afterword]
        for a in kinds { for b in kinds { for c in kinds { for d in kinds {
            var story = 0
            let spine = [a, b, c, d].enumerated().map { index, kind in
                if kind == .chapter { story += 1 }
                return section(index, kind, story: kind == .chapter ? story : nil)
            }
            for index in spine.indices {
                guard let end = ReaderChapterEndFacts.chapterEnd(endingSpineIndex: index, sections: spine)
                else { continue }
                #expect(end.spineIndex == index && end.nextSpineIndex == index + 1)
                #expect(end.nextStoryChapter == end.storyChapter + 1)
            }
        } } } }
    }

    @Test func nextChapterTitleKeepsAnExistingChapterPrefix() {
        #expect(ReaderChapterEndFacts.nextChapterTitle(number: 8, sectionTitle: "The Tide Table")
            == "Chapter 8: The Tide Table")
        #expect(ReaderChapterEndFacts.nextChapterTitle(number: 8, sectionTitle: "Chapter 8: The Tide Table")
            == "Chapter 8: The Tide Table")
        #expect(ReaderChapterEndFacts.nextChapterTitle(number: 8, sectionTitle: "  ") == "Chapter 8")
    }

    @Test func nextChapterTimeNeedsCountsThatLineUpWithTheChapters() {
        #expect(ReaderChapterEndFacts.nextChapterTime(
            chapterWordCounts: [1000, 3000, 3000], storyChapterTotal: 3, nextStoryChapter: 2) == "About 15 min")
        // Counts for a different number of chapters are never guessed from.
        #expect(ReaderChapterEndFacts.nextChapterTime(
            chapterWordCounts: [1000, 3000], storyChapterTotal: 3, nextStoryChapter: 2) == nil)
        #expect(ReaderChapterEndFacts.nextChapterTime(
            chapterWordCounts: [], storyChapterTotal: 0, nextStoryChapter: 1) == nil)
    }

    @Test func footerShowsPostedOnlyForAWorkInProgress() {
        #expect(ReaderChapterEndFacts.footer(chapter: 7, totalChapters: 20, postedChapters: 12)
            == "Chapter 7 of 20 · 12 posted")
        #expect(ReaderChapterEndFacts.footer(chapter: 7, totalChapters: 12, postedChapters: 12)
            == "Chapter 7 of 12")
        #expect(ReaderChapterEndFacts.footer(chapter: 7, totalChapters: nil, postedChapters: 0)
            == "Chapter 7")
        #expect(ReaderChapterEndFacts.footer(chapter: 7, totalChapters: nil, postedChapters: 12)
            == "Chapter 7 · 12 posted")
    }

    @Test func latestChapterLineNeverInventsATime() {
        #expect(ReaderChapterEndFacts.latestChapterLine(postedChapters: 15, totalChapters: 30, updated: "")
            == "Chapter 15 of 30 is the latest")
        #expect(ReaderChapterEndFacts.latestChapterLine(postedChapters: 15, totalChapters: nil, updated: "")
            == "Chapter 15 is the latest")
        #expect(ReaderChapterEndFacts.latestChapterLine(postedChapters: 0, totalChapters: 30, updated: "2026-11-03")
            == nil)
        let dated = ReaderChapterEndFacts.latestChapterLine(
            postedChapters: 15, totalChapters: 30, updated: "2026-11-03"
        )
        #expect(dated?.hasPrefix("Chapter 15 of 30 is the latest · updated ") == true)
        #expect(dated?.contains(" ago") == false)
    }

    @Test func endNoteIsReadFromAO3EndNotesMarkup() {
        let xhtml = """
        <html><body><div class="userstuff"><p>Story text.</p></div>
        <div class="end notes module" id="endnotes"><h3 class="heading">End Notes:</h3>
        <blockquote class="userstuff"><p>Thank you for every comment.</p></blockquote></div></body></html>
        """
        #expect(ReaderChapterEndFacts.endNote(fromChapterXHTML: xhtml) == "Thank you for every comment.")
        #expect(ReaderChapterEndFacts.endNote(fromChapterXHTML: "<html><body><p>Story</p></body></html>") == nil)
        #expect(ReaderChapterEndFacts.endNote(fromChapterXHTML: "") == nil)
        #expect(ReaderChapterEndFacts.endNote(
            fromChapterXHTML: "<div id=\"endnotes\"><h3>End Notes:</h3></div>") == nil)
    }

    @Test func caughtUpIsNeverClaimedByACopyThatIsBehindAO3() {
        #expect(ReaderChapterEndFacts.isCopyBehind(postedChapters: 13, epubStoryChapters: 12))
        #expect(!ReaderChapterEndFacts.isCopyBehind(postedChapters: 12, epubStoryChapters: 12))
        // Unknown counts never claim a gap.
        #expect(!ReaderChapterEndFacts.isCopyBehind(postedChapters: 13, epubStoryChapters: 0))
        #expect(!ReaderChapterEndFacts.isCopyBehind(postedChapters: 0, epubStoryChapters: 12))
        #expect(ReaderEndOfWorkFacts.heading(isComplete: false, copyBehind: true) == "End of this copy")
        #expect(ReaderEndOfWorkFacts.heading(isComplete: false, copyBehind: false) == "You're caught up")
        #expect(ReaderEndOfWorkFacts.heading(isComplete: true, copyBehind: true) == "The End")
        #expect(ReaderChapterEndFacts.latestChapterLine(
            postedChapters: 13, totalChapters: 20, updated: "", copyBehind: true)
            == "New chapters on AO3 · Chapter 13 of 20 is the latest")
    }

    @Test func convertedEndNotesCountOnlyWhenTheyTrailTheText() {
        let trailing = "<html><body><p>Story.</p><aside class=\"author-note\"><p>Thanks all.</p></aside></body></html>"
        #expect(ReaderChapterEndFacts.endNote(fromChapterXHTML: trailing) == "Thanks all.")
        let leading = "<html><body><aside class=\"author-note\"><p>Opening note.</p></aside><p>Story.</p></body></html>"
        #expect(ReaderChapterEndFacts.endNote(fromChapterXHTML: leading) == nil)
        let alone = "<html><body><aside class=\"author-note\"><p>Only.</p></aside></body></html>"
        #expect(ReaderChapterEndFacts.endNote(fromChapterXHTML: alone) == nil)
    }

    /// The note repeats a line of the story here, so only the place says which one is on the page.
    @Test func theNoteHoldsWhatIsInItAndNothingElse() {
        let xhtml = """
        <html><head><title>One</title></head><body><div class="userstuff"><p>Story text.</p><p>Thank\u{AD} you.</p></div>
        <div class="end notes module" id="endnotes"><h3 class="heading">End Notes:</h3>
        <blockquote class="userstuff"><p>Thank you.</p></blockquote></div><p>After it.</p></body></html>
        """
        func holds(_ offset: Int) -> Bool {
            ReaderChapterEndFacts.trailingEndNoteHolds(textAt: offset, chapterXHTML: xhtml)
        }
        // "Storytext." is 10 characters, "Thankyou." 9, "EndNotes:" 9.
        #expect(!holds(0))
        #expect(!holds(10))
        #expect(!holds(18))
        #expect(holds(19))
        #expect(holds(28))
        #expect(holds(36))
        #expect(!holds(37))
        #expect(!holds(500))
        let converted = """
        <html><body><aside class="author-note"><p>First.</p></aside><p>Story.</p>
        <aside class="author-note"><p>Last.</p></aside></body></html>
        """
        #expect(!ReaderChapterEndFacts.trailingEndNoteHolds(textAt: 0, chapterXHTML: converted))
        #expect(!ReaderChapterEndFacts.trailingEndNoteHolds(textAt: 11, chapterXHTML: converted))
        #expect(ReaderChapterEndFacts.trailingEndNoteHolds(textAt: 12, chapterXHTML: converted))
        #expect(!ReaderChapterEndFacts.trailingEndNoteHolds(textAt: 0, chapterXHTML: "<html><body><p>Story</p></body></html>"))
    }

    /// In an HTML copy the note is AO3's own block. An author's "endnotes" inside the story stays
    /// on the page, so a place in it is still there when the note is hidden.
    @Test func anHTMLCopysNoteIsOnlyTheArchivesOwn() {
        let page = """
        <html><head><title>One</title></head><body><div class="userstuff"><p>Story text.</p>
        <div class="endnotes"><p>A letter.</p></div></div>
        <div class="meta" id="endnotes1"><p>End Notes</p><blockquote class="userstuff"><p>Thanks.</p></blockquote></div>
        </body></html>
        """
        func holds(_ offset: Int, _ copy: ReaderCopy) -> Bool {
            ReaderChapterEndFacts.trailingEndNoteHolds(textAt: offset, chapterXHTML: page, copy: copy)
        }
        // "Storytext." is 10 characters, "Aletter." 8, "EndNotes" 8.
        #expect(!holds(0, .html))
        #expect(!holds(10, .html))
        #expect(!holds(17, .html))
        #expect(holds(18, .html))
        #expect(holds(26, .html))
        #expect(holds(10, .epub))
    }

    @Test func anOversizedChapterIsNotParsedForANote() {
        let big = "<div id=\"endnotes\"><p>Note</p></div>" + String(repeating: "x", count: ReaderChapterEndFacts.maxNoteSourceBytes)
        #expect(ReaderChapterEndFacts.endNote(fromChapterXHTML: big) == nil)
    }

    @Test func switchingAccountsNeverInheritsASubscribedAnswer() {
        // Nothing is known for a fresh model, whichever work or sign-in is asked about.
        let model = AO3WorkActionsModel()
        #expect(model.knownSubscribed(workID: 1, generation: 0) == nil)
        #expect(model.knownSubscribed(workID: 1, generation: 1) == nil)
    }
}
