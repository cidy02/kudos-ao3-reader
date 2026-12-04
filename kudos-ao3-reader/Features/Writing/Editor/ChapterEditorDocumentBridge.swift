import Foundation
import Observation

/// Identifies which local `WritingDocumentStore` work and chapter a `ChapterEditorScreen`
/// mirrors or owns directly.
nonisolated enum ChapterEditorDocumentTarget: Equatable, Hashable, Sendable {
    /// Mirrors an AO3 chapter or work draft into a local device copy under `WritingDocumentStore`.
    case ao3Mirror(ao3WorkID: Int?, ao3ChapterID: Int?, isChapterOne: Bool)
    /// Opens or creates a standalone manuscript stored only on this device (no AO3 account needed).
    case local(workID: UUID?, chapterID: UUID?)
}

/// Snapshot of editable chapter fields written to `WritingDocumentStore`.
nonisolated struct ChapterEditorChapterPayload: Equatable, Sendable {
    var workTitle: String
    var chapterTitle: String
    var summary: String
    var notesBefore: String
    var notesAfter: String
    var bodyHTML: String
    var ao3ChapterID: Int?
    var status: WritingChapterStatus
}

/// Loaded local state returned when `ChapterEditorDocumentBridge.open` completes.
nonisolated struct ChapterEditorDocumentSnapshot: Equatable, Sendable {
    var work: WritingWork
    var activeChapter: WritingChapter
    var activeBodyHTML: String
    var chapters: [WritingChapter]
    var storyNotes: [WritingStoryNote]
    var storyNoteNames: [String] = []
    var annotations: [WritingAnnotation] = []
    var annotationCount: Int
    var tkCount: Int
    var versionCount: Int
}

/// Bridges `ChapterEditorScreen` to the off-main-thread `WritingDocumentStore` actor.
/// Saves every chapter written in the screen as a device-local copy and supports
/// account-free local manuscripts, story notes, and chapter switching.
@MainActor @Observable
final class ChapterEditorDocumentBridge {
    @ObservationIgnored let store: WritingDocumentStore

    private(set) var workID: UUID?
    private(set) var ao3WorkID: Int?
    private(set) var chapterID: UUID?
    private(set) var activeChapter: WritingChapter?
    private(set) var chapters: [WritingChapter] = []
    private(set) var storyNotes: [WritingStoryNote] = []
    private(set) var storyNoteNames: [String] = []
    private(set) var annotations: [WritingAnnotation] = []
    private(set) var lostAnnotationIDs: Set<UUID> = []
    private(set) var annotationCount = 0
    private(set) var tkCount = 0
    private(set) var versionCount = 0
    private(set) var syncState: EditorSyncState = .saved
    private(set) var lastError: String?

    @ObservationIgnored private(set) var pendingSave: (id: UUID, task: Task<Bool, Never>)?
    @ObservationIgnored private var opening: (
        target: ChapterEditorDocumentTarget, task: Task<ChapterEditorDocumentSnapshot?, Never>
    )?

    init(store: WritingDocumentStore = WritingDocumentStore(root: WritingDocumentStore.defaultRoot)) {
        self.store = store
    }

    /// Maps stored local chapters to `ChapterSwitcherMenu` summaries in work order.
    var chapterSummaries: [EditorChapterSummary] {
        chapters.enumerated().map { index, chapter in
            EditorChapterSummary(
                id: chapter.id.uuidString,
                number: index + 1,
                title: chapter.title,
                wordCount: chapter.wordCount,
                status: Self.switcherStatus(for: chapter.status)
            )
        }
    }

    /// Resolves or creates the local work and chapter for `target`.
    /// For `.ao3Mirror`, writes `initialPayload` so this device immediately has a copy.
    /// For `.local`, loads any existing chapter text from disk or initializes a new chapter.
    @discardableResult
    func open(
        target: ChapterEditorDocumentTarget,
        initialPayload: ChapterEditorChapterPayload
    ) async -> ChapterEditorDocumentSnapshot? {
        // The appearance task and Done can both ask: share one open, or an unsaved AO3 work gets two manuscripts.
        if let opening, opening.target == target { return await opening.task.value }
        let task = Task { await performOpen(target: target, initialPayload: initialPayload) }
        opening = (target, task)
        let snapshot = await task.value
        if opening?.task == task { opening = nil }
        return snapshot
    }

