import SwiftUI

/// The sheets the chapter editor presents that a control on its screen can ask for.
enum ChapterEditorSheet: Hashable {
    case formatPanel, notes, annotation, betaReading, post
}

/// What those sheets grow out of. The keys bar above the keyboard is not here: it lives in the
/// keyboard's own window, so nothing in this screen can zoom out of it.
enum ChapterEditorSheetOrigin: String, Hashable {
    /// The ••• button, for every row of its menu.
    case more
    /// The Notes button in the bar.
    case notesButton
    /// The "1 note · 1 TK · Saved" text under the chapter.
    case statusLine

    /// A bar button is no zoom source on the Duo rail, where the actions share one group.
    static func barButton(_ button: ChapterEditorSheetOrigin, onRail: Bool) -> ChapterEditorSheetOrigin? {
        onRail ? nil : button
    }
}
