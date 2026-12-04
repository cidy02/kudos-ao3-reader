import Foundation
import SwiftUI
import Synchronization
import Testing
@testable import Kudos

/// `DraftSession` checkpoint scheduling and off-main-thread recovery writes
/// driven deterministically by `TestWritingClock` (§8.1, §8.2, §7.6).
@MainActor
struct DraftSessionCheckpointTests {
    private func makeRecoveryStore() -> (WritingTextRecovery, URL, WritingRecoveryWriter) {
        let dir = URL.temporaryDirectory
            .appendingPathComponent("draft-checkpoint-\(UUID().uuidString)", isDirectory: true)
        let store = WritingTextRecovery(directory: dir)
        let key = store.fileURL(account: "writer", target: "work:42", field: "content")
        let sessionURL = key.deletingPathExtension()
            .appendingPathExtension(UUID().uuidString)
            .appendingPathExtension("json")
        let writer = WritingRecoveryWriter(store: store, url: sessionURL, original: "start")
        return (store, key, writer)
    }

    @Test func sourceIdleCheckpointFiresAt1500msWithoutCommittingComposition() async throws {
        let (store, key, writer) = makeRecoveryStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let clock = TestWritingClock()
        let source = FakeSourceEditor(text: "start")
        var formValues: [String] = []

        let session = DraftSession(
            initialText: "start",
            fieldVariant: .content,
            source: source,
            recoveryWriter: writer,
            clock: clock,
            onCheckpointText: { formValues.append($0) }
        )

        source.simulateUserEdit("start plus typing")
        await clock.advance(by: .milliseconds(1499))
        #expect(formValues.isEmpty)
        #expect(session.text == "start")

        await clock.advance(by: .milliseconds(1))
        #expect(formValues == ["start plus typing"])
        #expect(session.text == "start plus typing")
        #expect(source.commitCompositionCount == 0)

        // Wait deterministically for the off-main-thread actor write.
        await session.waitForPendingRecoveryWrites()
        #expect(try store.copies(for: key).first?.entry.text == "start plus typing")
    }

    @Test func continuousTypingStillCheckpointsAtThe20SecondCeiling() async {
        let clock = TestWritingClock()
        let source = FakeSourceEditor(text: "base")
        var formValues: [String] = []

        let session = DraftSession(
            initialText: "base",
            fieldVariant: .content,
            source: source,
            clock: clock,
            onCheckpointText: { formValues.append($0) }
        )

        // One edit every 1 s keeps pushing the 1.5 s idle delay out.
        for step in 1...19 {
            source.simulateUserEdit("edit \(step)")
            await clock.advance(by: .seconds(1))
        }
        #expect(formValues.isEmpty)

        source.simulateUserEdit("edit 20")
        await clock.advance(by: .seconds(1))
        #expect(formValues == ["edit 20"])
        #expect(session.text == "edit 20")
        #expect(source.commitCompositionCount == 0)
    }

    @Test func typingAndRevertingWithinOneWindowWritesNothing() async throws {
        let (store, key, writer) = makeRecoveryStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let clock = TestWritingClock()
        let source = FakeSourceEditor(text: "same")
        var formValues: [String] = []

        let session = DraftSession(
            initialText: "same",
            fieldVariant: .content,
            source: source,
            recoveryWriter: writer,
            clock: clock,
            onCheckpointText: { formValues.append($0) }
        )

        source.simulateUserEdit("same typo")
        source.simulateUserEdit("same")
        await clock.advance(by: .milliseconds(1500))

        #expect(formValues.isEmpty)
        #expect(session.lastCheckpointedRevision == session.revision)
        await session.waitForPendingRecoveryWrites()
        #expect(try store.copies(for: key).isEmpty)
    }

    @Test func explicitCommitCommitsCompositionAndFlushesToDisk() async throws {
        let (store, key, writer) = makeRecoveryStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let clock = TestWritingClock()
        let source = FakeSourceEditor(text: "draft")
        var formValues: [String] = []

        let session = DraftSession(
            initialText: "draft",
            fieldVariant: .content,
            source: source,
            recoveryWriter: writer,
            clock: clock,
            onCheckpointText: { formValues.append($0) }
        )

        source.simulateUserEdit("draft final")
        let committed = await session.commit()

        #expect(committed == "draft final")
        #expect(source.commitCompositionCount == 1)
        #expect(formValues == ["draft final"])
        #expect(try store.copies(for: key).first?.entry.text == "draft final")

        // Pending timer was cleared, so advancing past idleDelay does not double-fire.
        await clock.advance(by: .seconds(2))
        #expect(formValues.count == 1)
    }

