import Foundation
import Testing
@testable import Kudos

/// Bar heights when only some chapters have a measured length. A work that gained
/// chapters after its download used to lose every height (all bars one height);
/// now the measured chapters keep theirs and the rest draw at the average.
struct ChapterBarPartialLengthsTests {
    @Test func newChaptersAfterTheDownloadKeepTheKnownHeights() {
        let items = ChapterBarGeometry.items(
            planned: nil, posted: 5, progress: nil, weights: [1, 1, 1], heights: [100, 300, 200]
        )
        #expect(items.prefix(5).map(\.weight) == [100, 300, 200, 200, 200])
    }

    @Test func aZeroWordChapterDoesNotFlattenTheRest() {
        let items = ChapterBarGeometry.items(
            planned: 3, posted: 3, progress: nil, weights: [1, 1, 1], heights: [120, 0, 360]
        )
        #expect(items.map(\.weight) == [120, 240, 360])
    }

    @Test func moreLengthsThanChaptersStayOneHeight() {
        let items = ChapterBarGeometry.items(
            planned: 2, posted: 2, progress: nil, weights: nil, heights: [100, 300, 200]
        )
        #expect(items.map(\.weight) == [1, 1])
    }

    @Test func exactLengthsAreUnchanged() {
        let items = ChapterBarGeometry.items(
            planned: 4, posted: 3, progress: 0.5, weights: [1, 1, 2], heights: [100, 300, 50]
        )
        #expect(items.map(\.weight) == [100, 300, 50, 150])
    }

    @Test func noLengthsStayOneHeight() {
        let items = ChapterBarGeometry.items(planned: 3, posted: 3, progress: nil, weights: nil)
        #expect(items.map(\.weight) == [1, 1, 1])
    }
}

extension ChapterBarPartialLengthsTests {
    /// One measured block against several posted chapters is a failed chapter split
    /// (a PDF with no recognizable headings), not one long chapter plus new ones.
    @Test func oneLengthForManyChaptersStaysOneHeight() {
        let items = ChapterBarGeometry.items(
            planned: 4, posted: 4, progress: nil, weights: nil, heights: [9_000]
        )
        #expect(items.map(\.weight) == [1, 1, 1, 1])
    }
}
