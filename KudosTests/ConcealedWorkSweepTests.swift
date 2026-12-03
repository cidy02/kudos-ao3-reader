#if os(iOS)

import Accessibility
import SwiftUI
import Testing
import UIKit
import Vision
@testable import Kudos

@MainActor
@Suite(.serialized)
struct ConcealedWorkSweepTests {
    @Test(arguments: ConcealedWorkSweepScreen.allCases)
    func concealedAndRelocked(_ screen: ConcealedWorkSweepScreen) async throws {
        let fixture = try ConcealedWorkSweepFixture(screen: screen)
        defer { fixture.cleanUp() }

        let defaults = UserDefaults.standard
        let biometricKey = "requireBiometricToReveal"
        let previousBiometric = defaults.object(forKey: biometricKey)
        defaults.set(false, forKey: biometricKey)
        defer { defaults.set(previousBiometric, forKey: biometricKey) }

        try await fixture.prepare(screen)
        let host = try SweepWindow(root: fixture.root(for: screen))
        defer { host.close() }

        let initiallyCovered = try await host.read(
            until: screen.hasCoverPlaceholder ? "Hidden mature work" : nil, attempts: 4
        )
        if screen.hasCoverPlaceholder {
            #expect(initiallyCovered.contains("Hidden mature work"), "\(screen) never showed the privacy cover")
        }
        let forbiddenText = fixture.forbiddenText(for: screen)
        check(initiallyCovered, for: forbiddenText, screen: screen, phase: "initially concealed")

        fixture.reveal()
        #expect(fixture.gate.hasActiveReveals)
        for control in screen.controls {
            let activated = try await host.activate(control)
            #expect(activated, "\(screen) could not reach the \(control) control")
            if !activated { break }
        }
        let opened = try await host.read(
            until: screen.revealedText, attempts: screen.needsReader || !screen.controls.isEmpty ? 12 : 3,
            minimumSheetDepth: screen.opensNestedSheet ? initiallyCovered.sheetDepth + 1 : 0
        )
        if screen.opensNestedSheet {
            #expect(opened.sheetDepth > initiallyCovered.sheetDepth, "\(screen) did not present its nested sheet")
        }
        #expect(opened.contains(screen.revealedText), "\(screen) never exposed its fixture after reveal")

        // MatureContentSnapshotCover invokes this on iOS when the app backgrounds.
        // Keep the same window and presentation alive while SwiftUI observes the lock.
        fixture.gate.handleScenePhase(.background)
        #expect(!fixture.gate.hasActiveReveals)
        let relocked = try await host.read(
            until: screen.hasCoverPlaceholder ? "Hidden mature work" : nil, attempts: 4
        )
        if screen.hasCoverPlaceholder {
            #expect(relocked.contains("Hidden mature work"), "\(screen) never showed the cover after lock")
        }
        check(relocked, for: forbiddenText, screen: screen, phase: "relocked")
    }

    // Positive controls for the scanner. The drawn Text is absent from accessibility,
    // and the VoiceOver data is absent from the painted text.
    @Test
    func observesPaintedTextAndVoiceOverMetadata() async throws {
        let host = try SweepWindow(root: AnyView(VStack {
            Text("ZZQ Painted Text 7741")
                .font(.title2)
                .accessibilityHidden(true)
            UILabelProbe()
                .frame(height: 35)
                .accessibilityHidden(true)
            Text("VoiceOver control")
                .accessibilityLabel("ZZQ Spoken Label 7742")
                .accessibilityValue("ZZQ Spoken Value 7743")
                .accessibilityHint("ZZQ Spoken Hint 7744")
        }))
        defer { host.close() }

        let surface = try await host.read()
        #expect(surface.paint.contains { $0.contains("Painted Text") })
        #expect(surface.labels.contains("ZZQ UIKit Label 7745"))
        #expect(surface.accessibility.contains("ZZQ Spoken Label 7742"))
        #expect(surface.accessibility.contains("ZZQ Spoken Value 7743"))
        #expect(surface.accessibility.contains("ZZQ Spoken Hint 7744"))
    }

