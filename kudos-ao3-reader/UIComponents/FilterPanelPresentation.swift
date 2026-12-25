import SwiftUI

#if os(iOS)
nonisolated enum FilterPanelPlacement: Equatable {
    case inspector, formSheet, compactSheet

    static func resolve(
        duoLayout: DuoLayoutSignal, isWide: Bool, isDocked: Bool, presentsUprightDuoAsForm: Bool
    ) -> Self {
        if isDocked { return .inspector }
        if presentsUprightDuoAsForm, duoLayout.isUprightFold { return .formSheet }
        return isWide ? .inspector : .compactSheet
    }
}
#endif

/// Filter presentation uses an inspector on wide screens and a sheet on compact
/// screens. Search opts into a form sheet on the upright Duo.
///
/// **Why compact layouts need a real sheet.** An inspector's content is part of
/// the *same* view tree as the screen it is attached to. In compact layouts there is no room
/// for a side panel, so it collapses into something that looks like a sheet — but it
/// is not a separate presentation context. A `NavigationStack` inside it therefore
/// lands inside the tab's own stack, and SwiftUI stops matching that stack's
/// `navigationDestination` declarations against links in it:
///
///     A NavigationLink is presenting a value of type "AO3MediaCategory" but there
///     is no matching navigationDestination declaration visible from the location
///     of the link. The link cannot be activated.
///
/// That is what broke Browse → any category when the panel gained a navigation bar
/// for its Apply/Reset buttons — on a screen the panel is not even attached to.
///
/// A real `.sheet` *is* a separate presentation context, which is why `CommentsView`
/// has wrapped itself in a `NavigationStack` since forever with no such effect.
/// Verified both directions in the simulator: same panel, same navigation stack —
/// inspector breaks the category link, sheet does not.
///
/// The compact fallback also applies to narrow iPad multitasking windows. Use
/// this view's size classes so a regular/regular phone display can use a sidebar.
private struct FilterPanelPresentation<Panel: View>: ViewModifier {
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.duoLayout) private var duoLayout
    #endif

    @Binding var isPresented: Bool
    /// Forces a trailing pane even when the Duo's size classes are compact.
    var isDocked: Bool = false
    var presentsUprightDuoAsForm = false
    /// The compact layout's sheet detents; nil keeps the sheet's own full height.
    var detents: Set<PresentationDetent>?
    /// A width swap can remove the compact sheet without SwiftUI's dismiss callback.
    var onDismiss: (() -> Void)? = nil
    /// The compact sheet grows out of the toolbar item marked "filters" in it.
    var zoomNamespace: Namespace.ID?
    @ViewBuilder var panel: () -> Panel

    /// The inspector's content lives in the host's view tree, so a panel built while
    /// closed leaks its own navigation title and Close button into the host's toolbar
    /// (Library and Search read "Filters" with a stray ✕, T-562c N1). Build it only
    /// while presented.
    @ViewBuilder private var inspectorPanel: some View {
        if isPresented { panel() }
    }

    func body(content: Content) -> some View {
        #if os(iOS)
        let placement = FilterPanelPlacement.resolve(
            duoLayout: duoLayout,
            isWide: WideLayout.isAvailable(horizontal: horizontalSizeClass, vertical: verticalSizeClass),
            isDocked: isDocked,
            presentsUprightDuoAsForm: presentsUprightDuoAsForm
        )
        let usesInspector = placement == .inspector
        return Group {
            if usesInspector {
                content.inspector(isPresented: $isPresented) {
                    inspectorPanel
                        .environment(\.filterPanelInInspector, true)
                        .environment(\.filterPanelIsDocked, isDocked)
                }
                    .onChange(of: isPresented) { _, presented in
                        if !presented { onDismiss?() }
                    }
            } else {
                content.sheet(isPresented: $isPresented, onDismiss: onDismiss) {
                    Group {
                        if placement == .formSheet {
                            panel().presentationSizing(.form)
                        } else {
                            panel()
                                // `[.large]` is what a compact sheet does without detents.
                                .presentationDetents(detents ?? [.large])
                                .workCardZoomDestination("filters", in: zoomNamespace)
                        }
                    }
                    .presentationDragIndicator(.visible)
                }
            }
        }
        .onChange(of: usesInspector) { _, _ in
            if !isPresented { onDismiss?() }
        }
        #else
        content.inspector(isPresented: $isPresented) {
            inspectorPanel.environment(\.filterPanelInInspector, true)
        }
            .onChange(of: isPresented) { _, presented in
                if !presented { onDismiss?() }
            }
        #endif
    }
}

