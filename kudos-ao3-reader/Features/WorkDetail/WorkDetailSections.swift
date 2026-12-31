import SwiftData
import SwiftUI

// The Tags, Comments, and Library sections of the Work Details hub. Tags carries
// the AO3 classification links (tap-to-search); Comments is the native
// comments entry point (no comment pages are fetched until the user opens
// them); Library holds every piece of local/personal state — the My copy
// sheet's rows, clearly separated from AO3 metadata.

extension WorkDetailView {
    // MARK: - Tags section

    private struct TagGroup {
        let title: String
        let tags: [String]
        let field: AO3TagSearch.Field
    }

    /// Version E's three groups lead; archive warnings and fandoms keep their
    /// place after them. Fandoms are links too: the label above the title names
    /// only the first, and these are how a reader reaches the others.
    private var tagGroups: [TagGroup] {
        let categorized: [TagGroup] = [
            TagGroup(title: "Relationships", tags: displayRelationships, field: .relationship),
            TagGroup(title: "Characters", tags: displayCharacters, field: .character),
            TagGroup(title: "Additional tags", tags: displayFreeforms, field: .freeform),
            TagGroup(title: "Warnings", tags: displayWarnings, field: .warning),
            TagGroup(title: "Fandoms", tags: displayFandoms, field: .fandom)
        ].filter { !$0.tags.isEmpty }
        if !categorized.isEmpty { return categorized }
        // Un-refreshed local imports carry only a flat, uncategorized tag list.
        if let flat = localWork?.workTags, !flat.isEmpty {
            return [TagGroup(title: "Tags", tags: flat, field: .freeform)]
        }
        return []
    }