    private func check(
        _ surface: SweepSurface, for forbiddenText: [String], screen: ConcealedWorkSweepScreen, phase: String
    ) {
        for (channel, strings) in surface.channels {
            let leaked = strings.filter { text in
                forbiddenText.contains { marker in
                    SweepSurface.matches(marker, in: text)
                }
            }
            #expect(leaked.isEmpty, "\(screen) [\(phase)] \(channel) exposed \(leaked)")
        }
    }
}

private struct UILabelProbe: UIViewRepresentable {
    func makeUIView(context: Context) -> UILabel {
        let label = UILabel()
        label.text = "ZZQ UIKit Label 7745"
        return label
    }

    func updateUIView(_ label: UILabel, context: Context) {}
}

private struct SweepSurface {
    var accessibility: Set<String> = []
    var labels: Set<String> = []
    var paint: Set<String> = []
    var buttons: [String: [NSObject]] = [:]
    var sheetDepth = 0

    var channels: [(String, Set<String>)] {
        [("VoiceOver", accessibility), ("UIKit text", labels), ("drawn text", paint)]
    }

    func contains(_ text: String) -> Bool {
        channels.contains { _, strings in strings.contains { Self.matches(text, in: $0) } }
    }

    static func matches(_ text: String, in candidate: String) -> Bool {
        candidate.localizedCaseInsensitiveContains(text)
    }

    mutating func visitViews(_ view: UIView, in window: UIWindow) {
        guard !view.isHidden, view.alpha > 0 else { return }
        if view.convert(view.bounds, to: window).intersects(window.bounds) {
            switch view {
            case let label as UILabel:
                if let text = label.text { labels.insert(text) }
            case let field as UITextField:
                if let text = field.text { labels.insert(text) }
                if let placeholder = field.placeholder { labels.insert(placeholder) }
            case let editor as UITextView:
                if let text = editor.text { labels.insert(text) }
            default: break
            }
        }
        for child in view.subviews { visitViews(child, in: window) }
    }

    mutating func visitAccessibility(_ object: NSObject, visited: inout Set<ObjectIdentifier>) {
        guard visited.insert(ObjectIdentifier(object)).inserted, !object.accessibilityElementsHidden else { return }
        if let view = object as? UIView, view.isHidden || view.alpha == 0 { return }

        collectAccessibilityStrings(from: object)
        // A combined element owns its spoken strings. Its UIKit implementation may
        // also retain decorative child views that VoiceOver never visits.
        guard !object.isAccessibilityElement else { return }
        if let elements = object.accessibilityElements {
            for element in elements {
                if let child = element as? NSObject { visitAccessibility(child, visited: &visited) }
            }
            return
        }
        let count = object.accessibilityElementCount()
        if count > 0, count != NSNotFound {
            for index in 0..<count {
                if let child = object.accessibilityElement(at: index) as? NSObject {
                    visitAccessibility(child, visited: &visited)
                }
            }
        } else if let view = object as? UIView {
            for child in view.subviews { visitAccessibility(child, visited: &visited) }
        }
    }
    private mutating func collectAccessibilityStrings(from object: NSObject) {
        for text in [object.accessibilityLabel, object.accessibilityValue, object.accessibilityHint,
                     object.accessibilityAttributedLabel?.string, object.accessibilityAttributedValue?.string,
                     object.accessibilityAttributedHint?.string].compactMap({ $0 }) {
            accessibility.insert(text)
        }
        if object.accessibilityTraits.contains(.button), let title = object.accessibilityLabel {
            buttons[title, default: []].append(object)
        }
        for action in object.accessibilityCustomActions ?? [] {
            accessibility.insert(action.name)
        }
        if let provider = object as? AXCustomContentProvider {
            let content = (provider.accessibilityCustomContentBlock ?? nil)?()
                ?? provider.accessibilityCustomContent ?? []
            for item in content {
                accessibility.insert(item.label)
                accessibility.insert(item.value)
            }
        }
    }
}

