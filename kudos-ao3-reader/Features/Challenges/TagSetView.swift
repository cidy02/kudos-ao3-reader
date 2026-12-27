import SwiftUI

/// Artboard **1ch** — Tag set.
///
/// A tag set is not addressed by `collectionSlug` like the other four screens in
/// this batch — AO3 gives it its own numeric id, so this screen takes `tagSetID`
/// directly, the way `AO3TagSet` and `AO3ChallengeURL.tagSet` already do. The id
/// comes from `AO3Client.collectionTagSets`, which reads the `Tag Set:` links off
/// the collection **profile** page; the two challenge screens
/// (`ChallengeSettingsView` 1by, `ChallengeSettingsEditView` 1cf) push here.
///
/// Read-only except for the two surfaces AO3 genuinely lets a caller write: the
/// four comma-separated tagname fields (`saveTagSetFields`) and a per-nomination
/// reject (`reportRejectedTag`). Everything else — `isVisible`, `isNominated`, the
/// four per-person nomination limits, approving a nomination, associating
/// nominations with a fandom, deleting the tag set — has no POST behind it
/// anywhere in `AO3ChallengeActions.swift`: `AO3TagSetSave` carries only the four
/// tagname strings (`AO3Client.tagSetSaveParameters`), so those are drawn
/// read-only or as "Open on AO3" rather than controls that would silently do
/// nothing. Approving in particular is never a client write at all — AO3 only
/// approves a nomination by associating it with a fandom, which is the
/// "Associate nominations" escape hatch below.
///
/// `AO3TagSet` carries no owner/moderator pseud fields, so "Ownership" shows only
/// what the model actually has (`title`, `isVisible`) rather than inventing a
/// roster. `isModerator` — which the pushing challenge screen passes in, `true`
/// from both owner-only challenge screens — only swaps the
/// header's kicker between "owner" and "moderator";
/// it does not gate which rows appear, since every write path above behaves the
/// same regardless of which relationship brought the reader here.
///
/// The review queue groups by `parentTagName` per the model's own note that a
/// nominated character or relationship needs its fandom association finished
/// before AO3 will approve it — grouping is how the queue keeps that dependency
/// visible.
struct TagSetView: View {
    let tagSetID: Int
    var tagSetTitle: String = ""
    /// Swaps the header kicker between "owner" and "moderator". `AO3TagSet` has
    /// no field for this — the challenge screen that pushes this one already
    /// knows whether it is the maintainer's edit form or the open read view.
    var isModerator: Bool = false

    @Environment(AO3AuthService.self) private var auth
    @Environment(ThemeManager.self) private var theme
    @Environment(AppRouter.self) private var router
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @ScaledMetric(relativeTo: .headline) private var stateTitleSize: CGFloat = 15
    @ScaledMetric(relativeTo: .body) private var rowTitleSize: CGFloat = 16
    @ScaledMetric(relativeTo: .footnote) private var editorSize: CGFloat = 15
    @ScaledMetric(relativeTo: .footnote) private var bodySize: CGFloat = 13
    @ScaledMetric(relativeTo: .footnote) private var noticeSize: CGFloat = 13
    @ScaledMetric(relativeTo: .footnote) private var subSize: CGFloat = 13

    @State private var tagSet: AO3TagSet?
    @State private var board = ChallengeBoardLoad("Tag set", style: .list)
    #if DEBUG
    @State private var debugTagEditor = false
    #endif

    @State private var fandomTagnames: String = ""
    @State private var characterTagnames: String = ""
    @State private var relationshipTagnames: String = ""
    @State private var freeformTagnames: String = ""
    /// The four fields as AO3 last had them, before any edit.
    @State private var loadedFields: AO3TagSetSave?
    @State private var isSavingFields: Bool = false
    @State private var saveFieldsNotice: String?
    @State private var saveFieldsError: String?

    @State private var nominationInFlight: Int?
    @State private var queueErrorMessage: String?

    private var phase: ChallengeBoardPhase {
        get { board.phase }
        nonmutating set { board.phase = newValue }
    }

    private var gutter: CGFloat { SubjectMetrics.accountGutter }
    private var selfGuttered: CGFloat { 0 }

    private var palette: SubjectPalette {
        theme.appTheme.subjectPalette(hue: CoverArt.workHue(fandoms: [], title: effectiveTitle))
    }

