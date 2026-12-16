import CoreGraphics
import Testing
@testable import Kudos

/// A cover title breaks only between words (owner, Kudos Next screenshot 2026-12-15:
/// a long word split letter by letter on a Home cover). Titles here are invented.
@MainActor
struct GeneratedCoverTitleFitTests {
    /// Home's cover cards, and the largest and smallest widths covers are drawn at.
    private let widths: [CGFloat] = [64, 112, 128, 150, 200]

    private func designed(_ width: CGFloat, _ base: CGFloat = 15) -> CGFloat { width / 112 * base }

    @Test func shortWordsKeepTheDesignedSize() {
        for width in widths {
            let size = GeneratedCoverTitleFit.fontSize(
                title: "A Map of Small Rooms", designedSize: designed(width), style: 1, columnWidth: width * 0.8
            )
            #expect(size == designed(width))
        }
    }

    @Test func aLongWordShrinksUntilItFitsTheColumn() {
        let title = "Accompanying Lanterns"
        for width in widths {
            for style in 0...2 {
                let tracking = style == 2 ? width / 112 * 0.6 : 0
                let column = width * 0.8
                let size = GeneratedCoverTitleFit.fontSize(
                    title: title, designedSize: designed(width), style: style,
                    columnWidth: column, tracking: tracking
                )
                #expect(size <= designed(width))
                let word = style == 2 ? "ACCOMPANYING" : "Accompanying"
                let drawn = GeneratedCoverTitleFit.width(of: word, size: size, style: style)
                    + tracking * CGFloat(word.count)
                // Fits unless the floor was reached.
                if size > designed(width) * GeneratedCoverTitleFit.minimumScale {
                    #expect(drawn <= column, "style \(style) at \(width)pt drew \(drawn) in \(column)")
                }
            }
        }
    }

    @Test func aKeyboardMashStopsAtTheFloor() {
        let size = GeneratedCoverTitleFit.fontSize(
            title: String(repeating: "w", count: 60), designedSize: 15, style: 0, columnWidth: 90
        )
        #expect(size == 15 * GeneratedCoverTitleFit.minimumScale)
    }

    @Test func linesMayBreakAfterHyphensAndSlashes() {
        #expect(GeneratedCoverTitleFit.breakableWords(in: "Well-Kept  Secrets/Lies")
            == ["Well-", "Kept", "Secrets/", "Lies"])
        #expect(GeneratedCoverTitleFit.breakableWords(in: "   ").isEmpty)
    }

    @Test func degenerateInputsKeepTheDesignedSize() {
        #expect(GeneratedCoverTitleFit.fontSize(title: "", designedSize: 15, style: 1, columnWidth: 90) == 15)
        #expect(GeneratedCoverTitleFit.fontSize(title: "Anything", designedSize: 15, style: 1, columnWidth: 0) == 15)
    }
}
