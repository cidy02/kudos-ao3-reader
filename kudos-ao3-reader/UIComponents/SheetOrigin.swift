import SwiftUI

/// Wiring for a sheet that grows out of the control that opened it and shrinks back into
/// it on dismiss. The same system zoom as `WorkCardZoomTransition`, whose helpers do the
/// work here; this only carries the namespace from the presenting screen to both ends.
///
///     .sheet(isPresented: $showing) { SaveForm().sheetOriginDestination("save") }
///     // on the button, inside that screen:    .sheetOrigin("save")
///     // on the screen, outside the `.sheet`:  .sheetOriginScope()
///
/// - When a menu row, fan pill or context-menu row asked, the origin is the button that
///   opened the menu: the row is gone by the time the sheet opens.
/// - A `ToolbarItem` takes `toolbarZoomSource(_:in:)` instead (the Liquid Glass morph). The
///   screen then owns the `@Namespace` and passes it to `sheetOriginScope(_:)` too.
/// - A nil id, or no scope, is a plain sheet: use nil when nothing on screen asked
///   (a link, a notification). Keep the id fixed while the sheet is up; changing it to or
///   from nil rebuilds the sheet's content.
extension EnvironmentValues {
    /// Set once per presenting screen; read by its controls and its sheets.
    @Entry var sheetOriginNamespace: Namespace.ID? = nil
}

extension View {
    /// Gives this screen's controls and sheets one namespace of its own.
    func sheetOriginScope() -> some View { modifier(SheetOriginOwnScope()) }

    /// As above, for a screen that holds the namespace (its toolbar items need it).
    func sheetOriginScope(_ namespace: Namespace.ID) -> some View {
        environment(\.sheetOriginNamespace, namespace)
    }

    /// Marks this control as what a sheet with the same id grows out of.
    func sheetOrigin<ID: Hashable>(_ id: ID?) -> some View {
        modifier(SheetOriginSource(id: id))
    }

    /// Marks a sheet's root view as growing out of the control with the same id.
    func sheetOriginDestination<ID: Hashable>(_ id: ID?) -> some View {
        modifier(SheetOriginDestination(id: id))
    }
}

private struct SheetOriginOwnScope: ViewModifier {
    @Namespace private var namespace

    func body(content: Content) -> some View { content.sheetOriginScope(namespace) }
}

private struct SheetOriginSource<ID: Hashable>: ViewModifier {
    @Environment(\.sheetOriginNamespace) private var namespace
    let id: ID?

    func body(content: Content) -> some View {
        if let id {
            content.workCardZoomSource(id, in: namespace)
        } else {
            content
        }
    }
}

private struct SheetOriginDestination<ID: Hashable>: ViewModifier {
    @Environment(\.sheetOriginNamespace) private var namespace
    let id: ID?

    func body(content: Content) -> some View {
        if let id {
            content.workCardZoomDestination(id, in: namespace)
        } else {
            content
        }
    }
}
