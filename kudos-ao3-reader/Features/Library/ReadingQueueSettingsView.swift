import Foundation
import SwiftData
import SwiftUI

// MARK: - Queue details (artboard 1h)

/// Artboard **1h**'s "Queue details" screen — a settings surface for one
/// queue, pushed from `ReadingQueueBrowserView`'s overflow menu. A restyle of
/// what that toolbar already offers (rename, delete, a look at what's
/// preserved), not a new feature.
///
/// **Built:** the bare progress strip under the header (`QueueProgressStrip`);
/// "Last read", the latest of the member works' `lastReadDate`s
/// (`ReadingQueueFacts.lastRead`); TAGS as removable chips with an "Add tag"
/// chip into `QueueTagSheet` and "Manage all tags N" into `QueueTagManagerView`,
/// always shown; and a "Keep downloaded" toggle storing
/// `ReadingQueue.keepsWorksOffline` (`offlinePanel`). On (or never asked), the
/// queue's works keep their EPUBs and turning it on fetches missing ones; off,
/// the queue is a plain list (`KeepOffline`, T-276).
///
/// **The DESCRIPTION note** is `ReadingQueue.notes` (T-276), drawn in serif and
/// edited in place (`descriptionPanel`).
///
/// **The colour is editable now.** It used to be derived from the queue's name,
/// so there was nothing an edit affordance could open; `ReadingQueue.hue` is a
/// stored field and 1h's Colour row sets it. A queue that has never been given
/// one still falls back to the name hash, so nothing changed appearance.
struct ReadingQueueSettingsView: View {
    let queue: ReadingQueue
    /// "Home" or "Library" — the queue page's own origin, for the kicker.
    var originKicker = "Library"
    var onShowOnlyTag: (Tag) -> Void = { _ in }