    /// Waits for an open in flight: until it ends there is no chapter to save into.
    func finishOpening() async {
        _ = await opening?.task.value
    }

    private func performOpen(
        target: ChapterEditorDocumentTarget,
        initialPayload: ChapterEditorChapterPayload
    ) async -> ChapterEditorDocumentSnapshot? {
        syncState = .saving
        lastError = nil
        do {
            let work = try await resolveWork(for: target, title: initialPayload.workTitle)
            if workID == nil { workID = work.id } // kept if the rest fails, so a retry finds it
            let chapterDoc = try await resolveChapter(
                in: work,
                target: target,
                initialPayload: initialPayload
            )
            workID = work.id
            chapterID = chapterDoc.chapter.id
            activeChapter = chapterDoc.chapter
            let snapshot = try await refreshSnapshot(work: work, activeDocument: chapterDoc)
            syncState = .localOnly
            return snapshot
        } catch {
            lastError = UserFacingError.message(for: error)
            syncState = .unsaved
            return nil
        }
    }

    /// Persists the current chapter fields and canonical HTML body on the store actor.
    /// Serialized so back-to-back checkpoints reach disk in order. True when this payload was written.
    @discardableResult
    func save(
        _ payload: ChapterEditorChapterPayload,
        kind: WritingChapterSaveKind = .edit,
        chapterID ownChapterID: UUID? = nil
    ) async -> Bool {
        await enqueueSave(payload, kind: kind, chapterID: ownChapterID)?.value ?? false
    }

    /// Reserves the save's place while the screen still owns these fields and this chapter.
    func enqueueSave(
        _ payload: ChapterEditorChapterPayload,
        kind: WritingChapterSaveKind,
        chapterID ownChapterID: UUID?,
        bodyCheckpoint: Task<String, Never>? = nil
    ) -> Task<Bool, Never>? {
        // The chapter this text came from (the screen's own, when it has one): a switch may finish before the
        // save's turn comes.
        guard let workID, let chapterID = ownChapterID ?? chapterID else { return nil }
        let id = UUID()
        let previous = pendingSave?.task
        let task = Task { @MainActor in
            defer { if pendingSave?.id == id { pendingSave = nil } }
            _ = await previous?.value
            var payload = payload
            if let bodyCheckpoint { payload.bodyHTML = await bodyCheckpoint.value }
            return await performSave(payload, kind: kind, workID: workID, chapterID: chapterID)
        }
        pendingSave = (id, task)
        return task
    }

    /// A lock can queue another save while Done or the chapter switch is waiting on Rich Text.
    private func finishSaving() async {
        while let pendingSave {
            _ = await pendingSave.task.value
        }
    }

    /// Saves the active chapter and loads `nextChapterID` in local multi-chapter mode.
    func switchChapter(
        to nextChapterID: UUID,
        savingCurrent payload: ChapterEditorChapterPayload? = nil
    ) async -> WritingChapterDocument? {
        if let payload { await save(payload, kind: .edit) }
        await finishSaving()
        guard let workID else { return nil }
        lastError = nil
        do {
            let work = try await store.openWork(workID)
            let loaded = try await store.loadChapter(workID: workID, chapterID: nextChapterID)
            // Current only once all of it loaded: the screen still shows the old chapter until then, and its next
            // save must not land in the new one.
            _ = try await refreshSnapshot(work: work, activeDocument: loaded)
            chapterID = loaded.chapter.id
            activeChapter = loaded.chapter
            syncState = .localOnly
            return loaded
        } catch {
            lastError = UserFacingError.message(for: error)
            return nil
        }
    }

