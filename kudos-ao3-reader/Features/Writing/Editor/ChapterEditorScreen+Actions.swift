import SwiftUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

// MARK: - Actions, command routing & local document persistence

extension ChapterEditorScreen {
    func makeMoreMenuActions() -> EditorMoreMenuActions {
        let handlers = ChapterEditorMoreMenuHandlers(
            postOrUpdate: {
                handlePostOrUpdateAction()
            },
            preview: {
                if let preview = ao3Actions?.preview {
                    commitAndClose(then: preview)
                }
            },
            find: {
                #if os(iOS)
                richHost?.presentFind()
                #endif
            },
            saveAsAO3Draft: {
                handleSaveAsAO3DraftAction()
            },
            chapterMetadata: {
                sheetAskers.ask(.notes, from: menuSheetOrigin)
                notesSheetTab = .forAO3
            },
            workDetails: {
                openWorkDetails()
            },
            editTags: {
                openEditTags()
            },
            copyAsAO3HTML: {
                copyAsAO3HTML()
            },
            sendToBeta: {
                sheetAskers.ask(.betaReading, from: menuSheetOrigin)
                showingBetaReadingSheet = true
            },
            addNote: {
                beginAddingNote(from: menuSheetOrigin)
            },
            format: {
                sheetAskers.ask(.formatPanel, from: menuSheetOrigin)
                showingFormatPanel = true
            },
            deleteChapter: {
                showingDeleteConfirmation = true
            },
            sprint: {
                sprintController.toggleFromMenu()
            },
            compareWithPosted: {
                togglePostedChangesView()
            },
            discardChanges: {
                showingDiscardChangesConfirmation = true
            }
        )
        return ChapterEditorMoreMenuWiring(
            capabilities: menuCapabilities,
            handlers: handlers
        ).actions()
    }

    /// Commands from the keys bar, the keyboard and the edit menu: none can be a sheet's origin.
    func handleHostCommand(_ command: RichEditorHostCommand) -> Bool {
        switch command {
        case .openFormatPanel:
            sheetAskers.ask(.formatPanel, from: nil)
            showingFormatPanel = true
            return true
        case .requestLink:
            showingLinkSheet = true
            return true
        case .presentFind:
            // `RichEditorWebView.presentFindNavigator` presents the iOS 16+ find
            // navigator before emitting `.presentFind`; never call it again here.
            return true
        case .format(.openTableInHTML):
            openTableInHTML()
            return true
        case .requestNote:
            beginAddingNote(from: nil)
            return true
        default:
            session?.apply(command)
            return true
        }
    }

    func handleFormatCommand(_ command: FormatCommand) {
        if command == .openTableInHTML {
            openTableInHTML()
            return
        }
        session?.apply(command)
    }

    func openTableInHTML() {
        showingFormatPanel = false
        Task { _ = await session?.switchToSource() }
    }

    func openWorkDetails() {
        if let open = ao3Actions?.openWorkDetails {
            commitAndClose(then: open)
        } else if resolvedAO3WorkID != nil,
                  (ao3Actions?.pushesWorkDetailsDestination == true) || (isLocalOnly && isSignedInToAO3) {
            Task {
                _ = await commitAndPersist(kind: .edit)
                showingWorkDetailsDestination = true
            }
        }
    }

    func handlePostOrUpdateAction() {
        switch studioPostRoute {
        case .updatePosted, .fallbackCallback:
            if let postOrUpdate = ao3Actions?.postOrUpdate {
                commitAndClose(then: postOrUpdate)
            }
        case let .postChapter(workID, chapterID):
            openPostSheet(.postChapter(workID: workID, chapterID: chapterID), from: menuSheetOrigin)
        case let .postNewWork(existingDraftWorkID):
            openPostSheet(.postNewWork(existingDraftWorkID: existingDraftWorkID), from: menuSheetOrigin)
        case .unavailable:
            break
        }
    }

    func handleSaveAsAO3DraftAction() {
        if let saveDraft = ao3Actions?.saveAsAO3Draft {
            commitAndClose(then: saveDraft)
            return
        }
        switch studioPostRoute {
        case let .postChapter(workID, chapterID):
            openPostSheet(.postChapter(workID: workID, chapterID: chapterID), from: menuSheetOrigin)
        case let .postNewWork(existingDraftWorkID):
            openPostSheet(.postNewWork(existingDraftWorkID: existingDraftWorkID), from: menuSheetOrigin)
        case .updatePosted, .fallbackCallback, .unavailable:
            break
        }
    }

