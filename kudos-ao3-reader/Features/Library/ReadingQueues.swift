import Foundation
import OSLog
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// Navigation route for Reading Queues beyond the Library carousel.
/// - `initialQueueID == nil` — the full grid of queue stack cards ("See all" chevron).
/// - non-nil — the Safari-style browser pre-selected on that queue (carousel tile
///   or a stack tapped inside the grid).
struct AllReadingQueuesDestination: Hashable {
    var initialQueueID: UUID?
}

// MARK: - Cards

struct ReadingQueueCard: View {
    @AppStorage("hideMatureContent") private var hideMature = true
    @AppStorage("matureContentMode") private var matureMode: MaturePrivacyMode = .obscure
    @Environment(ThemeManager.self) private var themeManager
    @Environment(PrivacyGate.self) private var gate
    let queue: ReadingQueue
    var precomputedSmartWorks: [SavedWork]?

    static let width: CGFloat = 300
    static let spacing: CGFloat = 16

    @ScaledMetric(relativeTo: .headline) private var titleSize: CGFloat = 17
    @ScaledMetric(relativeTo: .footnote) private var detailSize: CGFloat = 13

    init(queue: ReadingQueue, precomputedSmartWorks: [SavedWork]? = nil) {
        self.queue = queue
        self.precomputedSmartWorks = precomputedSmartWorks
    }

    // Ordered the same way the queue's own detail view is (sortOrderInQueue).
    // Memberships of a soft-deleted work survive (so restoring it re-joins its
    // queues), but the work itself belongs to Recently Deleted, not this card —
    // orderedWorks already excludes it.
    private var memberships: [ReadingQueueMembership] {
        queue.kind == .smart ? [] : ReadingQueueService.orderedMemberships(in: queue)
    }