    private var effectiveTitle: String {
        if !tagSetTitle.isEmpty { return tagSetTitle }
        if let title = tagSet?.title, !title.isEmpty { return title }
        return "Tag Set \(tagSetID)"
    }

    private var totalTagCount: Int {
        guard let tagSet else { return 0 }
        return tagSet.fandomCount + tagSet.characterCount + tagSet.relationshipCount + tagSet.freeformCount
    }

    private var reviewQueue: [AO3TagNomination] { tagSet?.reviewQueue ?? [] }

    var body: some View {
        List {
            Section {
                contextCard.pageBodyRow(top: 12, gutter: gutter)
                if let tagSet {
                    ChallengeBoardArriving(
                        load: board,
                        content: ChallengeBoardStatStrip(cells: statCells(for: tagSet), surface: .form)
                    )
                    .pageBodyRow(top: 14, gutter: gutter)
                }
            }

            ChallengeBoardLoadSections(load: board, gutter: gutter, retry: loadTagSet) {
                contentSections
            } failure: { failureCard($0) }
        }
        .cardList()
        .challengeBoardLoading(board)
        // Rows at their own padding, not the List minimum (L3-FORM-1).
        .environment(\.defaultMinListRowHeight, 0)
        .subjectScreenWash(title: "Tag Set", palette: palette, role: .grouped)
        .toolbar {
            if tagSet != nil {
                ToolbarItem(placement: .confirmationAction) {
                    ChallengeBoardConfirmToolbarButton(
                        title: "Save",
                        isBusy: isSavingFields,
                        isDisabled: isSavingFields
                    ) {
                        Task { await saveTagFields() }
                    }
                }
            }
        }
        .task { await loadTagSetIfNeeded() }
        #if DEBUG
        .task { if DebugLaunchRoute.takePush("tagseteditor") { debugTagEditor = true } }
        .navigationDestination(isPresented: $debugTagEditor) { tagEditorScreen }
        #endif
        .refreshable { await loadTagSet() }
            .screenTint(palette)
    }

    // MARK: - Header (`Prompt-Tags.dc.html`)

    private var contextCard: some View {
        let desc = tagSet?.description.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let meta = desc.isEmpty
            ? ChallengesBoardCopy.plural(totalTagCount, singular: "tag")
            : desc
        return ChallengeBoardContextCard(
            systemImage: "tag",
            kicker: ChallengesBoardCopy.tagSetKicker,
            title: effectiveTitle,
            meta: meta,
            palette: palette,
            surface: .form
        )
    }

    private func statCells(for tagSet: AO3TagSet) -> [ChallengeBoardStatStrip.Cell] {
        let toReview = reviewQueue.filter { $0.state == .unreviewed }.count
        return [
            ChallengeBoardStatStrip.Cell(value: tagSet.fandomCount.formatted(), label: "Fandoms"),
            ChallengeBoardStatStrip.Cell(value: tagSet.characterCount.formatted(), label: "Characters"),
            ChallengeBoardStatStrip.Cell(value: tagSet.relationshipCount.formatted(), label: "Relationships"),
            ChallengeBoardStatStrip.Cell(
                value: toReview.formatted(),
                label: "To review",
                tint: toReview > 0 ? ChallengeBoardColors.warningInk(for: theme.appTheme) : nil
            )
        ]
    }

    // MARK: - Content Sections (`Prompt-Tags.dc.html`)