    func openPostSheet(_ sheet: StudioEditorPostSheet, from origin: ChapterEditorSheetOrigin?) {
        guard mayActOnWork else { return }
        guard isSignedInToAO3 else { return }
        Task {
            _ = await commitAndPersist(kind: .edit)
            sheetAskers.ask(.post, from: origin)
            activePostSheet = sheet
        }
    }

    @ViewBuilder
    func studioPostSheetView(for sheet: StudioEditorPostSheet) -> some View {
        if let authService = auth {
            switch sheet {
            case let .postChapter(workID, chapterID):
                StudioPostChapterSheet(
                    workID: workID,
                    chapterID: chapterID,
                    workTitle: resolvedWorkTitle,
                    chapterTitle: $chapterTitle,
                    summary: $summary,
                    notesBefore: $notesBefore,
                    notesAfter: $notesAfter,
                    content: $content,
                    openTKCount: documentBridge.tkCount,
                    openNoteCount: documentBridge.annotationCount,
                    onPersistLocalCopy: { await persistLocalCopy(kind: .edit) }
                ) { isDraft in
                    handlePostSheetCompleted(isDraft: isDraft)
                }
                .environment(authService)

            case let .postNewWork(existingDraftWorkID):
                postNewWorkSheet(existingDraftWorkID: existingDraftWorkID, session: { session })
                    .environment(authService)
            }
        }
    }

    func postNewWorkSheet(
        existingDraftWorkID: Int?, session: @escaping () -> DraftSession?
    ) -> StudioPostNewWorkSheet {
        StudioPostNewWorkSheet(
            existingDraftWorkID: existingDraftWorkID,
            workTitle: resolvedWorkTitle,
            chapterTitle: $chapterTitle,
            summary: $summary,
            notesBefore: $notesBefore,
            notesAfter: $notesAfter,
            content: Binding(
                get: { content },
                set: { body in
                    content = body
                    // An ambiguous submission still copies back the sheet's text.
                    syncSessionFromPostSheet(session())
                }
            ),
            onPersistLocalCopy: { await persistPostSheetCopy(session: session()) }
        ) { isDraft in
            handlePostSheetCompleted(isDraft: isDraft)
        }
    }

    private func syncSessionFromPostSheet(_ session: DraftSession?) {
        if let session, session.text != content {
            let wasRich = session.owner == .rich
            session.restoreRecoveryCopy(content)
            if wasRich, session.isRichAvailable {
                Task { _ = await session.switchToRich() }
            }
        }
    }

    func persistPostSheetCopy(session: DraftSession?) async -> Bool {
        syncSessionFromPostSheet(session)
        return await persistLocalCopy(kind: .edit)
    }

    func handlePostSheetCompleted(isDraft: Bool) {
        syncSessionFromPostSheet(session)
        initialSnapshot = InitialSnapshot(
            title: chapterTitle,
            summary: summary,
            notesBefore: notesBefore,
            notesAfter: notesAfter,
            content: content
        )
        Task {
            await persistLocalCopy(kind: .edit)
        }
        showTransientStatus(isDraft ? "Saved as AO3 draft" : "Posted to AO3")
        if !isLocalOnly {
            dismiss()
        }
    }

    func togglePostedChangesView() {
        guard isPosted else { return }
        if isComparingPostedChanges {
            isComparingPostedChanges = false
            return
        }
        Task {
            let committed = await commitAndPersist(kind: .edit)
            postedChangesHTMLSnapshot = committed
            isComparingPostedChanges = true
        }
    }

    func discardUnpostedChanges() {
        let wasRich = isRichMode
        chapterTitle = initialSnapshot.title
        summary = initialSnapshot.summary
        notesBefore = initialSnapshot.notesBefore
        notesAfter = initialSnapshot.notesAfter
        content = initialSnapshot.content
        postedChangesHTMLSnapshot = initialSnapshot.content
        session?.restoreRecoveryCopy(initialSnapshot.content)
        isComparingPostedChanges = false
        showTransientStatus("Changes discarded")
        Task {
            await persistLocalCopy(kind: .destructive)
            if wasRich, let session, session.isRichAvailable {
                _ = await session.switchToRich()
            }
        }
    }

    func openEditTags() {
        guard ao3Actions?.canEditTags == true, ao3Actions?.ao3WorkID != nil else { return }
        Task {
            _ = await commitAndPersist(kind: .edit)
            showingEditTagsDestination = true
        }
    }

    func copyAsAO3HTML() {
        Task {
            let committedHTML = await commitAndPersist(kind: .edit)
            #if os(iOS)
            UIPasteboard.general.string = committedHTML
            #elseif os(macOS)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(committedHTML, forType: .string)
            #endif
            showTransientStatus("Copied AO3 HTML")
        }
    }