    @Test func sceneBackgroundAndMemoryWarningCheckpointWithoutCommittingAndDisposePreload() async {
        let clock = TestWritingClock()
        let source = FakeSourceEditor(text: "<p>One</p>")
        let transport = FakeRichTransport()
        var formValues: [String] = []

        let session = DraftSession(
            initialText: "<p>One</p>",
            fieldVariant: .content,
            source: source,
            clock: clock,
            richTransport: transport,
            onCheckpointText: { formValues.append($0) }
        )

        // Create a warm preload by visiting Rich Text and returning without edits.
        #expect(await session.switchToRich() == .switched)
        #expect(await session.switchToSource() == .switched)

        session.handleMemoryWarning()
        for _ in 0..<4 { await Task.yield() }
        #expect(transport.disposeCount == 1)

        source.simulateUserEdit("<p>Two</p>")
        let commitsBefore = source.commitCompositionCount
        session.handleSceneInactiveOrBackground()
        #expect(formValues == ["<p>Two</p>"])
        #expect(source.commitCompositionCount == commitsBefore)
    }

    @Test func richModeIdleCheckpointSnapshotsWithoutFreezingAndUsesReportedWordCount() async throws {
        let (store, key, writer) = makeRecoveryStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let clock = TestWritingClock()
        let source = FakeSourceEditor(text: "<p>One</p>")
        let transport = FakeRichTransport()

        let session = DraftSession(
            initialText: "<p>One</p>",
            fieldVariant: .content,
            source: source,
            recoveryWriter: writer,
            clock: clock,
            richTransport: transport
        )

        #expect(await session.switchToRich() == .switched)
        let freezesBefore = transport.recordedCalls.filter { $0 == "freeze" }.count

        transport.storedRevision = 1
        transport.storedHTML = "<p>One two three four</p>"
        transport.storedWords = 4
        transport.emit(.edited(revision: 1))

        await clock.advance(by: .milliseconds(1500))

        #expect(transport.recordedCalls.filter { $0 == "freeze" }.count == freezesBefore)
        #expect(session.text == "<p>One two three four</p>")
        #expect(session.wordCount == 4)
        await session.waitForPendingRecoveryWrites()
        #expect(try store.copies(for: key).first?.entry.text == "<p>One two three four</p>")
    }

    @Test func richModeExplicitCommitFreezesSnapshotsAndReEnablesEditing() async {
        let clock = TestWritingClock()
        let source = FakeSourceEditor(text: "<p>One</p>")
        let transport = FakeRichTransport()

        let session = DraftSession(
            initialText: "<p>One</p>",
            fieldVariant: .content,
            source: source,
            clock: clock,
            richTransport: transport
        )

        #expect(await session.switchToRich() == .switched)
        let activatesBefore = transport.activateCalls.count
        transport.storedRevision = 1
        transport.storedHTML = "<p>Committed rich</p>"
        transport.storedWords = 2
        transport.emit(.edited(revision: 1))

        let committed = await session.commit()
        #expect(committed == "<p>Committed rich</p>")
        #expect(transport.recordedCalls.contains("freeze"))
        #expect(transport.activateCalls.count == activatesBefore + 1)
        #expect(transport.activateCalls.last == RichEditorActivateArgs(caret: nil, focus: false))
    }

