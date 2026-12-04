import SwiftData
import SwiftUI
#if os(iOS)
import UIKit
#endif

/// The toolbar variant used by catalogue and search lists and by macOS.
struct WorkBulkActionBar: View {
    let selectedWorks: [SavedWork]
    var onDeleted: () -> Void = {}
    var onDone: () -> Void = {}

    @Environment(PrivacyGate.self) private var gate
    @AppStorage("hideMatureContent") private var hideMature = true
    @State private var request: WorkBulkActionRequest?

    var body: some View {
        let actions = WorkBulkPresentationAction.options(
            for: selectedWorks, gate: gate, hideMature: hideMature, onRequest: { request = $0 }
        )
        ForEach(actions.filter { $0.id == .delete }) { $0.button }
        Spacer()
        Menu {
            ForEach(actions.filter { $0.id != .delete }) { $0.button }
            WorkBulkActionItems(selectedWorks: selectedWorks)
        } label: {
            Text("Actions")
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(.regularMaterial, in: Capsule())
        }
        .disabled(LibraryWorkSwipePrivacy.actionableWorks(selectedWorks, gate: gate, hideMature: hideMature).isEmpty)
        Spacer()
        Button(action: onDone) {
            Image(systemName: "checkmark")
        }
        .accessibilityLabel("Done")
        .modifier(WorkBulkActionPresenters(request: $request, selectedWorks: selectedWorks, onDeleted: onDeleted))
    }
}

private struct WorkBulkActionItems: View {
    let selectedWorks: [SavedWork]

    @Environment(\.modelContext) private var context
    @Environment(DownloadQueue.self) private var downloadQueue
    @Environment(ActionToastCenter.self) private var toastCenter: ActionToastCenter?
    @Environment(PrivacyGate.self) private var gate
    @AppStorage("hideMatureContent") private var hideMature = true

    private var works: [SavedWork] {
        LibraryWorkSwipePrivacy.actionableWorks(selectedWorks, gate: gate, hideMature: hideMature)
    }

    private var allFavorited: Bool {
        !works.isEmpty && works.allSatisfy(\.isFavorite)
    }

    private var allSavedForLater: Bool {
        !works.isEmpty && works.allSatisfy(\.isInSavedForLaterQueue)
    }

    private var allFinished: Bool {
        !works.isEmpty && works.allSatisfy(\.isFinished)
    }

    private func allows(_ work: SavedWork) -> Bool {
        guard work.modelContext != nil else { return false }
        return LibraryWorkSwipePrivacy.allowsRowActions(for: work, gate: gate, hideMature: hideMature)
    }

    var body: some View {
        Button {
            bulkToggleSavedForLater()
        } label: {
            let label = WorkActionLabels.savedForLater(isQueued: allSavedForLater)
            Label(label.title, systemImage: label.systemImage)
        }
        Button {
            bulkToggleFinished()
        } label: {
            let labels = WorkActionLabels.finished(isFinished: allFinished)
            Label(labels.title, systemImage: labels.systemImage)
        }
        if let download = WorkDownload.bulkAction(for: works) {
            Button {
                Task {
                    await WorkDownload.performBulk(
                        download, on: works, in: context, queue: downloadQueue, allowsWork: allows
                    )
                }
            } label: {
                let label = WorkDownload.bulkLabel(download)
                Label(download == .download ? "Download All" : label.title, systemImage: label.systemImage)
            }
        }
        Button {
            bulkFavorite()
        } label: {
            Label(allFavorited ? "Favorited" : "Favorite", systemImage: allFavorited ? "star.fill" : "star")
        }
    }

    private func bulkFavorite() {
        let shouldFavorite = !allFavorited
        let now = Date()
        for work in works {
            work.isFavorite = shouldFavorite
            work.markModified(now)
        }
        try? context.save()
    }

