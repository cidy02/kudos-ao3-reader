import Foundation
import Testing
@testable import Kudos

struct CommentsHeaderLayoutTests {
    @Test func metaLineWithAllFieldsLoggedIn() {
        let data = CommentsHeaderLayout.metaLineData(
            totalComments: 286,
            threads: 12,
            mine: 1,
            isLoggedIn: true,
            latestRelativeText: "20h ago"
        )
        #expect(data.commentsText == "286 comments")
        #expect(data.threadsText == "12 threads")
        #expect(data.yoursText == "1 yours")
        #expect(data.isYoursHighlighted == true)
        #expect(data.latestText == "latest 20h ago")
        #expect(data.fullFormattedLine == "286 comments · 12 threads · 1 yours · latest 20h ago")
    }

    @Test func metaLineZeroYoursLoggedIn() {
        let data = CommentsHeaderLayout.metaLineData(
            totalComments: 10,
            threads: 3,
            mine: 0,
            isLoggedIn: true,
            latestRelativeText: "2d ago"
        )
        #expect(data.yoursText == "0 yours")
        #expect(data.isYoursHighlighted == false)
        #expect(data.fullFormattedLine == "10 comments · 3 threads · 0 yours · latest 2d ago")
    }

    @Test func metaLineSignedOutOmitYours() {
        let data = CommentsHeaderLayout.metaLineData(
            totalComments: 50,
            threads: 5,
            mine: 2,
            isLoggedIn: false,
            latestRelativeText: "1h ago"
        )
        #expect(data.yoursText == nil)
        #expect(data.isYoursHighlighted == false)
        #expect(data.fullFormattedLine == "50 comments · 5 threads · latest 1h ago")
    }

    @Test func metaLineSingularCounts() {
        let data = CommentsHeaderLayout.metaLineData(
            totalComments: 1,
            threads: 1,
            mine: 1,
            isLoggedIn: true,
            latestRelativeText: nil
        )
        #expect(data.commentsText == "1 comment")
        #expect(data.threadsText == "1 thread")
        #expect(data.yoursText == "1 yours")
        #expect(data.latestText == nil)
        #expect(data.fullFormattedLine == "1 comment · 1 thread · 1 yours")
    }

    @Test func totalChaptersFromRawString() {
        #expect(CommentsHeaderLayout.totalChaptersCount(chapters: [], chaptersLoaded: false, rawChapters: "7/20") == 20)
        #expect(CommentsHeaderLayout.totalChaptersCount(chapters: [], chaptersLoaded: false, rawChapters: " 12/24 ") == 24)
        #expect(CommentsHeaderLayout.totalChaptersCount(chapters: [], chaptersLoaded: false, rawChapters: "15") == 15)
        #expect(CommentsHeaderLayout.totalChaptersCount(chapters: [], chaptersLoaded: false, rawChapters: "3/?") == nil)
        #expect(CommentsHeaderLayout.totalChaptersCount(chapters: [], chaptersLoaded: false, rawChapters: "") == nil)
    }

    @Test func totalChaptersFromRawTakesPrecedenceOverLoadedList() {
        let list = [
            AO3ChapterRef(id: 101, position: 1, title: "Ch 1"),
            AO3ChapterRef(id: 102, position: 2, title: "Ch 2")
        ]
        #expect(CommentsHeaderLayout.totalChaptersCount(chapters: list, chaptersLoaded: true, rawChapters: "2/10") == 10)
    }

    @Test func totalChaptersFallbackToLoadedListWhenRawEmpty() {
        let list = [
            AO3ChapterRef(id: 101, position: 1, title: "Ch 1"),
            AO3ChapterRef(id: 102, position: 2, title: "Ch 2")
        ]
        #expect(CommentsHeaderLayout.totalChaptersCount(chapters: list, chaptersLoaded: true, rawChapters: "") == 2)
    }