    @ViewBuilder
    var tagSections: some View {
        let groups = tagGroups
        Section {
            WorkDetailDisclosureHeader(
                title: "Tags", digest: tagDigest(groups), isExpanded: $tagsExpanded
            )
            .pageBodyRow(top: 14)

            if tagsExpanded {
                if groups.isEmpty {
                    // A plain imported EPUB has no AO3 identity, so it says why it
                    // has no AO3 tags rather than that AO3 hasn't sent them yet.
                    Text(ao3WorkID != nil
                        ? "AO3 hasn't provided tags for this work yet."
                        : "This imported work isn't linked to AO3, so you won't see AO3 tags here.")
                        .font(.subheadline)
                        .foregroundStyle(.secondaryInk)
                        .pageBodyRow(top: 6)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(groups, id: \.title) { tagRow($0) }
                    }
                    .padding(.bottom, 12)
                    .pageBodyRow(top: 2)
                }
            }
        }
    }

    private func tagDigest(_ groups: [TagGroup]) -> String {
        let digest = WorkDetailDisclosure.tagsDigest(
            relationships: displayRelationships.count,
            characters: displayCharacters.count,
            additional: displayFreeforms.count
        )
        let total = groups.reduce(0) { $0 + $1.tags.count }
        guard digest == "No AO3 tags", total > 0 else { return digest }
        return "\(total) tag\(total == 1 ? "" : "s")"
    }

    /// The group's name on its own line, its comma-separated search links below it, so the
    /// tags use the full width (owner, 2026-11-16: "below - not next to - their header").
    private func tagRow(_ group: TagGroup) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            tagGroupLabel(group)
            WorkDetailTagLinks(tags: group.tags, field: group.field)
        }
    }

    private func tagGroupLabel(_ group: TagGroup) -> some View {
        Text(group.title)
            .font(.footnote)
            .foregroundStyle(.secondaryInk)
            .padding(.top, 1)
            .accessibilityAddTraits(.isHeader)
    }

    // MARK: - Comments

    /// Board 19's Comments row: the name, the count, a chevron into the
    /// discussion.
    ///
    /// The row replaces three (All comments, Chapter comments, Write a comment).
    /// Nothing is lost: the native Comments screen opens on all comments and
    /// carries the By Chapter picker and the write bar itself, and the ••• menu
    /// still lists Comments under On AO3.
    ///
    /// The link stays value-based. A destination-based `NavigationLink` would
    /// sit outside the stack's path and be discarded by the author-byline push
    /// made from inside Comments — see `AO3CommentsRoute`.
    @ViewBuilder
    var commentsSection: some View {
        if let id = ao3WorkID {
            Section {
                // Space above the card, as its own row: padding on the segment
                // would stretch the card's row background into it.
                Color.clear
                    .frame(height: 14)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .accessibilityHidden(true)

                WorkDetailCommentsRow(count: displayComments)
                    .subjectRowNavigation(
                        to: AO3CommentsRoute(workID: id, context: commentsWorkContext),
                        accessibilityLabel: WorkDetailCommentsRow.accessibilityLabel(count: displayComments)
                    )
                    .accessibilityHint("Comments load only when you open them")
                    .panelSegment(0, of: 1, gutter: SubjectMetrics.gutter)
            }
        }
    }

    // MARK: - Library section

    @ViewBuilder
    var librarySections: some View {
        if let work = localWork {
            myCopyStripSection(for: work)
            libraryStatusSection(for: work)
            libraryQueuesSection(for: work)
            libraryCollectionsSection(for: work)
            libraryStorageSection(for: work)
            libraryActivitySection(for: work)
            // Origin and conversion are facts about the local file, and 1a puts
            // everything local behind this sheet rather than on the page.
            WorkProvenanceSections(work: work, remote: privacyRemote)
        } else {
            Section {
                Text(BrowseBoardCopy.unsavedCopy)
                    .font(.subheadline)
                    .foregroundStyle(.secondaryInk)
                    .myCopyRow()
            } footer: {
                // The pre-redesign remote lifecycle guidance (reading downloads
                // the file; finishing frees it unless saved/favorited).
                Text(statusFooter)
            }
        }
        myTagsSection
    }

    /// 1a's three figures under the sheet's title: how far in, how much is on the
    /// device, and whether it is kept (never freed on finishing).
    private func myCopyStripSection(for work: SavedWork) -> some View {
        let copy = WorkDetailPresentation.localCopy(for: work)
        let hasFile = copy != nil
        // A work never opened has no progress, whatever its chapter count suggests.
        let fraction = work.usesHTMLPlace
            ? work.readingProgress
            : work.publicationProgress ?? (work.hasEPUB || !work.hasStartedReading ? nil : work.startedReadingProgress)
        let progress = fraction.map { "\(Int(($0 * 100).rounded()))%" } ?? "—"
        let size = copy.flatMap { WorkDetailPresentation.fileSizeLabel(forFileAt: $0.url) } ?? "—"
        // An HTML copy (phone test build) is never freed on finishing.
        let kept = hasFile && (work.isProtected || copy?.kind == "HTML")
        return Group {
            SubjectStatStrip(
                cells: [
                    .init(value: progress, label: "Progress"),
                    .init(value: size, label: "On device"),
                    .init(value: kept ? "Kept" : "No", label: "Preserved", tint: kept ? .green : nil)
                ],
                palette: workPalette
            )
            .myCopyRow(top: 0, bottom: 0)
        }
    }

    private func libraryStatusSection(for work: SavedWork) -> some View {
        Group {
            myCopyHeader("Status")
            let download = WorkDetailPresentation.downloadState(WorkDownload.action(for: work))
            myCopyToggleRow(download.title, isOn: download.isOn, disabled: working || !download.isEnabled,
                            action: toggleSaved)
            savedForLaterRow(for: work)
            // No retry for an HTML copy (phone test build): the work is already offline.
            // A queued or "preserving" work with no live run was stopped (pushback, or the
            // app was closed), so it gets Retry too, but only where a queue keeps it
            // offline: a work in a queue that doesn't is "queued" with nothing to fetch.
            if work.isQueuedForLater, !work.hasLocalCopy, !preservingStatusIsBusy,
               work.isInSavedForLaterQueue || work.isKeptOffline,
               [.failed, .missingFile, .queued, .preserving].contains(work.epubPreservationStatus) {
                Button {
                    retryPreservation(work)
                } label: {
                    myCopyAddLabel("Retry Queue Preservation", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.plain)
                .myCopyRow()
            }
            // 1a names the state and checks it, rather than a verb.
            myCopyToggleRow(
                "Finished",
                isOn: work.isFinished,
                disabled: working,
                action: toggleFinished
            )
        }
    }

    func myCopyHeader(_ title: String, note: String? = nil) -> some View {
        MyCopyGroupHeader(title: title, note: note)
    }

    /// Binary-state row: the name, and 1a's filled check in the work's colour
    /// when on. Tapping toggles in place, so no chevron.
    private func myCopyToggleRow(
        _ title: String, isOn: Bool, value: String? = nil, busy: Bool = false,
        disabled: Bool, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Text(title)
                    .font(.system(size: myCopyRowTitleSize))
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if isOn {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                }
                if busy {
                    ProgressView().controlSize(.small).accentFill()
                } else if let value {
                    myCopyValue(value)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .accessibilityValue(isOn ? "On" : "Off")
        .myCopyRow()
    }

    /// A fact row: name on the left, the value dim and tabular on the right.
    func myCopyValueRow(_ title: String, _ value: String) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.system(size: myCopyRowTitleSize))
                .frame(maxWidth: .infinity, alignment: .leading)
            myCopyValue(value)
        }
        .accessibilityElement(children: .combine)
        .myCopyRow()
    }

    private func myCopyValue(_ value: String) -> some View {
        Text(value)
            .font(.system(size: myCopyValueSize))
            .monospacedDigit()
            .foregroundStyle(.secondaryInk)
            .lineLimit(1)
            .truncationMode(.middle)
    }

    /// 1a's "+ Add to queue": an accent plus and label, the group's last row.
    private func myCopyAddLabel(_ title: String, systemImage: String = "plus") -> some View {
        HStack(spacing: 8) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .semibold))
            Text(title)
                .font(.system(size: myCopyActionSize, weight: .medium))
        }
        .foregroundStyle(.tint)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func savedForLaterRow(for work: SavedWork) -> some View {
        let queued = work.isInSavedForLaterQueue
        return myCopyToggleRow(
            "Want to Read",
            isOn: queued,
            value: queued ? WorkDetailPresentation.preservationStatusLabel(for: work) : nil,
            busy: preservingStatusIsBusy,
            disabled: working || preservingStatusIsBusy
        ) {
            if queued { removeFromSavedForLater() } else { saveForLater(from: nil) }
        }
    }

    /// One row per queue ("Neon reread · #3 of 12"), then Add to queue — 1a.
    private func libraryQueuesSection(for work: SavedWork) -> some View {
        Group {
            myCopyHeader("Queues")
            ForEach(queueMembershipLines(for: work)) { line in
                myCopyValueRow(line.name, line.position ?? "")
            }
            Button {
                showAddToQueue(from: nil)
            } label: {
                myCopyAddLabel("Add to queue")
            }
            .buttonStyle(.plain)
            .disabled(working)
            .myCopyRow(top: 6, bottom: 6)
        }
    }

    /// One display line per membership. Identified by the membership's UUID, not
    /// the rendered text — two same-named queues can produce identical strings.
    private struct QueueMembershipLine: Identifiable {
        let id: UUID
        let name: String
        let position: String?
    }

    /// Queue name and "#position of count", using the same ordering projection
    /// the queue screen itself renders. Counted from the live memberships: a
    /// soft-deleted queue keeps its memberships and must not be listed.
    private func queueMembershipLines(for work: SavedWork) -> [QueueMembershipLine] {
        work.activeQueueMemberships
            .compactMap { membership -> QueueMembershipLine? in
                guard let queue = membership.queue else { return nil }
                let orderedWorks = ReadingQueueService.orderedWorks(in: queue)
                let position = orderedWorks.firstIndex(where: { $0.id == work.id })
                    .map { "#\($0 + 1) of \(orderedWorks.count)" }
                return QueueMembershipLine(id: membership.id, name: queue.name, position: position)
            }
            .sorted { $0.name < $1.name }
    }

    private func libraryCollectionsSection(for work: SavedWork) -> some View {
        // A collection in Recently Deleted keeps its works, so only live ones.
        let names = work.activeCollections.map(\.name).sorted()
        return Group {
            myCopyHeader("Collections")
            ForEach(names, id: \.self) { name in
                Text(name)
                    .font(.system(size: myCopyRowTitleSize))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .myCopyRow()
            }
            Button {
                showAddToCollection(from: nil)
            } label: {
                myCopyAddLabel("Add to collection")
            }
            .buttonStyle(.plain)
            .disabled(working)
            .myCopyRow(top: 6, bottom: 6)
        }
    }

    private func libraryStorageSection(for work: SavedWork) -> some View {
        Group {
            myCopyHeader("Storage")
            myCopyValueRow("Download", downloadStatusText(for: work))
            if work.isQueuedForLater {
                myCopyValueRow(
                    "Preservation",
                    WorkDetailPresentation.preservationStatusLabel(for: work)
                )
            }
            myCopyValueRow("Source", work.origin.displayName)
            // What happens to the copy (kept, waiting, freed after finishing).
            Text(statusFooter)
                .font(.footnote)
                .foregroundStyle(.secondaryInk)
                .myCopyRow()
        }
    }

    private func downloadStatusText(for work: SavedWork) -> String {
        // A copy fetched only to read is not "Downloaded" (owner, 2026-10-01).
        let copy = WorkDetailPresentation.localCopy(for: work)
        if work.isDownloaded, let copy {
            if let size = WorkDetailPresentation.fileSizeLabel(forFileAt: copy.url) {
                return "Downloaded · \(size)"
            }
            return "Downloaded"
        }
        // A copy fetched only to read: here for now, but not kept.
        // Or never here at all: its download didn't finish.
        if copy != nil || (ao3WorkID != nil && work.neverHadCopy) { return "Not downloaded" }
        // Only an AO3-identified work can actually re-download; an imported EPUB
        // with a missing file has no recovery path to promise.
        return ao3WorkID != nil
            ? "Removed to save space. Kudos gets it again when you read it"
            : "File missing. An imported work can't be downloaded again"
    }

    private func libraryActivitySection(for work: SavedWork) -> some View {
        Group {
            myCopyHeader("Activity")
            myCopyValueRow("Added", WorkStat.displayDate(work.dateAdded, time: .shortened))
            let downloadedText = work.downloadedAt.map { WorkStat.displayDate($0) } ?? "Not recorded"
            Button { showingDownloadedDateEditor = true } label: {
                HStack(spacing: 10) {
                    Text("Downloaded")
                        .font(.system(size: myCopyRowTitleSize))
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    myCopyValue(downloadedText)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .sheetOrigin(WorkDetailSheetOrigin.downloaded.rawValue)
            .accessibilityLabel("Edit downloaded date")
            .accessibilityValue(downloadedText)
            .myCopyRow()
            myCopyValueRow(
                "Last opened",
                work.shelfLastReadDate.map { WorkStat.displayDate($0, time: .shortened) } ?? "Never"
            )
            // Bar and label share one source: `readingProgress`'s chapter
            // fallback draws a bar for works never opened. An HTML place (phone test
            // build) has no EPUB progress, so it uses its own.
            if let progress = work.usesHTMLPlace ? work.readingProgress : work.publicationProgress,
               let progressLabel = WorkReadingPosition.cardProgressLabel(progress: progress) {
                VStack(spacing: 8) {
                    HStack(spacing: 10) {
                        Text("Progress")
                            .font(.system(size: myCopyRowTitleSize))
                            .frame(maxWidth: .infinity, alignment: .leading)
                        myCopyValue(progressLabel)
                    }
                    ProgressView(value: progress).accentFill()
                }
                .accessibilityElement(children: .combine)
                .myCopyRow()
            }
        }
    }

    // MARK: My Tags

    /// 1a: chosen tags as tinted chips with a remove mark, an "Add a tag"
    /// field, then suggestions as plain chips. Private to this device.
    private var myTagsSection: some View {
        Group {
            myCopyHeader("My tags", note: "private")
            VStack(alignment: .leading, spacing: 9) {
                let myTags = (localWork?.tags ?? []).sorted { $0.name < $1.name }
                if !myTags.isEmpty {
                    FlowLayout(spacing: 7, rowSpacing: 7) {
                        ForEach(myTags) { tag in
                            myTagChip(tag)
                        }
                    }
                }

                HStack(spacing: 10) {
                    TextField("Add a tag", text: $newTagName)
                        .font(.system(size: myCopyActionSize))
                        .onSubmit(addTypedTag)
                    Button("Add", action: addTypedTag)
                        .font(.system(size: myCopyActionSize, weight: .medium))
                        .buttonStyle(.borderless)
                        .disabled(newTagName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .subjectPanel()

                if !suggestions.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 7) {
                            ForEach(suggestions, id: \.self) { name in
                                Button { apply(named: name) } label: {
                                    Text(name)
                                        .font(.system(size: tagChipSize))
                                        .foregroundStyle(.primary)
                                        .padding(.horizontal, 11)
                                        .padding(.vertical, 6)
                                        .subjectPanel(cornerRadius: SubjectMetrics.capsuleRadius)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Add tag \(name)")
                            }
                        }
                    }
                    .horizontalScrollViewport()
                }
            }
            .myCopyRow(bottom: 24)
        }
    }

    /// Tapping the name filters the Library by it; the minus removes it.
    private func myTagChip(_ tag: Tag) -> some View {
        HStack(spacing: 7) {
            Button { router.filterLibrary(.userTag, tag.name) } label: {
                Text(tag.name)
                    .font(.system(size: tagChipSize, weight: .medium))
            }
            .buttonStyle(.plain)
            Button { removeTag(tag) } label: {
                Image(systemName: "minus")
                    .font(.system(size: 11, weight: .semibold))
                    .opacity(0.6)
            }
            .buttonStyle(.plain)
            .layoutFreeHitTarget { removeTag(tag) }
            .accessibilityLabel("Remove tag \(tag.name)")
        }
        .foregroundStyle(.tint)
        .padding(.leading, 11)
        .padding(.trailing, 9)
        .padding(.vertical, 6)
        .background(
            SubjectMetrics.controlShape(dynamicTypeSize)
                .fill(.accentFill.opacity(0.16))
                .overlay(
                    SubjectMetrics.controlShape(dynamicTypeSize)
                        .strokeBorder(.tint.opacity(0.22), lineWidth: 0.5)
                )
        )
    }
}

struct DownloadedDateEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    let work: SavedWork
    let remote: AO3WorkSummary?
    private var privacy = WorkPresentationPrivacy()
    private var privacyTarget: WorkPrivacyTarget { .work(CanonicalWork(local: work, remote: remote)) }
    @State private var date: Date
    private let importFormat: String?

    init(work: SavedWork, remote: AO3WorkSummary? = nil) {
        self.work = work
        self.remote = remote
        _date = State(initialValue: work.downloadedAt ?? work.dateAdded)
        importFormat = work.origin.supportsLiveLookup ? nil : WorkRedownloadability.importFormatDisplayName(for: work.id)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    BrowseBoardWorkContext(
                        title: work.title,
                        kicker: work.origin.supportsLiveLookup ? work.workFandoms.first : importedKicker,
                        fandoms: work.workFandoms,
                        metadata: downloadedMetadata
                    )
                }
                .appThemedRows()

                Section {
                    DatePicker(selection: $date, in: ...Date(), displayedComponents: .date) {
                        Label("Date", systemImage: "calendar")
                    }
                    .accentFill()
                }
                .appThemedRows()
            }
            .formStyle(.grouped)
            .appThemedScroll()
            .navigationTitle("Downloaded")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        guard privacy.allows(privacyTarget) else { return }
                        work.downloadedAt = date
                        work.markModified()
                        context.saveBestEffort(reason: "Saving downloaded date failed")
                        dismiss()
                    }
                    .buttonStyle(.kudosPrimary)
                    .onGlassPanel()
                }
            }
        }
        .workPrivacyBoundary(privacyTarget)
    }

    private var importedKicker: String {
        guard let format = importFormat else {
            return "Imported"
        }
        return "Imported · \(format)"
    }

    private var downloadedMetadata: String {
        var parts: [String] = []
        if !work.origin.supportsLiveLookup && work.origin != .importedFile {
            parts.append("From \(work.origin.displayName)")
        }
        if let fandom = work.workFandoms.first, !work.origin.supportsLiveLookup {
            parts.append(fandom)
        }
        return parts.joined(separator: " · ")
    }
}