    private func bulkToggleSavedForLater() {
        guard !works.isEmpty else { return }
        let shouldSave = !allSavedForLater
        if shouldSave {
            let targets = works
            Task { @MainActor in
                for work in targets {
                    guard allows(work), !work.isInSavedForLaterQueue else { continue }
                    _ = await ReadingQueueService.addToSavedForLater(
                        work,
                        state: .new,
                        origin: ReadingQueueMembershipOrigin(kind: .manual),
                        in: context,
                        allowsPreservation: allows
                    )
                }
            }
        } else {
            let queued = works.filter(\.isInSavedForLaterQueue)
            let outcome = WorkActionUndo.removeFromQueue(
                queued,
                from: ReadingQueueService.ensureSavedForLaterQueue(in: context),
                deleteIfQueueOnly: true,
                in: context
            )
            toastCenter?.show(outcome, in: context, allowsUndo: { queued.allSatisfy(allows) })
        }
    }

    private func bulkToggleFinished() {
        let shouldFinish = !allFinished
        for work in works {
            if shouldFinish {
                WorkLifecycle.markFinished(work, in: context)
            } else {
                WorkLifecycle.markStillReading(work, in: context)
            }
        }
    }
}

/// Presentations keep the exact set the reader chose, even if the live selection shrinks.
struct WorkBulkActionRequest: Identifiable {
    enum Kind: Hashable {
        case delete, queue, collection, tag
        #if os(iOS)
        case export
        #endif
    }

    let id = UUID()
    let kind: Kind
    let works: [SavedWork]
    private let targetIDs: Set<UUID>

    static func capture(_ kind: Kind, from selected: [SavedWork], gate: PrivacyGate, hideMature: Bool) -> Self? {
        let live = selected.filter { $0.modelContext != nil && !$0.isPendingDeletion }
        var targets = LibraryWorkSwipePrivacy.actionableWorks(live, gate: gate, hideMature: hideMature)
        #if os(iOS)
        if kind == .export { targets = targets.filter(\.hasEPUB) }
        #endif
        guard !targets.isEmpty else { return nil }
        return Self(kind: kind, works: targets, targetIDs: Set(targets.map(\.id)))
    }

    func targets(in selection: [SavedWork], gate: PrivacyGate, hideMature: Bool) -> [SavedWork]? {
        let live = selection.filter { $0.modelContext != nil && !$0.isPendingDeletion }
        guard let targets = LibraryWorkSwipePrivacy.confirmationTargets(
            targetIDs, in: live, gate: gate, hideMature: hideMature
        ) else { return nil }
        #if os(iOS)
        if kind == .export, !targets.allSatisfy(\.hasEPUB) { return nil }
        #endif
        return targets
    }
}

struct WorkBulkPresentationAction: Identifiable {
    let id: WorkBulkActionRequest.Kind
    let isEnabled: Bool
    let perform: () -> Void

    var button: some View {
        let (title, symbol) = switch id {
        case .delete: ("Delete", "trash")
        case .queue: ("Add to Queue", "list.bullet.rectangle")
        case .collection: ("Add to Collection", "square.stack")
        case .tag: ("Tag", "tag")
        #if os(iOS)
        case .export: ("Export EPUBs…", "square.and.arrow.up")
        #endif
        }
        return Button(role: id == .delete ? .destructive : nil, action: perform) {
            Label(title, systemImage: symbol)
        }
        .disabled(!isEnabled)
    }

    static func options(
        for selectedWorks: [SavedWork], gate: PrivacyGate, hideMature: Bool,
        onRequest: @escaping (WorkBulkActionRequest) -> Void
    ) -> [Self] {
        let visible = LibraryWorkSwipePrivacy.actionableWorks(selectedWorks, gate: gate, hideMature: hideMature)
        var kinds: [WorkBulkActionRequest.Kind] = [.delete, .queue, .collection, .tag]
        #if os(iOS)
        if visible.contains(where: \.hasEPUB) { kinds.append(.export) }
        #endif
        return kinds.map { kind in
            Self(id: kind, isEnabled: !visible.isEmpty) {
                guard let request = WorkBulkActionRequest.capture(
                    kind, from: selectedWorks, gate: gate, hideMature: hideMature
                ) else { return }
                onRequest(request)
            }
        }
    }
}

