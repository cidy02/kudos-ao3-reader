import SwiftUI
import Testing
#if os(iOS)
import UIKit
#endif
@testable import Kudos

/// The shared sliding pill background.
@MainActor
@Suite(.serialized)
struct PillGlideTests {
    /// One namespace per row: without it there is no slide, and two rows sharing one would slide
    /// a pill from the first row into the second.
    @Test func eachRowHasItsOwnNamespace() throws {
        let probe = NamespaceProbe()
        _ = ImageRenderer(content: HStack {
            Reader(name: "outside", probe: probe)
            HStack {
                Reader(name: "a", probe: probe)
                Reader(name: "b", probe: probe)
            }
            .pillGlideRow(selection: 0)
            Reader(name: "second", probe: probe).pillGlideRow(selection: 0)
        }).cgImage
        let a = try #require(probe.seen["a"] ?? nil)
        #expect(try #require(probe.seen["b"] ?? nil) == a)
        #expect(try #require(probe.seen["second"] ?? nil) != a)
        #expect(probe.seen["outside"] == .some(nil))
    }

    #if os(iOS)
    /// At rest: the selected pill has the fill, the others their resting fill, and labels show.
    @Test func onlyTheSelectedPillIsFilled() async throws {
        let stage = try Stage(selection: 1)
        defer { stage.close() }
        try await Task.sleep(for: .milliseconds(300))
        let frame = try stage.frame()
        #expect((0..<3).map(frame.fill) == [.resting, .highlight, .resting])
        #expect((0..<3).map(frame.label) == [.label, .label, .label])
        stage.model.selection = nil
        try await Task.sleep(for: .milliseconds(600))
        #expect(try (0..<3).map(stage.frame().fill) == [.resting, .resting, .resting])
    }