    @Environment(\.modelContext) private var context
    @Environment(PrivacyGate.self) private var gate
    @AppStorage("hideMatureContent") private var hideMature = true
    @AppStorage("matureContentMode") private var matureMode: MaturePrivacyMode = .obscure
    @Environment(ThemeManager.self) private var themeManager
    /// The shared vocabulary "Manage all tags" counts.
    @Query private var allTags: [Tag]
    @Query(filter: #Predicate<SavedWork> { !$0.isPendingDeletion })
    private var libraryWorks: [SavedWork]
    @Query private var tagAliases: [TagAlias]
    @State private var tagsAsk = SheetAsk()
    #if DEBUG
    @State private var debugManageTags = false
    #endif

    @ScaledMetric(relativeTo: .caption) private var legendSize: CGFloat = 11.5
    @ScaledMetric(relativeTo: .caption) private var footnoteSize: CGFloat = 11.5

    private var palette: SubjectPalette {
        themeManager.appTheme.subjectPalette(hue: queue.displayHue, pickedHex: queue.colorHex)
    }

    private func resolveWorks() -> [SavedWork] {
        if queue.kind == .smart {
            let snapshot = ReadingQueueService.SmartLibrarySnapshot(
                works: libraryWorks,
                aliases: TagAliasResolver(models: tagAliases)
            )
            // Hide Mature before the limit, as on the queue page: these facts describe what the reader sees.
            return snapshot.matching(queue) { !gate.isHidden($0, enabled: hideMature, mode: matureMode) }
        }
        return ReadingQueueService.orderedMemberships(in: queue).compactMap(\.work)
    }

    private func subtitle(
        workCount: Int,
        preservedCount: Int,
        preservedByteCount: Int64
    ) -> String {
        let base = "\(workCount) work\(workCount == 1 ? "" : "s")"
        guard workCount > 0 else { return base }
        let offline = preservedCount == workCount
            ? "all kept offline"
            : "\(preservedCount) kept offline"
        return "\(base) · \(offline) · \(queueByteCountString(preservedByteCount))"
    }

    /// 1h's "DESCRIPTION note in serif". The field is the note: it reads as the
    /// description and edits in place, writing through like Colour does — this
    /// screen has no Save. Clearing it stores "" rather than nil, so the
    /// clearing travels through sync (`KudosBackupReadingQueue.notes`).
    private var descriptionPanel: some View {
        TextField(
            "Add a description",
            text: Binding(
                get: { queue.notes ?? "" },
                set: { newValue in
                    queue.notes = newValue
                    queue.markModified()
                    context.saveBestEffort(reason: "Saving queue description failed")
                }
            ),
            axis: .vertical
        )
        .font(.custom("New York", size: 16, relativeTo: .body))
        .accessibilityLabel("Description")
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The ground of the queue's cover: the same hue the cover's recipe takes.
    private var coverColour: Color {
        let fallback = queue.hue.map { Int($0 * 360) } ?? GeneratedCoverRecipe.collectionHue(for: queue.id)
        let ground = GeneratedCoverRecipe.collectionSwatch(queue.colorHex, fallback: fallback)
        return GeneratedCoverView.oklch(0.4, ground.chroma, Double(ground.hue))
    }

    /// 1h's queue tags: "the tags as removable chips ... with Manage all tags as
    /// the way out to the shared vocabulary". × takes a tag off this queue only
    /// (`ReadingQueue.removeTag`, `QueueTagSheet`'s own path); "Add tag" opens
    /// that sheet. 1i's organizer rail filters on the same relationship.
    private var tagsPanel: some View {
        FlowLayout(spacing: 8, rowSpacing: 8) {
            ForEach(queue.tags.sorted { $0.name < $1.name }) { tag in
                Button {
                    queue.removeTag(tag)
                    context.saveBestEffort(reason: "Removing queue tag failed")
                } label: {
                    queueDetailChip(tag.name, style: .tinted, trailingImage: "xmark")
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove \(tag.name)")
            }
            Button {
                tagsAsk.ask(from: "addTag")
            } label: {
                queueDetailChip("Add tag", style: .dashed, systemImage: "plus")
            }
            .buttonStyle(.plain)
            .sheetOrigin("addTag")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        let currentWorks = LibraryWorkSwipePrivacy.actionableWorks(resolveWorks(), gate: gate, hideMature: hideMature)
        let currentPreserved = currentWorks.filter {
            $0.hasEPUB && FileManager.default.fileExists(atPath: $0.fileURL.path)
        }
        let currentBytes = currentPreserved.reduce(Int64(0)) { $0 + queueWorkFileSize($1.fileURL) }
        List {
            Section {
                SubjectPageFact(subtitle(
                    workCount: currentWorks.count,
                    preservedCount: currentPreserved.count,
                    preservedByteCount: currentBytes
                ))
                    .pageBodyRow(top: 12, gutter: 0)
                if !currentWorks.isEmpty {
                    let progress = ReadingQueueFacts.progress(of: currentWorks.map(\.readingState))
                    // 1h.3 repeats the queue page's strip and its legend.
                    VStack(alignment: .leading, spacing: 7) {
                        QueueProgressStrip(progress: progress, palette: palette)
                        Text(ReadingQueueFacts.legend(progress, offlineCount: currentPreserved.count))
                            .font(.system(size: legendSize))
                            .foregroundStyle(.secondaryInk)
                    }
                    .pageBodyRow(top: 8, gutter: SubjectMetrics.gutter)
                }
            }

            Section {
                SubjectFieldLabel(text: "Description", style: .formGroup)
                    .pageBodyRow(top: 18, gutter: SubjectMetrics.gutter)
                descriptionPanel
                    .pageBodyRow(top: 8, gutter: SubjectMetrics.gutter)
            }

            Section {
                SubjectFieldLabel(text: "Tags", style: .formGroup)
                    .pageBodyRow(top: 24, gutter: SubjectMetrics.gutter)
                tagsPanel
                    .pageBodyRow(top: 8, gutter: SubjectMetrics.gutter)
            }

            Section {
                SubjectFieldLabel(text: "Details", style: .formGroup)
                    .pageBodyRow(top: 22, gutter: SubjectMetrics.gutter)
                detailsPanel(works: currentWorks)
                    .pageBodyRow(top: 8, gutter: SubjectMetrics.gutter)
                Text(
                    queue.kind == .smart
                        ? NewReadingQueueSheet.smartFootnote
                        : "When this is off, the queue keeps only your list. It doesn't download or keep copies, "
                            + "so it uses no extra storage."
                )
                    .font(.system(size: footnoteSize))
                    .foregroundStyle(.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
                    .pageBodyRow(top: 2, gutter: SubjectMetrics.gutter + 6)
            }

            Section {
                manageTagsPanel
                    .pageBodyRow(top: 16, gutter: SubjectMetrics.gutter)
            }
        }
        .cardList()
        // Rows at their own padding, not the List minimum (L3-FORM-1).
        .environment(\.defaultMinListRowHeight, 0)
        .subjectScreenWash(title: queue.displayName, palette: palette)
        .sheet(isPresented: $tagsAsk.isPresented) {
            QueueTagSheet(queue: queue).sheetOriginDestination(tagsAsk.origin)
        }
        .sheetOriginScope()
        #if DEBUG
        .task {
            if DebugLaunchRoute.takeSheet("queuetag") { tagsAsk.ask(from: nil) }
            if DebugLaunchRoute.takePush("queuetags") {
                try? await Task.sleep(for: .seconds(1))
                debugManageTags = true
            }
        }
        // A sheet: a push made from this page, itself pushed by the launch route, never happened.
        .sheet(isPresented: $debugManageTags) {
            NavigationStack { QueueTagManagerView(queue: queue, onShowOnlyTag: onShowOnlyTag) }
        }
        #endif
        .screenTint(palette)
    }

    /// 1h.3/1h.4's single Details card. The header and legend already report
    /// the preserved count, so it is not repeated as another row here.
    private func detailsPanel(works: [SavedWork]) -> some View {
        VStack(spacing: 0) {
            Menu {
                ForEach(SubjectHueSwatches.all) { swatch in
                    Button {
                        setHue(swatch.hue)
                    } label: {
                        if SubjectHueSwatches.matches(swatch, queue.hue) {
                            Label(swatch.name, systemImage: "checkmark")
                        } else {
                            Text(swatch.name)
                        }
                    }
                }
                Divider()
                Button("From Queue Name") { setHue(nil) }
            } label: {
                SubjectFormRow(label: "Colour", showsDisclosure: true) {
                    Circle()
                        .fill(coverColour)
                        .frame(width: 22, height: 22)
                        .accessibilityHidden(true)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Colour")
            SubjectRowSeparator()
            // The menu lists the presets; this is the colour well that ends them
            // for any other colour, stored as `colorHex` like New Queue's.
            SubjectFormRow(label: "Custom Colour") {
                CustomColorWell(
                    label: "Custom Colour",
                    current: queue.colorHex.flatMap(Color.init(hex:)),
                    fallback: themeManager.appTheme.subjectPalette(hue: queue.displayHue).accent,
                    onPick: setCustomColour
                )
            }
            if queue.kind != .smart {
                SubjectRowSeparator()
                SubjectFormRow(label: "Keep works offline", arrangement: .control) {
                    Toggle("Keep works offline", isOn: Binding(
                        // nil is "never asked", and a never-asked queue keeps its
                        // works downloaded as queues always did (`KeepOffline`).
                        get: { KeepOffline.queueKeeps(queue.keepsWorksOffline) },
                        set: { isOn in
                            queue.keepsWorksOffline = isOn
                            queue.markModified()
                            context.saveBestEffort(reason: "Saving queue offline setting failed")
                            if isOn { ReadingQueueService.preserveMissingWorks(in: queue, context: context) }
                        }
                    ))
                    .labelsHidden()
                    .accentFill()
                }
            }
            SubjectRowSeparator()
            SubjectFormRow(
                label: "Order",
                value: queue.kind == .smart
                    ? (SmartQueueRules.decode(queue.smartRulesJSON)?.sort.title ?? "By rules")
                    : "Manual"
            )
            SubjectRowSeparator()
            SubjectFormRow(
                label: "Last Read",
                value: ReadingQueueFacts.lastRead(works.map(\.lastReadDate))?
                    .formatted(.relative(presentation: .named)) ?? "Never"
            )
        }
        .subjectPanel()
    }

    private var manageTagsPanel: some View {
        SubjectFormRow(label: "Manage All Tags", value: "\(allTags.count)", showsDisclosure: true)
            .subjectPanel()
            .subjectRowNavigation(accessibilityLabel: "Manage All Tags") {
                QueueTagManagerView(queue: queue, onShowOnlyTag: onShowOnlyTag)
            }
    }

    private func queueDetailChip(
        _ text: String,
        style: SubjectChip.Style,
        systemImage: String? = nil,
        trailingImage: String? = nil
    ) -> some View {
        SubjectChip(
            text: text,
            style: style,
            systemImage: systemImage,
            trailingImage: trailingImage,
            palette: palette,
            fontWeight: .medium,
            horizontalPadding: 12,
            verticalPadding: 8
        )
    }

    /// A colour picked in the well: stored exactly, with its hue beside it.
    private func setCustomColour(_ color: Color) {
        queue.hue = color.hueComponent
        queue.colorHex = color.hexString
        queue.markModified()
        context.saveBestEffort(reason: "Saving queue colour failed")
    }

    /// A preset or the name hash replaces a picked custom colour.
    private func setHue(_ hue: Double?) {
        queue.hue = hue
        queue.colorHex = nil
        queue.markModified()
        context.saveBestEffort(reason: "Saving queue colour failed")
    }
}
