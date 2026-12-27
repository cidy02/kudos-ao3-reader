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

    /// A word that already fits keeps the designed size exactly: the measurement is
    /// not rounded up at a tiny size first, which shrank covers that fit.
    @Test func aWordThatJustFitsIsNotShrunk() {
        for style in 0...2 {
            let word = style == 2 ? "LANTERNS" : "Lanterns"
            let fitted = GeneratedCoverTitleFit.width(of: word, size: 22, style: style)
            let column = fitted / GeneratedCoverTitleFit.safety + 0.5
            let size = GeneratedCoverTitleFit.fontSize(
                title: "Lanterns", designedSize: 22, style: style, columnWidth: column
            )
            #expect(size == 22, "style \(style)")
        }
    }

    /// Titles written without spaces break between characters, so they are not shrunk
    /// as one long word.
    @Test func scriptsWithoutSpacesBreakBetweenCharacters() {
        #expect(GeneratedCoverTitleFit.breakableWords(in: "灯台の夜") == ["灯", "台", "の", "夜"])
        #expect(GeneratedCoverTitleFit.breakableWords(in: "Night 灯台") == ["Night", "灯", "台"])
        let size = GeneratedCoverTitleFit.fontSize(
            title: "灯台守の長い夜と小さな舟", designedSize: 22, style: 1, columnWidth: 90
        )
        #expect(size == 22)
        #expect(GeneratedCoverTitleFit.breakableWords(in: "마법사의긴밤")
            == ["마", "법", "사", "의", "긴", "밤"])
        let korean = GeneratedCoverTitleFit.fontSize(
            title: "마법사의긴밤", designedSize: 22, style: 1, columnWidth: 90
        )
        #expect(korean == 22)
    }

    /// Bold Text draws a heavier weight, so a long word shrinks at least as far.
    @Test func boldTextMeasuresTheHeavierWeight() {
        for style in 0...2 {
            let regular = GeneratedCoverTitleFit.fontSize(
                title: "Accompanying Lanterns", designedSize: 15, style: style, columnWidth: 90
            )
            let bold = GeneratedCoverTitleFit.fontSize(
                title: "Accompanying Lanterns", designedSize: 15, style: style, columnWidth: 90, boldText: true
            )
            #expect(bold <= regular, "style \(style)")
            #expect(
                GeneratedCoverTitleFit.width(of: "Accompanying", size: 15, style: style, bold: true)
                    >= GeneratedCoverTitleFit.width(of: "Accompanying", size: 15, style: style)
            )
        }
    }

    #if canImport(AppKit)
    /// Style 1 is semibold serif italic. The measurement has to keep that weight:
    /// AppKit's `withSymbolicTraits` drops it and the word is measured too narrow.
    @Test func italicSerifKeepsTheSemiboldWeight() {
        let word = "Accompanying" as NSString
        let drawn = GeneratedCoverTitleFit.width(of: "Accompanying", size: 22, style: 1)
        let base = NSFont.systemFont(ofSize: 22, weight: .semibold)
        var descriptor = base.fontDescriptor
        if let serif = descriptor.withDesign(.serif) { descriptor = serif }
        var traits = descriptor.object(forKey: .traits) as? [NSFontDescriptor.TraitKey: Any] ?? [:]
        traits[.symbolic] = descriptor.symbolicTraits.union(.italic).rawValue
        traits[.weight] = NSFont.Weight.semibold.rawValue
        let kept = NSFont(descriptor: descriptor.addingAttributes([.traits: traits]), size: 22) ?? base
        let keptWidth = ceil(word.size(withAttributes: [.font: kept]).width)
        #expect(drawn == keptWidth)
    }
    #endif

    @Test func degenerateInputsKeepTheDesignedSize() {
        #expect(GeneratedCoverTitleFit.fontSize(title: "", designedSize: 15, style: 1, columnWidth: 90) == 15)
        #expect(GeneratedCoverTitleFit.fontSize(title: "Anything", designedSize: 15, style: 1, columnWidth: 0) == 15)
    }
}