/// Sheets and the confirmation are mounted on the screen, outside the native menu.
private struct WorkBulkActionPresenters: ViewModifier {
    @Binding var request: WorkBulkActionRequest?
    let selectedWorks: [SavedWork]
    let onDeleted: () -> Void

    @Environment(\.modelContext) private var context
    @Environment(ActionToastCenter.self) private var toastCenter: ActionToastCenter?
    @Environment(PrivacyGate.self) private var gate
    @AppStorage("hideMatureContent") private var hideMature = true

    private func targets(_ request: WorkBulkActionRequest) -> [SavedWork]? {
        request.targets(in: selectedWorks, gate: gate, hideMature: hideMature)
    }

    private func presentation(where matches: @escaping (WorkBulkActionRequest.Kind) -> Bool)
        -> Binding<WorkBulkActionRequest?> {
        Binding(
            get: {
                guard let request, matches(request.kind), targets(request) != nil else { return nil }
                return request
            },
            set: { request = $0 }
        )
    }

    func body(content: Content) -> some View {
        let deletion = presentation { $0 == .delete }
        let count = deletion.wrappedValue?.works.count ?? 0
        content
            .sheet(item: presentation { $0 != .delete }) { request in
                switch request.kind {
                case .queue:
                    AddToQueueView(works: request.works, origin: ReadingQueueMembershipOrigin(kind: .manual))
                case .collection:
                    AddToCollectionView(works: request.works)
                case .tag:
                    WorkBulkTagSheet(works: request.works)
                #if os(iOS)
                case .export:
                    WorkEPUBExportSheet(works: request.works)
                #endif
                case .delete:
                    EmptyView()
                }
            }
            .destructiveConfirmation(
                for: deletion,
                style: .dialog,
                title: "Delete \(count) work\(count == 1 ? "" : "s")?",
                message: { targets($0).map { PreservedWorkService.deleteConfirmationMessage(for: $0) } ?? "" },
                perform: bulkDelete
            )
            .onChange(of: request.flatMap { targets($0) == nil ? nil : $0.id }) { _, validID in
                if validID == nil { request = nil }
            }
    }

    private func bulkDelete(_ request: WorkBulkActionRequest) {
        guard let works = targets(request) else { return }
        let outcome = WorkActionUndo.softDelete(works, in: context)
        toastCenter?.show(outcome, in: context, allowsUndo: {
            works.allSatisfy {
                $0.modelContext != nil && LibraryWorkSwipePrivacy.allowsRowActions(for: $0, gate: gate, hideMature: hideMature)
            }
        })
        Haptics.deleted()
        onDeleted()
    }
}

/// "Select All"/"Deselect All" toggle shared by the selection toolbars.
struct SelectAllButton: View {
    let allSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(allSelected ? "Deselect All" : "Select All", action: action)
    }
}

#if os(iOS)
#if DEBUG
extension EnvironmentValues {
    /// Hosted tests can invoke the same actions supplied to the UIKit-backed menu.
    @Entry var observeLocalSelectActions: (([WorkBulkPresentationAction]) -> Void)?
}
#endif

/// FID53 select chrome and its stable presentation host.
struct LocalSelectModeActions: ViewModifier {
    let isSelecting: Bool
    let selectedWorks: [SavedWork]
    let allSelected: Bool
    let canSelect: Bool
    let tint: Color
    let onSelectAll: () -> Void
    let onExit: () -> Void

    @State private var request: WorkBulkActionRequest?
    @State private var showsActions = false
    /// Captured while the actions popover is still the presented controller.
    /// Assigned to `request` only after that popover is gone.
    @State private var pendingRequest: WorkBulkActionRequest?
    @Environment(PrivacyGate.self) private var gate
    @AppStorage("hideMatureContent") private var hideMature = true
    #if DEBUG
    @Environment(\.observeLocalSelectActions) private var observeActions
    #endif