    @Test(.timeLimit(.minutes(1)))
    func inactiveFlushWaitsForTheCapturedChaptersCheckpoint() async throws {
        let (recovery, key, writer) = makeRecoveryStore()
        defer { try? FileManager.default.removeItem(at: recovery.directory) }
        let saves = Mutex(0)
        let root = recovery.directory.appendingPathComponent("documents")
        let store = WritingDocumentStore(root: root, deviceID: "test") {
            saves.withLock { $0 += 1 }
            return Date()
        }
        let work = try await store.createWork(title: "Manuscript")
        let first = try await store.addChapter(workID: work.id, title: "First")
        let second = try await store.addChapter(workID: work.id, title: "Second")
        let original = "start"
        let latest = "<p>Latest body</p>"
        _ = try await store.saveChapter(workID: work.id, chapter: first, bodyHTML: original)
        let fields = ChapterEditorChapterPayload(
            workTitle: work.title, chapterTitle: "Revised first", summary: "New summary",
            notesBefore: "Opening note", notesAfter: "End note", bodyHTML: original,
            ao3ChapterID: nil, status: .local
        )
        let bridge = ChapterEditorDocumentBridge(store: store)
        _ = try #require(await bridge.open(
            target: .local(workID: work.id, chapterID: first.id), initialPayload: fields
        ))
        var activeChapterID: UUID? = first.id
        var displayedBody = original
        let firstBody = LocalChapterEditorScreen.chapterContent(
            for: first.id,
            activeChapterID: Binding(get: { activeChapterID }, set: { activeChapterID = $0 }),
            content: Binding(get: { displayedBody }, set: { displayedBody = $0 })
        )

        let transport = FakeRichTransport()
        let session = DraftSession(
            initialText: original, fieldVariant: .content, source: FakeSourceEditor(text: original),
            recoveryWriter: writer, clock: TestWritingClock(), richTransport: transport,
            onCheckpointText: { firstBody.wrappedValue = $0 }
        )
        try #require(await session.switchToRich() == .switched)
        defer { session.teardown() }
        let initialSnapshots = transport.recordedCalls.filter { $0 == "snapshot" }.count
        let (started, markStarted) = AsyncStream<Void>.makeStream()
        let (release, releaseSnapshot) = AsyncStream<Void>.makeStream()
        defer { releaseSnapshot.finish() }
        transport.snapshotHandler = { _ in
            markStarted.yield(())
            for await _ in release {}
            return RichEditorSnapshotResult(revision: 1, html: latest, caretOffset: nil, words: 2)
        }
        transport.emit(.edited(revision: 1))
        session.handleSceneInactiveOrBackground()
        var iterator = started.makeAsyncIterator()
        let snapshotStarted: Void? = await iterator.next()
        try #require(snapshotStarted != nil)
        #expect(session.text == original)

        let secondBeforeFlush = try await store.loadChapter(workID: work.id, chapterID: second.id)
        let beforeFlush = saves.withLock { $0 }
        let (debounceWait, cancelDebounceWait) = AsyncStream<Void>.makeStream()
        defer { cancelDebounceWait.finish() }
        let debounce = Task { for await _ in debounceWait {} }
        var pending: Task<Void, Never>? = debounce
        var backgroundSaveEvents: [String] = []
        let flush = ChapterEditorScreen.flushPendingLocalSave(
            pending: &pending, payload: fields, chapterID: first.id, session: session, bridge: bridge,
            beginBackgroundSave: {
                backgroundSaveEvents.append("begin")
                return { backgroundSaveEvents.append("end") }
            }
        )
        let flushed = try #require(flush)
        #expect(pending == nil)
        #expect(debounce.isCancelled)
        #expect(backgroundSaveEvents == ["begin"])

        // The shared bridge can be on another chapter by the time the body is ready to save.
        _ = try #require(await bridge.open(
            target: .local(workID: work.id, chapterID: second.id), initialPayload: fields
        ))
        activeChapterID = second.id
        displayedBody = secondBeforeFlush.bodyHTML
        #expect(backgroundSaveEvents == ["begin"])
        releaseSnapshot.finish()
        #expect(await flushed.value)

        let savedFirst = try await store.loadChapter(workID: work.id, chapterID: first.id)
        let savedSecond = try await store.loadChapter(workID: work.id, chapterID: second.id)
        #expect(savedFirst.bodyHTML == latest)
        #expect(savedFirst.chapter.title == fields.chapterTitle)
        #expect(savedFirst.chapter.summary == fields.summary)
        #expect(savedFirst.chapter.notesBefore == fields.notesBefore)
        #expect(savedFirst.chapter.notesAfter == fields.notesAfter)
        #expect(savedSecond == secondBeforeFlush)
        #expect(displayedBody == secondBeforeFlush.bodyHTML)
        #expect(backgroundSaveEvents == ["begin", "end"])
        #expect(bridge.pendingSave == nil)
        #expect(try recovery.copies(for: key).first?.entry.text == latest)
        #expect(saves.withLock { $0 } == beforeFlush + 1)
        #expect(transport.recordedCalls.filter { $0 == "snapshot" }.count == initialSnapshots + 1)
    }

    @Test func failedPostSheetCopyUpdatesTheEditorSessionBeforeSaving() async throws {
        let document = try await LocalDocument.make()
        defer { document.remove() }
        let sheetBody = "<p>Text edited in Post New Work</p>"
        let session = DraftSession(
            initialText: document.payload.bodyHTML, fieldVariant: .content,
            source: FakeSourceEditor(text: document.payload.bodyHTML), clock: TestWritingClock()
        )
        defer { session.teardown() }
        let editor = ChapterEditorScreen(
            workTitle: document.payload.workTitle, chapterTitle: .constant(document.payload.chapterTitle),
            summary: .constant(""), notesBefore: .constant(""), notesAfter: .constant(""),
            content: .constant(sheetBody), account: "local", recoveryTarget: "test",
            localDocumentTarget: .local(workID: document.workID, chapterID: document.chapterID),
            documentStore: document.bridge.store, documentBridge: document.bridge
        )

        let saved = await editor.persistPostSheetCopy(session: session)
        #expect(saved)
        #expect(session.text == sheetBody)
        #expect(try await document.savedBody() == sheetBody)
    }

    @Test func doneSavesTypingAfterAnAmbiguousPostNewWorkCopyBack() async throws {
        let document = try await LocalDocument.make()
        defer { document.remove() }
        var body = document.payload.bodyHTML
        let source = FakeSourceEditor(text: body)
        let session = DraftSession(
            initialText: body, fieldVariant: .content, source: source, clock: TestWritingClock(),
            onCheckpointText: { body = $0 }
        )
        defer { session.teardown() }
        let editor = ChapterEditorScreen(
            workTitle: document.payload.workTitle, chapterTitle: .constant(document.payload.chapterTitle),
            summary: .constant(""), notesBefore: .constant(""), notesAfter: .constant(""),
            content: Binding(get: { body }, set: { body = $0 }), account: "local", recoveryTarget: "test",
            localDocumentTarget: .local(workID: document.workID, chapterID: document.chapterID),
            documentStore: document.bridge.store, documentBridge: document.bridge
        )

        // The submit flow sets this binding for every outcome. The ambiguous outcome skips onPersistLocalCopy.
        let sheet = editor.postNewWorkSheet(existingDraftWorkID: nil, session: { session })
        let sheetBody = "Text edited in Post New Work"
        sheet.content = sheetBody
        #expect(source.text == sheetBody)
        source.simulateUserEdit(source.text + " and more typing")
        let latest = sheetBody + " and more typing"
        #expect(editor.currentPayload().bodyHTML == sheetBody)

        let done = await ChapterEditorScreen.enqueueCommitAndSave(
            editor.currentPayload(), kind: .edit, chapterID: document.chapterID,
            session: session, bridge: document.bridge
        ).value
        #expect(done.saved)
        #expect(done.html == latest)
        #expect(try await document.savedBody() == latest)
    }

    @Test(arguments: ["start and more typing", "<p>start</p>"])
    func doneSavesTypingAfterAnUneditedRichRoundTrip(latest: String) async throws {
        let document = try await LocalDocument.make()
        defer { document.remove() }
        var payload = document.payload
        let source = FakeSourceEditor(text: payload.bodyHTML)
        let transport = FakeRichTransport()
        let session = DraftSession(
            initialText: payload.bodyHTML, fieldVariant: .content, source: source, clock: TestWritingClock(),
            richTransport: transport, onCheckpointText: { payload.bodyHTML = $0 }
        )
        defer { session.teardown() }
        try #require(await session.switchToRich() == .switched)
        let normalized = "<p>start</p>"
        transport.storedHTML = normalized
        _ = await session.commit()
        try #require(await session.switchToSource() == .switched)
        try #require(payload.bodyHTML == normalized)
        try #require(session.text == document.payload.bodyHTML)
        source.simulateUserEdit(latest)

        let done = await ChapterEditorScreen.enqueueCommitAndSave(
            payload, kind: .edit, chapterID: document.chapterID, session: session, bridge: document.bridge
        ).value
        #expect(done.saved)
        #expect(done.html == latest)
        #expect(try await document.savedBody() == latest)
    }

    @Test func lockAndDoneKeepABodyThatIsNewerThanTheEditorSession() async throws {
        let document = try await LocalDocument.make()
        defer { document.remove() }
        var posted = document.payload
        posted.bodyHTML = "<p>Text restored to the manuscript by the sheet</p>"
        let saved = await document.bridge.save(posted)
        try #require(saved)
        let session = DraftSession(
            initialText: document.payload.bodyHTML, fieldVariant: .content,
            source: FakeSourceEditor(text: document.payload.bodyHTML), clock: TestWritingClock()
        )
        defer { session.teardown() }

        var pending: Task<Void, Never>?
        let flush = ChapterEditorScreen.flushPendingLocalSave(
            pending: &pending, payload: posted, chapterID: document.chapterID,
            session: session, bridge: document.bridge, beginBackgroundSave: { {} }
        )
        let flushed = try #require(flush)
        #expect(await flushed.value)
        #expect(try await document.savedBody() == posted.bodyHTML)

        let done = await ChapterEditorScreen.enqueueCommitAndSave(
            posted, kind: .edit, chapterID: document.chapterID, session: session, bridge: document.bridge
        ).value
        #expect(done.saved)
        #expect(done.html == posted.bodyHTML)
        #expect(try await document.savedBody() == posted.bodyHTML)
    }

    @Test func returningToActiveSavesACheckpointThatLandedAfterTheFlush() async throws {
        let document = try await LocalDocument.make()
        defer { document.remove() }
        var payload = document.payload
        let source = FakeSourceEditor(text: payload.bodyHTML)
        let session = DraftSession(
            initialText: payload.bodyHTML, fieldVariant: .content, source: source, clock: TestWritingClock(),
            onCheckpointText: { payload.bodyHTML = $0 }
        )
        defer { session.teardown() }
        var pending: Task<Void, Never>?
        var flushed: Task<Bool, Never>?
        var resumedSave: Task<Void, Never>?
        func flush() {
            flushed = ChapterEditorScreen.flushPendingLocalSave(
                pending: &pending, payload: payload, chapterID: document.chapterID,
                session: session, bridge: document.bridge, beginBackgroundSave: { {} }
            )
        }
        func schedule() {
            resumedSave = Task {
                await ChapterEditorScreen.saveCheckpointedCopy(
                    payload, chapterID: document.chapterID, session: session, bridge: document.bridge
                )
            }
        }
        ChapterEditorScreen.handleLocalSaveScenePhaseChange(
            from: .active, to: .inactive, flush: flush, schedule: schedule
        )
        let firstSave = try #require(flushed)
        #expect(await firstSave.value)
        #expect(resumedSave == nil)

        source.simulateUserEdit("Body delivered by the inactive checkpoint")
        session.handleSceneInactiveOrBackground()
        #expect(try await document.savedBody() == document.payload.bodyHTML)
        ChapterEditorScreen.handleLocalSaveScenePhaseChange(
            from: .inactive, to: .background, flush: flush, schedule: schedule
        )
        #expect(flushed == firstSave)
        ChapterEditorScreen.handleLocalSaveScenePhaseChange(
            from: .background, to: .active, flush: flush, schedule: schedule
        )
        let lastSave = try #require(resumedSave)
        await lastSave.value
        #expect(try await document.savedBody() == "Body delivered by the inactive checkpoint")
    }

    @Test(.timeLimit(.minutes(1)))
    func sameTurnLockQueuesBehindDonesCompositionCheckpoint() async throws {
        let document = try await LocalDocument.make()
        defer { document.remove() }
        let (recovery, key, writer) = makeRecoveryStore()
        defer { try? FileManager.default.removeItem(at: recovery.directory) }
        let transport = FakeRichTransport()
        let session = DraftSession(
            initialText: document.payload.bodyHTML, fieldVariant: .content,
            source: FakeSourceEditor(text: document.payload.bodyHTML), recoveryWriter: writer,
            clock: TestWritingClock(), richTransport: transport
        )
        defer { session.teardown() }
        try #require(await session.switchToRich() == .switched)
        let latest = "<p>Text with committed composition</p>"
        transport.storedHTML = "<p>Text before composition</p>"
        transport.storedRevision = 1
        transport.emit(.edited(revision: 1))
        transport.freezeHandler = {
            transport.storedHTML = latest
            transport.storedRevision = 2
            return RichEditorFreezeResult(revision: 2)
        }
        defer { transport.freezeHandler = nil }

        // Both actions register their work before the main actor can start either checkpoint.
        let done = ChapterEditorScreen.enqueueCommitAndSave(
            document.payload, kind: .edit, chapterID: document.chapterID, session: session, bridge: document.bridge
        )
        var pending: Task<Void, Never>?
        let flush = ChapterEditorScreen.flushPendingLocalSave(
            pending: &pending, payload: document.payload, chapterID: document.chapterID,
            session: session, bridge: document.bridge, beginBackgroundSave: { {} }
        )
        let flushed = try #require(flush)
        let committed = await done.value
        #expect(committed.saved)
        #expect(committed.html == latest)
        #expect(await flushed.value)
        #expect(try await document.savedBody() == latest)
        #expect(try recovery.copies(for: key).first?.entry.text == latest)
    }

    @Test(.timeLimit(.minutes(1)))
    func doneSnapshotInFlightCannotOverwriteTheLaterLockCheckpoint() async throws {
        let document = try await LocalDocument.make()
        defer { document.remove() }
        let transport = FakeRichTransport()
        let session = DraftSession(
            initialText: document.payload.bodyHTML, fieldVariant: .content,
            source: FakeSourceEditor(text: document.payload.bodyHTML), clock: TestWritingClock(), richTransport: transport
        )
        try #require(await session.switchToRich() == .switched)
        defer { session.teardown() }
        let (started, markStarted) = AsyncStream<Void>.makeStream()
        let (release, releaseSnapshot) = AsyncStream<Void>.makeStream()
        defer { releaseSnapshot.finish() }
        let older = "<p>Earlier Done snapshot</p>"
        let latest = "<p>Final edit as the app locks</p>"
        var snapshots = 0
        transport.snapshotHandler = { _ in
            snapshots += 1
            if snapshots == 1 {
                markStarted.yield(())
                for await _ in release {}
                return RichEditorSnapshotResult(revision: 1, html: older, caretOffset: nil, words: 3)
            }
            return RichEditorSnapshotResult(revision: 2, html: latest, caretOffset: nil, words: 6)
        }
        let done = ChapterEditorScreen.enqueueCommitAndSave(
            document.payload, kind: .edit, chapterID: document.chapterID, session: session, bridge: document.bridge
        )
        var iterator = started.makeAsyncIterator()
        let snapshotStarted: Void? = await iterator.next()
        try #require(snapshotStarted != nil)
        // Done must hold the first queue slot even while its body is unavailable.
        try #require(document.bridge.pendingSave != nil)
        transport.emit(.edited(revision: 2))
        var pending: Task<Void, Never>?
        let flush = ChapterEditorScreen.flushPendingLocalSave(
            pending: &pending, payload: document.payload, chapterID: document.chapterID,
            session: session, bridge: document.bridge, beginBackgroundSave: { {} }
        )
        let flushed = try #require(flush)

        releaseSnapshot.finish()
        #expect(await done.value.saved)
        #expect(await flushed.value)
        #expect(snapshots == 2)
        #expect(try await document.savedBody() == latest)
    }

    private struct LocalDocument {
        let bridge: ChapterEditorDocumentBridge
        let workID: UUID
        let chapterID: UUID
        let payload: ChapterEditorChapterPayload

        static func make() async throws -> LocalDocument {
            let root = URL.temporaryDirectory.appendingPathComponent("chapter-save-\(UUID().uuidString)")
            let store = WritingDocumentStore(root: root, deviceID: "test")
            let bridge = ChapterEditorDocumentBridge(store: store)
            let payload = ChapterEditorChapterPayload(
                workTitle: "Manuscript", chapterTitle: "Chapter", summary: "", notesBefore: "", notesAfter: "",
                bodyHTML: "start", ao3ChapterID: nil, status: .local
            )
            let snapshot = try #require(await bridge.open(
                target: .local(workID: nil, chapterID: nil), initialPayload: payload
            ))
            return LocalDocument(
                bridge: bridge, workID: snapshot.work.id, chapterID: snapshot.activeChapter.id, payload: payload
            )
        }

        func savedBody() async throws -> String {
            try await bridge.store.loadChapter(workID: workID, chapterID: chapterID).bodyHTML
        }

        func remove() {
            try? FileManager.default.removeItem(at: bridge.store.root)
        }
    }
}