extension View {
    /// Presents the AO3 filter panel — see `FilterPanelPresentation` for why compact
    /// layouts need a sheet rather than a collapsed inspector.
    /// `detents` applies to the compact sheet only: the AO3 search panel passes
    /// `[.medium, .large]`, spec 1ao's "opens over the results at half height".
    func filterPanelPresentation(
        isPresented: Binding<Bool>,
        isDocked: Bool = false,
        presentsUprightDuoAsForm: Bool = false,
        detents: Set<PresentationDetent>? = nil,
        onDismiss: (() -> Void)? = nil,
        zoomNamespace: Namespace.ID? = nil,
        @ViewBuilder panel: @escaping () -> some View
    ) -> some View {
        modifier(FilterPanelPresentation(
            isPresented: isPresented, isDocked: isDocked, presentsUprightDuoAsForm: presentsUprightDuoAsForm,
            detents: detents, onDismiss: onDismiss,
            zoomNamespace: zoomNamespace, panel: panel
        ))
    }
}

extension EnvironmentValues {
    /// True inside the filter panel's inspector (wide layouts, macOS), false in the sheet.
    @Entry var filterPanelInInspector = false
    /// True when the inspector is docked beside its host (Duo Search).
    @Entry var filterPanelIsDocked = false
}

/// The filter panel's header. In a sheet it is the navigation title and Close button. In an
/// inspector the panel's navigation stack is part of the host's, so a title there replaces the
/// screen's own ("Library" read "Filters" while the Library was still showing, T-562c): the
/// inspector draws its own header inside the pane instead and publishes no title.
struct FilterPanelChrome: ViewModifier {
    @Environment(\.filterPanelInInspector) private var inInspector
    @Environment(\.filterPanelIsDocked) private var isDocked
    @Environment(\.dismiss) private var dismiss
    let title: String
    var dockedActions: DockedActions?

    struct DockedActions {
        var canReset: Bool
        var canApply: Bool
        let reset: () -> Void
        let apply: () -> Void
    }

    func body(content: Content) -> some View {
        if inInspector {
            content.safeAreaInset(edge: .top, spacing: 0) {
                Group {
                    if isDocked, let dockedActions {
                        dockedHeader(actions: dockedActions)
                    } else {
                        HStack {
                            if !isDocked {
                                Button { dismiss() } label: { Image(systemName: "xmark") }
                                    .accessibilityLabel("Close")
                            }
                            Spacer(minLength: 0)
                            heading
                            Spacer(minLength: 0)
                            if !isDocked {
                                // Balances the Close button so the title stays centred.
                                Image(systemName: "xmark").hidden().accessibilityHidden(true)
                            }
                        }
                    }
                }
                .frame(minHeight: isDocked ? 44 : 0)
                .padding(.horizontal, 16)
                .padding(.vertical, isDocked ? 8 : 12)
            }
        } else {
            content
                .navigationTitle(title)
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button { dismiss() } label: { Image(systemName: "xmark") }
                            .accessibilityLabel("Close")
                    }
                }
        }
    }

    private var heading: some View {
        Text(title).font(.headline).accessibilityAddTraits(.isHeader)
    }

    private func dockedHeader(actions: DockedActions) -> some View {
        let reset = Button(action: actions.reset) {
            Text("Reset")
                .frame(minHeight: 44)
        }
        // The filters scroll under this header, so Reset is the system's glass with the system's
        // ink, like "Customize…" in the reader's panel.
        .buttonStyle(.glass)
        .buttonBorderShape(.capsule)
        .disabled(!actions.canReset)
        let apply = Button(action: actions.apply) {
            Image(systemName: "checkmark")
                .font(.body.weight(.semibold))
                .frame(minWidth: 44, minHeight: 44)
        }
        .buttonStyle(.accentProminent)
        .buttonBorderShape(.circle)
        .accessibilityLabel("Apply Filters")
        .disabled(!actions.canApply)
        return ViewThatFits(in: .horizontal) {
            HStack {
                reset
                Spacer(minLength: 0)
                heading.fixedSize()
                Spacer(minLength: 0)
                apply
            }
            VStack {
                heading
                HStack {
                    reset
                    Spacer(minLength: 0)
                    apply
                }
            }
        }
    }
}

extension View {
    func filterPanelChrome(title: String, dockedActions: FilterPanelChrome.DockedActions? = nil) -> some View {
        modifier(FilterPanelChrome(title: title, dockedActions: dockedActions))
    }
}
