import SwiftUI
import Testing
@testable import Kudos

/// The shared sliding pill background. The slide itself is for a device; these cover what it needs.
@MainActor
struct PillGlideTests {
    /// One namespace per row: without it there is no slide, and two rows sharing one would slide
    /// a pill from the first row into the second.
    @Test func eachRowHasItsOwnNamespace() throws {
        let probe = NamespaceProbe()
        render(HStack {
            Reader(name: "outside", probe: probe)
            HStack {
                Reader(name: "a", probe: probe)
                Reader(name: "b", probe: probe)
            }
            .pillGlideRow(selection: 0)
            Reader(name: "second", probe: probe).pillGlideRow(selection: 0)
        })
        let a = try #require(probe.seen["a"] ?? nil)
        #expect(try #require(probe.seen["b"] ?? nil) == a)
        #expect(try #require(probe.seen["second"] ?? nil) != a)
        #expect(probe.seen["outside"] == .some(nil))
    }

    /// Only the selected pill draws the fill.
    @Test func onlyTheSelectedPillIsFilled() {
        var filled: [Int] = []
        render(HStack {
            ForEach(0..<3, id: \.self) { index in
                Color.clear.frame(width: 10, height: 10)
                    .pillGlideSelection(isSelected: index == 1) {
                        FillProbe { filled.append(index) }
                    }
            }
        }
        .pillGlideRow(selection: 1))
        #expect(Set(filled) == [1])
    }

    private func render(_ view: some View) {
        _ = ImageRenderer(content: view).cgImage
    }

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

    private struct FillProbe: View {
        let onBody: () -> Void

        var body: some View {
            onBody()
            return Color.red
        }
    }
}
