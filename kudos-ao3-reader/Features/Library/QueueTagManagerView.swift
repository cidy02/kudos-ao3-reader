import SwiftData
import SwiftUI

/// Artboard **1bh**'s tag manager, minus the half that needs collaboration.
///
/// 1bh is the *shared* queue's tag manager, and its own label says what makes it
/// different: "tags on a shared queue have an author, so every row carries who
/// added it — that is the only thing that separates this from a private queue's
/// tag list". There is no sharing in this app, so there is no author to name, and
/// a "you" on every row would be a column that never says anything else.
/// Everything else the board draws is about tags and works, and all of it is
/// local.
///
/// Reached from Queue Details, which 1h calls "Manage all tags as the way out to
/// the shared vocabulary" — the same `Tag` a work carries, not a queue-only copy.
struct QueueTagManagerView: View {
    let queue: ReadingQueue?
    var onShowOnlyTag: (Tag) -> Void = { _ in }

    init(queue: ReadingQueue? = nil, onShowOnlyTag: @escaping (Tag) -> Void = { _ in }) {
        self.queue = queue
        self.onShowOnlyTag = onShowOnlyTag
    }

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(ThemeManager.self) private var themeManager
    @Environment(PrivacyGate.self) private var gate
    @AppStorage("hideMatureContent") private var hideMature = true
    @AppStorage("matureContentMode") private var matureMode: MaturePrivacyMode = .obscure
    /// Smart queues count and edit only what Hide Mature lets the reader see.
    private func isVisible(_ work: SavedWork) -> Bool { !gate.isHidden(work, enabled: hideMature, mode: matureMode) }
    @Query(filter: #Predicate<ReadingQueue> { !$0.isPendingDeletion }, sort: \ReadingQueue.sortOrder)
    private var allQueues: [ReadingQueue]
    @Query(sort: \Tag.name) private var allTags: [Tag]
    @State private var newTagName = ""
    @State private var editing: Tag?
    /// "Remove from N works" asks first, like every other removal (T-288).
    @State private var pendingRemoval: Tag?

    @ScaledMetric(relativeTo: .subheadline) private var countSize: CGFloat = 15
    @ScaledMetric(relativeTo: .subheadline) private var inputSize: CGFloat = 15
    @ScaledMetric(relativeTo: .headline) private var buttonLabelSize: CGFloat = 15
    @ScaledMetric(relativeTo: .caption) private var footnoteSize: CGFloat = 11.5

    /// The queue's own colour, as Queue Details draws it — or the app's accent
    /// scope when opened from the Reading Queues organizer across all queues.
    private var palette: SubjectPalette {
        guard let queue else { return themeManager.scopePalette }
        return themeManager.appTheme.subjectPalette(hue: queue.displayHue, pickedHex: queue.colorHex)
    }

    private var gutter: CGFloat { SubjectMetrics.gutter }

    var body: some View {
        // Counted once per body rather than per row and per sort comparison,
        // which walked every work in the queue for every tag, twice per compare.
        let counts = queue?.workCountsByTag(where: isVisible) ?? Self.queueCountsByTag(in: allQueues)
        let sourceTags = queue?.tags ?? allTags
        let used = sourceTags.filter { counts[$0.persistentModelID, default: 0] > 0 }
            .sorted {
                let lhs = counts[$0.persistentModelID, default: 0]
                let rhs = counts[$1.persistentModelID, default: 0]
                return lhs != rhs ? lhs > rhs : $0.name < $1.name
            }
        let unused = sourceTags.filter { counts[$0.persistentModelID, default: 0] == 0 }
            .sorted { $0.name < $1.name }
        let headerFact = if let queue {
            "\(queue.displayName) · \(singleQueueTally(for: queue))"
        } else {
            "All Queues · \(Self.allQueuesTally(tagCount: used.count, queueCount: allQueues.count))"
        }
        return List {
            Section {
                SubjectPageFact(headerFact, gutter: gutter)
                    .pageBodyRow(top: 12, gutter: 0)
            }

            if !used.isEmpty {
                Section {
                    groupLabel(queue == nil ? "On Your Queues" : "In This Queue")
                    tagPanel(used, counts: counts).pageBodyRow(top: 8, gutter: gutter)
                }
            }

            // 1bh keeps these in their own group rather than sweeping them up,
            // and says why: on a shared queue "a collaborator may still be
            // filling an empty tag". The grouping is still right for one person —
            // a tag you have made but not applied yet is not rubbish.
            if !unused.isEmpty {
                Section {
                    groupLabel("Unused")
                    tagPanel(unused, counts: counts).pageBodyRow(top: 8, gutter: gutter)
                    footnote("Unused tags stay here until you remove them. You can apply them later.")
                }
            }

            // Last, where 1bh draws it — below the tags it adds to.
            Section {
                groupLabel("Add")
                addPanel.pageBodyRow(top: 8, gutter: gutter)
                footnote("A tag you use here is the same tag on your works.")
            }
        }
        .cardList()
        // Rows at their own padding, not the List minimum (L3-FORM-1).
        .environment(\.defaultMinListRowHeight, 0)
        .subjectScreenWash(title: "Manage Tags", palette: palette)
        #if DEBUG
        .task {
            if DebugLaunchRoute.takePush("queuetagedit") {
                try? await Task.sleep(for: .seconds(1))
                editing = sourceTags.min { $0.name < $1.name }
            }
        }
        #endif
        .sheet(item: $editing) { tag in
            QueueTagEditSheet(
                tag: tag,
                queue: queue,
                siblings: sourceTags.filter { $0.persistentModelID != tag.persistentModelID }
            )
        }
            .screenTint(palette)
    }

    /// The same ask as the edit sheet's Remove row, on the tag's own menu button.
    private func removalQuestion(
        on row: some View, for rowTag: Tag, counts: [PersistentIdentifier: Int]
    ) -> some View {
        row.confirmationDialog(
            removalTitle(counts: counts),
            isPresented: Binding(
                get: { pendingRemoval?.persistentModelID == rowTag.persistentModelID },
                set: { if !$0 { pendingRemoval = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingRemoval
        ) { tag in
            Button("Remove", role: .destructive) {
                if let queue {
                    queue.removeTagFromWorks(tag, where: isVisible)
                } else {
                    Self.removeTagFromQueues(tag, in: allQueues)
                }
                context.saveBestEffort(reason: "Removing tag failed")
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func removalTitle(counts: [PersistentIdentifier: Int]) -> String {
        guard let tag = pendingRemoval else { return "" }
        let count = counts[tag.persistentModelID, default: 0]
        if queue != nil {
            return count == 0
                ? "Remove “\(tag.name)” from this queue?"
                : "Remove “\(tag.name)” from \(count) work\(count == 1 ? "" : "s")?"
        }
        return "Remove “\(tag.name)” from \(count) queue\(count == 1 ? "" : "s")?"
    }

    /// 1bh's subtitle, minus its "everyone can add, only you can rename": there
    /// is no sharing in this app, so there is no one else to say it about.
    private func singleQueueTally(for queue: ReadingQueue) -> String {
        let tags = queue.tags.count
        let works = ReadingQueueService.orderedWorks(in: queue, where: isVisible).count
        guard tags > 0 else { return "No tags on this queue yet" }
        return "\(tags) tag\(tags == 1 ? "" : "s") across "
            + "\(works) work\(works == 1 ? "" : "s")"
    }

    static func allQueuesTally(tagCount: Int, queueCount: Int) -> String {
        guard tagCount > 0 else { return "No tags on your queues yet" }
        return "\(tagCount) tag\(tagCount == 1 ? "" : "s") across "
            + "\(queueCount) queue\(queueCount == 1 ? "" : "s")"
    }

    @MainActor
    static func queueCountsByTag(in queues: [ReadingQueue]) -> [PersistentIdentifier: Int] {
        var counts: [PersistentIdentifier: Int] = [:]
        for queue in queues {
            for tag in queue.tags {
                counts[tag.persistentModelID, default: 0] += 1
            }
        }
        return counts
    }

    @MainActor
    static func removeTagFromQueues(_ tag: Tag, in queues: [ReadingQueue]) {
        for queue in queues where queue.tags.contains(where: { $0.persistentModelID == tag.persistentModelID }) {
            queue.removeTag(tag)
        }
    }

    /// Renames `tag` and reindexes every saved work carrying it so Library
    /// search picks up the new name immediately (without bumping sync stamps).
    @MainActor
    static func renameTag(_ tag: Tag, to newName: String) {
        tag.name = newName
        for work in tag.works {
            WorkSearchIndex.reindex(work)
        }
    }

    private func groupLabel(_ text: String) -> some View {
        SubjectFieldLabel(text: text, style: .formGroup)
            .pageBodyRow(top: 18, gutter: gutter)
    }

    /// 1bh's rows: name, how many works IN THIS QUEUE carry the tag, and the
    /// prescribed five-item menu. `Tag` has no colour, so no colour dot is
    /// invented from its name.
    private func tagPanel(_ tags: [Tag], counts: [PersistentIdentifier: Int]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(tags.enumerated()), id: \.element.persistentModelID) { index, tag in
                if index > 0 { SubjectRowSeparator() }
                let count = counts[tag.persistentModelID, default: 0]
                removalQuestion(on: Menu {
                    tagMenu(tag, workCount: count)
                } label: {
                    SubjectFormRow(label: tag.name) {
                        HStack(spacing: 10) {
                            Text(count.compactCount)
                                .font(.system(size: countSize))
                                .monospacedDigit()
                                .foregroundStyle(.secondaryInk)
                            Image(systemName: "ellipsis")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.secondaryInk)
                                .accessibilityHidden(true)
                        }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tag.name)
                .accessibilityValue(
                    queue != nil
                        ? "\(count) work\(count == 1 ? "" : "s") in this queue"
                        : "\(count) queue\(count == 1 ? "" : "s")"
                ), for: tag, counts: counts)
            }
        }
        .subjectPanel()
    }

    @ViewBuilder
    private func tagMenu(_ tag: Tag, workCount: Int) -> some View {
        Button {
            editing = tag
        } label: {
            Label("Rename", systemImage: "pencil")
        }
        Button {
            editing = tag
        } label: {
            Label("Merge Into…", systemImage: "arrow.triangle.merge")
        }
        Button {
            dismiss()
            onShowOnlyTag(tag)
        } label: {
            Label("Show Only This Tag", systemImage: "line.3.horizontal.decrease.circle")
        }
        if queue != nil {
            Menu {
                ForEach(otherQueues) { destination in
                    Button(destination.displayName) { copy(tag, to: destination) }
                }
            } label: {
                Label("Copy Tag to Another Queue", systemImage: "square.on.square")
            }
            .disabled(otherQueues.isEmpty)
            Divider()
            Button(role: .destructive) {
                pendingRemoval = tag
            } label: {
                Label(
                    "Remove from \(workCount.compactCount) \(workCount == 1 ? "Work" : "Works")",
                    systemImage: "trash"
                )
            }
        } else if workCount > 0 {
            Divider()
            Button(role: .destructive) {
                pendingRemoval = tag
            } label: {
                Label(
                    "Remove from \(workCount.compactCount) \(workCount == 1 ? "Queue" : "Queues")",
                    systemImage: "trash"
                )
            }
        }
    }

    private var otherQueues: [ReadingQueue] {
        guard let queue else { return [] }
        return allQueues.filter { $0.persistentModelID != queue.persistentModelID }
    }

    private func copy(_ tag: Tag, to destination: ReadingQueue) {
        guard destination.addTag(named: tag.name, in: context) != nil else { return }
        context.saveBestEffort(reason: "Copying queue tag failed")
    }

    private var addPanel: some View {
        HStack(spacing: 10) {
            Image(systemName: "plus")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(themeManager.accentInk)
                .frame(width: 20)
                .accessibilityHidden(true)
            TextField("New Tag", text: $newTagName)
                .font(.system(size: inputSize))
                .onSubmit(addTypedTag)
            // Always present, dimmed while empty, as the old screen had it —
            // appearing only once typing starts put a submit control into a
            // panel VoiceOver had already read past.
            Button("Add", action: addTypedTag)
                .font(.system(size: buttonLabelSize, weight: .semibold))
                .foregroundStyle(themeManager.accentInk)
                .buttonStyle(.plain)
                .disabled(trimmedNewTag.isEmpty)
                .opacity(trimmedNewTag.isEmpty ? 0.35 : 1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .subjectPanel()
    }

    private func footnote(_ text: String) -> some View {
        Text(text)
            .font(.system(size: footnoteSize))
            .foregroundStyle(.secondaryInk)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .pageBodyRow(top: 8, gutter: gutter)
    }

    private var trimmedNewTag: String {
        newTagName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Looked up by name before being created: `Tag.name` is
    /// `@Attribute(.unique)`, so inserting a second one by the same name throws.
    private func addTypedTag() {
        let name = trimmedNewTag
        guard !name.isEmpty else { return }
        if let queue {
            guard queue.addTag(named: name, in: context) != nil else { return }
        } else {
            guard let known = try? context.fetch(FetchDescriptor<Tag>()) else { return }
            if !known.contains(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) {
                context.insert(Tag(name: name))
            }
        }
        context.saveBestEffort(reason: "Adding queue tag failed")
        newTagName = ""
    }
}

extension ReadingQueue {
    /// How many of this queue's works — `orderedWorks`, the set a reader sees,
    /// so Recently Deleted is excluded — carry each tag. One pass over the
    /// works, shared by the tag manager and its edit sheet so their figures
    /// cannot disagree.
    @MainActor
    func workCountsByTag(where include: ((SavedWork) -> Bool)? = nil) -> [PersistentIdentifier: Int] {
        var counts: [PersistentIdentifier: Int] = [:]
        for work in ReadingQueueService.orderedWorks(in: self, where: include) {
            for tag in work.tags {
                counts[tag.persistentModelID, default: 0] += 1
            }
        }
        return counts
    }

    /// Removes a tag from every visible member work and from this queue's tag
    /// vocabulary. Recently Deleted works keep their data, matching the count
    /// and merge population shown by the tag manager.
    @MainActor
    func removeTagFromWorks(_ tag: Tag, where include: ((SavedWork) -> Bool)? = nil) {
        for work in ReadingQueueService.orderedWorks(in: self, where: include) {
            guard work.tags.contains(where: { $0.persistentModelID == tag.persistentModelID })
            else { continue }
            work.tags.removeAll { $0.persistentModelID == tag.persistentModelID }
            work.markModified()
        }
        removeTag(tag)
    }
}

/// 1bh's second sheet: "one tag: rename, merge into a sibling with its count, or
/// strip it from all 18 works".
struct QueueTagEditSheet: View {
    let tag: Tag
    let queue: ReadingQueue?
    let siblings: [Tag]

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(ThemeManager.self) private var themeManager
    @Environment(PrivacyGate.self) private var gate
    @AppStorage("hideMatureContent") private var hideMature = true
    @AppStorage("matureContentMode") private var matureMode: MaturePrivacyMode = .obscure
    /// Smart queues count and edit only what Hide Mature lets the reader see.
    private func isVisible(_ work: SavedWork) -> Bool { !gate.isHidden(work, enabled: hideMature, mode: matureMode) }
    @Query(filter: #Predicate<ReadingQueue> { !$0.isPendingDeletion }, sort: \ReadingQueue.sortOrder)
    private var allQueues: [ReadingQueue]
    @Query(sort: \Tag.name) private var allTags: [Tag]
    @State private var name: String
    @State private var confirmStrip = false
    @State private var mergeTarget: Tag?

    init(tag: Tag, queue: ReadingQueue?, siblings: [Tag]) {
        self.tag = tag
        self.queue = queue
        self.siblings = siblings
        self._name = State(initialValue: tag.name)
    }

    @ScaledMetric(relativeTo: .caption) private var footnoteSize: CGFloat = 11.5

    private var palette: SubjectPalette {
        guard let queue else { return themeManager.scopePalette }
        return themeManager.appTheme.subjectPalette(hue: queue.displayHue, pickedHex: queue.colorHex)
    }

    private var gutter: CGFloat { SubjectMetrics.gutter }

    private var trimmed: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The tag this rename would collide with. `Tag.name` is
    /// `@Attribute(.unique)`, and `rename()` used to write the new name
    /// straight in. Measured (`collidingTagRenameCollapsesTheTwoTags`): the
    /// save does not throw — SwiftData's unique constraint silently collapses
    /// the two tags into one across the whole library, carrying both tags'
    /// works and queues onto the survivor. Nothing is lost, but a
    /// library-wide merge was happening under a button labelled Save, with no
    /// word of it. Blocked instead, case-insensitively: the store's constraint
    /// is case-sensitive, so "Angst" and "angst" would coexist, which every
    /// in-app add path refuses.
    private var renameConflict: Tag? {
        Tag.renameConflict(for: tag, proposedName: trimmed, among: allTags)
    }

    var body: some View {
        let counts = queue?.workCountsByTag(where: isVisible) ?? QueueTagManagerView.queueCountsByTag(in: allQueues)
        let itemCount = counts[tag.persistentModelID, default: 0]
        return NavigationStack {
            List {
                Section {
                    groupLabel("Name")
                    SubjectFormRow(label: "Name", arrangement: .control) {
                        TextField("Name", text: $name)
                            .multilineTextAlignment(.trailing)
                            .onSubmit(rename)
                    }
                    .subjectPanel()
                    .pageBodyRow(top: 8, gutter: gutter)
                    if let renameConflict {
                        footnote(conflictNote(renameConflict))
                    } else {
                        // The rename is global because the Tag is: this is the
                        // same word the reader's works carry.
                        footnote("Renaming this tag also renames it on your works and other queues.")
                    }
                }

                if !siblings.isEmpty {
                    Section {
                        groupLabel("Merge into Another Tag")
                        mergePanel(counts: counts, itemCount: itemCount).pageBodyRow(top: 8, gutter: gutter)
                        footnote(mergeNote(count: itemCount))
                    }
                }

                if queue != nil || itemCount > 0 {
                    Section {
                        groupLabel("Remove")
                        SubjectFormRow(
                            label: removeRowLabel(count: itemCount),
                            isDestructive: true,
                            action: { confirmStrip = true }
                        ) { EmptyView() }
                            .confirmationDialog(
                                removeDialogTitle(count: itemCount),
                                isPresented: $confirmStrip,
                                titleVisibility: .visible
                            ) {
                                Button("Remove", role: .destructive, action: strip)
                                Button("Cancel", role: .cancel) {}
                            } message: {
                                Text(stripNote(count: itemCount))
                            }
                            .subjectPanel()
                            .pageBodyRow(top: 8, gutter: gutter)
                    }
                }
            }
            .cardList()
            // Rows at their own padding, not the List minimum (L3-FORM-1).
            .environment(\.defaultMinListRowHeight, 0)
            .navigationTitle("Edit Tag")
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
                .subjectScreenWash(palette: palette)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save", action: rename)
                            .disabled(trimmed.isEmpty || trimmed == tag.name || renameConflict != nil)
                    }
                }
        }
        .screenTint(palette)
        #if os(iOS)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        #endif
    }

    private func groupLabel(_ text: String) -> some View {
        SubjectFieldLabel(text: text, style: .formGroup)
            .pageBodyRow(top: 18, gutter: gutter)
    }

    private func footnote(_ text: String) -> some View {
        Text(text)
            .font(.system(size: footnoteSize))
            .foregroundStyle(.secondaryInk)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .pageBodyRow(top: 8, gutter: gutter)
    }

    /// 1bh: each sibling with its count in this queue. The rows only ask — the
    /// merge happens behind a confirmation, on the row that asked. It used to run on
    /// the first tap with nothing to catch a slip, though the board's own note says it
    /// "cannot be undone from the app".
    private func mergePanel(counts: [PersistentIdentifier: Int], itemCount: Int) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(siblings.enumerated()), id: \.element.persistentModelID) { index, sibling in
                if index > 0 { SubjectRowSeparator() }
                let count = counts[sibling.persistentModelID, default: 0]
                SubjectFormRow(
                    label: sibling.name,
                    value: "\(count)",
                    isMonospaced: true,
                    action: { mergeTarget = sibling }
                )
                .accessibilityLabel("Merge into \(sibling.name)")
                .accessibilityValue(
                    queue != nil
                        ? "\(count) work\(count == 1 ? "" : "s") in this queue"
                        : "\(count) queue\(count == 1 ? "" : "s")"
                )
                .confirmationDialog(
                    "Merge “\(tag.name)” into “\(sibling.name)”?",
                    isPresented: Binding(
                        get: { mergeTarget?.persistentModelID == sibling.persistentModelID },
                        set: { if !$0 { mergeTarget = nil } }
                    ),
                    titleVisibility: .visible,
                    presenting: mergeTarget
                ) { target in
                    Button("Merge", role: .destructive) { merge(into: target) }
                    Button("Cancel", role: .cancel) {}
                } message: { _ in
                    Text(mergeNote(count: itemCount))
                }
            }
        }
        .subjectPanel()
    }

    private func removeRowLabel(count: Int) -> String {
        if queue != nil {
            return count == 0
                ? "Remove from This Queue"
                : "Remove Tag from \(count) \(count == 1 ? "Work" : "Works")"
        }
        return "Remove Tag from \(count) \(count == 1 ? "Queue" : "Queues")"
    }

    private func removeDialogTitle(count: Int) -> String {
        if queue != nil {
            return count == 0
                ? "Remove “\(tag.name)” from this queue?"
                : "Remove “\(tag.name)” from \(count) work\(count == 1 ? "" : "s")?"
        }
        return "Remove “\(tag.name)” from \(count) queue\(count == 1 ? "" : "s")?"
    }

    /// True of `merge(into:)` as written: works in THIS queue move over (or queues
    /// carrying this tag move over in all-queues mode), and the tag is not deleted
    /// because works elsewhere may still carry it.
    private func mergeNote(count: Int) -> String {
        let undo = " You can't undo this in Kudos."
        if queue == nil {
            switch count {
            case 0:
                return "No queue uses “\(tag.name)”."
            case 1:
                return "The 1 queue with “\(tag.name)” gets the tag you pick instead." + undo
            default:
                return "All \(count) queues with “\(tag.name)” get the tag you pick instead." + undo
            }
        }
        switch count {
        case 0:
            // No "cannot be undone" here: with nothing to retag, merging only
            // takes the tag off the queue, and `QueueTagSheet` puts it back in
            // one tap — the same change Remove makes, and Remove says so.
            return "No work in this queue uses “\(tag.name)”. Merging removes the tag from this queue."
        case 1:
            return "The 1 work in this queue gets the tag you pick, and “\(tag.name)” leaves the queue." + undo
        default:
            return "All \(count) works in this queue get the tag you pick, and “\(tag.name)” leaves the queue."
                + undo
        }
    }

    /// Points at Merge only when the colliding tag is actually in the merge
    /// list, i.e. on this queue — the library-wide `allTags` lookup can find a
    /// tag that lives only on works, which the list below never shows. And it
    /// says what Merge does (this queue's works), not "make them one tag",
    /// which a queue-scoped merge does not do.
    private func conflictNote(_ existing: Tag) -> String {
        let taken = "You already have a tag called “\(existing.name)”."
        let isSibling = siblings.contains { $0.persistentModelID == existing.persistentModelID }
        return isSibling
            ? taken + (queue != nil
                ? " To use it for this queue's works, choose it below."
                : " To merge your queues onto it, choose it below.")
            : taken
    }

    private func stripNote(count: Int) -> String {
        if queue == nil {
            return "This tag stays on your works."
        }
        switch count {
        case 0: return "This tag stays on your other works and queues."
        case 1: return "That work keeps its other tags. Works outside this queue keep this tag."
        default: return "Those works keep their other tags. Works outside this queue keep this tag."
        }
    }

    private func rename() {
        let next = trimmed
        guard !next.isEmpty, next != tag.name, renameConflict == nil else { return }
        QueueTagManagerView.renameTag(tag, to: next)
        if context.saveBestEffort(reason: "Renaming tag failed") {
            // Tags carry no stamp, so the sync observer can't see a rename.
            NotificationCenter.default.post(name: .kudosSyncRelevantSettingChanged, object: nil)
        }
        dismiss()
    }

    /// Moves every work in this queue off `tag` and onto `other`, then takes
    /// `tag` off the queue (or moves every queue carrying `tag` onto `other`
    /// in all-queues mode). The tag itself is left alone: it may still be on
    /// works outside this scope, and deleting it would strip those too.
    private func merge(into other: Tag) {
        if let queue {
            for work in ReadingQueueService.orderedWorks(in: queue) {
                guard work.tags.contains(where: { $0.persistentModelID == tag.persistentModelID })
                else { continue }
                work.tags.removeAll { $0.persistentModelID == tag.persistentModelID }
                if !work.tags.contains(where: { $0.persistentModelID == other.persistentModelID }) {
                    work.tags.append(other)
                }
                work.markModified()
            }
            queue.tags.removeAll { $0.persistentModelID == tag.persistentModelID }
            if !queue.tags.contains(where: { $0.persistentModelID == other.persistentModelID }) {
                queue.tags.append(other)
            }
            queue.markModified()
        } else {
            for candidate in allQueues
                where candidate.tags.contains(where: { $0.persistentModelID == tag.persistentModelID }) {
                candidate.tags.removeAll { $0.persistentModelID == tag.persistentModelID }
                if !candidate.tags.contains(where: { $0.persistentModelID == other.persistentModelID }) {
                    candidate.tags.append(other)
                }
                candidate.markModified()
            }
        }
        context.saveBestEffort(reason: "Merging tags failed")
        dismiss()
    }

    /// The same population as `merge(into:)` and every figure on this sheet —
    /// see its comment.
    private func strip() {
        if let queue {
            queue.removeTagFromWorks(tag, where: isVisible)
        } else {
            QueueTagManagerView.removeTagFromQueues(tag, in: allQueues)
        }
        context.saveBestEffort(reason: "Removing tag failed")
        dismiss()
    }
}

extension Tag {
    /// The existing tag a rename of `tag` to `proposedName` would collide with,
    /// or nil. Case-insensitive, matching how every in-app "add a tag" path
    /// dedupes (backup restore is the exception: it matches exact case), so
    /// "Fluff" and "fluff" are never both created by a rename either; `tag` itself is excluded so a case-only rename ("slow burn" →
    /// "Slow Burn") still goes through.
    static func renameConflict(for tag: Tag, proposedName: String, among tags: [Tag]) -> Tag? {
        let name = proposedName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        return tags.first {
            $0.persistentModelID != tag.persistentModelID
                && $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame
        }
    }
}