    func showTransientStatus(_ message: String) {
        transientStatusMessage = message
        statusClearTask?.cancel()
        statusClearTask = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            transientStatusMessage = nil
        }
    }

    var deleteAlertTitle: String {
        if let name = ao3Actions?.deleteChapterName {
            return "Delete “\(name)”?"
        }
        return "Delete “\(chapterDisplayTitle)”?"
    }

    var deleteAlertMessage: String {
        if ao3Actions?.deleteChapter != nil {
            return "This will delete all comments on the chapter as well and cannot be undone."
        }
        return "This moves the chapter to Recently Deleted on this \(ThisDevice.name) for 30 days."
    }

    func confirmDeleteChapter() {
        guard mayActOnWork else { return }
        if let deleteChapter = ao3Actions?.deleteChapter {
            commitAndClose(then: deleteChapter)
        } else if let onDeleteLocalChapter {
            Task {
                _ = await commitAndPersist(kind: .edit)
                onDeleteLocalChapter()
            }
        }
    }

    func currentPayload() -> ChapterEditorChapterPayload {
        ChapterEditorChapterPayload(
            workTitle: workTitle,
            chapterTitle: chapterTitle,
            summary: summary,
            notesBefore: notesBefore,
            notesAfter: notesAfter,
            bodyHTML: content,
            ao3ChapterID: ao3Actions?.ao3ChapterID,
            status: currentChapterStatus
        )
    }

    func openDocumentBridge() async {
        // When an external host (`LocalChapterEditorScreen`) already opened the shared bridge
        // for this exact chapter, reuse its loaded snapshot without reopening on disk.
        if case let .local(workID, chapterID) = localDocumentTarget,
           workID != nil,
           documentBridge.workID == workID,
           documentBridge.chapterID == chapterID,
           let active = documentBridge.activeChapter {
            fallbackWordCount = active.wordCount
            if initialWordCount == nil { initialWordCount = active.wordCount }
            if session?.owner == .rich {
                await syncAnnotationsToRichEditor(useCurrentHTML: false)
                syncKeysAccessorySuggestions()
            }
            return
        }
        let snapshot = await documentBridge.open(
            target: currentDocumentTarget,
            initialPayload: currentPayload()
        )
        if let snapshot {
            fallbackWordCount = snapshot.activeChapter.wordCount
            if initialWordCount == nil {
                initialWordCount = snapshot.activeChapter.wordCount
            }
            if session?.owner == .rich {
                await syncAnnotationsToRichEditor(useCurrentHTML: false)
                syncKeysAccessorySuggestions()
            }
        }
    }

    func scheduleLocalSave() {
        guard scenePhase == .active else { return }
        metadataSaveTask?.cancel()
        metadataSaveTask = Task {
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled else { return }
            metadataSaveTask = nil
            await Self.saveCheckpointedCopy(
                currentPayload(), chapterID: ownChapterID, session: session, bridge: documentBridge
            )
        }
    }

    static func handleLocalSaveScenePhaseChange(
        from previous: ScenePhase, to phase: ScenePhase, flush: () -> Void, schedule: () -> Void
    ) {
        if previous == .active, phase != .active {
            flush()
        } else if previous != .active, phase == .active {
            // A checkpoint can update the binding after the inactive flush captured its body.
            schedule()
        }
    }

    static func saveCheckpointedCopy(
        _ payload: ChapterEditorChapterPayload, chapterID: UUID?, session: DraftSession?,
        bridge: ChapterEditorDocumentBridge
    ) async {
        let checkpoint = sessionOwningBody(payload.bodyHTML, session: session)?.bodyAfterPendingCheckpoint()
        _ = await bridge.enqueueSave(payload, kind: .edit, chapterID: chapterID, bodyCheckpoint: checkpoint)?.value
    }

    /// Captures fields before the privacy cover or a chapter switch can replace this editor.
    func flushPendingLocalSave() {
        var pending = metadataSaveTask
        Self.flushPendingLocalSave(
            pending: &pending, payload: currentPayload(), chapterID: ownChapterID,
            session: session, bridge: documentBridge
        )
        metadataSaveTask = pending
    }

    @discardableResult
    static func flushPendingLocalSave(
        pending: inout Task<Void, Never>?,
        payload: ChapterEditorChapterPayload,
        chapterID: UUID?,
        session: DraftSession?,
        bridge: ChapterEditorDocumentBridge,
        beginBackgroundSave: (() -> (@MainActor () -> Void))? = nil
    ) -> Task<Bool, Never>? {
        guard pending?.isCancelled == false || session != nil else { return nil }
        pending?.cancel()
        pending = nil
        // Start before WebKit or the disk can suspend the save: the chapter fields have no recovery copy.
        let endBackgroundSave = if let beginBackgroundSave {
            beginBackgroundSave()
        } else {
            holdBackgroundSaveAssertion()
        }
        let checkpoint = sessionOwningBody(payload.bodyHTML, session: session)?.checkpointForInactiveSave()
        guard let save = bridge.enqueueSave(payload, kind: .edit, chapterID: chapterID, bodyCheckpoint: checkpoint)
        else {
            endBackgroundSave()
            return nil
        }
        return Task {
            defer { endBackgroundSave() }
            return await save.value
        }
    }

    private static func holdBackgroundSaveAssertion() -> @MainActor () -> Void {
        #if os(iOS)
        var assertion = UIBackgroundTaskIdentifier.invalid
        let end: @MainActor () -> Void = {
            guard assertion != .invalid else { return }
            UIApplication.shared.endBackgroundTask(assertion)
            assertion = .invalid
        }
        assertion = UIApplication.shared.beginBackgroundTask(withName: "Saving manuscript", expirationHandler: end)
        return end
        #else
        return {}
        #endif
    }

    @discardableResult
    func commitAndPersist(kind: WritingChapterSaveKind) async -> String {
        await commitAndSave(kind: kind).html
    }

    private func commitAndSave(kind: WritingChapterSaveKind) async -> (html: String, saved: Bool) {
        metadataSaveTask?.cancel()
        return await Self.enqueueCommitAndSave(
            currentPayload(), kind: kind, chapterID: ownChapterID, session: session, bridge: documentBridge
        ).value
    }

    static func enqueueCommitAndSave(
        _ payload: ChapterEditorChapterPayload, kind: WritingChapterSaveKind, chapterID: UUID?,
        session: DraftSession?, bridge: ChapterEditorDocumentBridge
    ) -> Task<(html: String, saved: Bool), Never> {
        let checkpoint = sessionOwningBody(payload.bodyHTML, session: session)?.enqueueCommit()
        // Reserve the write before awaiting the snapshot. An overlapping lock queues behind it.
        let save = bridge.enqueueSave(payload, kind: kind, chapterID: chapterID, bodyCheckpoint: checkpoint)
        return Task {
            let html = await checkpoint?.value ?? payload.bodyHTML
            return (html, await save?.value ?? false)
        }
    }

    private static func sessionOwningBody(_ body: String, session: DraftSession?) -> DraftSession? {
        // An unedited Rich → HTML switch can restore source bytes while the binding still holds the last checkpoint.
        guard let session, session.text == body || session.lastCheckpointedText == body else { return nil }
        return session
    }

    /// A local chapter's screen saves only to its own chapter, even while the bridge is moving to another.
    private var ownChapterID: UUID? {
        if case let .local(_, chapterID) = localDocumentTarget { return chapterID }
        return nil
    }

    @discardableResult
    func persistLocalCopy(kind: WritingChapterSaveKind) async -> Bool {
        await documentBridge.save(currentPayload(), kind: kind, chapterID: ownChapterID)
    }

    func commitAndClose(then action: (() -> Void)? = nil) {
        saveThenLeave {
            isClosing = true
            dismiss()
            action?()
        }
    }

    /// Saves this chapter, then leaves it (Done, or another chapter). A failed save stays and asks first:
    /// leaving would lose the edit.
    func saveThenLeave(_ leave: @escaping () -> Void) {
        guard !isSavingToLeave, !isClosing else { return }
        isSavingToLeave = true
        Task {
            // An AO3 chapter's local copy opens as the editor appears: wait for it, and try again if it failed.
            await documentBridge.finishOpening()
            if documentBridge.chapterID == nil { await openDocumentBridge() }
            let saved = await commitAndSave(kind: .edit).saved
            isSavingToLeave = false
            if saved {
                leave()
            } else {
                leaveAfterFailedSave = leave
            }
        }
    }

    var failedSaveMessage: String {
        let consequence = "If you leave now, changes since the last save on this \(ThisDevice.name) may be lost."
        guard let error = documentBridge.lastError else { return consequence }
        return error + " " + consequence
    }
}

/// A save before leaving failed: stay, or leave knowing what that costs. A modifier so `body` stays within the
/// type checker.
struct ChapterEditorFailedSaveAlert: ViewModifier {
    @Binding var leave: (() -> Void)?
    let message: String

    func body(content: Content) -> some View {
        content.alert(
            "Couldn't save this chapter",
            isPresented: Binding(get: { leave != nil }, set: { if !$0 { leave = nil } }),
            presenting: leave
        ) { leave in
            Button("Leave Anyway", role: .destructive, action: leave)
            Button("Keep Editing", role: .cancel) {}
        } message: { _ in
            Text(message)
        }
    }
}
