import SwiftUI

/// The sheets Work Detail presents because the reader tapped something on the page.
enum WorkDetailSheet: Hashable, Identifiable {
    case addToCollection, addToQueue, epubExport, myCopy, downloadedDate, stopped, seriesPrompt

    var id: Self { self }
}

/// What those sheets grow out of. String ids, because `ActionToolbar` marks its button with one.
enum WorkDetailSheetOrigin: String, Hashable {
    /// The ••• button, for every row of its menu: the row is gone by the time the sheet opens.
    case more
    /// The My copy card's own buttons.
    case downloaded, collections, queues, storage

    /// On the Duo rail ••• shares one group with the star, which is no zoom source.
    static func menu(onRail: Bool) -> WorkDetailSheetOrigin? { onRail ? nil : .more }

    /// The button in a My copy cell; nil where the cell opens no sheet.
    static func cell(_ kind: WorkDetailPresentation.MyCopyRow.Kind) -> WorkDetailSheetOrigin? {
        switch kind {
        case .downloaded: .downloaded
        case .collections: .collections
        case .queues: .queues
        case .progress, .file, .tags: nil
        }
    }
}

/// Favorite and •••, with ••• marked as what its menu's sheets grow out of.
/// `ActionToolbar` marks only its first button, so off the rail ••• is a toolbar of its own.
struct WorkDetailToolbar: ToolbarContent {
    let favorite: AnyView
    let more: AnyView
    let namespace: Namespace.ID

    @Environment(\.duoLayout) private var duoLayout

    var body: some ToolbarContent {
        if duoLayout.usesSingleRailActionGroup {
            ActionToolbar(items: [favorite, more])
        } else {
            ActionToolbar(items: [favorite])
            ToolbarSpacer(.fixed, placement: .primaryAction)
            ActionToolbar(items: [more], firstItemZoom: (WorkDetailSheetOrigin.more.rawValue, namespace))
        }
    }
}
