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

/// The bulk commands of a selection menu. Select mode's Actions menu passes its
/// presentation commands too, so the Menu is built from this one view.
struct WorkBulkActionItems: View {
    var presentations: [WorkBulkPresentationAction] = []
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
        ForEach(presentations) { $0.button }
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
                        download, on: works, in: context, queue: downloadQueue, report: toastCenter,
                        allowsWork: allows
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
                // One run over many works: a gap between works and a stop on pushback.
                let queue = ReadingQueueService.ensureSavedForLaterQueue(in: context)
                await ReadingQueueService.addAndPreserveMany(
                    targets.filter { allows($0) && !$0.isInSavedForLaterQueue },
                    to: queue,
                    state: .new,
                    origin: ReadingQueueMembershipOrigin(kind: .manual),
                    in: context,
                    allowsPreservation: allows
                )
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
    /// Chosen in the Actions menu; becomes `request` once the menu is gone.
    @State private var pendingRequest: WorkBulkActionRequest?
    @Environment(PrivacyGate.self) private var gate
    @AppStorage("hideMatureContent") private var hideMature = true

    func body(content: Content) -> some View {
        content
            .modifier(WorkBulkActionPresenters(
                request: $request, selectedWorks: isSelecting ? selectedWorks : [], onDeleted: onExit
            ))
            .background {
                BulkSheetHandoff(pending: isSelecting ? pendingRequest : nil) { next in
                    pendingRequest = nil
                    if let next { request = next }
                }
            }
            .onChange(of: isSelecting) { _, selecting in
                if !selecting { pendingRequest = nil }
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
                            .buttonStyle(.accentProminent(tint: tint))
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
        ToolbarMenu(
            items: WorkBulkActionItems(
                presentations: WorkBulkPresentationAction.options(
                    for: selectedWorks, gate: gate, hideMature: hideMature, onRequest: { pendingRequest = $0 }
                ),
                selectedWorks: selectedWorks
            ),
            label: Label("Actions", systemImage: "ellipsis.circle")
        )
        .disabled(selectedWorks.isEmpty)
    }
}

/// Hands a menu's request to the presenters on a later main-queue turn, once no
/// controller in the window is presenting (UIKit drops a sheet presented over
/// another). A presentation on its way out gets a completion and a fallback.
/// Anything still up when the wait ends gets dropped. Leaving selection or
/// losing the host window cancels the request and invalidates any completion.
struct BulkSheetHandoff: UIViewControllerRepresentable {
    var pending: WorkBulkActionRequest?
    /// Called once per request: with it to present, or nil when it is dropped.
    var finish: (WorkBulkActionRequest?) -> Void

    func makeUIViewController(context: Context) -> HandoffController { HandoffController() }

    func updateUIViewController(_ controller: HandoffController, context: Context) {
        controller.finish = finish
        controller.offer(pending)
    }

    static func dismantleUIViewController(_ controller: HandoffController, coordinator: ()) {
        controller.offer(nil)
    }

    final class HandoffController: UIViewController {
        static let turns = 4
        /// When a dismissing attempt's fallback looks. Not the transition's own
        /// duration: an interactive dismissal outlasts it, and UIKit's completion
        /// can beat this anyway.
        static let fallbackDelay: TimeInterval = 1
        /// If an accepted dismissal is still running, give it one more look.
        /// The timers wait at most 1.25 seconds, followed by one main-queue turn.
        private static let recoveryDelay: TimeInterval = 0.25

        var finish: ((WorkBulkActionRequest?) -> Void)?
        /// Runs a dismissing attempt's fallback after the delay. A test holds the
        /// work and fires it itself, so a paused simulator cannot fire it early.
        var schedule: (TimeInterval, @escaping () -> Void) -> Void = { delay, work in
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { work() }
        }
        private var pending: WorkBulkActionRequest?
        private var detachedWhilePending = false
        /// The one continuation a dismissing attempt may take. The UIKit
        /// completion and the fallback both try to claim it; the loser
        /// enqueues nothing, so one request cannot fork into two budgets.
        private var continuation: UUID?
        /// Looks started for this request, including one that finds it already settled.
        private(set) var attempts = 0
        /// Continuations taken. A dismissing attempt takes one.
        private(set) var claims = 0