    /// Both ways past the middle pill: the highlight shows over its resting fill, never over its label.
    @Test(arguments: [(0, 2), (2, 0)])
    func theSlidePassesBetweenTheMiddlePillsFillAndLabel(_ from: Int, _ to: Int) async throws {
        let stage = try Stage(selection: from)
        defer { stage.close() }
        try await Task.sleep(for: .milliseconds(300))
        var crossings = 0
        var gapCrossings = 0
        var (start, end) = (from, to)
        // A busy machine can miss the few frames in the middle, so slide until some were seen.
        // Every second slide is the way back; only the way being tested is counted.
        for attempt in 0..<40 where crossings < 3 || gapCrossings < 1 {
            stage.model.selection = end
            let deadline = ContinuousClock.now + .milliseconds(600)
            while ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(4))
                let frame = try stage.frame()
                #expect(frame.label(1) == .label, "The highlight covered the middle label")
                if attempt.isMultiple(of: 2) {
                    if frame.fill(1) == .highlight { crossings += 1 }
                    if frame.gapAfter(0) == .highlight || frame.gapAfter(1) == .highlight { gapCrossings += 1 }
                }
            }
            #expect(try stage.frame().fill(end) == .highlight)
            swap(&start, &end)
        }
        #expect(crossings >= 3, "The highlight never showed over the middle pill's resting fill")
        #expect(gapCrossings >= 1, "The highlight never showed between two pills")
    }

    /// A pill narrower than the selected one masks only its own bounds, so the highlight still
    /// shows in the gaps on either side of it.
    @Test func theSlideShowsInTheGapsBesideANarrowerPill() async throws {
        let stage = try Stage(selection: 0, widths: [100, 40, 100])
        defer { stage.close() }
        try await Task.sleep(for: .milliseconds(300))
        var gapCrossings = 0
        var end = 2
        // A busy machine can miss the few frames in the middle, so slide until some were seen.
        for _ in 0..<40 where gapCrossings < 2 {
            stage.model.selection = end
            let deadline = ContinuousClock.now + .milliseconds(600)
            while ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(4))
                let frame = try stage.frame()
                #expect(frame.label(1) == .label, "The highlight covered the narrow pill's label")
                if frame.gapAfter(0) == .highlight || frame.gapAfter(1) == .highlight { gapCrossings += 1 }
            }
            #expect(try stage.frame().fill(end) == .highlight)
            end = 2 - end
        }
        #expect(gapCrossings >= 2, "The highlight never showed beside the narrow pill")
    }

    /// Reduce Motion: the first frame that changes has the new pill filled and the old one at rest,
    /// and nothing is ever drawn on the way.
    @Test(arguments: [(0, 2), (2, 0)])
    func reduceMotionSelectsTheNewPillAtOnce(_ from: Int, _ to: Int) async throws {
        let stage = try Stage(selection: from, reduceMotion: true)
        defer { stage.close() }
        try await Task.sleep(for: .milliseconds(300))
        try #require(stage.frame().fill(from) == .highlight)
        var (start, end) = (from, to)
        for _ in 0..<6 {
            stage.model.selection = end
            let deadline = ContinuousClock.now + .milliseconds(400)
            while ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(4))
                let frame = try stage.frame()
                let fills = [frame.fill(start), frame.fill(1), frame.fill(end)]
                #expect(
                    fills == [.highlight, .resting, .resting] || fills == [.resting, .resting, .highlight],
                    "The highlight was between two pills"
                )
                #expect([frame.gapAfter(0), frame.gapAfter(1)] == [.page, .page])
            }
            #expect(try stage.frame().fill(end) == .highlight)
            swap(&start, &end)
        }
    }

    @Observable
    final class Model {
        var selection: Int?
        init(selection: Int?) { self.selection = selection }
    }

    /// Three pills 40 high (60 wide unless given), 10 apart, with an opaque resting fill; the label
    /// is a 10-point block.
    private struct Pills: View {
        let model: Model
        let widths: [CGFloat]

        var body: some View {
            HStack(spacing: 10) {
                ForEach(0..<3, id: \.self) { index in
                    Button { model.selection = index } label: {
                        Color.black.frame(width: 10, height: 10)
                            .frame(width: widths[index], height: 40)
                            .pillGlideSelection(isSelected: model.selection == index) {
                                Rectangle().fill(Color.red)
                            }
                            .background(Color.blue)
                    }
                    .buttonStyle(.plain)
                }
            }
            .pillGlideRow(selection: model.selection)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color.white)
            .ignoresSafeArea()
        }
    }

    private enum Ink { case label, highlight, resting, page, other }

    private struct Frame {
        let image: CGImage
        let bytes: [UInt8]
        let widths: [Int]

        init(_ image: CGImage, widths: [Int]) throws {
            self.image = image
            self.widths = widths
            var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
            let context = try #require(CGContext(
                data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            self.bytes = bytes
        }

        func label(_ pill: Int) -> Ink { ink(x: origin(pill) + widths[pill] / 2) }
        /// Just beside the label, in the pill's middle.
        func fill(_ pill: Int) -> Ink { ink(x: origin(pill) + widths[pill] / 2 - 12) }
        func gapAfter(_ pill: Int) -> Ink { ink(x: origin(pill) + widths[pill] + 5) }

        private func origin(_ pill: Int) -> Int { widths.prefix(pill).reduce(0, +) + pill * 10 }

        private func ink(x: Int) -> Ink {
            let index = (20 * image.width + x) * 4
            let (red, green, blue) = (bytes[index], bytes[index + 1], bytes[index + 2])
            if red > 200, green > 200, blue > 200 { return .page }
            if red < 60, green < 60, blue < 60 { return .label }
            if red > 200, blue < 120 { return .highlight }
            if blue > 200, red < 120 { return .resting }
            return .other
        }
    }

    private final class Stage {
        let model: Model
        private let window: UIWindow
        private let widths: [Int]

        init(selection: Int?, widths: [Int] = [60, 60, 60], reduceMotion: Bool = false) throws {
            model = Model(selection: selection)
            self.widths = widths
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: widths.reduce(0, +) + 40, height: 60)
            window.rootViewController = UIHostingController(
                rootView: Pills(model: model, widths: widths.map { CGFloat($0) })
                    .environment(\.motionReduceMotionOverride, reduceMotion)
            )
            window.isHidden = false
            window.layoutIfNeeded()
        }

        func close() {
            window.isHidden = true
            window.rootViewController = nil
        }

        /// What is on screen now, mid-animation included.
        func frame() throws -> Frame {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
            }
            return try Frame(#require(image.cgImage), widths: widths)
        }
    }
    #endif

    private final class NamespaceProbe {
        var seen: [String: Namespace.ID?] = [:]
    }

    private struct Reader: View {
        let name: String
        let probe: NamespaceProbe
        @Environment(\.pillGlideNamespace) private var namespace

        var body: some View {
            probe.seen.updateValue(namespace, forKey: name)
            return Color.clear.frame(width: 10, height: 10)
        }
    }
}