    @ViewBuilder
    private var contentSections: some View {
        saveFieldsFeedback

        Section {
            ChallengeBoardSectionHeader(title: "Fandoms")
                .loadingArrivalFocus(board.handoff)
                .padding(.bottom, 6)
                .pageBodyRow(top: 18, gutter: selfGuttered)
            allowedTagsRow(
                tagTypeLabel: "Fandoms",
                rawNames: fandomTagnames,
                totalCount: tagSet?.fandomCount ?? 0,
                limit: 4
            )
            .panelSegment(0, of: 1, gutter: gutter)
        }

        Section {
            ChallengeBoardSectionHeader(title: "Characters")
                .padding(.bottom, 6)
                .pageBodyRow(top: 18, gutter: selfGuttered)
            allowedTagsRow(
                tagTypeLabel: "Characters",
                rawNames: characterTagnames,
                totalCount: tagSet?.characterCount ?? 0,
                limit: 3
            )
            .panelSegment(0, of: 2, gutter: gutter)
            SubjectFormRow(label: ChallengesBoardCopy.tagSetLetNominateLabel, arrangement: .control) {
                Toggle("", isOn: .constant(tagSet?.isNominated ?? false))
                    .labelsHidden()
                    .disabled(true)
                    .accentFill()
            }
            .panelSegment(1, of: 2, gutter: gutter)
        }

        Section {
            ChallengeBoardSectionHeader(title: "Relationships")
                .padding(.bottom, 6)
                .pageBodyRow(top: 18, gutter: selfGuttered)
            allowedTagsRow(
                tagTypeLabel: "Relationships",
                rawNames: relationshipTagnames,
                totalCount: tagSet?.relationshipCount ?? 0,
                limit: 3,
                isTinted: true
            )
            .panelSegment(0, of: 1, gutter: gutter)
        }

        Section {
            ChallengeBoardSectionHeader(title: "Additional tags")
                .padding(.bottom, 6)
                .pageBodyRow(top: 18, gutter: selfGuttered)
            allowedTagsRow(
                tagTypeLabel: "Additional tags",
                rawNames: freeformTagnames,
                totalCount: tagSet?.freeformCount ?? 0,
                limit: 3
            )
            .panelSegment(0, of: 1, gutter: gutter)
        }

        Section {
            ChallengeBoardSectionHeader(title: ChallengesBoardCopy.tagSetNominationsHeader)
                .pageBodyRow(top: 18, gutter: selfGuttered)

            if let queueErrorMessage {
                errorCard(queueErrorMessage).pageBodyRow(top: 6, gutter: gutter)
            }

            reviewQueueList.pageBodyRow(top: 6, gutter: gutter)
            reviewFootnote.pageBodyRow(top: 6, gutter: gutter)
        }

        Section {
            ChallengeBoardSectionHeader(title: "Ownership")
                .pageBodyRow(top: 18, gutter: selfGuttered)
            ownershipPanel.pageBodyRow(top: 6, gutter: gutter)
        }

        Section {
            ChallengeBoardSectionHeader(title: "Nomination limits")
                .pageBodyRow(top: 18, gutter: selfGuttered)
            nominationsPanel.pageBodyRow(top: 6, gutter: gutter)
        }

        Section {
            ChallengeBoardSectionHeader(title: "At AO3")
                .pageBodyRow(top: 18, gutter: selfGuttered)
            atAO3Panel.pageBodyRow(top: 6, gutter: gutter)
        }
    }

    // MARK: - Ownership

    private var ownershipPanel: some View {
        VStack(spacing: 0) {
            SubjectFormRow(label: "Title", value: effectiveTitle)

            SubjectRowSeparator()

            SubjectFormRow(label: "Visible to everyone", arrangement: .control) {
                Toggle("", isOn: .constant(tagSet?.isVisible ?? true))
                    .labelsHidden()
                    .disabled(true)
                    .accentFill()
            }
        }
        .challengeBoardCard()
    }

    // MARK: - Tags

    private func allowedTagsRow(
        tagTypeLabel: String,
        rawNames: String,
        totalCount: Int,
        limit: Int,
        isTinted: Bool = false
    ) -> some View {
        let parsed = ChallengesBoardCopy.tagSetParsedNames(rawNames)
        let preview = ChallengesBoardCopy.cappedTagPreview(parsed, limit: limit)
        let extraCount = max(preview.extra, max(0, totalCount - preview.shown.count))

        return SubjectFormRow(label: "Allowed", arrangement: .control, showsDisclosure: true) {
            if preview.shown.isEmpty {
                Text(totalCount > 0 ? totalCount.formatted() : "None")
                    .font(.system(size: bodySize))
                    .monospacedDigit()
                    .foregroundStyle(.secondaryInk)
            } else {
                FlowLayout(spacing: 6, rowSpacing: 6) {
                    ForEach(Array(preview.shown.enumerated()), id: \.offset) { _, name in
                        ChallengeBoardTagPill(text: name, isTinted: isTinted)
                    }
                    if extraCount > 0 {
                        ChallengeBoardTagPill(text: "+\(extraCount)", isTinted: false)
                    }
                }
                .frame(maxWidth: .infinity, alignment: dynamicTypeSize.isAccessibilitySize ? .leading : .trailing)
            }
        }
        .subjectRowNavigation(accessibilityLabel: "\(tagTypeLabel), allowed tags, \(totalCount)") {
            tagEditorScreen
        }
    }