    func body(content: Content) -> some View {
        content
            .modifier(WorkBulkActionPresenters(
                request: $request, selectedWorks: isSelecting ? selectedWorks : [], onDeleted: onExit
            ))
            // UIKit drops a sheet presented while this popover is still up.
            .background {
                BulkSheetHandoff(pending: pendingRequest) { next in
                    pendingRequest = nil
                    request = next
                }
            }
            .toolbar {
                if isSelecting {
                    ToolbarItem(placement: .topBarLeading) {
                        SelectAllButton(allSelected: allSelected, action: onSelectAll)
                            .disabled(!canSelect)
                    }
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        actionsMenu

                        Button("Done", action: onExit)
                            .fontWeight(.semibold)
                            .buttonStyle(.borderedProminent)
                            .tint(tint)
                            .prominentLabel()
                    }
                }
            }
            #if DEBUG
            .task(id: isSelecting) {
                guard isSelecting, DebugLaunchRoute.takeSheet("bulktag") else { return }
                request = WorkBulkActionRequest.capture(.tag, from: selectedWorks, gate: gate, hideMature: hideMature)
            }
            #endif
    }

    private var actionsMenu: some View {
        let actions = WorkBulkPresentationAction.options(
            for: selectedWorks, gate: gate, hideMature: hideMature, onRequest: { next in
                // Dismiss first. Presenting the sheet in this turn is dropped.
                pendingRequest = next
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { showsActions = false }
            }
        )
        return Button {
            showsActions = true
        } label: {
            Label("Actions", systemImage: "ellipsis.circle")
        }
        // A glass-toolbar Menu does not publish its items in a hosted window.
        // The popover is those same items, so removing one fails the select test.
        .popover(isPresented: $showsActions, attachmentAnchor: .rect(.bounds)) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(actions) { $0.button }
                WorkBulkActionItems(selectedWorks: selectedWorks)
            }
            .labelStyle(.titleAndIcon)
            .padding(.vertical, 8)
            .frame(minWidth: 220)
            .presentationCompactAdaptation(.popover)
        }
        .disabled(selectedWorks.isEmpty)
        #if DEBUG
        .onChange(of: selectedWorks.map(\.id), initial: true) { _, _ in observeActions?(actions) }
        #endif
    }
}

/// Delivers a bulk sheet once no controller in this window is presenting.
/// The actions popover and the sheet cannot be on screen together.
private struct BulkSheetHandoff: UIViewControllerRepresentable {
    var pending: WorkBulkActionRequest?
    var deliver: (WorkBulkActionRequest) -> Void

    func makeUIViewController(context: Context) -> HandoffController { HandoffController() }

    func updateUIViewController(_ controller: HandoffController, context: Context) {
        controller.pending = pending
        controller.deliver = deliver
        controller.schedule()
    }

    final class HandoffController: UIViewController {
        var pending: WorkBulkActionRequest?
        var deliver: ((WorkBulkActionRequest) -> Void)?
        private var scheduled = false
        private var delivered: UUID?

        func schedule() {
            guard let pending, delivered != pending.id, !scheduled else { return }
            scheduled = true
            DispatchQueue.main.async { [weak self] in self?.fireIfClear() }
        }

        private func fireIfClear() {
            scheduled = false
            guard let pending, delivered != pending.id else { return }
            guard let root = view.window?.rootViewController else {
                schedule()
                return
            }
            if Self.hasPresented(root) {
                schedule()
                return
            }
            delivered = pending.id
            self.pending = nil
            deliver?(pending)
        }

        private static func hasPresented(_ controller: UIViewController) -> Bool {
            if controller.presentedViewController != nil { return true }
            return controller.children.contains(where: hasPresented)
        }
    }
}
#endif

/// What the title bar says while works are being selected — spec 1af: "Select
/// mode takes the title bar for a count". One function so Library's dashboard
/// and the pushed section lists count the same way.
enum WorkSelectionTitle {
    static func text(selectedCount: Int) -> String {
        selectedCount == 0 ? "Select Works" : "\(selectedCount) Selected"
    }
}
