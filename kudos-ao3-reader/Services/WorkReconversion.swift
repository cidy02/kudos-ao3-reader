import Foundation
import OSLog
import SwiftData

/// Rebuilds a converted work from the original file it was imported from.
///
/// Exists because the converter keeps improving. Every fix in this series — paragraphs
/// rebuilt from geometry, a title no longer duplicated, front matter no longer dropped
/// — left previously-imported works stale, and before this the only remedy was to
/// delete the work and import the file again, losing its reading progress, tags,
/// collections and queue memberships along with it.
///
/// The archived original plus a recorded converter version make that unnecessary: the
/// EPUB is regenerated in place and everything *about* the work is untouched.
@MainActor
enum WorkReconversion {
    /// A work that can be rebuilt, and whether doing so would change anything.
    struct Candidate {
        let work: SavedWork
        let record: WorkConversionRecord
        let originalURL: URL

        var isStale: Bool { record.isStale }
    }

    /// Nil when the work has no archived original — the file is what makes a rebuild
    /// possible, so without it there is nothing honest to offer.
    ///
    /// A work whose original exists but has **no record** is treated as version 0, i.e.
    /// stale. That is not an edge case: every work imported before conversion
    /// versioning existed is in exactly that state, and those are the works most in need
    /// of a rebuild. Requiring a record first made the feature invisible to all of them.
    static func candidate(for work: SavedWork) -> Candidate? {
        guard let original = Storage.existingOriginalDocumentURL(for: work.id),
              FileManager.default.fileExists(atPath: original.path)
        else { return nil }
        let record = WorkConversionRecord.read(for: work.id)
            ?? WorkConversionRecord(
                converterVersion: 0,
                format: ImportedFileFormat.detect(at: original).rawValue,
                originalFileName: original.lastPathComponent,
                convertedAt: work.dateAdded
            )
        return Candidate(work: work, record: record, originalURL: original)
    }

    /// Early conversions may have neither the original nor a conversion record.
    /// Their EPUB still has the package layout and manifest IDs that Kudos's
    /// converter wrote. The arrival source alone also describes ordinary EPUBs.
    nonisolated static func hasConvertedPackage(at url: URL) -> Bool {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              let zip = try? MiniZip(data: data),
              let container = zip.data(named: "META-INF/container.xml"),
              EPUBDocument.rootfilePath(from: container) == "OEBPS/content.opf",
              zip.uncompressedSize(named: "OEBPS/nav.xhtml") != nil,
              zip.uncompressedSize(named: "OEBPS/chapter-1.xhtml") != nil,
              let package = zip.data(named: "OEBPS/content.opf"),
              let xml = String(data: package, encoding: .utf8)
        else { return false }
        return xml.contains("unique-identifier=\"bookid\"")
            && xml.contains("<item id=\"nav\" href=\"nav.xhtml\"")
            && xml.contains("<item id=\"chapter-1\" href=\"chapter-1.xhtml\"")
    }

    /// Every work in the library whose EPUB an improved converter would now produce
    /// differently.
    static func staleWorks(in context: ModelContext) -> [Candidate] {
        let works = (try? context.fetch(FetchDescriptor<SavedWork>())) ?? []
        return works.compactMap(candidate).filter(\.isStale)
    }

    enum ReconversionError: LocalizedError {
        case noOriginalAvailable

        var errorDescription: String? {
            switch self {
            case .noOriginalAvailable:
                "The original file this work was converted from is no longer stored, so it "
                    + "can't be rebuilt. Import the file again instead."
            }
        }
    }

    /// Re-runs conversion and swaps in the new EPUB.
    ///
    /// Reading progress is deliberately **kept**. A Readium locator can drift when the
    /// underlying document changes — that is the same risk the reader already carries
    /// when an author edits a posted chapter — and keeping an approximate position is
    /// plainly better than resetting a long work to page one. Chapter *count* changes
    /// (a recovered Preface, say) shift positions by a chapter at most.
    @discardableResult
    static func reconvert(
        _ work: SavedWork,
        in context: ModelContext,
        applyMetadata: (@MainActor (SavedWork, ModelContext) async -> Void)? = nil,
        convert: (@Sendable (URL) throws -> ImportedDocumentConverter.Outcome)? = nil
    ) async throws -> WorkConversionRecord {
        try requireLiveWork(work, in: context)
        guard let candidate = candidate(for: work) else { throw ReconversionError.noOriginalAvailable }
        let url = candidate.originalURL

        // Conversion unzips and re-serializes a whole work, so it stays off the main
        // actor exactly as it does during import.
        let converter = convert ?? { try ImportedDocumentConverter.convert(fileAt: $0) }
        let outcome = try await Task.detached(priority: .userInitiated) {
            try converter(url)
        }.value
        // Detached conversion can finish after Close or after deletion. From
        // here through replacement and save, the main actor does not yield.
        try requireLiveWork(work, in: context)

        let epub: Data
        switch outcome {
        case .alreadyEPUB:
            // The original was an EPUB, so there is nothing for a new converter to do
            // differently. Record the version and stop rather than rewriting the file.
            let updated = updatedRecord(for: candidate)
            updated.write(for: work.id)
            return updated
        case let .converted(data, _):
            epub = data
        }

        let staged = Storage.tempDownloadURL(suggestedName: "\(UUID().uuidString).epub")
        try epub.write(to: staged, options: .atomic)
        defer { try? FileManager.default.removeItem(at: staged) }

        // Same atomic replace the importer uses, so a failure here leaves the previous
        // EPUB intact rather than destroying the only readable copy.
        try requireLiveWork(work, in: context)
        try ReadingQueueService.replaceEPUB(for: work, with: staged)
        work.hasEPUB = true
        work.markModified()
        WorkSearchIndex.reindex(work)
        context.saveBestEffort(reason: "Saving the re-converted work failed")

        // The rebuilt EPUB usually knows *more* than the old one — a recovered source
        // URL, a rating, a word count, real fandoms — so its metadata is applied too.
        // Without this a rebuild swapped the text and left every field as it was, and
        // the work still claimed its origin was unknown.
        if let applyMetadata {
            await applyMetadata(work, context)
        } else {
            await applyStoredEPUBMetadata(to: work, in: context)
        }
        // Replacement has committed. Finish its bookkeeping if the work still
        // exists, even if the reader closed during inspection.
        try requireLiveWork(work, in: context, checkCancellation: false)

        let updated = updatedRecord(for: candidate)
        updated.write(for: work.id)
        Log.library.info(
            "Rebuilt “\(work.title)” with converter v\(ImportedDocumentConverter.converterVersion)"
        )
        return updated
    }

    private static func requireLiveWork(
        _ work: SavedWork, in context: ModelContext, checkCancellation: Bool = true
    ) throws {
        if checkCancellation { try Task.checkCancellation() }
        guard work.modelContext === context,
              !work.isPendingDeletion,
              !context.deletedModelsArray.contains(where: { $0 === work })
        else { throw CancellationError() }
    }

    private static func updatedRecord(for candidate: Candidate) -> WorkConversionRecord {
        WorkConversionRecord(
            format: candidate.record.format,
            originalFileName: candidate.record.originalFileName,
            convertedAt: candidate.record.convertedAt
        )
    }
}