    /// Saves the active chapter, creates a new local chapter, and makes it active.
    func addChapter(
        savingCurrent payload: ChapterEditorChapterPayload? = nil,
        title: String = ""
    ) async -> WritingChapterDocument? {
        if let payload { await save(payload, kind: .edit) }
        await finishSaving()
        guard let workID else { return nil }
        lastError = nil
        do {
            let created = try await store.addChapter(workID: workID, title: title)
            let work = try await store.openWork(workID)
            let loaded = WritingChapterDocument(chapter: created, bodyHTML: "")
            _ = try await refreshSnapshot(work: work, activeDocument: loaded)
            chapterID = created.id
            activeChapter = created
            syncState = .localOnly
            return loaded
        } catch {
            lastError = UserFacingError.message(for: error)
            return nil
        }
    }

    /// Moves the active local chapter to Recently Deleted and switches to a sibling chapter.
    /// Returns `nil` if the work has no other chapters or if deletion fails.
    func deleteActiveChapter() async -> WritingChapterDocument? {
        guard let workID, let chapterID, chapters.count > 1 else { return nil }
        lastError = nil
        do {
            let remainingIDs = chapters.map(\.id).filter { $0 != chapterID }
            try await store.deleteChapter(workID: workID, chapterID: chapterID)
            guard let fallbackID = remainingIDs.first else { return nil }
            let work = try await store.openWork(workID)
            let loaded = try await store.loadChapter(workID: workID, chapterID: fallbackID)
            _ = try await refreshSnapshot(work: work, activeDocument: loaded)
            self.chapterID = loaded.chapter.id
            activeChapter = loaded.chapter
            syncState = .localOnly
            return loaded
        } catch {
            lastError = UserFacingError.message(for: error)
            return nil
        }
    }

    nonisolated static func switcherStatus(for status: WritingChapterStatus) -> EditorChapterStatus {
        switch status {
        case .local: .writing
        case .ao3Draft: .ao3Draft
        case .posted: .posted
        }
    }

    // MARK: - Internals

    private func performSave(
        _ payload: ChapterEditorChapterPayload,
        kind: WritingChapterSaveKind,
        workID: UUID,
        chapterID: UUID
    ) async -> Bool {
        syncState = .saving
        lastError = nil
        do {
            let trimmedWorkTitle = payload.workTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedWorkTitle.isEmpty {
                _ = try await store.renameWork(workID, title: trimmedWorkTitle)
            }
            let current = try await store.loadChapter(workID: workID, chapterID: chapterID).chapter
            var updated = current
            updated.title = payload.chapterTitle
            updated.summary = payload.summary
            updated.notesBefore = payload.notesBefore
            updated.notesAfter = payload.notesAfter
            if let ao3ChapterID = payload.ao3ChapterID {
                updated.ao3ChapterID = ao3ChapterID
            }
            updated.status = payload.status
            let saved = try await store.saveChapter(
                workID: workID,
                chapter: updated,
                bodyHTML: payload.bodyHTML,
                kind: kind
            )
            chapters = try await store.listChapters(workID: workID)
            let versions = try await store.listVersions(workID: workID, chapterID: chapterID).count
            if self.chapterID == chapterID {
                activeChapter = saved.chapter
                versionCount = versions
            }
            syncState = .localOnly
            return true
        } catch {
            lastError = UserFacingError.message(for: error)
            syncState = .unsaved
            return false
        }
    }

    private func resolveWork(
        for target: ChapterEditorDocumentTarget,
        title: String
    ) async throws -> WritingWork {
        let resolvedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "Untitled"
            : title
        switch target {
        case let .ao3Mirror(ao3WorkID, _, _):
            if let ao3WorkID,
               let existing = try await store.listWorks().first(where: { $0.ao3WorkID == ao3WorkID }) {
                if !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                   existing.title != title {
                    return try await store.renameWork(existing.id, title: title)
                }
                return existing
            }
            // Not on AO3 yet, so only this bridge knows which manuscript is its own.
            if ao3WorkID == nil, let workID, let own = try? await store.openWork(workID) {
                return own
            }
            return try await store.createWork(title: resolvedTitle, ao3WorkID: ao3WorkID)
        case let .local(existingWorkID, _):
            if let existingWorkID {
                return try await store.openWork(existingWorkID)
            }
            return try await store.createWork(title: resolvedTitle, ao3WorkID: nil)
        }
    }