    var body: some View {
        let orderedMemberships = memberships
        let works: [SavedWork] = if queue.kind == .smart {
            precomputedSmartWorks ?? ReadingQueueService.orderedWorks(in: queue) {
                !gate.isHidden($0, enabled: hideMature, mode: matureMode)
            }
        } else {
            orderedMemberships.compactMap(\.work)
        }
        let population = ReadingQueueFacts.SummaryPopulation(
            works, gate: gate, hideMature: hideMature, mode: matureMode
        )
        let queued = population.uncovered
        let palette = themeManager.appTheme.subjectPalette(hue: queue.displayHue, pickedHex: queue.colorHex)
        HStack(spacing: 12) {
            deck(memberships: orderedMemberships, works: queued)
            VStack(alignment: .leading, spacing: 3) {
                Text(queue.displayName)
                    .font(.system(size: titleSize, weight: .semibold))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(population.planFacts())
                    .font(.system(size: detailSize))
                    .foregroundStyle(.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
                if !queued.isEmpty {
                    QueueProgressStrip(
                        progress: population.progress,
                        palette: palette,
                        fills: population.segmentFills,
                        height: 4
                    )
                    .padding(.top, 3)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: Self.width, alignment: .leading)
    }

    /// Board 00: a fixed 72pt queue stack beside the row's text. The front is
    /// the queue's own identity; the next visible works wait behind it.
    private func deck(memberships: [ReadingQueueMembership], works: [SavedWork]) -> some View {
        StackedWorkCover(
            kind: .queue,
            name: queue.displayName,
            identity: queue.id,
            hue: queue.hue,
            pickedHex: queue.colorHex,
            backs: worksBehind(in: memberships, works: works),
            size: CGSize(width: 72, height: 72)
        )
        .accessibilityHidden(true)
    }

    /// Cover art and progress share the same uncovered works.
    private func worksBehind(
        in memberships: [ReadingQueueMembership],
        works: [SavedWork]
    ) -> [SavedWork] {
        if queue.kind == .smart {
            guard let first = works.first(where: { !$0.isFinished }) else {
                return Array(works.prefix(CoverStackLayout.maxBacks))
            }
            let rest = works.filter { $0.id != first.id }
            return Array(([first] + rest).prefix(CoverStackLayout.maxBacks))
        }
        let ids = Set(works.map(\.id))
        let visible = memberships.filter { $0.work.map { ids.contains($0.id) } ?? false }
        let split = ReadingQueueFacts.upNext(inMemberships: visible)
        var ordered = split.inLine
        if let upNext = split.upNext { ordered.insert(upNext, at: 0) }
        return Array(ordered.prefix(CoverStackLayout.maxBacks))
    }
}

// MARK: - Queue detail (redirect)

/// Formerly the full manage surface. Management now lives on
/// `ReadingQueueBrowserView` (queue switcher + filters/reorder/select/rename).
/// Kept as a thin entry point for any remaining `NavigationLink(value: ReadingQueue)`.
struct ReadingQueueDetailView: View {
    let queue: ReadingQueue

    var body: some View {
        ReadingQueueBrowserView(initialQueueID: queue.id)
    }
}

/// Live-reorders as the drag crosses into each card's drop target, purely from
/// local state — the drag payload itself is never decoded back, which keeps this
/// synchronous and avoids `NSItemProvider` async-decode pitfalls for what is always
/// a same-app-only reorder. `dropEntered` writes only `pendingOrder` (plain local
/// state); the SwiftData write is deferred to `performDrop`. An earlier version
/// called `ReadingQueueService.reorder(_:)` straight from `dropEntered` on every
/// drag-over. The actual failure wasn't the resulting SwiftUI re-render by itself —
/// this type's ForEach already re-renders on every `pendingOrder` write today, and
/// that's fine, because `SavedWork` identities stay stable across a plain local-array
/// reorder. What broke the drag was that call's `context.saveBestEffort` writing
/// `queue.memberships` — a SwiftData relationship this screen *observes* — which
/// invalidates the owning `@Model` and tore down the OS drag session mid-gesture, not
/// merely rebuilding views under it. That's the reproduced failure behind A6-F1
/// (owner-confirmed broken): the drag visibly starts but never completes, and nothing
/// is ever persisted. A future edit must not reintroduce any observed-model write
/// inside `dropEntered` — only `performDrop`, once the gesture has actually ended, is
/// safe for that.
struct WorkReorderDropDelegate: DropDelegate {
    let canDrop: () -> Bool
    let onEnter: () -> Void
    let onDrop: () -> Bool

    func validateDrop(info: DropInfo) -> Bool { canDrop() }

    func dropEntered(info: DropInfo) {
        onEnter()
    }

    func performDrop(info: DropInfo) -> Bool {
        onDrop()
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: canDrop() ? .move : .forbidden)
    }
}

// MARK: - Queue storage

struct ReadingQueueStorageView: View {
    @Environment(\.modelContext) private var context
    @Environment(ActionToastCenter.self) private var toastCenter: ActionToastCenter?
    @Query(filter: #Predicate<SavedWork> { !$0.isPendingDeletion }, sort: \SavedWork.dateAdded, order: .reverse)
    private var works: [SavedWork]
    @Environment(PrivacyGate.self) private var gate
    @AppStorage("hideMatureContent") private var hideMature = true
    @AppStorage("matureContentMode") private var matureMode: MaturePrivacyMode = .obscure
    @State private var pendingQueueRemoval: SavedWork?

    /// Hide mode leaves a hidden work off this page and out of its totals, as on
    /// Recently Deleted.
    private var queuedWorks: [SavedWork] {
        works.filter { $0.isQueuedForLater && !gate.isHidden($0, enabled: hideMature, mode: matureMode) }
    }

    private func isConcealed(_ work: SavedWork) -> Bool {
        !LibraryWorkSwipePrivacy.allowsRowActions(for: work, gate: gate, hideMature: hideMature)
    }

    /// The menu can still be up when the work is covered again. Asking then would put the
    /// question off until the next reveal.
    private func askToRemove(_ work: SavedWork) {
        guard !isConcealed(work) else { return }
        pendingQueueRemoval = work
    }

    /// A work covered again while the question is up takes the question with it.
    private var confirmableRemoval: Binding<SavedWork?> {
        Binding(
            get: {
                LibraryWorkSwipePrivacy.confirmableWork(pendingQueueRemoval, gate: gate, hideMature: hideMature)
            },
            set: { pendingQueueRemoval = $0 }
        )
    }

    private var preservedWorks: [SavedWork] {
        queuedWorks.filter { work in
            (work.hasEPUB && FileManager.default.fileExists(atPath: work.fileURL.path))
                || AO3HTMLLibraryStore.hasCopy(forWorkID: work.id)
        }
    }

    private var queueOnlyWorks: [SavedWork] {
        queuedWorks.filter(\.isQueueOnlyWork)
    }

    private var preservedByteCount: Int64 {
        preservedWorks.reduce(0) { total, work in
            total + fileSize(for: WorkDetailPresentation.localCopy(for: work)?.url ?? work.fileURL)
        }
    }

    var body: some View {
        List {
            Group {
                Section("Summary") {
                    LabeledContent("Queued Works", value: queuedWorks.count.formatted())
                    LabeledContent("Queue-only Works", value: queueOnlyWorks.count.formatted())
                    LabeledContent("Offline Copies", value: preservedWorks.count.formatted())
                    LabeledContent("Preserved Storage", value: byteString(preservedByteCount))
                }

                Section {
                    if preservedWorks.isEmpty {
                        Text("None of your queued works is downloaded on this device.")
                            .foregroundStyle(.secondaryInk)
                    } else {
                        ForEach(preservedWorks) { work in
                            if isConcealed(work) {
                                preservedWorkRow(work).concealedForPrivacy(true) { gate.reveal(work) }
                            } else {
                                actionableRow(work)
                            }
                        }
                    }
                } header: {
                    Text("Offline Copies")
                } footer: {
                    Text("Removing a work here takes it out of its queues. It stays in Kudos if you saved "
                        + "or favorited it, but a work kept only by queues is removed when its last queue is gone.")
                }
            }
            .appThemedRows()
        }
        .appThemedScroll()
        .navigationTitle("Queue Storage")
        #if !os(macOS)
            .navigationBarTitleDisplayMode(.inline)
        #endif
            // Centred: only a swipe or a press-and-hold asks, and neither leaves a button.
            .destructiveConfirmation(
                for: confirmableRemoval,
                title: "Remove from reading queues?",
                confirmLabel: queueRemovalButtonTitle,
                message: { _ in queueRemovalMessage },
                perform: removeFromQueues
            )
            .onChange(of: confirmableRemoval.wrappedValue == nil) { _, refused in
                if refused { pendingQueueRemoval = nil }
            }
    }

    private func actionableRow(_ work: SavedWork) -> some View {
        preservedWorkRow(work)
            .swipeActions(edge: .trailing) {
                Button(role: .destructive) {
                    askToRemove(work)
                } label: {
                    Label("Remove from Queues", systemImage: "minus.circle")
                }
                // These are already on the device — a queue keeps them.
                // This keeps the file after they leave their queues.
                if !work.isSaved {
                    Button {
                        WorkLifecycle.setSaved(work, true, in: context)
                    } label: {
                        Label("Keep Download", systemImage: "pin")
                    }
                    .tint(.blue)
                }
            }
            .contextMenu {
                if !work.isSaved {
                    Button {
                        WorkLifecycle.setSaved(work, true, in: context)
                    } label: {
                        Label("Keep Download", systemImage: "pin")
                    }
                }
                Button(role: .destructive) {
                    askToRemove(work)
                } label: {
                    Label("Remove from Reading Queues", systemImage: "minus.circle")
                }
            }
    }

    private func preservedWorkRow(_ work: SavedWork) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: work.isInSavedForLaterQueue
                ? WorkActionLabels.savedForLaterSymbol
                : "list.bullet.rectangle")
                .foregroundStyle(.tint)
                .frame(width: 28, height: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(work.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                if !work.author.isEmpty {
                    AO3AuthorBylineView(
                        displayText: work.author,
                        identities: work.verifiedAuthorIdentities,
                        includesBy: false,
                        font: .caption,
                        compact: true
                    )
                }
                Text(byteString(fileSize(for: WorkDetailPresentation.localCopy(for: work)?.url ?? work.fileURL)))
                    .font(.caption2)
                    .foregroundStyle(.secondaryInk)
            }
            Spacer(minLength: 8)
            if work.isQueueOnlyWork {
                Text("Queue")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondaryInk)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.quaternary, in: Capsule())
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    private var queueRemovalMessage: String {
        guard let work = pendingQueueRemoval else { return "" }
        if work.isSaved || work.isFavorite {
            return "Kudos will remove the work from its reading queues. It will stay in your Library."
        }
        return "Kudos will remove this work if it isn't in another queue, because you haven't saved or favorited it."
    }

    private var queueRemovalButtonTitle: String {
        guard let work = pendingQueueRemoval else { return "Remove from Queues" }
        return work.isQueueOnlyWork ? "Remove Queues & Delete" : "Remove from Queues"
    }

    private func removeFromQueues(_ work: SavedWork) {
        guard !isConcealed(work) else { return }
        let outcome = WorkActionUndo.removeFromAllQueues(work, deleteIfQueueOnly: true, in: context)
        toastCenter?.show(outcome, in: context)
    }

    private func fileSize(for url: URL) -> Int64 {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey])
        return Int64(values?.fileSize ?? 0)
    }

