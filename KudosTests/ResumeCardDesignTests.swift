import CoreGraphics
import Foundation
import Testing
@testable import Kudos

@MainActor struct ResumeCardDesignTests {
    private func model(chapters: String, words: Int, finished: Bool = false) -> ResumeCardModel {
        let work = SavedWork(title: "The Long Frost", author: "fogandlamplight")
        work.chapters = chapters
        work.wordCount = words
        work.isFinished = finished
        return ResumeCardModel(work: work)
    }

    @Test func aOneShotSaysTheTimeLeft() {
        let minutes = ReadingQueueFacts.estimatedMinutes(wordCount: 10_000) ?? 0
        let time = ReadingQueueFacts.readingTimeEstimate(minutes: minutes) ?? ""
        #expect(model(chapters: "1/1", words: 10_000).oneShotLine == "One-shot · \(time) left")
        #expect(model(chapters: "1/1", words: 10_000, finished: true).oneShotLine == "One-shot · finished")
        #expect(model(chapters: "1/1", words: 0).oneShotLine == "One-shot")
    }

    @Test func onlyAWorkMarkedOneOfOneIsAOneShot() {
        #expect(model(chapters: "1/?", words: 5_000).oneShotLine == nil)
        #expect(model(chapters: "1/3", words: 5_000).oneShotLine == nil)
        #expect(model(chapters: "3/3", words: 5_000).oneShotLine == nil)
    }

    @Test func aTitleShrinksUntilItsLongestWordFitsAndNoFurtherThanElevenPoints() {
        let short = CoverTitleFit.fit("The Long Frost", style: 0, designSize: 30, width: 224)
        #expect(short.size == 30 && short.wordsFit)
        let long = CoverTitleFit.fit("An Extraordinarily Quiet Year", style: 0, designSize: 30, width: 112)
        #expect(long.size < 30 && long.size >= 11)
        let endless = CoverTitleFit.fit(String(repeating: "a", count: 60), style: 0, designSize: 15, width: 112)
        #expect(endless.size == 11 && !endless.wordsFit)
        // A thumbnail already drawn under 11 pt is not enlarged.
        #expect(CoverTitleFit.fit("Extraordinarily", style: 0, designSize: 7, width: 56).size == 7)
    }

    @Test func theRingOnlyRunsWhenADrawnValueMoved() {
        func runs(_ drawn: Double?, _ to: Double, reduce: Bool = false, low: Bool = false) -> Bool {
            ResumeRingArc.animates(from: drawn, to: to, reduceMotion: reduce, lowPower: low)
        }
        #expect(runs(0.2, 0.3))
        #expect(!runs(nil, 0.3))
        #expect(!runs(0.3, 0.3))
        #expect(!runs(0.2, 0.3, reduce: true))
        #expect(!runs(0.2, 0.3, low: true))
    }

    /// Every hue, the lightest ground a drawn cover or a collection's can have,
    /// with the motif behind the words and under the buttons' pale fill.
    @Test func cardWordsClearFourPointFiveToOneOnTheLightestAndDarkestCoverColour() {
        func linear(_ value: Double) -> Double {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        func luminance(_ rgb: [Double]) -> Double {
            0.2126 * linear(rgb[0]) + 0.7152 * linear(rgb[1]) + 0.0722 * linear(rgb[2])
        }
        let shade = 1 - WorkCoverCardBackground.resumeScrimOpacity
        let motif = 0.55 * WorkCoverCardBackground.ink
        for hue in 0..<360 {
            for (lightness, chroma) in [(0.50, 0.09), (0.27, 0.08)] {
                let (red, green, blue) = GeneratedCoverView.rgb(lightness, chroma, Double(hue))
                for motifAlpha in [0, motif] {
                    let ground = [red, green, blue].map { ($0 + motifAlpha * (1 - $0)) * shade }
                    // Plain text at its faintest, then white words on the button fill.
                    let faint = ground.map { 0.85 + 0.15 * $0 }
                    #expect((luminance(faint) + 0.05) / (luminance(ground) + 0.05) >= 4.5, "\(hue)")
                    let button = ground.map { $0 + 0.18 * (1 - $0) }
                    #expect(1.05 / (luminance(button) + 0.05) >= 4.5, "\(hue)")
                }
            }
        }
    }
}
