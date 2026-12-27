import LocalAuthentication
import OSLog
import SwiftData
import SwiftUI

/// How adult or unverified-rating works are presented when content privacy is on.
enum MaturePrivacyMode: String, CaseIterable, Identifiable {
    case obscure, hide
    var id: String {
        rawValue
    }

    var title: String {
        switch self {
        case .obscure: "Blur"
        case .hide: "Hide"
        }
    }
}

/// AO3's own rule (otwarchive `Taggable#adult?` and `ensure_required_tags.rb`): only
/// General and Teen are not adult; Mature, Explicit and Not Rated are, and so is any
/// rating this build does not recognize. No rating data at all (`nil`) fails closed.
/// A blank rating is "not supplied yet": not adult by itself, but `PrivacyGate.isPrivacyUndetermined`
/// covers it in either mode for an AO3 listing and an AO3-backed saved copy alike (a missing rating
/// is never safe). Only a local file with no AO3 id stays uncovered.
nonisolated enum MatureContentRating {
    static func isAdult(_ rating: String?) -> Bool {
        guard let rating else { return true }
        let normalized = rating
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .lowercased()
        return switch normalized {
        case "", "general audiences", "teen and up audiences": false
        default: true
        }
    }
}

extension SavedWork {
    var isAdult: Bool {
        MatureContentRating.isAdult(rating)
    }
}

extension AO3WorkSummary {
    var isAdult: Bool {
        MatureContentRating.isAdult(rating)
    }
}

/// One reveal affordance everywhere a mature item keeps its blurred footprint.
struct MatureRevealCapsule: View {
    var body: some View {
        Label("Tap to Reveal", systemImage: "eye.slash")
            .font(.caption.weight(.medium))
            .foregroundStyle(.primary)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(.regularMaterial, in: Capsule())
            .accessibilityHidden(true)
    }
}

