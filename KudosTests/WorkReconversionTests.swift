import Foundation
import SwiftData
import Testing
@testable import Kudos

/// Tests converter versioning and rebuilding a work from its archived original.
@MainActor
struct WorkReconversionTests {
    private func makeContext() throws -> ModelContext {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self,
            SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self, ReadingAnnotation.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        return ModelContext(try ModelContainer(for: schema, configurations: [configuration]))
    }

    private func write(_ contents: String, _ ext: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("reconv-\(UUID().uuidString)")
            .appendingPathExtension(ext)
        try Data(contents.utf8).write(to: url)
        return url
    }

    private func cleanUp(_ work: SavedWork) {
        try? FileManager.default.removeItem(at: work.fileURL)
        if let original = Storage.existingOriginalDocumentURL(for: work.id) {
            try? FileManager.default.removeItem(at: original)
        }
        WorkConversionRecord.delete(for: work.id)
    }

    // MARK: - The record

    @Test func eachAppJudgesOnlyItsOwnConversionRecords() throws {
        // T-421: Android numbers its converter on its own scale and writes "android".
        var android = WorkConversionRecord(converterVersion: 1, format: "pdf", originalFileName: "a.pdf")
        android.converterPlatform = "android"
        #expect(android.isStale == false)
        let olderOwn = WorkConversionRecord(converterVersion: 1, format: "pdf", originalFileName: "a.pdf")
        #expect(olderOwn.isStale)
        let decoded = try JSONDecoder().decode(WorkConversionRecord.self, from: Data(
            #"{"converterVersion":1,"format":"pdf","originalFileName":"a.pdf","convertedAt":0,"converterPlatform":"android"}"#.utf8))
        #expect(decoded.converterPlatform == "android" && decoded.isStale == false)
        let encoded = String(decoding: try JSONEncoder().encode(olderOwn), as: UTF8.self)
        #expect(!encoded.contains("converterPlatform"))
    }

    @Test func aConvertedImportRecordsTheConverterVersion() async throws {
        let context = try makeContext()
        let source = try write("Chapter 1: Start\n\nSome prose to convert.", "txt")
        defer { try? FileManager.default.removeItem(at: source) }

        let result = try await UserDocumentImport.perform(source, into: context)
        let work = result.outcome.work
        defer { cleanUp(work) }

        let record = try #require(WorkConversionRecord.read(for: work.id))
        #expect(record.converterVersion == ImportedDocumentConverter.converterVersion)
        #expect(record.format == ImportedFileFormat.plainText.rawValue)
        #expect(record.originalFileName == source.lastPathComponent)
        #expect(!record.isStale)
    }

    @Test func theRecordSidecarIsNotMistakenForTheOriginalFile() async throws {
        // Both are named after the work id and live in the same directory. Returning the
        // JSON here would make re-conversion try to convert its own bookkeeping.
        let context = try makeContext()
        let source = try write("Prose for the original file.", "txt")
        defer { try? FileManager.default.removeItem(at: source) }

        let work = try await UserDocumentImport.perform(source, into: context).outcome.work
        defer { cleanUp(work) }

        let original = try #require(Storage.existingOriginalDocumentURL(for: work.id))
        #expect(original.pathExtension == "txt")
        #expect(!original.lastPathComponent.hasSuffix(".conversion.json"))
    }

    // MARK: - Staleness

    @Test func aScanConvertedBeforeSceneBreaksSurvivedOCRIsStale() {
        // Version 11 lost scene breaks in scanned PDFs, so its works must be offered a rebuild.
        let record = WorkConversionRecord(converterVersion: 11, format: "pdf", originalFileName: "scan.pdf")
        #expect(record.isStale)
    }

    @Test func anOlderVersionIsReportedAsStaleAndOffersARebuild() async throws {
        let context = try makeContext()
        let source = try write("Chapter 1: One\n\nFirst.\n\nChapter 2: Two\n\nSecond.", "txt")
        defer { try? FileManager.default.removeItem(at: source) }

        let work = try await UserDocumentImport.perform(source, into: context).outcome.work
        defer { cleanUp(work) }

        // Pretend it was imported by an earlier converter.
        WorkConversionRecord(
            converterVersion: ImportedDocumentConverter.converterVersion - 1,
            format: ImportedFileFormat.plainText.rawValue,
            originalFileName: source.lastPathComponent
        ).write(for: work.id)

        let candidate = try #require(WorkReconversion.candidate(for: work))
        #expect(candidate.isStale)
        #expect(WorkReconversion.staleWorks(in: context).count == 1)
    }

    @Test func aWorkImportedBeforeVersioningExistedIsOfferedARebuild() async throws {
        // The case that made this feature invisible when it shipped: everything already
        // in the Library has an archived original but no record, and those are exactly
        // the works an improved converter should be re-run over.
        let context = try makeContext()
        let source = try write("Chapter 1: One\n\nProse.", "txt")
        defer { try? FileManager.default.removeItem(at: source) }

        let work = try await UserDocumentImport.perform(source, into: context).outcome.work
        defer { cleanUp(work) }

        // Simulate a pre-versioning import: original kept, no record written.
        WorkConversionRecord.delete(for: work.id)
        #expect(WorkConversionRecord.read(for: work.id) == nil)

        let candidate = try #require(WorkReconversion.candidate(for: work))
        #expect(candidate.record.converterVersion == 0)
        #expect(candidate.isStale)
        #expect(WorkReconversion.staleWorks(in: context).count == 1)

        // And rebuilding it writes the record, so it stops asking.
        try await WorkReconversion.reconvert(work, in: context)
        #expect(WorkConversionRecord.read(for: work.id)?.isStale == false)
    }

    @Test func aWorkAtTheCurrentVersionIsNotStale() async throws {
        let context = try makeContext()
        let source = try write("Just prose.", "txt")
        defer { try? FileManager.default.removeItem(at: source) }

        let work = try await UserDocumentImport.perform(source, into: context).outcome.work
        defer { cleanUp(work) }

        #expect(WorkReconversion.candidate(for: work)?.isStale == false)
        #expect(WorkReconversion.staleWorks(in: context).isEmpty)
    }

    @Test func aPlainEPUBImportOffersNoRebuild() async throws {
        // Nothing was converted, so there is no original archived and nothing to redo.
        let context = try makeContext()
        let epub = try EPUBBuilder.archive(
            metadata: .init(title: "Already An EPUB"),
            chapters: [.init(title: "One", bodyXHTML: "<p>Text.</p>")]
        )
        let source = FileManager.default.temporaryDirectory
            .appendingPathComponent("plain-\(UUID().uuidString).epub")
        try epub.write(to: source)
        defer { try? FileManager.default.removeItem(at: source) }

        let work = try await UserDocumentImport.perform(source, into: context).outcome.work
        defer { cleanUp(work) }

        #expect(WorkConversionRecord.read(for: work.id) == nil)
        #expect(WorkReconversion.candidate(for: work) == nil)
    }

    // MARK: - Rebuilding

    @Test func rebuildingReplacesTheEPUBAndKeepsTheWorksIdentity() async throws {
        let context = try makeContext()
        let source = try write("Chapter 1: One\n\nFirst chapter.\n\nChapter 2: Two\n\nSecond chapter.", "txt")
        defer { try? FileManager.default.removeItem(at: source) }

        let work = try await UserDocumentImport.perform(source, into: context).outcome.work
        defer { cleanUp(work) }

        // Things that must survive a rebuild: the record, and the reading position.
        let id = work.id
        work.isFavorite = true
        work.readiumLocator = "{\"href\":\"chapter-2.xhtml\"}"
        let originalDate = Date(timeIntervalSince1970: 1_000)
        WorkConversionRecord(
            converterVersion: 1,
            format: ImportedFileFormat.plainText.rawValue,
            originalFileName: source.lastPathComponent,
            convertedAt: originalDate
        ).write(for: work.id)

        try await WorkReconversion.reconvert(work, in: context)

        #expect(work.id == id, "a rebuild must not create a new work")
        #expect(work.isFavorite, "library state must survive")
        #expect(work.readiumLocator == "{\"href\":\"chapter-2.xhtml\"}", "progress must survive")
        #expect(work.hasEPUB)
        #expect(try EPUBDocument.inspectPackage(ofEPUBAt: work.fileURL).readableItemCount == 2)
        // And the record now says it is current, so it stops offering a rebuild.
        #expect(WorkConversionRecord.read(for: work.id)?.isStale == false)
        #expect(WorkConversionRecord.read(for: work.id)?.convertedAt == originalDate)
        #expect(WorkReconversion.staleWorks(in: context).isEmpty)
    }

    @Test func rebuildingWithoutAnOriginalFailsWithAnActionableMessage() async throws {
        let context = try makeContext()
        let work = SavedWork(title: "No Original", author: "A")
        context.insert(work)

        await #expect(throws: WorkReconversion.ReconversionError.noOriginalAvailable) {
            try await WorkReconversion.reconvert(work, in: context)
        }
        let message = WorkReconversion.ReconversionError.noOriginalAvailable.errorDescription ?? ""
        #expect(message.lowercased().contains("import the file again"))
    }

    @Test func aCancelledRebuildDoesNotReplaceTheInstalledCopy() async throws {
        let context = try makeContext()
        let source = try write("Original content.", "txt")
        defer { try? FileManager.default.removeItem(at: source) }
        let work = try await UserDocumentImport.perform(source, into: context).outcome.work
        defer { cleanUp(work) }

        let previousBytes = Data("Installed copy".utf8)
        try previousBytes.write(to: work.fileURL, options: .atomic)
        let previousRecord = WorkConversionRecord.read(for: work.id)

        let rebuild = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await WorkReconversion.reconvert(work, in: context)
        }
        await #expect(throws: CancellationError.self) { try await rebuild.value }
        #expect(try Data(contentsOf: work.fileURL) == previousBytes)
        #expect(WorkConversionRecord.read(for: work.id) == previousRecord)

        // Cancel that lands after detached conversion has started must also stop
        // before replacing the installed EPUB or writing the conversion record.
        let (started, markStarted) = AsyncStream<Void>.makeStream()
        let release = DispatchSemaphore(value: 0)
        let inFlightRebuild = Task {
            try await WorkReconversion.reconvert(work, in: context) { url in
                markStarted.yield()
                markStarted.finish()
                _ = release.wait(timeout: .now() + 5)
                return try ImportedDocumentConverter.convert(fileAt: url)
            }
        }
        for await _ in started {}
        inFlightRebuild.cancel()
        release.signal()
        await #expect(throws: CancellationError.self) { try await inFlightRebuild.value }
        #expect(try Data(contentsOf: work.fileURL) == previousBytes)
        #expect(WorkConversionRecord.read(for: work.id) == previousRecord)
    }