extension View {
    /// A My copy row: flush to the sheet's edge, no card, no separator.
    func myCopyRow(top: CGFloat = 3, bottom: CGFloat = 3) -> some View {
        let edge = SubjectMetrics.gutter
        return listRowInsets(EdgeInsets(top: top, leading: edge, bottom: bottom, trailing: edge))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }
}

/// Version E: one group's tags as wrapping text with inline links, the way AO3
/// prints them. Not a Button per tag in a flow layout: those caught taps well
/// below their own line, on the next section's header (seen on Lane E, 11-10).
struct WorkDetailTagLinks: View {
    let tags: [String]
    let field: AO3TagSearch.Field

    @Environment(AppRouter.self) private var router
    @Environment(\.accentInk) private var accentInk

    var body: some View {
        Text(WorkDetailTagLink.text(tags))
            .font(.subheadline)
            .tint(accentInk)
            .frame(maxWidth: .infinity, alignment: .leading)
            .environment(\.openURL, OpenURLAction { url in
                guard let tag = WorkDetailTagLink.tag(from: url) else { return .discarded }
                router.searchAO3(field, tag)
                return .handled
            })
    }
}

/// The in-app link a tag carries: any tag text survives the round trip
/// ("Tenth Doctor & Donna Noble", "Ben Solo/Rey").
enum WorkDetailTagLink {
    static let scheme = "kudos-tag"

