import Foundation
import SwiftData
import Testing
@testable import Kudos

/// The one-time fix for works imported before imports counted story chapters only:
/// a count the old import took from the spine ("3/3" for a Preface and two chapters)
/// becomes the story chapter count ("2/2"). Titles are invented.
extension PersistenceGateSuites {
// The pass takes the process-wide persistence gate, so it runs under the umbrella
// that serializes every suite that does.
@MainActor
@Suite(.serialized)
struct ImportedChapterCountCorrectionTests {
    // MARK: The decision

    @Test func aSpineCountWithFewerStoryChaptersIsCorrected() {
        #expect(ImportedChapterCountCorrection.correctedChapters(current: "3/3", spineCount: 3, storyCount: 2) == "2/2")
        #expect(ImportedChapterCountCorrection.correctedChapters(current: " 12 / 12 ", spineCount: 12, storyCount: 11)
            == "11/11")
    }

    @Test func anyOtherCountIsLeftAlone() {
        let cases: [(String, Int, Int?)] = [
            ("3/3", 4, 2),   // not the spine's length: came from somewhere else
            ("2/3", 3, 2),   // a work in progress, not written by an import
            ("3/3", 3, 3),   // already right
            ("3/3", 3, 4),   // more story chapters than counted: not this bug
            ("3/3", 3, nil), // couldn't measure
            ("3/3", 3, 0),
            ("3/3", 3, 1),   // one titled chapter against a longer spine: a failed split
            ("5/5", 5, 1),
            ("1/1", 1, 1),
            ("", 3, 2),
            ("3/?", 3, 2)
        ]
        for (current, spine, story) in cases {
            #expect(
                ImportedChapterCountCorrection.correctedChapters(current: current, spineCount: spine, storyCount: story)
                    == nil,
                "\(current) spine \(spine) story \(String(describing: story))"
            )
        }
    }

    // MARK: The pass

    private func container() throws -> ModelContainer {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self,
            SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self, ReadingAnnotation.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        return try ModelContainer(for: schema, configurations: [configuration])
    }

    private func epub(withPreface: Bool) throws -> Data {
        let words = { (count: Int) in "<p>\(String(repeating: "word ", count: count))</p>" }
        var chapters: [EPUBBuilder.Chapter] = []
        if withPreface { chapters.append(.init(title: "Preface", bodyXHTML: words(20))) }
        chapters.append(.init(title: "Chapter 1", bodyXHTML: words(300)))
        chapters.append(.init(title: "Chapter 2", bodyXHTML: words(900)))
        return try EPUBBuilder.archive(metadata: .init(title: "Invented Old Import"), chapters: chapters)
    }

    private func savedWork(
        in context: ModelContext, chapters: String, preface: Bool, sourceURL: String = ""
    ) throws -> SavedWork {
        let work = SavedWork(title: "Invented Old Import", author: "Invented Author", sourceURL: sourceURL)
        work.hasEPUB = true
        work.chapters = chapters
        try FileManager.default.createDirectory(
            at: work.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try epub(withPreface: preface).write(to: work.fileURL)
        context.insert(work)
        return work
    }

    @Test func correctsOldImportsAndLeavesTheRest() async throws {
        let container = try container()
        let context = ModelContext(container)
        let oldImport = try savedWork(in: context, chapters: "3/3", preface: true)
        let noPreface = try savedWork(in: context, chapters: "2/2", preface: false)
        let fromAO3 = try savedWork(
            in: context, chapters: "3/3", preface: true, sourceURL: "https://archiveofourown.org/works/900000123"
        )
        let before = Date(timeIntervalSince1970: 1_700_000_000)
        oldImport.lastModifiedAt = before
        noPreface.lastModifiedAt = before
        try context.save()
        defer {
            for work in [oldImport, noPreface, fromAO3] { try? FileManager.default.removeItem(at: work.fileURL) }
        }
        let suite = "ImportedChapterCountCorrectionTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        try await ImportedChapterCountCorrection(modelContainer: container).run(defaults: defaults)

        let works = try ModelContext(container).fetch(FetchDescriptor<SavedWork>())
        let byID = Dictionary(uniqueKeysWithValues: works.map { ($0.id, $0) })
        #expect(byID[oldImport.id]?.chapters == "2/2")
        #expect(byID[noPreface.id]?.chapters == "2/2")
        #expect(byID[fromAO3.id]?.chapters == "3/3")
        // The clock moves just past the old stamp, so Folder Sync carries the corrected
        // count rather than the folder's equally dated old one; an untouched work keeps its.
        let stepped = before.addingTimeInterval(ImportedChapterCountCorrection.clockStep)
        #expect(byID[oldImport.id]?.lastModifiedAt == stepped)
        #expect(byID[noPreface.id]?.lastModifiedAt == before)
        // And the next Folder Sync upload is requested, so other devices get it.
        #expect(FolderSyncService.snapshot(defaults: defaults).isDirty)
    }

    /// A sync that brings the old count back, or a work restored later, is corrected
    /// on the next launch; a work whose file hasn't arrived yet waits for it.
    @Test func laterArrivalsAndRevertedCountsAreCorrectedNextLaunch() async throws {
        let container = try container()
        let context = ModelContext(container)
        let synced = try savedWork(in: context, chapters: "3/3", preface: true)
        let pending = try savedWork(in: context, chapters: "3/3", preface: true)
        let pendingFile = try Data(contentsOf: pending.fileURL)
        try FileManager.default.removeItem(at: pending.fileURL)
        try context.save()
        defer {
            for work in [synced, pending] { try? FileManager.default.removeItem(at: work.fileURL) }
        }
        let suite = "ImportedChapterCountCorrectionTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        try await ImportedChapterCountCorrection(modelContainer: container).run(defaults: defaults)
        var works = try ModelContext(container).fetch(FetchDescriptor<SavedWork>())
        #expect(works.first { $0.id == synced.id }?.chapters == "2/2")
        #expect(works.first { $0.id == pending.id }?.chapters == "3/3")

        // Sync puts the old count back on one work; the other's file arrives.
        let edit = ModelContext(container)
        try edit.fetch(FetchDescriptor<SavedWork>()).first { $0.id == synced.id }?.chapters = "3/3"
        try edit.save()
        try pendingFile.write(to: pending.fileURL)

        try await ImportedChapterCountCorrection(modelContainer: container).run(defaults: defaults)
        works = try ModelContext(container).fetch(FetchDescriptor<SavedWork>())
        #expect(works.first { $0.id == synced.id }?.chapters == "2/2")
        #expect(works.first { $0.id == pending.id }?.chapters == "2/2")
    }

    /// Nav titles one chapter and leaves the other spine items untitled. That measures
    /// as one story chapter; the old spine count stays, and the work is not recorded
    /// as checked.
    @Test func oneTitledChapterIsNotRewrittenOrRecorded() async throws {
        let container = try container()
        let context = ModelContext(container)
        let work = SavedWork(title: "Invented One Title", author: "Invented Author", sourceURL: "")
        work.hasEPUB = true
        work.chapters = "5/5"
        try FileManager.default.createDirectory(
            at: work.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try oneTitledChapterEPUB(spineCount: 5).write(to: work.fileURL)
        context.insert(work)
        try context.save()
        defer { try? FileManager.default.removeItem(at: work.fileURL) }
        let suite = "ImportedChapterCountCorrectionTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        try await ImportedChapterCountCorrection(modelContainer: container).run(defaults: defaults)

        let saved = try ModelContext(container).fetch(FetchDescriptor<SavedWork>())
        #expect(saved.first { $0.id == work.id }?.chapters == "5/5")
        let checked = defaults.dictionary(forKey: ImportedChapterCountCorrection.checkedKey)
        #expect(checked?[work.id.uuidString] == nil)
    }

    /// Five spine items, and a nav document that names only the first.
    private func oneTitledChapterEPUB(spineCount: Int) throws -> Data {
        let names = (1...spineCount).map { "chapter-\($0).xhtml" }
        let manifest = names.enumerated().map { index, name in
            "    <item id=\"chapter-\(index + 1)\" href=\"\(name)\" media-type=\"application/xhtml+xml\"/>"
        }.joined(separator: "\n")
        let spine = names.indices.map { "    <itemref idref=\"chapter-\($0 + 1)\"/>" }.joined(separator: "\n")
        let opf = """
        <?xml version="1.0" encoding="UTF-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="bookid">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:identifier id="bookid">invented-one-title</dc:identifier>
            <dc:title>Invented One Title</dc:title>
            <dc:language>en</dc:language>
            <meta property="dcterms:modified">2020-01-01T00:00:00Z</meta>
          </metadata>
          <manifest>
            <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
        \(manifest)
          </manifest>
          <spine>
        \(spine)
          </spine>
        </package>
        """
        let nav = """
        <?xml version="1.0" encoding="UTF-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" xml:lang="en">
          <head><title>Contents</title></head>
          <body>
            <nav epub:type="toc" id="toc">
              <ol>
                <li><a href="chapter-1.xhtml">Chapter 1</a></li>
              </ol>
            </nav>
          </body>
        </html>
        """
        let containerXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles>
            <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
          </rootfiles>
        </container>
        """
        func chapter(_ title: String) -> Data {
            Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <html xmlns="http://www.w3.org/1999/xhtml" xml:lang="en">
              <head><title>\(title)</title></head>
              <body><h1>\(title)</h1><p>\(String(repeating: "word ", count: 40))</p></body>
            </html>
            """.utf8)
        }
        var entries: [(name: String, data: Data)] = [
            ("mimetype", Data("application/epub+zip".utf8)),
            ("META-INF/container.xml", Data(containerXML.utf8)),
            ("OEBPS/content.opf", Data(opf.utf8)),
            ("OEBPS/nav.xhtml", Data(nav.utf8))
        ]
        for (index, name) in names.enumerated() {
            let title = index == 0 ? "Chapter 1" : "Untitled \(index + 1)"
            entries.append(("OEBPS/\(name)", chapter(title)))
        }
        return try MiniZip.archiveData(entries)
    }
}
}