    private func byteString(_ bytes: Int64) -> String {
        queueByteCountString(bytes)
    }
}

// MARK: - Add to queue

struct AddToQueueView: View {
    @Environment(PrivacyGate.self) private var gate
    @AppStorage("hideMatureContent") private var hideMature = true
    @AppStorage("matureContentMode") private var matureMode: MaturePrivacyMode = .obscure
    let works: [SavedWork]
    private let remoteWorks: [AO3WorkSummary]
    private let onMoved: (([SavedWork]) -> Void)?
    private let sourceQueueID: UUID?
    private var privacy = WorkPresentationPrivacy()

    var privacyTarget: WorkPrivacyTarget {
        .works(works, twins: remoteWorks)
    }
    let entryState: ReadingQueueMembershipState
    let origin: ReadingQueueMembershipOrigin?
    @State private var sourceQueue: ReadingQueue?

    init(
        work: SavedWork,
        movingFrom: ReadingQueue? = nil,
        origin: ReadingQueueMembershipOrigin? = nil,
        remote: AO3WorkSummary? = nil
    ) {
        works = [work]
        remoteWorks = remote.map { [$0] } ?? []
        onMoved = nil
        sourceQueueID = movingFrom?.id
        entryState = .inLine
        self.origin = origin
        _sourceQueue = State(initialValue: movingFrom)
    }