@MainActor
private final class SweepWindow {
    private let window: UIWindow
    private weak var previousKeyWindow: UIWindow?
    private let animationsWereEnabled: Bool

    init(root: AnyView) throws {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let foreground = scenes.first { $0.windows.contains(where: \.isKeyWindow) }
        let scene = try #require(foreground ?? scenes.first)
        previousKeyWindow = scene.windows.first(where: \.isKeyWindow)
        animationsWereEnabled = UIView.areAnimationsEnabled
        UIView.setAnimationsEnabled(false)
        window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: root)
        window.makeKeyAndVisible()
    }

    func close() {
        window.isHidden = true
        window.rootViewController = nil
        previousKeyWindow?.makeKey()
        UIView.setAnimationsEnabled(animationsWereEnabled)
    }

    func activate(_ title: String) async throws -> Bool {
        for attempt in 0..<6 {
            try await Task.sleep(for: .milliseconds(40))
            let (view, _) = try frontView()
            var surface = SweepSurface()
            var visited: Set<ObjectIdentifier> = []
            surface.visitAccessibility(view, visited: &visited)
            let matching = surface.buttons.filter { label, _ in
                SweepSurface.matches(title, in: label)
            }
            for button in matching.values.joined() where button.accessibilityActivate() {
                return true
            }
            if attempt > 0, let scroll = verticalScrollView(in: view) {
                let bottom = scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom
                let next = min(bottom, scroll.contentOffset.y + scroll.bounds.height * 0.7)
                scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: next), animated: false)
            }
        }
        return false
    }

    private func verticalScrollView(in view: UIView) -> UIScrollView? {
        guard !view.isHidden, view.alpha > 0 else { return nil }
        if let scroll = view as? UIScrollView, scroll.contentSize.height > scroll.bounds.height + 1 {
            return scroll
        }
        return view.subviews.lazy.compactMap { self.verticalScrollView(in: $0) }.first
    }

    private func frontView() throws -> (UIView, Int) {
        window.layoutIfNeeded()
        var depth = 0
        var controller = try #require(window.rootViewController)
        while let presented = controller.presentedViewController, !presented.isBeingDismissed {
            controller = presented
            depth += 1
        }
        let view = try #require(controller.viewIfLoaded)
        try #require(view.window === window, "The hosting view is detached")
        view.layoutIfNeeded()
        return (view, depth)
    }

    func read(
        until expected: String? = nil, attempts: Int = 1, minimumSheetDepth: Int = 0
    ) async throws -> SweepSurface {
        var surface = SweepSurface()
        for _ in 0..<attempts {
            // SwiftUI presentation, AX and Core Animation commit on the run loop.
            try await Task.sleep(for: .milliseconds(40))
            let (view, depth) = try frontView()

            surface = SweepSurface(sheetDepth: depth)
            surface.visitViews(view, in: window)
            var visited: Set<ObjectIdentifier> = []
            surface.visitAccessibility(view, visited: &visited)

            // SwiftUI Text usually has no UILabel. OCR the actual composited view
            // so an accessibility-hidden label can still fail the visual check.
            let format = UIGraphicsImageRendererFormat()
            format.scale = min(window.screen.scale, 2)
            var didDraw = false
            let image = UIGraphicsImageRenderer(bounds: view.bounds, format: format).image { _ in
                didDraw = view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
            }
            try #require(didDraw, "UIKit did not draw the hosting view")
            let rendered = try #require(image.cgImage)
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .fast
            request.usesLanguageCorrection = false
            try VNImageRequestHandler(cgImage: rendered).perform([request])
            surface.paint = Set((request.results ?? []).compactMap { $0.topCandidates(1).first?.string })

            if depth >= minimumSheetDepth, expected.map(surface.contains) ?? true { break }
        }
        return surface
    }
}

#endif