        override func loadView() {
            let host = HostView()
            host.onDetach = { [weak self] in self?.cancelForDetachment() }
            view = host
        }

        func offer(_ request: WorkBulkActionRequest?) {
            guard request?.id != pending?.id else { return }
            pending = request
            detachedWhilePending = false
            continuation = nil
            attempts = 0
            claims = 0
            if let request { enqueue(request.id, turnsLeft: Self.turns) }
        }

        private func cancelForDetachment() {
            guard let id = pending?.id, !detachedWhilePending else { return }
            detachedWhilePending = true
            continuation = nil
            // Invalidate immediately, then notify SwiftUI outside its view update.
            // Keep the ID until then so a representable update cannot re-offer it.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.pending?.id == id else { return }
                self.settle(nil)
            }
        }

        /// The next look is queued only while this request is still current.
        private func enqueue(_ id: UUID, turnsLeft: Int) {
            guard pending?.id == id else { return }
            DispatchQueue.main.async { [weak self] in self?.attempt(id, turnsLeft: turnsLeft) }
        }

        private func attempt(_ id: UUID, turnsLeft: Int) {
            // Counted before the current-request check, so a second continuation
            // still shows up after the first look has settled.
            attempts += 1
            // Cleared (host gone, selection left), replaced, or already settled
            // (a late transition completion after the other path delivered).
            guard let request = pending, request.id == id else { return }
            guard !detachedWhilePending, let root = view.window?.rootViewController else { return settle(nil) }
            guard let presented = Self.presented(in: root) else { return settle(request) }
            // A presentation on its way out is waited for, even on the last turn:
            // four immediate main-queue turns expire while the sheet is still linked.
            // The completion and the fallback share one claim, and the winner looks once more.
            if turnsLeft > 0, presented.isBeingDismissed, let coordinator = presented.transitionCoordinator {
                let token = UUID()
                continuation = token
                let proceed: () -> Void = { [weak self] in self?.claim(token, id: id) }
                // Passed even when this returns false: the header may run the completion anyway.
                let accepted = coordinator.animate(alongsideTransition: nil, completion: { _ in proceed() })
                schedule(Self.fallbackDelay) { [weak self, weak presented] in
                    if accepted, presented?.isBeingDismissed == true {
                        guard let self, self.continuation == token else { return }
                        self.schedule(Self.recoveryDelay, proceed)
                    } else {
                        proceed()
                    }
                }
                return
            }
            guard turnsLeft > 1 else { return settle(nil) }
            enqueue(id, turnsLeft: turnsLeft - 1)
        }

        /// Continues this attempt once. A second caller, or a request that is
        /// no longer current, does not schedule another look. The look after a
        /// dismissal wait delivers if the sheet has cleared and drops if it has not.
        private func claim(_ token: UUID, id: UUID) {
            guard continuation == token, pending?.id == id else { return }
            continuation = nil
            claims += 1
            enqueue(id, turnsLeft: 0)
        }

        private func settle(_ request: WorkBulkActionRequest?) {
            pending = nil
            detachedWhilePending = false
            continuation = nil
            finish?(request)
        }

        private static func presented(in controller: UIViewController) -> UIViewController? {
            controller.presentedViewController ?? controller.children.lazy.compactMap(presented).first
        }

        private final class HostView: UIView {
            var onDetach: (() -> Void)?

            override func didMoveToWindow() {
                super.didMoveToWindow()
                if window == nil { onDetach?() }
            }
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

    static func count(selected: Int, of total: Int) -> String {
        "\(selected) of \(total) selected"
    }
}