extension View {
    /// A custom row that may not name its work yet: blurred under the reveal capsule,
    /// its own controls inert, one tap (or VoiceOver activate) reveals it.
    @ViewBuilder
    func concealedForPrivacy(_ concealed: Bool, reveal: @escaping () -> Void) -> some View {
        if concealed {
            self.blur(radius: 6)
                .allowsHitTesting(false)
                .overlay {
                    Button(action: reveal) {
                        MatureRevealCapsule()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Hidden mature work")
                .accessibilityHint("Activate to reveal.")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { reveal() }
        } else {
            self
        }
    }
}

/// Placeholder shown when a full-screen work surface (reader, work detail, linked-work sheet)
/// is open for a mature or unrated work while privacy is active.
struct ConcealedMatureWorkView: View {
    let reveal: () -> Void
    var close: (() -> Void)?
    var isRow = false

    @ViewBuilder
    var body: some View {
        if isRow {
            Button(action: reveal) {
                HStack {
                    Text("Hidden mature work")
                    Spacer()
                    MatureRevealCapsule()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Reveal hidden mature work")
        } else {
            let placeholder = ContentUnavailableView {
                Label("Hidden mature work", systemImage: "eye.slash")
            } actions: {
                Button("Reveal", action: reveal)
                if let close {
                    Button("Close", action: close)
                }
            }
            if close != nil {
                placeholder.navigationTitle("")
            } else {
                placeholder
            }
        }
    }
}

/// The inputs a presentation must retain even when a parent or its originating row
/// goes away. A membership sheet can have several targets and requires all of them.
enum WorkPrivacyTarget {
    case works([CanonicalWork])
    case seriesRow(AO3SeriesWorkRow, local: SavedWork? = nil)

    static func work(_ work: CanonicalWork) -> Self {
        .works([work])
    }

    static func works(_ works: [SavedWork], twins: [AO3WorkSummary]) -> Self {
        let byID = Dictionary(twins.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return .works(works.map { work in
            let ao3ID = work.ao3WorkID ?? WorkTags.ao3WorkID(from: work.sourceURL)
            return CanonicalWork(local: work, remote: ao3ID.flatMap { byID[$0] })
        })
    }

    static func seriesRow(_ row: AO3SeriesWorkRow, in context: ModelContext) -> Self {
        let local = row.sourceWorkID.flatMap { id in
            existingWork(forSource: AO3AuthService.workURL(id), in: context)
        }
        return .seriesRow(row, local: local?.isPendingDeletion == true ? nil : local)
    }

    static func ao3Work(id: Int?, rating: String = "", in context: ModelContext) -> Self {
        guard let id else { return .works([]) }
        var remote = AO3WorkSummary.subscription(id: id, title: "", authors: [])
        remote.rating = rating
        let local = existingWork(forSource: remote.workURL, in: context)
        return .work(CanonicalWork(local: local?.isPendingDeletion == true ? nil : local, remote: remote))
    }

    /// A writer's own Studio manuscript, linked to AO3 or not. Owner decision 2026-12-02 (T-600 review 4):
    /// with no rating known here (signed out, offline, or opened without the AO3 listing) it is treated
    /// like an unlinked manuscript and not covered, because the Studio list already names it. A known
    /// rating, from the listing or a library copy, decides as everywhere else.
    static func ownManuscript(ao3ID: Int?, rating: String?, in context: ModelContext) -> Self {
        let target = ao3Work(id: ao3ID, rating: rating ?? "", in: context)
        guard case .works(let works) = target, let work = works.first,
              PrivacyGate.isBlankRating(rating ?? ""), PrivacyGate.isBlankRating(work.local?.rating ?? "")
        else { return target }
        return .works([])
    }

    func concealedTarget(gate: PrivacyGate, enabled: Bool) -> Self? {
        switch self {
        case .works(let works):
            return works.first { gate.isConcealed($0, enabled: enabled) }.map(Self.work)
        case .seriesRow(let row, let local):
            if gate.isConcealed(row, enabled: enabled) { return self }
            if let local, local.isAdult, gate.isConcealed(local, enabled: enabled) { return self }
            return nil
        }
    }

    func reveal(using gate: PrivacyGate) {
        switch self {
        case .works(let works):
            guard let work = works.first else { return }
            gate.reveal(work)
        case .seriesRow(let row, _):
            gate.reveal(row)
        }
    }
}

/// Used both by the presentation and by callbacks that may execute after it re-locks.
struct WorkPresentationPrivacy: DynamicProperty {
    @Environment(PrivacyGate.self) private var gate
    @AppStorage("hideMatureContent") private var enabled = true

    func concealedTarget(_ target: WorkPrivacyTarget) -> WorkPrivacyTarget? {
        target.concealedTarget(gate: gate, enabled: enabled)
    }

    func allows(_ target: WorkPrivacyTarget) -> Bool {
        Self.allows(target, gate: gate, enabled: enabled)
    }

    static func allows(_ target: WorkPrivacyTarget, gate: PrivacyGate, enabled: Bool) -> Bool {
        target.concealedTarget(gate: gate, enabled: enabled) == nil
    }

    func reveal(_ target: WorkPrivacyTarget) {
        target.reveal(using: gate)
    }
}

private struct WorkPrivacyBoundary: ViewModifier {
    let target: WorkPrivacyTarget
    var close: (() -> Void)?
    var showsClose: Bool
    var onConceal: (() -> Void)?
    var asRow: Bool
    @Environment(\.dismiss) private var dismiss
    private var privacy = WorkPresentationPrivacy()

    func body(content: Content) -> some View {
        if let concealed = privacy.concealedTarget(target) {
            ConcealedMatureWorkView(
                reveal: { privacy.reveal(concealed) },
                close: showsClose ? (close ?? { dismiss() }) : nil,
                isRow: asRow
            )
            .onAppear { onConceal?() }
        } else {
            content
        }
    }
}

extension View {
    /// Place work-specific content, toolbars and nested presenters inside this boundary.
    func workPrivacyBoundary(
        _ target: WorkPrivacyTarget,
        close: (() -> Void)? = nil,
        showsClose: Bool = true,
        onConceal: (() -> Void)? = nil,
        asRow: Bool = false
    ) -> some View {
        modifier(WorkPrivacyBoundary(
            target: target,
            close: close,
            showsClose: showsClose,
            onConceal: onConceal,
            asRow: asRow
        ))
    }
}

/// Tracks which sensitive works the user has temporarily revealed this session,
/// and gates reveals behind device biometrics when the user has enabled that.
@MainActor
@Observable
final class PrivacyGate {
    private(set) var revealedIDs: Set<UUID> = []
    private(set) var revealedRemoteIDs: Set<Int> = []
    private(set) var revealedSerialWorkIDs: Set<Int> = []
    /// When true, every sensitive work is shown until toggled back off.
    private(set) var revealAll = false
    private var signedInAccount: String?
    private(set) var revealGeneration = 0

    var hasActiveReveals: Bool {
        revealAll || !revealedIDs.isEmpty || !revealedRemoteIDs.isEmpty || !revealedSerialWorkIDs.isEmpty
    }

    func isRevealed(_ work: SavedWork) -> Bool {
        let remoteID = work.ao3WorkID ?? WorkTags.ao3WorkID(from: work.sourceURL)
        return revealAll || revealedIDs.contains(work.id)
            || (remoteID.map { revealedRemoteIDs.contains($0) } ?? false)
    }

    func isRevealed(_ work: AO3WorkSummary) -> Bool {
        isRevealed(remoteID: work.id)
    }

    func isRevealed(remoteID: Int) -> Bool {
        revealAll || revealedRemoteIDs.contains(remoteID)
    }

    /// Reveals a single work (a Blur-mode tap), authenticating first if required.
    /// `alsoRemoteID` is the canonical remote twin's id, revealed in the same (single) authentication.
    func reveal(_ work: SavedWork, alsoRemoteID: Int? = nil) {
        authenticate {
            self.revealedIDs.insert(work.id)
            if let ao3ID = work.ao3WorkID ?? WorkTags.ao3WorkID(from: work.sourceURL) {
                self.revealedRemoteIDs.insert(ao3ID)
            }
            if let alsoRemoteID { self.revealedRemoteIDs.insert(alsoRemoteID) }
            Log.privacy.info("Revealed a mature work for this session")
        }
    }

    func reveal(_ work: AO3WorkSummary) {
        reveal(remoteID: work.id)
    }

    // Rows known only by an AO3 work id and maybe a rating (mail updates, scan snapshots).

    /// Hide omits a row whose rating is known to be adult. A missing or blank rating is
    /// not known, so the row is never omitted: it is blurred instead.
    func isHidden(remoteID: Int, rating: String?, enabled: Bool, mode: MaturePrivacyMode) -> Bool {
        guard enabled, mode == .hide, let rating, !Self.isBlankRating(rating) else { return false }
        return isAdult(rating, remoteID: remoteID) && !isRevealed(remoteID: remoteID)
    }

    /// Blurred until revealed by id: a known-adult rating in Blur, or a rating that is
    /// not known yet in either mode (the `isPrivacyUndetermined` rule).
    func isBlurred(remoteID: Int, rating: String?, enabled: Bool, mode: MaturePrivacyMode) -> Bool {
        guard enabled, !isRevealed(remoteID: remoteID) else { return false }
        guard let rating, !Self.isBlankRating(rating) else { return true }
        return mode == .obscure && isAdult(rating, remoteID: remoteID)
    }

    /// The listing's own rating, or a newer one AO3's work page showed this session.
    private func isAdult(_ rating: String, remoteID: Int) -> Bool {
        MatureContentRating.isAdult(rating) || AO3LearnedRatings.shared.isAdult(remoteID)
    }

    private func isAdult(_ work: AO3WorkSummary) -> Bool {
        work.isAdult || AO3LearnedRatings.shared.isAdult(work.id)
    }

    /// A record a newer rating couldn't be written to (one in Recently Deleted, say).
    private func isAdult(_ work: SavedWork) -> Bool {
        work.isAdult || (work.ao3WorkID.map { AO3LearnedRatings.shared.isAdult($0) } ?? false)
    }

    nonisolated static func isBlankRating(_ rating: String) -> Bool {
        rating.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func reveal(remoteID: Int) {
        authenticate {
            self.revealedRemoteIDs.insert(remoteID)
            Log.privacy.info("Revealed a mature remote work for this session")
        }
    }

    /// Reveals a single deleted/historical work row without revealing other mature works.
    func reveal(workID: UUID) {
        authenticate {
            self.revealedIDs.insert(workID)
            Log.privacy.info("Revealed a mature work for this session")
        }
    }

    /// Shows or re-hides every sensitive work for the session.
    func toggleRevealAll() {
        if revealAll {
            clearReveals()
            Log.privacy.info("Re-hid all mature works")
        } else {
            authenticate {
                self.revealAll = true
                Log.privacy.info("Revealed all mature works for this session")
            }
        }
    }

    func noteSignedInAccount(_ username: String?) {
        guard signedInAccount != username else { return }
        let leavingAccount = signedInAccount != nil
        signedInAccount = username
        guard leavingAccount else { return }
        clearReveals()
        Log.privacy.info("Cleared mature-content reveals after the signed-in account changed")
    }

    /// Re-hides revealed works when Kudos leaves the foreground (lock / app switch).
    /// Ignores `.inactive` so Face ID prompts and Control Center do not immediately
    /// re-hide a work.
    func handleScenePhase(_ phase: ScenePhase) {
        guard phase == .background else { return }
        clearReveals()
        Log.privacy.info("Cleared mature-content reveals when moving to the background")
    }

    func clearReveals() {
        revealGeneration += 1
        revealAll = false
        revealedIDs.removeAll()
        revealedRemoteIDs.removeAll()
        revealedSerialWorkIDs.removeAll()
    }

    /// Whether this work should be omitted from a list right now (Hide mode only).
    func isHidden(_ work: SavedWork, enabled: Bool, mode: MaturePrivacyMode) -> Bool {
        enabled && isAdult(work) && mode == .hide && !isRevealed(work)
    }

    func isHidden(_ work: AO3WorkSummary, enabled: Bool, mode: MaturePrivacyMode) -> Bool {
        enabled && isAdult(work) && mode == .hide && !isRevealed(work)
    }

    /// Whether this work is drawn blurred right now (Blur mode only): until it is revealed,
    /// nothing may open it or name it.
    func isBlurred(_ work: SavedWork, enabled: Bool, mode: MaturePrivacyMode) -> Bool {
        (enabled && isAdult(work) && mode == .obscure && !isRevealed(work))
            || isPrivacyUndetermined(work, enabled: enabled)
    }

    /// An unknown rating is drawn blurred in either mode (we do not know it is safe), and
    /// stays revealable by its id; once enrichment supplies a rating the normal rules apply.
    func isBlurred(_ work: AO3WorkSummary, enabled: Bool, mode: MaturePrivacyMode) -> Bool {
        (enabled && isAdult(work) && mode == .obscure && !isRevealed(work))
            || isPrivacyUndetermined(work, enabled: enabled)
    }

    /// Whether a place that shows a work's title or author must leave this one out right
    /// now: Hide keeps it out of lists, and Blur lets nothing name it until it is revealed.
    /// For anything that cannot draw the blurred card (a picker row, a tile's small cover).
    func isConcealed(_ work: SavedWork, enabled: Bool) -> Bool {
        enabled && needsReveal(work) && !isRevealed(work)
    }

    /// Population for facets, suggestions and other metadata summaries. A
    /// placeholder can still count as a listed work in Blur mode.
    func worksExposingMetadata(
        in works: [SavedWork], enabled: Bool, includingRevealed: Bool = true
    ) -> [SavedWork] {
        guard enabled else { return works }
        return works.filter { !needsReveal($0) || (includingRevealed && isRevealed($0)) }
    }

    private func needsReveal(_ work: SavedWork) -> Bool {
        isAdult(work) || hasUndeterminedRating(work)
    }

    func isConcealed(_ work: AO3WorkSummary, enabled: Bool) -> Bool {
        (enabled && isAdult(work) && !isRevealed(work)) || isPrivacyUndetermined(work, enabled: enabled)
    }

    /// Locally imported files have no AO3 rating. An AO3-backed copy with an
    /// empty rating, however, is a sparse record and needs a reveal just like a blurb.
    private func isPrivacyUndetermined(_ work: SavedWork, enabled: Bool) -> Bool {
        enabled && hasUndeterminedRating(work) && !isRevealed(work)
    }

    private func hasUndeterminedRating(_ work: SavedWork) -> Bool {
        Self.isBlankRating(work.rating)
            && (work.ao3WorkID != nil || WorkTags.ao3WorkID(from: work.sourceURL) != nil)
    }

    /// A sparse AO3 listing has not supplied the rating yet. Keep it anonymous
    /// while privacy is on rather than briefly exposing a possibly-adult work.
    func isPrivacyUndetermined(_ work: AO3WorkSummary, enabled: Bool) -> Bool {
        enabled
            && work.rating.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !isRevealed(work)
    }

    func isHidden(_ work: CanonicalWork, enabled: Bool, mode: MaturePrivacyMode) -> Bool {
        (work.local.map { isHidden($0, enabled: enabled, mode: mode) } ?? false)
            || (work.remote.map { isHidden($0, enabled: enabled, mode: mode) } ?? false)
    }

    /// A sparse remote with no rating defers to a rated local twin instead of blurring it.
    private func remoteDefersToLocal(_ work: CanonicalWork) -> Bool {
        guard let local = work.local, let remote = work.remote else { return false }
        return !Self.isBlankRating(local.rating) && Self.isBlankRating(remote.rating)
    }

    private func localDefersToRemote(_ work: CanonicalWork) -> Bool {
        guard let local = work.local, let remote = work.remote else { return false }
        return Self.isBlankRating(local.rating) && !Self.isBlankRating(remote.rating)
    }

    func isBlurred(_ work: CanonicalWork, enabled: Bool, mode: MaturePrivacyMode) -> Bool {
        (!localDefersToRemote(work) && (work.local.map { isBlurred($0, enabled: enabled, mode: mode) } ?? false))
            || (!remoteDefersToLocal(work)
                && (work.remote.map { isBlurred($0, enabled: enabled, mode: mode) } ?? false))
    }

    func isConcealed(_ work: CanonicalWork, enabled: Bool) -> Bool {
        (!localDefersToRemote(work) && (work.local.map { isConcealed($0, enabled: enabled) } ?? false))
            || (!remoteDefersToLocal(work)
                && (work.remote.map { isConcealed($0, enabled: enabled) } ?? false))
    }

    func reveal(_ work: CanonicalWork) {
        if let local = work.local {
            reveal(local, alsoRemoteID: work.remote?.id)
        } else if let remote = work.remote {
            reveal(remote)
        }
    }

    /// A series-edit row carries only its blurb's rating and id when matched.
    /// A missing/blank rating (unloaded page, draft, or ambiguous title match)
    /// counts as undetermined and stays concealed just like Mature/Explicit/Not Rated,
    /// in Blur and Hide alike (the row cannot be omitted without breaking reorder).
    func isRevealed(_ row: AO3SeriesWorkRow) -> Bool {
        revealAll
            || revealedSerialWorkIDs.contains(row.serialWorkID)
            || (row.sourceWorkID.map { revealedRemoteIDs.contains($0) } ?? false)
    }

    func reveal(_ row: AO3SeriesWorkRow) {
        authenticate {
            self.revealedSerialWorkIDs.insert(row.serialWorkID)
            if let remoteID = row.sourceWorkID {
                self.revealedRemoteIDs.insert(remoteID)
            }
            Log.privacy.info("Revealed a mature series work for this session")
        }
    }

    func isConcealed(_ row: AO3SeriesWorkRow, enabled: Bool) -> Bool {
        guard enabled, !isRevealed(row) else { return false }
        return Self.isBlankRating(row.rating) || row.isAdult
            || (row.sourceWorkID.map { AO3LearnedRatings.shared.isAdult($0) } ?? false)
    }

    private func authenticate(_ onSuccess: @escaping () -> Void) {
        guard UserDefaults.standard.bool(forKey: "requireBiometricToReveal") else {
            onSuccess(); return
        }
        let context = LAContext()
        var error: NSError?
        // If no passcode/biometrics are enrolled, don't lock the user out of their library.
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            onSuccess(); return
        }
        let generation = revealGeneration
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "View mature content") { success, _ in
            if success {
                Task { @MainActor in
                    guard generation == self.revealGeneration else { return }
                    onSuccess()
                }
            } else {
                Log.privacy.notice("Biometric auth failed or was cancelled; mature content stays hidden")
            }
        }
    }
}

/// A work row that respects content privacy. When the work is Mature/Explicit and
/// Blur mode is on, it blurs the row and reveals on tap; in Hide mode the list
/// filters the work out before it reaches this view (or this view renders EmptyView).
/// Otherwise it's a normal navigation row. The caller still attaches its own `.swipeActions`.
struct SensitiveWorkRow: View {
    private enum Target {
        case saved(SavedWork)
        case remote(AO3WorkSummary)
    }

    private let target: Target
    var expandAll: Bool = false
    var openMode: LocalWorkRowOpenMode = .detail
    var onSelect: (() -> Void)?
    private var onOpen: (() -> Void)?
    var isSelecting: Bool = false
    var isSelected: Bool = false
    var onToggleSelection: (() -> Void)?
    var savedPresentation: WorkRow.Presentation = .standard
    var remotePresentation: AO3WorkRow.Presentation = .standard
    var showsFavoriteStar = false
    var showsFullLedgerStats = false
    var showsPerformance = false
    var bookmark: AO3AuthorBookmark?
    var signal: String?
    var qualitySignal: WorkSignal? = nil
    var rankedContext: RankedWork? = nil
    var remoteBadgeTitle: String?
    var quickQueue: (() -> Void)?
    var showsSummary = true
    var showsTags = true
    var showsProgress = true
    var leadingSelection = true
    var badgeCount = 0
    var wide = false
    var showsSeparator = true
    var usesInlineNavigation: Bool = false
    var contentInsets = EdgeInsets()
    var scopedRemoval: ScopedRemoval?
    var queueMenu: QueueItemMenuActions?
    /// Spoken position (e.g. "Part 2") folded into Select mode's accessibility value for visible rows.
    var accessibilityPosition: String?
    private var localSearchQuery: String?
    /// Grows with the text, so a 53 pt AX5 title is as unreadable as a body-size one (6 pt at the default size).
    @ScaledMetric(relativeTo: .body) private var blurRadius: CGFloat = 6
    /// The canonical remote twin of a saved work: if it is Mature/Explicit the row is
    /// concealed even when the local copy's rating is empty or stale.
    private var twin: AO3WorkSummary?

    @Environment(PrivacyGate.self) private var gate
    @Environment(DownloadQueue.self) private var downloads
    @AppStorage("hideMatureContent") private var hideMature = true
    @AppStorage("matureContentMode") private var mode: MaturePrivacyMode = .obscure
    @AppStorage(WorkSymbolPlacement.storageKey) private var symbolPlacement: WorkSymbolPlacement = .defaultValue
    @State private var blurredExpanded = false

    init(
        work: SavedWork,
        expandAll: Bool = false,
        openMode: LocalWorkRowOpenMode = .detail,
        onSelect: (() -> Void)? = nil,
        isSelecting: Bool = false,
        isSelected: Bool = false,
        onToggleSelection: (() -> Void)? = nil,
        presentation: WorkRow.Presentation = .standard,
        showsFavoriteStar: Bool = false,
        showsFullLedgerStats: Bool = false,
        showsSummary: Bool = true,
        showsTags: Bool = true,
        showsProgress: Bool = true,
        leadingSelection: Bool = true,
        badgeCount: Int = 0,
        wide: Bool = false,
        showsSeparator: Bool = true,
        usesInlineNavigation: Bool = false,
        contentInsets: EdgeInsets = EdgeInsets(),
        scopedRemoval: ScopedRemoval? = nil,
        queueMenu: QueueItemMenuActions? = nil,
        accessibilityPosition: String? = nil,
        localSearchQuery: String? = nil,
        twin: AO3WorkSummary? = nil,
        onOpen: (() -> Void)? = nil
    ) {
        self.target = .saved(work)
        self.twin = twin
        self.expandAll = expandAll
        self.openMode = openMode
        self.onSelect = onSelect
        self.onOpen = onOpen
        self.isSelecting = isSelecting
        self.isSelected = isSelected
        self.onToggleSelection = onToggleSelection
        self.savedPresentation = presentation
        self.showsFavoriteStar = showsFavoriteStar
        self.showsFullLedgerStats = showsFullLedgerStats
        self.showsSummary = showsSummary
        self.showsTags = showsTags
        self.showsProgress = showsProgress
        self.leadingSelection = leadingSelection
        self.badgeCount = badgeCount
        self.wide = wide
        self.showsSeparator = showsSeparator
        self.usesInlineNavigation = usesInlineNavigation
        self.contentInsets = contentInsets
        self.scopedRemoval = scopedRemoval
        self.queueMenu = queueMenu
        self.accessibilityPosition = accessibilityPosition
        self.localSearchQuery = localSearchQuery
    }

    init(
        work: AO3WorkSummary,
        expandAll: Bool = false,
        onSelect: (() -> Void)? = nil,
        isSelecting: Bool = false,
        isSelected: Bool = false,
        onToggleSelection: (() -> Void)? = nil,
        presentation: AO3WorkRow.Presentation = .standard,
        showsPerformance: Bool = false,
        bookmark: AO3AuthorBookmark? = nil,
        signal: String? = nil,
        qualitySignal: WorkSignal? = nil,
        rankedContext: RankedWork? = nil,
        badgeTitle: String? = nil,
        quickQueue: (() -> Void)? = nil,
        showsSummary: Bool = true,
        badgeCount: Int = 0,
        wide: Bool = false,
        showsSeparator: Bool = true,
        usesInlineNavigation: Bool = false,
        contentInsets: EdgeInsets = EdgeInsets(),
        accessibilityPosition: String? = nil
    ) {
        self.target = .remote(work)
        self.expandAll = expandAll
        self.onSelect = onSelect
        self.isSelecting = isSelecting
        self.isSelected = isSelected
        self.onToggleSelection = onToggleSelection
        self.remotePresentation = presentation
        self.showsPerformance = showsPerformance
        self.bookmark = bookmark
        self.signal = signal
        self.qualitySignal = qualitySignal
        self.rankedContext = rankedContext
        self.remoteBadgeTitle = badgeTitle
        self.quickQueue = quickQueue
        self.showsSummary = showsSummary
        self.badgeCount = badgeCount
        self.wide = wide
        self.showsSeparator = showsSeparator
        self.usesInlineNavigation = usesInlineNavigation
        self.contentInsets = contentInsets
        self.accessibilityPosition = accessibilityPosition
    }

    private var isHidden: Bool {
        switch target {
        case .saved(let work):
            gate.isHidden(CanonicalWork(local: work, remote: twin), enabled: hideMature, mode: mode)
        case .remote(let work):
            gate.isHidden(work, enabled: hideMature, mode: mode)
        }
    }

    private var blurred: Bool {
        switch target {
        case .saved(let work):
            gate.isBlurred(CanonicalWork(local: work, remote: twin), enabled: hideMature, mode: mode)
        case .remote(let work):
            gate.isBlurred(work, enabled: hideMature, mode: mode)
        }
    }

    var body: some View {
        if isHidden {
            EmptyView()
        } else if blurred {
            blurredBody
        } else {
            visibleBody
        }
    }

    /// Only `.standard` remote rows show the external unblurred expand toggle;
    /// `.searchLedger` and `.fandomTop` hide it while blurred (`SR-App-Restyled`).
    static func showsBlurredExpandButton(for presentation: AO3WorkRow.Presentation) -> Bool {
        presentation == .standard
    }

    @ViewBuilder
    private var blurredBody: some View {
        switch target {
        case .saved(let work):
            let content = WorkRow(
                work: work,
                expandAll: expandAll,
                isSelecting: false,
                isSelected: false,
                showsSelectionIndicator: false,
                showsExpandButton: false,
                externalExpanded: $blurredExpanded,
                presentation: savedPresentation,
                showsFavoriteStar: showsFavoriteStar,
                showsFullLedgerStats: showsFullLedgerStats,
                showsSummary: showsSummary,
                showsTags: showsTags,
                showsProgress: showsProgress,
                leadingSelection: leadingSelection,
                badgeCount: badgeCount,
                wide: wide,
                showsSeparator: showsSeparator
            )
            .padding(contentInsets)
            .environment(\.ao3AuthorNavigationEnabled, false)
            .disabled(true)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .blur(radius: blurRadius)
            .overlay { MatureRevealCapsule() }
            .contentShape(Rectangle())
            sensitiveActionContainer(for: content, allowsSelection: false)

        case .remote(let work):
            let isExpandableWork = Self.showsBlurredExpandButton(for: remotePresentation)
                && AO3WorkRow.isExpandable(for: work, bookmark: bookmark, showsSummary: showsSummary)
            let content = AO3WorkRow(
                work: work,
                expandAll: expandAll,
                isSelecting: isSelecting,
                isSelected: isSelected,
                showsSelectionIndicator: false,
                presentation: remotePresentation,
                showsPerformance: showsPerformance,
                bookmark: bookmark,
                signal: signal,
                qualitySignal: qualitySignal,
                rankedContext: rankedContext,
                badgeTitle: remoteBadgeTitle,
                quickQueue: quickQueue,
                showsSummary: showsSummary,
                badgeCount: badgeCount,
                wide: wide,
                showsSeparator: showsSeparator,
                showsExpandButton: false,
                externalExpanded: $blurredExpanded,
                showsContextMenu: false
            )
            .padding(contentInsets)
            .environment(\.ao3AuthorNavigationEnabled, false)
            .disabled(true)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .blur(radius: blurRadius)
            .overlay {
                if !isSelecting {
                    MatureRevealCapsule()
                }
            }
            .contentShape(Rectangle())
            .overlay(alignment: .topTrailing) {
                if isExpandableWork {
                    WorkRowExpandButton(expanded: $blurredExpanded)
                        // The unblurred row's controls sit inside its gutter; 8 pt left them out of line.
                        .padding(.top, 8)
                        .padding(.trailing, SubjectMetrics.gutter + contentInsets.trailing)
                }
            }
            .overlay(alignment: blurredCheckAlignment) {
                if isSelecting { blurredSelectionCheck }
            }
            sensitiveActionContainer(for: content)
        }
    }

    /// Where the blurred row's own (hidden) check sits: centred on the grid at the
    /// top beside the title, centred on the row when the symbols sit under it.
    private var blurredCheckAlignment: Alignment {
        symbolPlacement == .underTitle ? .leading : .topLeading
    }

    private var blurredSelectionCheck: some View {
        WorkLeadingSelectionCheck(isSelected: isSelected)
            .frame(height: symbolPlacement == .underTitle ? nil : WorkRowMetrics.gridColumn)
            .padding(.top, symbolPlacement == .underTitle ? 0 : WorkRowMetrics.verticalPadding + contentInsets.top)
            .padding(.leading, WorkRowMetrics.horizontalPadding + contentInsets.leading)
    }

    @ViewBuilder
    private func sensitiveActionContainer(for content: some View, allowsSelection: Bool = true) -> some View {
        if isSelecting && allowsSelection {
            Button {
                onToggleSelection?()
            } label: {
                content
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Hidden mature work")
            .accessibilityValue(isSelected ? "Selected" : "Not selected")
            .accessibilityHint("Double-tap to \(isSelected ? "deselect" : "select") this work.")
        } else {
            Button {
                revealTarget()
            } label: {
                content
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Hidden mature work")
            .accessibilityHint("Activate to reveal.")
        }
    }

    private func revealTarget() {
        switch target {
        case .saved(let work):
            gate.reveal(work, alsoRemoteID: twin?.id)
        case .remote(let work):
            gate.reveal(work)
        }
    }

    @ViewBuilder
    private var visibleBody: some View {
        switch target {
        case .saved(let work):
            let notes = localSearchQuery.map { SearchLocalResultNotes.lines(for: work, query: $0) } ?? []
            let downloadStatus = downloads.rowStatus(for: work)
            let title = [work.title, downloadStatus].compactMap { $0 }.joined(separator: ", ")
            let row = WorkRow(
                work: work,
                expandAll: expandAll,
                isSelecting: isSelecting,
                isSelected: isSelected,
                presentation: savedPresentation,
                showsFavoriteStar: showsFavoriteStar,
                showsFullLedgerStats: showsFullLedgerStats,
                showsSummary: showsSummary,
                showsTags: showsTags,
                showsProgress: showsProgress,
                leadingSelection: leadingSelection,
                badgeCount: badgeCount,
                wide: wide,
                showsSeparator: showsSeparator,
                metadataNotes: notes,
                downloadStatus: downloadStatus
            )
            .padding(contentInsets)
            .contentShape(Rectangle())
            .localWorkContextMenu(
                work: work, onSelect: onSelect, scopedRemoval: scopedRemoval, queueMenu: queueMenu, remote: twin
            )
            selectingOrNavigating(for: row, title: ([title] + notes).joined(separator: ", ")) {
                if let onOpen {
                    Button(action: onOpen) { row }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                } else {
                    switch openMode {
                    case .detail:
                        if let twin {
                            localNavigation(row, to: .detail(work, remote: twin), title: title)
                        } else if usesInlineNavigation {
                            NavigationLink(value: work) { row }.buttonStyle(.plain)
                        } else {
                            row.cardNavigation(to: work, accessibilityLabel: title)
                        }
                    case .reader:
                        localNavigation(row, to: .reader(work, remote: twin), title: title)
                    }
                }
            }

        case .remote(let work):
            let row = AO3WorkRow(
                work: work,
                expandAll: expandAll,
                isSelecting: isSelecting,
                isSelected: isSelected,
                presentation: remotePresentation,
                showsPerformance: showsPerformance,
                bookmark: bookmark,
                signal: signal,
                qualitySignal: qualitySignal,
                rankedContext: rankedContext,
                badgeTitle: remoteBadgeTitle,
                quickQueue: quickQueue,
                showsSummary: showsSummary,
                badgeCount: badgeCount,
                wide: wide,
                showsSeparator: showsSeparator,
                showsContextMenu: true
            )
            .padding(contentInsets)
            .contentShape(Rectangle())
            selectingOrNavigating(for: row, title: work.title) {
                if usesInlineNavigation {
                    RemoteWorkLink(work: work) { row }.buttonStyle(.plain)
                } else {
                    row.remoteWorkNavigation(to: work)
                }
            }
        }
    }

    @ViewBuilder
    private func localNavigation(_ row: some View, to destination: LocalWorkDestination, title: String) -> some View {
        if usesInlineNavigation {
            NavigationLink(value: destination) { row }.buttonStyle(.plain)
        } else {
            row.cardNavigation(to: destination, accessibilityLabel: title)
        }
    }

    static func selectionAccessibilityValue(position: String?, isSelected: Bool) -> String {
        let state = isSelected ? "Selected" : "Not selected"
        guard let position, !position.isEmpty else { return state }
        return "\(position), \(state)"
    }

    @ViewBuilder
    private func selectingOrNavigating(
        for row: some View,
        title: String,
        @ViewBuilder content: () -> some View
    ) -> some View {
        if isSelecting {
            Button {
                onToggleSelection?()
            } label: {
                row.environment(\.ao3AuthorNavigationEnabled, false)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityValue(
                Self.selectionAccessibilityValue(position: accessibilityPosition, isSelected: isSelected)
            )
            .accessibilityHint("Double-tap to \(isSelected ? "deselect" : "select") this work.")
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        } else {
            content()
        }
    }
}

/// A carousel card that respects content privacy, mirroring `SensitiveWorkRow` for
/// `WorkCoverCard` and `AO3WorkCoverCard`. When the work is Mature/Explicit and Blur mode is on, it blurs
/// the card and reveals on tap; in Hide mode the carousel filters the work out (or this view renders EmptyView).
struct SensitiveWorkCoverCard: View {
    private enum Target {
        case saved(SavedWork)
        case remote(AO3WorkSummary)
    }

    private let target: Target
    var footer: String?
    var progress: Double?
    var metadataStyle: WorkCoverMetadataStyle = .standard
    var showsProvenanceBadge: Bool = false
    var isSelecting: Bool = false
    var isSelected: Bool = false
    var onToggleSelection: (() -> Void)?
    /// The canonical remote twin of a saved work (see `SensitiveWorkRow.twin`).
    private var twin: AO3WorkSummary?
    @Environment(PrivacyGate.self) private var gate
    @AppStorage("hideMatureContent") private var hideMature = true
    @AppStorage("matureContentMode") private var mode: MaturePrivacyMode = .obscure

    init(
        work: SavedWork,
        footer: String? = nil,
        progress: Double? = nil,
        metadataStyle: WorkCoverMetadataStyle = .standard,
        isSelecting: Bool = false,
        isSelected: Bool = false,
        onToggleSelection: (() -> Void)? = nil,
        twin: AO3WorkSummary? = nil
    ) {
        self.target = .saved(work)
        self.twin = twin
        self.footer = footer
        self.progress = progress
        self.metadataStyle = metadataStyle
        self.showsProvenanceBadge = false
        self.isSelecting = isSelecting
        self.isSelected = isSelected
        self.onToggleSelection = onToggleSelection
    }

    init(
        work: AO3WorkSummary,
        showsProvenanceBadge: Bool = false,
        isSelecting: Bool = false,
        isSelected: Bool = false,
        onToggleSelection: (() -> Void)? = nil
    ) {
        self.target = .remote(work)
        self.footer = nil
        self.progress = nil
        self.metadataStyle = .standard
        self.showsProvenanceBadge = showsProvenanceBadge
        self.isSelecting = isSelecting
        self.isSelected = isSelected
        self.onToggleSelection = onToggleSelection
    }

    private var isHidden: Bool {
        switch target {
        case .saved(let work):
            gate.isHidden(CanonicalWork(local: work, remote: twin), enabled: hideMature, mode: mode)
        case .remote(let work):
            gate.isHidden(work, enabled: hideMature, mode: mode)
        }
    }

    private var blurred: Bool {
        switch target {
        case .saved(let work):
            gate.isBlurred(CanonicalWork(local: work, remote: twin), enabled: hideMature, mode: mode)
        case .remote(let work):
            gate.isBlurred(work, enabled: hideMature, mode: mode)
        }
    }

    var body: some View {
        if isHidden {
            EmptyView()
        } else if blurred {
            blurredCard
        } else {
            visibleCard
        }
    }

    @ViewBuilder
    private var blurredCard: some View {
        switch target {
        case .saved(let work):
            let card = WorkCoverCard(
                work: work,
                footer: footer,
                progress: progress,
                metadataStyle: metadataStyle,
                showsInitial: false,
                isMatureObscured: true,
                showsMatureRevealCapsule: true
            )
            .environment(\.ao3AuthorNavigationEnabled, false)
            .contentShape(Rectangle())
            sensitiveCoverContainer(for: card, allowsSelection: false)

        case .remote(let work):
            let card = AO3WorkCoverCard(
                work: work,
                showsProvenanceBadge: showsProvenanceBadge,
                showsInitial: false,
                isMatureObscured: true,
                showsMatureRevealCapsule: !isSelecting,
                showsContextMenu: false
            )
            .environment(\.ao3AuthorNavigationEnabled, false)
            .contentShape(Rectangle())
            sensitiveCoverContainer(for: card)
        }
    }

    @ViewBuilder
    private func sensitiveCoverContainer(for card: some View, allowsSelection: Bool = true) -> some View {
        if isSelecting && allowsSelection {
            card
                .overlay(alignment: .topTrailing) {
                    WorkSelectionBubble(isSelected: isSelected)
                        .padding(8)
                }
                .overlay {
                    RoundedRectangle(cornerRadius: SubjectMetrics.cornerRadius, style: .continuous)
                        .strokeBorder(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.clear), lineWidth: 2)
                        .allowsHitTesting(false)
                }
                .onTapGesture { onToggleSelection?() }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Hidden mature work")
                .accessibilityValue(isSelected ? "Selected" : "Not selected")
                .accessibilityHint("Double-tap to \(isSelected ? "deselect" : "select") this work.")
        } else {
            card
                .onTapGesture { revealTarget() }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Hidden mature work")
                .accessibilityHint("Activate to reveal.")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { revealTarget() }
        }
    }

    private func revealTarget() {
        switch target {
        case .saved(let work):
            gate.reveal(work, alsoRemoteID: twin?.id)
        case .remote(let work):
            gate.reveal(work)
        }
    }

    @ViewBuilder
    private var visibleCard: some View {
        switch target {
        case .saved(let work):
            if isSelecting {
                Button {
                    onToggleSelection?()
                } label: {
                    SelectableWorkCoverCard(
                        work: work,
                        footer: footer,
                        progress: progress,
                        metadataStyle: metadataStyle,
                        isSelected: isSelected
                    )
                    .environment(\.ao3AuthorNavigationEnabled, false)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(work.title)
                .accessibilityValue(isSelected ? "Selected" : "Not selected")
                .accessibilityHint("Double-tap to \(isSelected ? "deselect" : "select") this work.")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            } else {
                WorkCoverCard(
                    work: work,
                    footer: footer,
                    progress: progress,
                    metadataStyle: metadataStyle
                )
            }

        case .remote(let work):
            if isSelecting {
                Button {
                    onToggleSelection?()
                } label: {
                    AO3WorkCoverCard(
                        work: work,
                        showsProvenanceBadge: showsProvenanceBadge,
                        showsInitial: true,
                        showsContextMenu: false
                    )
                    .overlay(alignment: .topTrailing) {
                        WorkSelectionBubble(isSelected: isSelected)
                            .padding(8)
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: SubjectMetrics.cornerRadius, style: .continuous)
                            .strokeBorder(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.clear), lineWidth: 2)
                            .allowsHitTesting(false)
                    }
                    .environment(\.ao3AuthorNavigationEnabled, false)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(work.title)
                .accessibilityValue(isSelected ? "Selected" : "Not selected")
                .accessibilityHint("Double-tap to \(isSelected ? "deselect" : "select") this work.")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            } else {
                AO3WorkCoverCard(
                    work: work,
                    showsProvenanceBadge: showsProvenanceBadge,
                    showsInitial: true,
                    showsContextMenu: true
                )
            }
        }
    }
}

/// Privacy wrapper for remote work cards with a surface-specific layout.
/// It keeps the real card in place under Blur and owns navigation after reveal.
struct SensitiveRemoteWorkCard<Content: View>: View {
    let work: AO3WorkSummary
    let content: Content
    /// False for a surface that owns its own destination (an own draft opens the editor).
    var opensWork = true

    @Environment(PrivacyGate.self) private var gate
    @AppStorage("hideMatureContent") private var hideMature = true
    @AppStorage("matureContentMode") private var mode: MaturePrivacyMode = .obscure

    init(work: AO3WorkSummary, opensWork: Bool = true, @ViewBuilder content: () -> Content) {
        self.work = work
        self.opensWork = opensWork
        self.content = content()
    }

    var body: some View {
        if gate.isHidden(work, enabled: hideMature, mode: mode) {
            EmptyView()
        } else if gate.isBlurred(work, enabled: hideMature, mode: mode) {
            Button { gate.reveal(work) } label: {
                content
                    .environment(\.ao3AuthorNavigationEnabled, false)
                    .blur(radius: 6)
                    .overlay { MatureRevealCapsule() }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Hidden mature work")
            .accessibilityHint("Activate to reveal.")
        } else if opensWork {
            content.cardNavigation(to: work, accessibilityLabel: work.title)
        } else {
            content
        }
    }
}

/// The eye toolbar button that reveals / re-hides Mature works for the session
/// (gated by Face ID when enabled). Shared by Library, History, and Favorites.
struct MatureRevealToggle: View {
    @Environment(PrivacyGate.self) private var gate

    var body: some View {
        Button {
            gate.toggleRevealAll()
        } label: {
            Label(gate.revealAll ? "Hide Mature" : "Show Mature",
                  systemImage: gate.revealAll ? "eye.slash" : "eye")
        }
        // Matches FilterButton: neutral unless actively toggled on. .tint(), not
        // .foregroundStyle() — see FilterButton's own comment on why.
        // nil inherits the screen's tint.
        .tint(gate.revealAll ? nil : Color.primary)
    }
}
