import Testing
@testable import Kudos

/// Which control each chapter editor sheet grows out of. Whether the zoom looks right is for a device.
@MainActor
struct ChapterEditorSheetOriginTests {
    @Test(arguments: [ChapterEditorSheetOrigin.more, .notesButton])
    func barButtonsAreOriginsOnlyOffTheRail(_ button: ChapterEditorSheetOrigin) {
        #expect(ChapterEditorSheetOrigin.barButton(button, onRail: false) == button)
        #expect(ChapterEditorSheetOrigin.barButton(button, onRail: true) == nil)
    }

    /// Format from •••, then again from the keys bar: the second panel has no button to grow out of,
    /// and a notes sheet asked for earlier keeps its own.
    @Test func theKeysBarClearsOnlyItsOwnSheet() {
        var askers = SheetAskers<ChapterEditorSheet, ChapterEditorSheetOrigin>()
        askers.ask(.notes, from: .statusLine)
        askers.ask(.formatPanel, from: .more)
        askers.ask(.formatPanel, from: nil)
        #expect(askers[.formatPanel] == nil)
        #expect(askers[.notes] == .statusLine)
    }
}