    init(
        works: [SavedWork], origin: ReadingQueueMembershipOrigin? = nil, remoteWorks: [AO3WorkSummary] = [],
        sourceQueueID: UUID? = nil, onMoved: (([SavedWork]) -> Void)? = nil
    ) {
        self.works = works
        self.remoteWorks = remoteWorks
        self.onMoved = onMoved
        self.sourceQueueID = sourceQueueID
        entryState = .new
        self.origin = origin
        _sourceQueue = State(initialValue: nil)
    }

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(DownloadQueue.self) private var downloadQueue
    @Query(filter: #Predicate<ReadingQueue> { !$0.isPendingDeletion }, sort: \ReadingQueue.sortOrder)
    private var queues: [ReadingQueue]
    @State private var newName = ""
    @State private var workingQueueIDs: Set<UUID> = []
    @State private var includeSeries = false
    @State private var checkingSeriesPreview = false
    @State private var seriesPrompt: ReadingQueueService.SeriesPreservationPrompt?
    @State private var preservingSeries = false
    @State private var seriesResult: ReadingQueueService.SeriesPreservationResult?
    @State private var seriesTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(sortedQueues) { queue in
                        Button {
                            toggle(queue)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Label(queue.displayName, systemImage: queueSymbol(queue))
                                        .foregroundStyle(.primary)
                                    Text(queueDetail(queue))
                                        .font(.footnote)
                                        .foregroundStyle(.secondaryInk)
                                }
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityElement(children: .combine)
                                Spacer()
                                if workingQueueIDs.contains(queue.id) {
                                    ProgressView().accentFill()
                                } else if isMember(queue) {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(.tint)
                                        .accessibilityLabel("In this queue")
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(workingQueueIDs.contains(queue.id))
                    }
                } header: {
                    Text("Queues")
                } footer: {
                    Text("A queue with Keep works offline turned on keeps its works downloaded for you.")
                }
                .appThemedRows()

                Section {
                    HStack {
                        TextField("New Queue…", text: $newName)
                            .onSubmit(create)
                        Button("Add", action: create)
                            .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .appThemedRows()

                if hasSeries {
                    Section {
                        Toggle("Also add works from this AO3 series", isOn: $includeSeries).accentFill()

                        if includeSeries {
                            if checkingSeriesPreview {
                                HStack {
                                    ProgressView().accentFill()
                                    Text("Checking series size…")
                                        .foregroundStyle(.secondaryInk)
                                }
                            } else if let seriesPrompt {
                                Text(seriesPrompt.message)
                                    .font(.footnote)
                                    .foregroundStyle(.secondaryInk)
                            }

                            Button {
                                preserveSelectedSeries()
                            } label: {
                                HStack {
                                    Label("Add Series to Selected Queues", systemImage: "square.stack.3d.up")
                                    Spacer()
                                    if preservingSeries { ProgressView().accentFill() }
                                }
                            }
                            .disabled(preservingSeries || selectedQueuesForSeries.isEmpty)

                            if preservingSeries {
                                Button(role: .cancel) {
                                    cancelSeriesPreservation()
                                } label: {
                                    Label("Cancel Series Addition", systemImage: "xmark.circle")
                                }
                            }

                            if let seriesResult {
                                Text(seriesCompletionText(seriesResult))
                                    .font(.footnote)
                                    .foregroundStyle(.secondaryInk)
                            }
                        }
                    } header: {
                        Text("Series")
                    } footer: {
                        Text("Kudos adds series works only after you choose Add Series, one work at a time.")
                    }
                    .appThemedRows()
                }
            }
            .formStyle(.grouped)
            .appThemedScroll()
            .navigationTitle("Add to Queue")
            #if !os(macOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button { dismiss() } label: {
                            Image(systemName: "checkmark")
                        }
                        .sheetConfirmStyle()
                        .accessibilityLabel("Done")
                    }
                }
                .task {
                    ReadingQueueService.ensureSavedForLaterQueue(in: context)
                }
                .onChange(of: includeSeries) { _, isEnabled in
                    if isEnabled {
                        Task { await loadSeriesPreview() }
                    } else {
                        seriesPrompt = nil
                        seriesResult = nil
                    }
                }
        }
        .workPrivacyBoundary(privacyTarget, onConceal: cancelSeriesPreservation)
        .holdsWorkRecords(works, isSheet: true)
        .presentationDragIndicator(.visible)
        .onDisappear {
            // A metadata-only work opened for this picker may never join a queue or collection.
            for work in works {
                ReadingQueueService.discardUnattachedMetadataIfNeeded(work, in: context)
            }
        }
    }

    private var sortedQueues: [ReadingQueue] {
        queues.filter { $0.kind != .smart && (onMoved == nil || $0.id != sourceQueueID) }.sorted {
            if $0.kind != $1.kind { return $0.kind == .savedForLater }
            if $0.sortOrder != $1.sortOrder { return $0.sortOrder < $1.sortOrder }
            return $0.displayName < $1.displayName
        }
    }

    private func isMember(_ queue: ReadingQueue) -> Bool {
        works.allSatisfy { work in work.queueMemberships.contains { $0.queue?.id == queue.id } }
    }

    private func queueDetail(_ queue: ReadingQueue) -> String {
        let works = ReadingQueueService.orderedMemberships(in: queue).compactMap(\.work)
        return ReadingQueueFacts.SummaryPopulation(works, gate: gate, hideMature: hideMature, mode: matureMode)
            .planDetail(offlineCount: 0)
    }

    private func queueSymbol(_ queue: ReadingQueue) -> String {
        queue.kind == .savedForLater
            ? WorkActionLabels.savedForLaterEmptySymbol
            : "list.bullet.rectangle"
    }

    // Series preservation is anchored to a single AO3 series, so it only applies
    // when this sheet is managing one work.
    private var soloWork: SavedWork? {
        works.count == 1 ? works[0] : nil
    }

    private var hasSeries: Bool {
        guard let soloWork else { return false }
        return URL(string: soloWork.seriesURL) != nil && !soloWork.seriesURL.isEmpty
    }

    private var selectedQueuesForSeries: [ReadingQueue] {
        sortedQueues.filter(isMember)
    }

    private func loadSeriesPreview() async {
        guard includeSeries, let soloWork, let url = URL(string: soloWork.seriesURL) else { return }
        checkingSeriesPreview = true
        do {
            let preview = try await AO3Client.shared.seriesPreview(seriesURL: url)
            seriesPrompt = ReadingQueueService.seriesPrompt(for: preview, threshold: 5)
        } catch {
            seriesPrompt = ReadingQueueService.seriesPrompt(for: nil, threshold: 5, previewFailed: true)
        }
        checkingSeriesPreview = false
    }

    private func preserveSelectedSeries() {
        guard privacy.allows(privacyTarget), !preservingSeries, let soloWork,
              URL(string: soloWork.seriesURL) != nil else { return }
        let queues = selectedQueuesForSeries
        guard !queues.isEmpty else { return }
        preservingSeries = true
        seriesResult = nil
        seriesTask = Task { @MainActor in
            defer {
                preservingSeries = false
                seriesTask = nil
            }
            guard !Task.isCancelled, privacy.allows(privacyTarget) else { return }
            let result: ReadingQueueService.SeriesPreservationResult = if let seriesPrompt,
                                                                          seriesPrompt.canUsePreviewForPreservation,
                                                                          let summaries = seriesPrompt.preview?.works {
                await ReadingQueueService.preserveSeries(
                    summaries,
                    to: queues,
                    state: .new,
                    origin: origin ?? ReadingQueueMembershipOrigin(kind: .manual),
                    in: context,
                    progress: { seriesResult = $0 }
                )
            } else {
                await ReadingQueueService.preserveSeries(
                    anchoredAt: soloWork,
                    to: queues,
                    state: .new,
                    origin: origin ?? ReadingQueueMembershipOrigin(kind: .manual),
                    in: context,
                    progress: { seriesResult = $0 }
                )
            }
            if privacy.allows(privacyTarget) { seriesResult = result }
        }
    }

    private func cancelSeriesPreservation() {
        seriesTask?.cancel()
        preservingSeries = false
    }

    private func toggle(_ queue: ReadingQueue) {
        guard !works.isEmpty, privacy.allows(privacyTarget) else { return }
        guard !workingQueueIDs.contains(queue.id) else { return }
        Haptics.selection()
        if let sourceQueue {
            move(to: queue, from: sourceQueue)
            return
        }
        if onMoved == nil, isMember(queue) {
            ReadingQueueService.removeFromQueue(works, from: queue, in: context)
            return
        }
        let resolvedOrigin = origin ?? ReadingQueueMembershipOrigin(kind: .manual)
        if let onMoved {
            let result = ReadingQueueService.prepareBulkMove(
                works, to: queue, excluding: sourceQueueID, state: entryState, origin: resolvedOrigin, in: context
            )
            guard !result.moved.isEmpty else { return }
            onMoved(result.moved)
            if KeepOffline.queueKeeps(queue.keepsWorksOffline) {
                Task {
                    // One run over many works: a gap between works and a stop on pushback.
                    await ReadingQueueService.preserveMany(result.added, in: context, allowsWork: { work in
                        work.activeQueueMemberships.contains(where: { $0.queue?.id == queue.id })
                            && privacy.allows(.works([work], twins: remoteWorks))
                    })
                }
            }
            UserDefaults.standard.set(queue.id.uuidString, forKey: "lastAddedReadingQueueID")
            dismiss()
            return
        }
        let nonMembers = works.filter { work in !work.queueMemberships.contains { $0.queue?.id == queue.id } }
        workingQueueIDs.insert(queue.id)
        Task {
            defer { workingQueueIDs.remove(queue.id) }
            guard privacy.allows(privacyTarget) else { return }
            await addWorks(nonMembers, to: queue, origin: resolvedOrigin)
            UserDefaults.standard.set(queue.id.uuidString, forKey: "lastAddedReadingQueueID")
        }
    }

    private func addWorks(_ works: [SavedWork], to queue: ReadingQueue, origin: ReadingQueueMembershipOrigin) async {
        guard privacy.allows(privacyTarget) else { return }
        guard KeepOffline.queueKeeps(queue.keepsWorksOffline) else {
            ReadingQueueService.append(works, to: queue, state: entryState, origin: origin, in: context)
            return
        }
        // One work the reader picked downloads signed in, so a work for registered
        // users is kept too; more than one is a run, anonymous, with a gap and a stop.
        if works.count == 1, let work = works.first {
            _ = await ReadingQueueService.addAndPreserve(
                work, to: queue, state: entryState, origin: origin, in: context,
                allowsPreservation: { _ in privacy.allows(privacyTarget) },
                fetchMetadata: WorkAvailability.signedInFetch, signedInDownload: true
            )
            return
        }
        // One run over many works: a gap between works and a stop on pushback.
        await ReadingQueueService.addAndPreserveMany(
            works, to: queue, state: entryState, origin: origin, in: context,
            // Each work for itself: one that AO3 has rated up is skipped, not the rest.
            allowsPreservation: { work in privacy.allows(.works([work], twins: remoteWorks)) }
        )
    }

    private func move(to queue: ReadingQueue, from source: ReadingQueue) {
        if source.id != queue.id {
            ReadingQueueService.move(
                works,
                from: source,
                to: queue,
                state: entryState,
                origin: origin,
                in: context
            )
            if KeepOffline.queueKeeps(queue.keepsWorksOffline) {
                downloadQueue.enqueue(KeepOffline.downloadItems(for: works).map { item in
                    var item = item
                    item.requiresOfflineQueue = true
                    return item
                }, into: context)
            }
            UserDefaults.standard.set(queue.id.uuidString, forKey: "lastAddedReadingQueueID")
        }
        sourceQueue = nil
        dismiss()
    }

    private func seriesCompletionText(_ result: ReadingQueueService.SeriesPreservationResult) -> String {
        if preservingSeries, result.total > 0 {
            return "Adding \(result.completed) of \(result.total) series works…"
        }
        if result.cancelled > 0 {
            return "Stopped adding the series. \(result.preserved) work"
                + "\(result.preserved == 1 ? " was" : "s were") added."
        }
        if result.total == 0 { return "No series works were found." }
        let parts = result.summaryParts(verb: "added")
        return parts.isEmpty ? "Series works are already in the selected queues." : parts.joined(separator: ", ") + "."
    }

    private func create() {
        guard privacy.allows(privacyTarget) else { return }
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let queue = ReadingQueueService.createQueue(named: trimmed, in: context)
        newName = ""
        if onMoved != nil {
            toggle(queue)
            return
        }
        if let sourceQueue {
            move(to: queue, from: sourceQueue)
            return
        }
        let resolvedOrigin = origin ?? ReadingQueueMembershipOrigin(kind: .manual)
        workingQueueIDs.insert(queue.id)
        Task {
            defer { workingQueueIDs.remove(queue.id) }
            guard privacy.allows(privacyTarget) else { return }
            await addWorks(works, to: queue, origin: resolvedOrigin)
            UserDefaults.standard.set(queue.id.uuidString, forKey: "lastAddedReadingQueueID")
        }
    }
}
