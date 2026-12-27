#if os(iOS)

import SwiftUI
import Testing
import UIKit
@testable import Kudos

/// That the modifiers behind the sheet zoom and the button glass are really on their views. How
/// either looks is for a device.
@MainActor
@Suite(.serialized)
struct SheetZoomAndGlassWiringTests {
    /// Three sheets the My copy card opens. Not covered: "Storage and History", which takes no
    /// press from inside the test process, and the ••• menu's sheets, because a native menu can't
    /// be opened in a hosted window.
    @Test(arguments: ["Add collections", "Add queues", "Edit downloaded"])
    func theSheetZoomsOutOfItsButton(_ button: String) async throws {
        let fixture = try ConcealedWorkSweepFixture(screen: .localDetails)
        defer { fixture.cleanUp() }
        fixture.work.rating = "General Audiences"
        let suite = "SheetZoomAndGlassWiringTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "workDetailMyCopyExpanded")
        let page = NavigationStack { WorkDetailView(work: fixture.work, isLibraryPane: true) }
            .defaultAppStorage(defaults)
        // Tall enough for the whole page, so the card's buttons exist without scrolling to them.
        let host = try SweepWindow(root: fixture.root(hosting: page), size: CGSize(width: 390, height: 2400))
        defer { host.close() }

        let pressed = try await host.activate(button)
        try #require(pressed)
        try await host.waitForSheetDepth(1)
        let sheet = try #require(host.window.rootViewController?.presentedViewController)
        #expect(sheet.preferredTransition != nil, "The sheet does not grow out of its button")
    }

    /// What the test above relies on: SwiftUI gives a sheet no transition of its own.
    @Test func aPlainSheetHasNoTransition() async throws {
        let host = try SweepWindow(root: AnyView(Color.clear.sheet(isPresented: .constant(true)) { Text("Sheet") }))
        defer { host.close() }
        try await host.waitForSheetDepth(1)
        let sheet = try #require(host.window.rootViewController?.presentedViewController)
        #expect(sheet.preferredTransition == nil)
    }

    /// Glass samples what is behind it through a backdrop layer, and adds layers that the flat
    /// fill hasn't got. Without `.glassEffect` there is no backdrop and the two trees are the same.
    /// Skipped where the reader's settings turn glass off (`KudosButtonStyle.usesGlass`).
    @Test(
        .enabled(if: !UIAccessibility.isReduceTransparencyEnabled && !UIAccessibility.isDarkerSystemColorsEnabled),
        arguments: [KudosButtonStyle.Variant.primary, .secondary, .onGradient]
    )
    func theButtonIsDrawnInGlass(_ variant: KudosButtonStyle.Variant) async throws {
        let glass = try await layers(of: variant, onGlassPanel: false)
        let flat = try await layers(of: variant, onGlassPanel: true)
        #expect(glass.contains { $0.contains("Backdrop") }, "No glass in \(glass)")
        #expect(glass != flat, "The glass button is drawn like the flat one")
    }

    private func layers(of variant: KudosButtonStyle.Variant, onGlassPanel: Bool) async throws -> [String] {
        let button = Button("Go") {}
            .buttonStyle(KudosButtonStyle(variant: variant))
            .environment(\.isOnGlassPanel, onGlassPanel)
            .environment(ThemeManager())
        let host = try SweepWindow(root: AnyView(button))
        defer { host.close() }
        try await Task.sleep(for: .milliseconds(300))
        func classes(in layer: CALayer) -> [String] {
            [String(describing: type(of: layer))] + (layer.sublayers ?? []).flatMap(classes)
        }
        return classes(in: host.window.layer)
    }
}

#endif
