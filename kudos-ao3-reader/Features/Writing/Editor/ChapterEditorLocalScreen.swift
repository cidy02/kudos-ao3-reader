import SwiftUI

/// Account-free chapter editor backed solely by `WritingDocumentStore`.
/// Opens an existing local manuscript or creates a new one on this device with
/// multi-chapter switching, chapter creation, and local soft-delete support.
struct LocalChapterEditorScreen: View {
    let initialWorkID: UUID?
    let initialChapterID: UUID?
    let initialWorkTitle: String
    private let ratedAO3WorkID: Int?
    /// The linked AO3 work's rating when the opening screen has it; nil is "not known here".
    let workRating: String?
    let store: WritingDocumentStore

    @State private var bridge: ChapterEditorDocumentBridge
    @State private var workTitle: String
    @State private var activeChapterID: UUID?
    @State private var chapterNumber = 1
    @State private var chapterTitle = ""
    @State private var summary = ""
    @State private var notesBefore = ""
    @State private var notesAfter = ""
    @State private var content = ""
    @State private var isLoaded = false

    init(
        workID: UUID? = nil,
        chapterID: UUID? = nil,
        initialWorkTitle: String = "",
        ratedAO3WorkID: Int? = nil,
        workRating: String? = nil,
        store: WritingDocumentStore = WritingDocumentStore(root: WritingDocumentStore.defaultRoot)
    ) {
        self.initialWorkID = workID
        self.initialChapterID = chapterID
        self.initialWorkTitle = initialWorkTitle
        self.ratedAO3WorkID = ratedAO3WorkID
        self.workRating = workRating
        self.store = store
        _bridge = State(initialValue: ChapterEditorDocumentBridge(store: store))
        _workTitle = State(initialValue: initialWorkTitle)
    }

    init(
        target: StudioLocalDocumentTarget,
        store: WritingDocumentStore = WritingDocumentStore(root: WritingDocumentStore.defaultRoot)
    ) {
        self.init(
            workID: target.workID,
            chapterID: target.chapterID,
            initialWorkTitle: target.title,
            ratedAO3WorkID: target.ao3WorkID,
            workRating: target.workRating,
            store: store
        )
    }

    var body: some View {
        Group {
            if isLoaded, let workID = bridge.workID, let chapterID = activeChapterID {
                loadedEditor(using: bridge, workID: workID, chapterID: chapterID)
                    .id(chapterID)
            } else if let error = bridge.lastError {
                ContentUnavailableView(
                    "Couldn't Open Document",
                    systemImage: "exclamationmark.triangle",
                    description: Text(error)
                )
            } else {
                ProgressView("Opening document…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accentFill()
            }
        }
        .task {
            guard !isLoaded else { return }
            if let snapshot = await openDocument(using: bridge) {
                workTitle = snapshot.work.title
                applyLoadedDocument(
                    WritingChapterDocument(
                        chapter: snapshot.activeChapter,
                        bodyHTML: snapshot.activeBodyHTML
                    )
                )
                isLoaded = true
            }
        }
    }

    func openDocument(using bridge: ChapterEditorDocumentBridge) async -> ChapterEditorDocumentSnapshot? {
        let payload = ChapterEditorChapterPayload(
            workTitle: initialWorkTitle,
            chapterTitle: "",
            summary: "",
            notesBefore: "",
            notesAfter: "",
            bodyHTML: "",
            ao3ChapterID: nil,
            status: .local
        )
        return await bridge.open(
            target: .local(workID: initialWorkID, chapterID: initialChapterID),
            initialPayload: payload
        )
    }

    func loadedEditor(using bridge: ChapterEditorDocumentBridge, workID: UUID, chapterID: UUID) -> ChapterEditorScreen {
        // A rating carried by Overview is valid only for the linked work it matched.
        let rating = ratedAO3WorkID == nil || ratedAO3WorkID == bridge.ao3WorkID ? workRating : nil
        let chapterContent = Binding(
            get: { content },
            set: { value in
                // Recovery can finish after the former chapter's editor has been replaced.
                guard activeChapterID == chapterID else { return }
                content = value
            }
        )
        return ChapterEditorScreen(
            workTitle: workTitle,
            chapterNumber: chapterNumber,
            chapterTitle: $chapterTitle,
            summary: $summary,
            notesBefore: $notesBefore,
            notesAfter: $notesAfter,
            content: chapterContent,
            account: "local",
            recoveryTarget: "local:\(workID.uuidString):chapter:\(chapterID.uuidString)",
            manuscriptRating: rating,
            localDocumentTarget: .local(workID: workID, chapterID: chapterID),
            documentStore: store,
            documentBridge: bridge,
            onSwitchLocalChapter: { nextID in
                Task { await switchToChapter(nextID) }
            },
            onNewLocalChapter: {
                Task { await createNewChapter() }
            },
            onDeleteLocalChapter: {
                Task { await deleteCurrentChapter() }
            }
        )
    }

    private func currentPayload() -> ChapterEditorChapterPayload {
        ChapterEditorChapterPayload(
            workTitle: workTitle,
            chapterTitle: chapterTitle,
            summary: summary,
            notesBefore: notesBefore,
            notesAfter: notesAfter,
            bodyHTML: content,
            ao3ChapterID: nil,
            status: .local
        )
    }

    private func switchToChapter(_ nextID: UUID) async {
        if let loaded = await bridge.switchChapter(to: nextID, savingCurrent: currentPayload()) {
            applyLoadedDocument(loaded)
        }
    }

    private func createNewChapter() async {
        if let loaded = await bridge.addChapter(savingCurrent: currentPayload()) {
            applyLoadedDocument(loaded)
        }
    }

    private func deleteCurrentChapter() async {
        if let loaded = await bridge.deleteActiveChapter() {
            applyLoadedDocument(loaded)
        }
    }

    private func applyLoadedDocument(_ document: WritingChapterDocument) {
        activeChapterID = document.chapter.id
        chapterTitle = document.chapter.title
        summary = document.chapter.summary
        notesBefore = document.chapter.notesBefore
        notesAfter = document.chapter.notesAfter
        content = document.bodyHTML
        if let index = bridge.chapters.firstIndex(where: { $0.id == document.chapter.id }) {
            chapterNumber = index + 1
        } else {
            chapterNumber = 1
        }
    }
}