    static func url(for tag: String) -> URL? {
        tag.addingPercentEncoding(withAllowedCharacters: .alphanumerics)
            .flatMap { URL(string: scheme + ":" + $0) }
    }

    static func tag(from url: URL) -> String? {
        guard url.scheme == scheme else { return nil }
        return String(url.absoluteString.dropFirst(scheme.count + 1)).removingPercentEncoding
    }

    static func text(_ tags: [String]) -> AttributedString {
        var text = AttributedString()
        for (index, tag) in tags.enumerated() {
            if index > 0 { text += AttributedString(", ") }
            var link = AttributedString(tag)
            link.link = url(for: tag)
            text += link
        }
        return text
    }
}

/// Work Detail's Comments row (`iPhone-WorkDetail`, `WorkDetail-Proposed`,
/// `WD-E-Mix`): leading accent speech-bubble icon, 17pt label and count,
/// trailing chevron, 52pt minimum height, stacking the count under the label
/// at accessibility sizes.
struct WorkDetailCommentsRow: View {
    let count: Int?

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    static func countText(_ count: Int?) -> String? {
        count.map { $0.formatted() }
    }

    static func accessibilityLabel(count: Int?) -> String {
        guard let text = countText(count) else { return "Comments" }
        return "Comments, \(text)"
    }

    var body: some View {
        let countLabel = Self.countText(count)
        HStack(spacing: 10) {
            Image(systemName: "bubble.left")
                .font(.title3)
                .foregroundStyle(.accentInk)
                .accessibilityHidden(true)
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 2) {
                    commentsTitle
                    if let countLabel {
                        commentsCount(countLabel)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                commentsTitle
                Spacer(minLength: 0)
                if let countLabel {
                    commentsCount(countLabel)
                }
            }
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Color.secondary.opacity(0.7))
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(minHeight: 52)
        .contentShape(Rectangle())
    }

    /// The row is pushed by a background link that already speaks
    /// `accessibilityLabel(count:)`. Leaving these texts in the tree makes
    /// VoiceOver read the count twice.
    private var commentsTitle: some View {
        Text("Comments")
            .font(.body)
            .foregroundStyle(.primary)
            .accessibilityHidden(true)
    }

    private func commentsCount(_ text: String) -> some View {
        Text(text)
            .font(.body)
            .monospacedDigit()
            .foregroundStyle(.secondaryInk)
            .accessibilityHidden(true)
    }
}