    @Test func deletionDuringMetadataInspectionDoesNotRecreateTheConversionRecord() async throws {
        let context = try makeContext()
        let source = try write("Content to rebuild.", "txt")
        defer { try? FileManager.default.removeItem(at: source) }
        let work = try await UserDocumentImport.perform(source, into: context).outcome.work
        let id = work.id

        await #expect(throws: CancellationError.self) {
            try await WorkReconversion.reconvert(work, in: context, applyMetadata: { work, context in
                // The replacement is already installed. Simulate deletion while its metadata is being read.
                #expect(WorkConversionRecord.read(for: id) != nil)
                WorkLifecycle.hardDelete(work, in: context)
            })
        }
        #expect(WorkConversionRecord.read(for: id) == nil)
        #expect(Storage.existingOriginalDocumentURL(for: id) == nil)
    }

    @Test func permanentDeletionRemovesTheConversionRecordToo() async throws {
        let context = try makeContext()
        let source = try write("Prose.", "txt")
        defer { try? FileManager.default.removeItem(at: source) }

        let work = try await UserDocumentImport.perform(source, into: context).outcome.work
        let id = work.id
        #expect(WorkConversionRecord.read(for: id) != nil)

        WorkLifecycle.hardDelete(work, in: context)
        #expect(WorkConversionRecord.read(for: id) == nil)
        #expect(Storage.existingOriginalDocumentURL(for: id) == nil)
    }
}