    private var tagEditorScreen: some View {
        List {
            Section {
                ChallengeBoardSectionHeader(title: "Fandom tags to add")
                    .pageBodyRow(top: 14, gutter: selfGuttered)
                tagFieldEditor(
                    placeholder: "Comma-separated fandom names…",
                    text: $fandomTagnames
                ).pageBodyRow(top: 6, gutter: gutter)

                ChallengeBoardSectionHeader(title: "Character tags to add")
                    .pageBodyRow(top: 14, gutter: selfGuttered)
                tagFieldEditor(
                    placeholder: "Comma-separated character names…",
                    text: $characterTagnames
                ).pageBodyRow(top: 6, gutter: gutter)

                ChallengeBoardSectionHeader(title: "Relationship tags to add")
                    .pageBodyRow(top: 14, gutter: selfGuttered)
                tagFieldEditor(
                    placeholder: "Comma-separated relationships…",
                    text: $relationshipTagnames
                ).pageBodyRow(top: 6, gutter: gutter)

                ChallengeBoardSectionHeader(title: "Additional tags to add")
                    .pageBodyRow(top: 14, gutter: selfGuttered)
                tagFieldEditor(
                    placeholder: "Comma-separated additional tags…",
                    text: $freeformTagnames
                ).pageBodyRow(top: 6, gutter: gutter)

                tagFieldsFootnote.pageBodyRow(top: 8, gutter: gutter)
            }
            saveFieldsFeedback
        }
        .cardList()
        .environment(\.defaultMinListRowHeight, 0)
        .subjectScreenWash(title: "Add Tags", palette: palette, role: .grouped)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                ChallengeBoardConfirmToolbarButton(
                    title: "Save",
                    isBusy: isSavingFields,
                    isDisabled: isSavingFields || tagSet == nil
                ) {
                    Task { await saveTagFields() }
                }
            }
        }
        .screenTint(palette)
    }

    private func tagFieldEditor(placeholder: String, text: Binding<String>) -> some View {
        ZStack(alignment: .topLeading) {
            if text.wrappedValue.isEmpty {
                Text(placeholder)
                    .font(.system(size: editorSize))
                    .foregroundStyle(.secondary.opacity(0.6))
                    .padding(.horizontal, 4)
                    .padding(.vertical, 8)
            }

            TextEditor(text: text)
                .font(.system(size: editorSize))
                .frame(minHeight: 60)
                .scrollContentBackground(.hidden)
                .background(Color.clear)
        }
        .padding(14)
        .challengeBoardCard()
    }

    /// The spec's review caption (C2-8).
    private var reviewFootnote: some View {
        ChallengeBoardSectionFooter(
            text: "Before you approve a nominated character or relationship, it must be linked to a fandom. "
                + "Associate nominations on AO3 to approve them.",
            horizontalInset: 16
        )
    }

    private var tagFieldsFootnote: some View {
        ChallengeBoardSectionFooter(
            text: "Enter each tag type as its own comma-separated list, as on AO3. If AO3 rejects a tag, "
                + "Kudos shows which list it came from.",
            horizontalInset: 16
        )
    }

    @ViewBuilder
    private var saveFieldsFeedback: some View {
        if let saveFieldsError {
            Section {
                errorCard(saveFieldsError).pageBodyRow(top: 8, gutter: gutter)
            }
        }
        if let saveFieldsNotice {
            Section {
                noticeCard(saveFieldsNotice).pageBodyRow(top: 8, gutter: gutter)
            }
        }
    }

    // MARK: - Nominations

    private var nominationsPanel: some View {
        VStack(spacing: 0) {
            SubjectFormRow(
                label: "Fandoms per person",
                value: "\(tagSet?.fandomNominationLimit ?? 0)"
            )

            SubjectRowSeparator()

            SubjectFormRow(
                label: "Characters per person",
                value: "\(tagSet?.characterNominationLimit ?? 0)"
            )

            SubjectRowSeparator()

            SubjectFormRow(
                label: "Relationships per person",
                value: "\(tagSet?.relationshipNominationLimit ?? 0)"
            )

            SubjectRowSeparator()

            SubjectFormRow(
                label: "Additional tags per person",
                value: "\(tagSet?.freeformNominationLimit ?? 0)"
            )
        }
        .challengeBoardCard()
    }

    // MARK: - Review

    private var orderedReviewQueue: [AO3TagNomination] {
        reviewQueue.sorted { lhs, rhs in
            if lhs.parentTagName.isEmpty != rhs.parentTagName.isEmpty {
                return rhs.parentTagName.isEmpty
            }
            let parentCmp = lhs.parentTagName.localizedStandardCompare(rhs.parentTagName)
            if parentCmp != .orderedSame { return parentCmp == .orderedAscending }
            return lhs.tagName.localizedStandardCompare(rhs.tagName) == .orderedAscending
        }
    }

    @ViewBuilder
    private var reviewQueueList: some View {
        if reviewQueue.isEmpty {
            emptyQueueCard
        } else {
            VStack(spacing: 0) {
                ForEach(Array(orderedReviewQueue.enumerated()), id: \.element.id) { index, nomination in
                    if index > 0 { SubjectRowSeparator() }
                    nominationRow(nomination)
                }
            }
            .challengeBoardCard()
        }
    }

    private func nominationRow(_ nomination: AO3TagNomination) -> some View {
        let subtitle = ChallengesBoardCopy.tagSetNominationSubtitle(
            field: nomination.field,
            parentTagName: nomination.parentTagName
        )
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 10))
        return layout {
            VStack(alignment: .leading, spacing: 2) {
                Text(nomination.tagName)
                    .font(.system(size: rowTitleSize))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(subtitle)
                    .font(.system(size: subSize))
                    .foregroundStyle(.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            switch nomination.state {
            case .unreviewed:
                let warn = ChallengeBoardColors.warningBadge(for: theme.appTheme)
                HStack(spacing: 8) {
                    ChallengeBoardBadge(
                        text: ChallengesBoardCopy.tagSetNewBadge,
                        style: .tinted(foreground: warn.foreground, background: warn.background)
                    )
                    rejectButton(for: nomination)
                }
            case .approved:
                let ok = ChallengeBoardColors.successBadge(for: theme.appTheme)
                ChallengeBoardBadge(
                    text: "Approved",
                    style: .tinted(foreground: ok.foreground, background: ok.background)
                )
            case .rejected:
                let bad = ChallengeBoardColors.destructiveBadge(for: theme.appTheme)
                ChallengeBoardBadge(
                    text: "Rejected",
                    style: .tinted(foreground: bad.foreground, background: bad.background)
                )
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
    }

    private func rejectButton(for nomination: AO3TagNomination) -> some View {
        ChallengeBoardInlineActionButton(
            title: "Reject",
            role: .destructive,
            isBusy: nominationInFlight == nomination.id,
            isDisabled: nominationInFlight != nil
        ) {
            Task { await reject(nomination) }
        }
    }

    private var emptyQueueCard: some View {
        VStack(spacing: 6) {
            Text(ChallengesBoardCopy.tagSetEmptyNominationsTitle)
                .font(.system(size: stateTitleSize, weight: .semibold))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)

            Text(ChallengesBoardCopy.tagSetEmptyNominationsBody)
                .font(.system(size: bodySize))
                .foregroundStyle(.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(16)
        .challengeBoardCard()
    }

    // MARK: - At AO3

    private var atAO3Panel: some View {
        VStack(spacing: 0) {
            SubjectFormRow(
                label: "Associate nominations",
                value: "Opens AO3",
                showsDisclosure: true
            ) {
                router.open(tagSet?.associationOpenOnAO3 ?? AO3ChallengeURL.tagSetAssociations(id: tagSetID))
            }

            SubjectRowSeparator()

            SubjectFormRow(
                label: "Delete tag set",
                value: "Opens AO3",
                showsDisclosure: true,
                isDestructive: true
            ) {
                router.open(AO3ChallengeURL.tagSetEdit(tagSetID))
            }
        }
        .challengeBoardCard()
    }

    // MARK: - State Cards

    private func failureCard(_ message: String) -> some View {
        VStack(spacing: 8) {
            Text("Couldn't load tag set")
                .font(.system(size: stateTitleSize, weight: .semibold))
                .fixedSize(horizontal: false, vertical: true)
            Text(message)
                .font(.system(size: noticeSize))
                .foregroundStyle(.secondaryInk)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button("Try Again") {
                Task { await loadTagSet() }
            }
            .buttonStyle(.kudosSecondary)
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(16)
        .challengeBoardCard()
    }

    private func noticeCard(_ text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle")
                .foregroundStyle(palette.accent)
            Text(text)
                .font(.system(size: noticeSize, weight: .medium))
                .foregroundStyle(palette.accent)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .challengeBoardCard()
    }

    private func errorCard(_ text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(theme.appTheme.errorColor)
            Text(text)
                .font(.system(size: bodySize))
                .foregroundStyle(theme.appTheme.errorColor)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .challengeBoardCard()
    }

    // MARK: - Actions

    private func loadTagSetIfNeeded() async {
        guard phase == .idle else { return }
        await loadTagSet()
    }

    private func loadTagSet() async {
        await board.paced { await fetchTagSet() }
    }

    private func fetchTagSet() async {
        phase = .loading
        let before = ChallengeFormSnapshot(form: tagSet == nil ? nil : typedFields, loaded: loadedFields)
        do {
            var baseRequest: URLRequest?
            if auth.isLoggedIn {
                baseRequest = try? auth.authenticatedRequest(for: AO3ChallengeURL.tagSet(tagSetID))
            }
            var loaded = try await AO3Client.shared.tagSet(id: tagSetID, request: baseRequest)

            // The edit form is the owner-only surface: CSRF, the save action, and
            // the writable tagname fields all live there rather than on the public
            // read. Fall back to the public read's own fields when signed out or
            // when the caller isn't the owner and AO3 refuses the edit page.
            if auth.isLoggedIn,
               let editRequest = try? auth.authenticatedRequest(for: AO3ChallengeURL.tagSetEdit(tagSetID)),
               let editForm = try? await AO3Client.shared.tagSetEditForm(id: tagSetID, request: editRequest) {
                loaded = editForm
            }

            // The dedicated nominations route is the actual review queue; the base
            // page's own best-effort parse of it (`parseTagSet` calling
            // `parseTagSetNominations` on whatever HTML it was given) is the
            // fallback for a signed-out or non-owner read.
            if auth.isLoggedIn,
               let nominationsRequest = try? auth.authenticatedRequest(for: AO3ChallengeURL.tagSetNominations(tagSetID)),
               let queue = try? await AO3Client.shared.tagSetNominations(id: tagSetID, request: nominationsRequest) {
                loaded.reviewQueue = queue
            }

            // Tags the reader has typed stay; the rest of the page is AO3's.
            if before.takesAnswer(form: tagSet == nil ? nil : typedFields, loaded: loadedFields) {
                resetEditFields(from: loaded)
            }
            tagSet = loaded
            phase = .loaded
        } catch {
            phase = .failed(UserFacingError.message(for: error))
        }
    }

    private var typedFields: AO3TagSetSave {
        AO3TagSetSave(
            fandomTagnames: fandomTagnames,
            characterTagnames: characterTagnames,
            relationshipTagnames: relationshipTagnames,
            freeformTagnames: freeformTagnames
        )
    }

    private func resetEditFields(from tagSet: AO3TagSet) {
        fandomTagnames = tagSet.fandomTagnames
        characterTagnames = tagSet.characterTagnames
        relationshipTagnames = tagSet.relationshipTagnames
        freeformTagnames = tagSet.freeformTagnames
        loadedFields = AO3TagSetSave(
            fandomTagnames: tagSet.fandomTagnames,
            characterTagnames: tagSet.characterTagnames,
            relationshipTagnames: tagSet.relationshipTagnames,
            freeformTagnames: tagSet.freeformTagnames
        )
    }

    private func saveTagFields() async {
        guard let tagSet else { return }
        isSavingFields = true
        saveFieldsError = nil
        saveFieldsNotice = nil
        let fields = typedFields
        do {
            try await auth.saveTagSetFields(tagSet: tagSet, fields: fields)
            loadedFields = fields
            saveFieldsNotice = "Tags saved."
        } catch {
            saveFieldsError = UserFacingError.message(for: error)
        }
        isSavingFields = false
    }

    private func reject(_ nomination: AO3TagNomination) async {
        nominationInFlight = nomination.id
        queueErrorMessage = nil
        do {
            try await auth.reportRejectedTag(
                tagSetID: tagSetID, field: nomination.field, tagName: nomination.tagName
            )
            withAnimation { markRejectedLocally(nomination) }
        } catch {
            let reason = UserFacingError.message(for: error)
            queueErrorMessage = "Couldn't reject \u{201c}\(nomination.tagName)\u{201d}: \(reason)"
        }
        nominationInFlight = nil
    }

    private func markRejectedLocally(_ nomination: AO3TagNomination) {
        guard var current = tagSet,
              let index = current.reviewQueue.firstIndex(where: { $0.id == nomination.id })
        else { return }
        current.reviewQueue[index].state = .rejected
        tagSet = current
    }
}