    private func resolveChapter(
        in work: WritingWork,
        target: ChapterEditorDocumentTarget,
        initialPayload: ChapterEditorChapterPayload
    ) async throws -> WritingChapterDocument {
        let existingChapters = try await store.listChapters(workID: work.id)
        switch target {
        case let .ao3Mirror(_, ao3ChapterID, isChapterOne):
            let matched: WritingChapter?
            if let ao3ChapterID {
                matched = existingChapters.first(where: { $0.ao3ChapterID == ao3ChapterID })
            } else if isChapterOne {
                matched = existingChapters.first
            } else {
                matched = existingChapters.first { $0.id == chapterID }
            }
            var chapter: WritingChapter
            if let matched {
                chapter = matched
            } else {
                chapter = try await store.addChapter(workID: work.id, title: initialPayload.chapterTitle)
                if chapterID == nil { chapterID = chapter.id } // kept if the first write fails, as `workID` is
            }
            chapter.title = initialPayload.chapterTitle
            chapter.summary = initialPayload.summary
            chapter.notesBefore = initialPayload.notesBefore
            chapter.notesAfter = initialPayload.notesAfter
            chapter.ao3ChapterID = ao3ChapterID ?? chapter.ao3ChapterID
            chapter.status = initialPayload.status
            return try await store.saveChapter(
                workID: work.id,
                chapter: chapter,
                bodyHTML: initialPayload.bodyHTML,
                kind: .edit
            )

        case let .local(_, requestedChapterID):
            if let requestedChapterID {
                return try await store.loadChapter(workID: work.id, chapterID: requestedChapterID)
            }
            if let first = existingChapters.first {
                return try await store.loadChapter(workID: work.id, chapterID: first.id)
            }
            let created = try await store.addChapter(workID: work.id, title: initialPayload.chapterTitle)
            if initialPayload.bodyHTML.isEmpty,
               initialPayload.summary.isEmpty,
               initialPayload.notesBefore.isEmpty,
               initialPayload.notesAfter.isEmpty {
                return WritingChapterDocument(chapter: created, bodyHTML: "")
            }
            var updated = created
            updated.summary = initialPayload.summary
            updated.notesBefore = initialPayload.notesBefore
            updated.notesAfter = initialPayload.notesAfter
            updated.status = .local
            return try await store.saveChapter(
                workID: work.id,
                chapter: updated,
                bodyHTML: initialPayload.bodyHTML,
                kind: .edit
            )
        }
    }

    private func refreshAnnotations(workID: UUID, chapterID: UUID) async throws {
        let loaded = try await store.listAnnotations(workID: workID, chapterID: chapterID)
        let counts = ChapterEditorAnnotationCounts.count(loaded)
        annotations = loaded
        annotationCount = counts.openNoteCount
        tkCount = counts.openTKCount
    }

    private func refreshSnapshot(
        work: WritingWork,
        activeDocument: WritingChapterDocument
    ) async throws -> ChapterEditorDocumentSnapshot {
        let listedChapters = try await store.listChapters(workID: work.id)
        let notes = try await store.listStoryNotes(workID: work.id)
        let names = try await store.storyNoteNames(workID: work.id)
        let loadedAnnotations = try await store.listAnnotations(
            workID: work.id,
            chapterID: activeDocument.chapter.id
        )
        let versions = try await store.listVersions(
            workID: work.id,
            chapterID: activeDocument.chapter.id
        )
        let counts = ChapterEditorAnnotationCounts.count(loadedAnnotations)

        ao3WorkID = work.ao3WorkID
        chapters = listedChapters
        storyNotes = notes
        storyNoteNames = names
        annotations = loadedAnnotations
        lostAnnotationIDs = []
        annotationCount = counts.openNoteCount
        tkCount = counts.openTKCount
        versionCount = versions.count

        return ChapterEditorDocumentSnapshot(
            work: work,
            activeChapter: activeDocument.chapter,
            activeBodyHTML: activeDocument.bodyHTML,
            chapters: listedChapters,
            storyNotes: notes,
            storyNoteNames: names,
            annotations: loadedAnnotations,
            annotationCount: counts.openNoteCount,
            tkCount: counts.openTKCount,
            versionCount: versions.count
        )
    }
}