    @Test func chapterSubtitleByChapter() {
        let chapter = AO3ChapterRef(id: 700, position: 7, title: "Seven")
        let subWithTotal = CommentsHeaderLayout.chapterSubtitle(
            scope: .byChapter,
            selectedChapter: chapter,
            totalChapters: 20
        )
        #expect(subWithTotal == "Chapter 7 of 20")

        let subWithoutTotal = CommentsHeaderLayout.chapterSubtitle(
            scope: .byChapter,
            selectedChapter: chapter,
            totalChapters: nil
        )
        #expect(subWithoutTotal == "Chapter 7")

        let subMalformedTotal = CommentsHeaderLayout.chapterSubtitle(
            scope: .byChapter,
            selectedChapter: chapter,
            totalChapters: 3
        )
        #expect(subMalformedTotal == "Chapter 7")
    }

    @Test func chapterSubtitleAllScopeReturnsNil() {
        let chapter = AO3ChapterRef(id: 700, position: 7, title: "Seven")
        let sub = CommentsHeaderLayout.chapterSubtitle(
            scope: .all,
            selectedChapter: chapter,
            totalChapters: 20
        )
        #expect(sub == nil)
    }

    /// The Comments screen's cover, decided by the shared boundary since T-600 (it replaced
    /// `CommentsHeaderLayout.isWorkConcealed`): the same cases, through the target Comments builds.
    @MainActor
    @Test func matureWorkConcealment() {
        func target(_ rating: String) -> WorkPrivacyTarget {
            var remote = AO3WorkSummary.subscription(id: 9_100, title: "Remote", authors: [])
            remote.rating = rating
            return .work(CanonicalWork(local: nil, remote: remote))
        }
        let gate = PrivacyGate()
        #expect(target("Mature").concealedTarget(gate: gate, enabled: true) != nil)
        #expect(target("Explicit").concealedTarget(gate: gate, enabled: true) != nil)
        #expect(target("General Audiences").concealedTarget(gate: gate, enabled: true) == nil)
        #expect(target("Teen And Up Audiences").concealedTarget(gate: gate, enabled: true) == nil)
        #expect(target("Mature").concealedTarget(gate: gate, enabled: false) == nil)
        // A rating not known yet counts as covered (house rule since T-600; it was uncovered before).
        #expect(target("").concealedTarget(gate: gate, enabled: true) != nil)
        let key = "requireBiometricToReveal", previous = UserDefaults.standard.object(forKey: key)
        UserDefaults.standard.set(false, forKey: key)   // reveal would otherwise ask for Face ID
        defer { UserDefaults.standard.set(previous, forKey: key) }
        target("Mature").reveal(using: gate)
        #expect(target("Mature").concealedTarget(gate: gate, enabled: true) == nil)
    }

    @Test func shortChapterLabelUsesBoardForm() {
        #expect(CommentsHeaderLayout.shortChapterLabel("Chapter 7") == "Ch 7")
        #expect(CommentsHeaderLayout.shortChapterLabel("Chapter 12: The Flats") == "Ch 12")
        #expect(CommentsHeaderLayout.shortChapterLabel("Prologue") == "Prologue")
        #expect(CommentsHeaderLayout.shortChapterLabel("Chapter ") == "Chapter ")
    }

    @Test func shortCommentAgeUsesBoardUnits() {
        #expect(AO3CommentTimestamp.shortAge(seconds: 5) == "now")
        #expect(AO3CommentTimestamp.shortAge(seconds: 5 * 60) == "5m")
        #expect(AO3CommentTimestamp.shortAge(seconds: 20 * 3600) == "20h")
        #expect(AO3CommentTimestamp.shortAge(seconds: 2 * 86_400) == "2d")
        #expect(AO3CommentTimestamp.shortAge(seconds: 125 * 86_400) == "4mo")
        #expect(AO3CommentTimestamp.shortAge(seconds: 800 * 86_400) == "2y")
        #expect(AO3CommentTimestamp.shortText(rawText: "garbled", date: nil) == "garbled")
    }
}