// MARK: - Story Notes & Chapter Annotations (device-local, never sent to AO3)

extension ChapterEditorDocumentBridge {
    func addStoryNote(
        kind: WritingStoryNoteKind,
        name: String,
        detail: String,
        pinned: Bool
    ) async {
        guard let workID else { return }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return }
        lastError = nil
        do {
            _ = try await store.addStoryNote(
                workID: workID,
                kind: kind,
                name: trimmedName,
                detail: detail.trimmingCharacters(in: .whitespacesAndNewlines),
                pinned: pinned
            )
            storyNotes = try await store.listStoryNotes(workID: workID)
            storyNoteNames = try await store.storyNoteNames(workID: workID)
        } catch {
            lastError = UserFacingError.message(for: error)
        }
    }

    func togglePinStoryNote(_ note: WritingStoryNote) async {
        guard let workID else { return }
        lastError = nil
        do {
            var updated = note
            updated.pinned.toggle()
            _ = try await store.updateStoryNote(workID: workID, note: updated)
            storyNotes = try await store.listStoryNotes(workID: workID)
            storyNoteNames = try await store.storyNoteNames(workID: workID)
        } catch {
            lastError = UserFacingError.message(for: error)
        }
    }

    func deleteStoryNote(_ noteID: UUID) async {
        guard let workID else { return }
        lastError = nil
        do {
            try await store.deleteStoryNote(workID: workID, noteID: noteID)
            storyNotes = try await store.listStoryNotes(workID: workID)
            storyNoteNames = try await store.storyNoteNames(workID: workID)
        } catch {
            lastError = UserFacingError.message(for: error)
        }
    }

    @discardableResult
    func addAnnotation(
        anchor: WritingAnnotationAnchor,
        text: String,
        kind: WritingAnnotationKind
    ) async -> WritingAnnotation? {
        guard let workID, let chapterID else { return nil }
        lastError = nil
        do {
            let created = try await store.addAnnotation(
                workID: workID,
                chapterID: chapterID,
                anchor: anchor,
                text: text,
                kind: kind
            )
            lostAnnotationIDs.remove(created.id)
            try await refreshAnnotations(workID: workID, chapterID: chapterID)
            return created
        } catch {
            lastError = UserFacingError.message(for: error)
            return nil
        }
    }

    @discardableResult
    func updateAnnotation(_ annotation: WritingAnnotation) async -> WritingAnnotation? {
        guard let workID, let chapterID else { return nil }
        lastError = nil
        do {
            let saved = try await store.updateAnnotation(workID: workID, annotation: annotation)
            try await refreshAnnotations(workID: workID, chapterID: chapterID)
            return saved
        } catch {
            lastError = UserFacingError.message(for: error)
            return nil
        }
    }

    @discardableResult
    func setAnnotationResolved(
        _ annotation: WritingAnnotation,
        resolved: Bool
    ) async -> WritingAnnotation? {
        var updated = annotation
        updated.resolvedAt = resolved ? Date() : nil
        return await updateAnnotation(updated)
    }

    @discardableResult
    func deleteAnnotation(_ annotationID: UUID) async -> Bool {
        guard let workID, let chapterID else { return false }
        lastError = nil
        do {
            try await store.deleteAnnotation(workID: workID, annotationID: annotationID)
            lostAnnotationIDs.remove(annotationID)
            try await refreshAnnotations(workID: workID, chapterID: chapterID)
            return true
        } catch {
            lastError = UserFacingError.message(for: error)
            return false
        }
    }

    @discardableResult
    func reanchorAnnotations(in bodyHTML: String) async -> WritingAnnotationReanchorReport? {
        guard let workID, let chapterID else { return nil }
        lastError = nil
        do {
            let report = try await store.reanchorAnnotations(
                workID: workID,
                chapterID: chapterID,
                bodyHTML: bodyHTML
            )
            lostAnnotationIDs = Set(report.lost.map(\.id))
            try await refreshAnnotations(workID: workID, chapterID: chapterID)
            return report
        } catch {
            lastError = UserFacingError.message(for: error)
            return nil
        }
    }
}
