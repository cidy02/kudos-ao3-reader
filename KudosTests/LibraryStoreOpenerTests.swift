import CoreData
import CryptoKit
import Foundation
import SQLite3
import SwiftData
import SwiftUI
import Testing
@testable import Kudos

/// A row that is not in `LibraryStoreOpener.schema`. A store that contains it
/// is the stand-in for a library a newer Kudos wrote. Release A has no new fields.
@Model
final class LibraryStoreFutureEntity {
    var marker: String = ""

    init(marker: String) {
        self.marker = marker
    }
}

/// Calls `MyApp.openLaunchStore`, which `MyApp.libraryLaunch` calls
/// (`MyApp.swift`). Restoring `fatalError` in that function traps these tests.
/// They are not run by `build-check.sh`.
@MainActor
@Suite(.serialized)
struct LibraryStoreOpenerTests {
    /// Nothing says a newer Kudos made it, so this is not the newer-version screen.
    @Test func unloadableDirectoryIsNotOpenedAndKeepsBytes() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data("do not touch".utf8).write(to: directory.appendingPathComponent("marker.txt"))
        let before = try digest(directory)
        let outcome = MyApp.openLaunchStore(storeURL: directory)
        let after = try digest(directory)
        #expect(before == after)
        switch outcome {
        case .notOpened:
            break
        case .opened, .newerVersion:
            Issue.record("opened a directory, or called it newer")
        case .outOfSpace:
            Issue.record("refused for want of space")
        }
    }

    @Test func newerSchemaStoreReturnsNewerVersionAndKeepsBytes() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        try writeFutureStore(at: storeURL)
        let before = try digest(directory)
        let outcome = MyApp.openLaunchStore(storeURL: storeURL)
        let after = try digest(directory)
        #expect(before == after)
        switch outcome {
        case .newerVersion:
            break
        case .opened, .notOpened:
            Issue.record("opened a store written with a newer schema")
        case .outOfSpace:
            Issue.record("refused for want of space")
        }
    }

    /// Same models, so every entity hash matches. Only the version says newer.
    @Test func higherVersionOfTheSameModelsIsRefusedWithBytesUnchanged() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        try writeHigherVersionStore(at: storeURL)
        let model = try #require(NSManagedObjectModel.makeManagedObjectModel(for: LibraryStoreOpener.schema))
        let metadata = try NSPersistentStoreCoordinator.metadataForPersistentStore(
            ofType: NSSQLiteStoreType, at: storeURL
        )
        #expect(model.isConfiguration(withName: nil, compatibleWithStoreMetadata: metadata))
        try expectRefusedUnchanged(storeURL, in: directory)
    }

    private func writeHigherVersionStore(at url: URL) throws {
        let schema = Schema(LibraryStoreOpener.modelTypes, version: Schema.Version(2, 0, 0))
        let configuration = ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
        let context = try ModelContext(ModelContainer(for: schema, configurations: [configuration]))
        context.insert(SavedWork(title: "Kept", author: "A"))
        try context.save()
    }

    /// Release B adds defaulted attributes on existing entities and no new
    /// entity. This store is Release A's schema plus one such column on
    /// `SavedWork`. The pre-fix opener lightweight-migrates that column away.
    @Test func addedAttributeStoreReturnsNewerVersionAndKeepsTheColumn() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        try writeStoreWithExtraSavedWorkColumn(at: storeURL)
        try expectSavedWorkColumn(at: storeURL)
        try expectIncompatible(storeURL)
        let before = try digest(directory)
        let outcome = MyApp.openLaunchStore(storeURL: storeURL)
        let after = try digest(directory)
        #expect(before == after)
        #expect(try savedWorkHasColumn(named: addedSavedWorkColumn, at: storeURL))
        switch outcome {
        case .newerVersion:
            break
        case .opened, .notOpened:
            Issue.record("opened a store that has a column this schema lacks")
        case .outOfSpace:
            Issue.record("refused for want of space")
        }
    }

    /// The extra column is already checkpointed. One later commit stays in the
    /// WAL. `metadataForPersistentStore` on that live URL rewrites `-shm`
    /// before the refusal, read-only included. The directory hash covers it.
    @Test func uncheckpointedWalStoreReturnsNewerVersionAndKeepsBytes() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        try writeStoreWithExtraSavedWorkColumn(at: storeURL)
        try leaveUncheckpointedFrame(at: storeURL)
        let before = try digest(directory)
        let outcome = MyApp.openLaunchStore(storeURL: storeURL)
        let after = try digest(directory)
        #expect(before == after)
        #expect(try savedWorkHasColumn(named: addedSavedWorkColumn, at: storeURL))
        switch outcome {
        case .newerVersion:
            break
        case .opened, .notOpened:
            Issue.record("opened a newer store that still had a WAL frame")
        case .outOfSpace:
            Issue.record("refused for want of space")
        }
    }

    /// Same uncheckpointed frame on a store this schema can migrate. A refusal
    /// of every store that has a `-wal` would pass the test above and block
    /// the upgrade path.
    @Test func olderAttributeStoreWithUncheckpointedWalOpensAndKeepsRows() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        try writeOlderAttributeStore(at: storeURL)
        try leaveUncheckpointedFrame(at: storeURL)
        switch MyApp.openLaunchStore(storeURL: storeURL) {
        case .newerVersion, .notOpened:
            Issue.record("refused an older store because it had a WAL frame")
        case .outOfSpace:
            Issue.record("refused for want of space")
        case .opened(let container):
            let context = ModelContext(container)
            let titles = try context.fetch(FetchDescriptor<SavedWork>()).map(\.title)
            let sessions = try context.fetch(FetchDescriptor<ReadingSession>())
            #expect(titles == ["WALFRAME"])
            #expect(sessions.map(\.durationSeconds) == [600])
        }
    }

    @Test func normalStoreOpensAndReopens() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        try writeCurrentStore(at: storeURL)
        switch MyApp.openLaunchStore(storeURL: storeURL) {
        case .newerVersion, .notOpened:
            Issue.record("refused a store this schema just wrote")
        case .outOfSpace:
            Issue.record("refused for want of space")
        case .opened(let container):
            let titles = try ModelContext(container).fetch(FetchDescriptor<SavedWork>()).map(\.title)
            #expect(titles == ["Kept"])
        }
    }

    /// Reviewer's case: with the library closed no background task handler was registered,
    /// and iOS can launch the app for a request an earlier launch submitted. `MyApp`
    /// registers it once for every outcome. The handler asks for the library when it runs,
    /// so it finds one only while the launch is open, also after Try Again opened it.
    @Test func everyOutcomeRegistersTheBackgroundTask() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        try writeCurrentStore(at: storeURL)
        let opened = MyApp.openLaunchStore(storeURL: storeURL)
        _ = try #require(opened.container)
        let outcomes: [LibraryStoreOpenOutcome] = [opened, .newerVersion, .notOpened, .outOfSpace]
        for outcome in outcomes {
            var launch = outcome
            var calls = 0
            var library: (@MainActor () -> ModelContainer?)?
            MyApp.registerBackgroundTask(launch: { launch }) { found in
                calls += 1
                library = found
            }
            #expect(calls == 1)
            let found = try #require(library)
            #expect(found() === outcome.container)
            launch = opened
            #expect(found() === opened.container)
        }
        #expect(LibraryStoreOpenOutcome.newerVersion.container == nil)
        #expect(LibraryStoreOpenOutcome.notOpened.container == nil)
        #expect(LibraryStoreOpenOutcome.outOfSpace.container == nil)
    }

    @Test func olderAttributeStoreOpensAndKeepsRows() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        try writeOlderAttributeStore(at: storeURL)
        try expectIncompatible(storeURL)
        switch MyApp.openLaunchStore(storeURL: storeURL) {
        case .newerVersion, .notOpened:
            Issue.record("refused a store whose ReadingSession lacks a later attribute")
        case .outOfSpace:
            Issue.record("refused for want of space")
        case .opened(let container):
            let context = ModelContext(container)
            let titles = try context.fetch(FetchDescriptor<SavedWork>()).map(\.title)
            let sessions = try context.fetch(FetchDescriptor<ReadingSession>())
            #expect(titles == ["Kept"])
            #expect(sessions.map(\.durationSeconds) == [600])
        }
    }

    @Test func storeMissingAnEntityOpensAndKeepsTheWork() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        try writeStoreMissingSeries(at: storeURL)
        try expectIncompatible(storeURL)
        switch MyApp.openLaunchStore(storeURL: storeURL) {
        case .newerVersion, .notOpened:
            Issue.record("refused a store that only lacks an entity this schema adds")
        case .outOfSpace:
            Issue.record("refused for want of space")
        case .opened(let container):
            let titles = try ModelContext(container).fetch(FetchDescriptor<SavedWork>()).map(\.title)
            #expect(titles == ["Kept"])
        }
    }

    private func writeCurrentStore(at url: URL) throws {
        guard case .opened(let container) = MyApp.openLaunchStore(storeURL: url) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let context = ModelContext(container)
        context.insert(SavedWork(title: "Kept", author: "A"))
        try context.save()
    }

    private func writeFutureStore(at url: URL) throws {
        let schema = Schema(
            LibraryStoreOpener.modelTypes + [LibraryStoreFutureEntity.self],
            version: Schema.Version(2, 0, 0)
        )
        let configuration = ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)
        context.insert(SavedWork(title: "Kept", author: "A"))
        context.insert(LibraryStoreFutureEntity(marker: "newer"))
        try context.save()
    }

    /// Production `ReadingSession` with one later attribute removed. The entity
    /// name matches, so the version hashes do not.
    private func writeOlderAttributeStore(at url: URL, without missing: (any PersistentModel.Type)? = nil) throws {
        let types: [any PersistentModel.Type] = LibraryStoreOpener.modelTypes.filter { type in
            missing.map { ObjectIdentifier($0) != ObjectIdentifier(type) } ?? true
        }.map { type in
            if ObjectIdentifier(type) == ObjectIdentifier(ReadingSession.self) {
                return PreT625ReadingSessionSchema.ReadingSession.self
            }
            return type
        }
        try writeFixture(types: types, at: url) { context in
            context.insert(SavedWork(title: "Kept", author: "A"))
            let session = PreT625ReadingSessionSchema.ReadingSession()
            session.durationSeconds = 600
            context.insert(session)
        }
    }

    /// Every current entity except `SavedSeries`. Shared hashes match; the
    /// current schema only adds that entity.
    private func writeStoreMissingSeries(at url: URL) throws {
        let types = LibraryStoreOpener.modelTypes.filter {
            ObjectIdentifier($0) != ObjectIdentifier(SavedSeries.self)
        }
        try writeFixture(types: types, at: url) { context in
            context.insert(SavedWork(title: "Kept", author: "A"))
        }
    }

    private func writeFixture(
        types: [any PersistentModel.Type],
        at url: URL,
        insert: (ModelContext) -> Void
    ) throws {
        let schema = Schema(types)
        let configuration = ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)
        insert(context)
        try context.save()
    }

    /// `ZIMPORTRATINGUNVERIFIED`: the column Core Data writes for a defaulted
    /// Bool added to `SavedWork`. Release A has no such field.
    private let addedSavedWorkColumn = "ZIMPORTRATINGUNVERIFIED"

    /// Release A's managed-object model plus one defaulted Bool on `SavedWork`,
    /// written by Core Data. SwiftData's schema copy does not add the column:
    /// `ModelContainer` keeps the class's entity. A flipped hash makes
    /// `ModelContainer` throw, which the pre-fix opener already refuses.
    private func writeStoreWithExtraSavedWorkColumn(at url: URL) throws {
        guard let model = NSManagedObjectModel.makeManagedObjectModel(
            for: LibraryStoreOpener.schema
        )?.copy() as? NSManagedObjectModel else {
            throw StoreFixtureError("no managed object model")
        }
        guard let saved = model.entitiesByName["SavedWork"] else {
            throw StoreFixtureError("entities \(model.entitiesByName.keys.sorted())")
        }
        let attribute = NSAttributeDescription()
        attribute.name = "importRatingUnverified"
        attribute.attributeType = .booleanAttributeType
        attribute.isOptional = false
        attribute.defaultValue = false
        saved.properties.append(attribute)
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        try coordinator.addPersistentStore(
            ofType: NSSQLiteStoreType,
            configurationName: nil,
            at: url,
            options: nil
        )
        let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        let work = NSManagedObject(entity: saved, insertInto: context)
        work.setValue("Kept", forKey: "title")
        work.setValue("A", forKey: "author")
        try context.save()
    }

    private func expectSavedWorkColumn(at url: URL) throws {
        let db = try openSQLite(url)
        defer { sqlite3_close(db) }
        let table = try savedWorkTable(db)
        let columns = try columnNames(db, table: table)
        if !columns.contains(addedSavedWorkColumn) {
            throw StoreFixtureError("\(table) columns \(columns.sorted())")
        }
    }

    private func savedWorkHasColumn(named column: String, at url: URL) throws -> Bool {
        let db = try openSQLite(url)
        defer { sqlite3_close(db) }
        let table = try savedWorkTable(db)
        let columns = try columnNames(db, table: table)
        return columns.contains(column)
    }

    private func savedWorkTable(_ db: OpaquePointer) throws -> String {
        // `_` is a LIKE wildcard, so the Z_ tables are dropped in Swift.
        let tables = try sqliteTextColumn(
            db,
            "SELECT name FROM sqlite_master WHERE type = 'table' AND name LIKE 'Z%'"
        ).filter { $0.hasPrefix("Z") && !$0.hasPrefix("Z_") }
        for table in tables where sqliteIdentifier(table) {
            let columns = try columnNames(db, table: table)
            // SavedSeries also has ZTITLE and ZWORDCOUNT. ZAUTHOR is SavedWork.
            if columns.contains("ZAUTHOR"), columns.contains("ZREADIUMLOCATOR") {
                return table
            }
        }
        throw StoreFixtureError("no SavedWork table in \(tables)")
    }

    private func columnNames(_ db: OpaquePointer, table: String) throws -> [String] {
        guard sqliteIdentifier(table) else { throw CocoaError(.fileReadCorruptFile) }
        return try sqliteTextColumn(db, "PRAGMA table_info(\"\(table)\")", column: 1)
    }

    /// Commits one SavedWork title change, then puts the pre-close files back.
    /// Closing the connection checkpoints, so the uncheckpointed `-wal` is the
    /// copy taken while that connection was still open. With `checkpoint`, a passive
    /// checkpoint copies the change into the main file first, and the `-wal` keeps its
    /// frames and its size, as a killed app leaves it. `extra` runs after `sql`.
    private func leaveUncheckpointedFrame(
        at url: URL, sql: String = "UPDATE ZSAVEDWORK SET ZTITLE = 'WALFRAME';", checkpoint: Bool = false,
        extra: String = ""
    ) throws {
        var db: OpaquePointer?
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, let db else {
            let message = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "no handle"
            if db != nil { sqlite3_close(db) }
            throw StoreFixtureError("sqlite open \(url.lastPathComponent): \(message)")
        }
        var closed = false
        defer {
            if !closed { sqlite3_close(db) }
        }
        var errmsg: UnsafeMutablePointer<CChar>?
        defer { sqlite3_free(UnsafeMutableRawPointer(errmsg)) }
        func exec(_ sql: String) throws {
            guard sqlite3_exec(db, sql, nil, nil, &errmsg) == SQLITE_OK else {
                let text = errmsg.map { String(cString: $0) } ?? sql
                throw StoreFixtureError(text)
            }
        }
        try exec("PRAGMA wal_autocheckpoint=0;")
        try exec(sql)
        guard sqlite3_changes(db) > 0 else {
            throw StoreFixtureError("update matched no row")
        }
        try exec(extra)
        if checkpoint { try exec("PRAGMA wal_checkpoint(PASSIVE);") }
        let side = FileManager.default.temporaryDirectory
            .appendingPathComponent("kudos-wal-frame-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: side) }
        try copyFixtureStore(from: url, to: side)
        let copiedWal = URL(fileURLWithPath: side.appendingPathComponent(url.lastPathComponent).path + "-wal")
        let copied = try Data(contentsOf: copiedWal)
        guard copied.range(of: Data("WALFRAME".utf8)) != nil else {
            throw StoreFixtureError("wal has no uncheckpointed frame (\(copied.count) bytes)")
        }
        sqlite3_close(db)
        closed = true
        try restoreFixtureStore(at: url, from: side)
        let restored = try Data(contentsOf: URL(fileURLWithPath: url.path + "-wal"))
        guard restored.range(of: Data("WALFRAME".utf8)) != nil else {
            throw StoreFixtureError("restored wal lost the frame")
        }
    }

    private func copyFixtureStore(from source: URL, to directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent(source.lastPathComponent)
        try FileManager.default.copyItem(at: source, to: destination)
        for suffix in ["-wal", "-shm", "-journal"] {
            let side = URL(fileURLWithPath: source.path + suffix)
            guard FileManager.default.fileExists(atPath: side.path) else { continue }
            try FileManager.default.copyItem(at: side, to: URL(fileURLWithPath: destination.path + suffix))
        }
    }

    private func restoreFixtureStore(at url: URL, from directory: URL) throws {
        let source = directory.appendingPathComponent(url.lastPathComponent)
        let manager = FileManager.default
        for suffix in ["", "-wal", "-shm", "-journal"] {
            let live = URL(fileURLWithPath: url.path + suffix)
            if manager.fileExists(atPath: live.path) {
                try manager.removeItem(at: live)
            }
            let from = URL(fileURLWithPath: source.path + suffix)
            guard manager.fileExists(atPath: from.path) else { continue }
            try manager.copyItem(at: from, to: live)
        }
    }

    private func openSQLite(_ url: URL) throws -> OpaquePointer {
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE
        guard sqlite3_open_v2(url.path, &db, flags, nil) == SQLITE_OK, let db else {
            let message = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "no handle"
            if db != nil { sqlite3_close(db) }
            throw StoreFixtureError("sqlite open \(url.lastPathComponent): \(message)")
        }
        return db
    }

    private func sqliteTextColumn(
        _ db: OpaquePointer,
        _ sql: String,
        column: Int32 = 0
    ) throws -> [String] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw StoreFixtureError(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(statement) }
        var values: [String] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let bytes = sqlite3_column_text(statement, column) else { continue }
            let count = Int(sqlite3_column_bytes(statement, column))
            values.append(String(decoding: UnsafeBufferPointer(start: bytes, count: count), as: UTF8.self))
        }
        return values
    }

    private func sqliteIdentifier(_ name: String) -> Bool {
        !name.isEmpty && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }
    }

    private struct StoreFixtureError: LocalizedError {
        var message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    /// The fixture really is incompatible with this build's schema. A compatible
    /// file would open even if every older store were refused.
    private func expectIncompatible(_ url: URL) throws {
        let model = try #require(
            NSManagedObjectModel.makeManagedObjectModel(for: LibraryStoreOpener.schema)
        )
        let metadata = try NSPersistentStoreCoordinator.metadataForPersistentStore(
            ofType: NSSQLiteStoreType, at: url
        )
        #expect(!model.isConfiguration(withName: nil, compatibleWithStoreMetadata: metadata))
    }

    private func makeDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("kudos-store-opener-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func digest(_ directory: URL) throws -> String {
        let keys: Set<URLResourceKey> = [.isRegularFileKey]
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsPackageDescendants]
        ) else {
            throw CocoaError(.fileReadUnknown)
        }
        var files: [URL] = []
        for case let url as URL in enumerator {
            if try url.resourceValues(forKeys: keys).isRegularFile == true {
                files.append(url)
            }
        }
        files.sort { $0.path < $1.path }
        var hasher = SHA256()
        for url in files {
            hasher.update(data: Data(url.path.dropFirst(directory.path.count).utf8))
            hasher.update(data: Data([0]))
            hasher.update(data: try Data(contentsOf: url))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// Stores an older Kudos wrote with a column this schema lacks. The shapes are in
/// `RetiredStoreSchemas.swift`. Deleting a `retiredColumns` row in the opener fails
/// the test of the shape that had the column.
extension LibraryStoreOpenerTests {
    @Test func isDeletedStoreOpensAndKeepsTheLibrary() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        // The whole schema d808a5e38's parent passed to ModelContainer.
        try writeFixture(types: [
            IsDeletedStoreSchema.SavedWork.self, IsDeletedStoreSchema.Tag.self, Kudos.Bookmark.self,
            CustomFont.self, IsDeletedStoreSchema.WorkCollection.self, IsDeletedStoreSchema.ReadingQueue.self,
            IsDeletedStoreSchema.ReadingQueueMembership.self, LanguageEnumStoreSchema.SavedSearch.self,
            SyncTombstone.self
        ], at: storeURL) { context in
            let work = IsDeletedStoreSchema.SavedWork(title: "Kept", author: "A")
            work.wordCount = 1234
            let tag = IsDeletedStoreSchema.Tag(name: "T")
            let shelf = IsDeletedStoreSchema.WorkCollection(name: "Shelf")
            let queue = IsDeletedStoreSchema.ReadingQueue(name: "Queue")
            context.insert(work)
            context.insert(tag)
            context.insert(shelf)
            context.insert(queue)
            work.tags = [tag]
            work.collections = [shelf]
            context.insert(IsDeletedStoreSchema.ReadingQueueMembership(queue: queue, work: work, note: "N"))
        }
        for table in ["ZSAVEDWORK", "ZWORKCOLLECTION", "ZREADINGQUEUE", "ZREADINGQUEUEMEMBERSHIP"] {
            try expectColumn("ZISDELETED", type: "INTEGER", in: table, at: storeURL)
        }
        try expectIncompatible(storeURL)
        let context = try ModelContext(openedContainer(storeURL))
        let work = try #require(try context.fetch(FetchDescriptor<SavedWork>()).first)
        #expect(work.title == "Kept")
        #expect(work.wordCount == 1234)
        #expect(work.tags.map(\.name) == ["T"])
        #expect(work.collections.map(\.name) == ["Shelf"])
        #expect(work.queueMemberships.map(\.note) == ["N"])
        #expect(work.queueMemberships.first?.queue?.name == "Queue")
    }

    @Test func languageEnumStoreWithNoSavedSearchOpens() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        try writeFixture(types: [LanguageEnumStoreSchema.SavedSearch.self, Kudos.Bookmark.self], at: storeURL) {
            $0.insert(Kudos.Bookmark(title: "Kept", urlString: "u"))
        }
        try expectColumn("ZLANGUAGE", type: "VARCHAR", in: "ZSAVEDSEARCH", at: storeURL)
        try expectColumn("ZID", type: "BLOB", in: "ZSAVEDSEARCH", at: storeURL)
        try expectIncompatible(storeURL)
        let context = try ModelContext(openedContainer(storeURL))
        #expect(try context.fetch(FetchDescriptor<Kudos.Bookmark>()).map(\.title) == ["Kept"])
    }

    @Test func languageTitleOnlyStoreWithNoSavedSearchOpens() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        try writeFixture(types: [LanguageTitleOnlyStoreSchema.SavedSearch.self, Kudos.Bookmark.self], at: storeURL) {
            $0.insert(Kudos.Bookmark(title: "Kept", urlString: "u"))
        }
        try expectIncompatible(storeURL)
        let context = try ModelContext(openedContainer(storeURL))
        #expect(try context.fetch(FetchDescriptor<Kudos.Bookmark>()).map(\.title) == ["Kept"])
    }

    /// Before 5f0717763 `filters` had no `title`, and Core Data cannot fill that mandatory
    /// column for a row that exists, so the migration throws. Every launch showed the Try
    /// Again screen, which never helped. The redesign builds of 2026-08-05 and 06 wrote
    /// these searches, with the language title NULL. They are carried over as `main`'s
    /// are (`TitleOnlyStoreShape`), and the second launch changes nothing more.
    @Test func searchesSavedBeforeFilterTitleOpenWithEverySearch() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        var old = LanguageTitleOnlyStoreSchema.Filters()
        old.query = "slow burn"
        old.fandom = "Naruto"
        old.rating = .teen
        old.warnings = [.violence]
        old.chapterCount = .singleChapter
        old.wordsFrom = "100"
        old.language = .init(id: "fr", title: "Français")
        old.sort = .kudos
        let current = AO3SearchFilters(
            query: "slow burn", fandom: "Naruto", rating: .teen, warnings: [.violence],
            chapterCount: .singleChapter, wordsFrom: "100", language: .init(id: "fr"), sort: .kudos
        )
        var expected: [UUID: MainSavedSearchRescue.Row] = [:]
        try writeFixture(types: [LanguageTitleOnlyStoreSchema.SavedSearch.self, Kudos.Bookmark.self], at: storeURL) {
            let cases = [(old, current), (LanguageTitleOnlyStoreSchema.Filters(), AO3SearchFilters())]
            for (index, filters) in cases.enumerated() {
                let search = LanguageTitleOnlyStoreSchema.SavedSearch(name: "Search \(index)", filters: filters.0)
                search.dateAdded = Date(timeIntervalSinceReferenceDate: 700_000_000.25 + Double(index))
                $0.insert(search)
                expected[search.id] = MainSavedSearchRescue.Row(
                    id: search.id, name: search.name, dateAdded: search.dateAdded, filters: filters.1
                )
            }
            $0.insert(Kudos.Bookmark(title: "Kept", urlString: "u"))
        }
        try expectIncompatible(storeURL)
        for launch in 1...2 {
            let container = try openedContainer(storeURL)
            #expect(try savedSearches(in: container) == expected, "launch \(launch)")
            let links = try ModelContext(container).fetch(FetchDescriptor<Kudos.Bookmark>())
            #expect(links.map(\.title) == ["Kept"])
            #expect(!FileManager.default.fileExists(atPath: MainSavedSearchRescue.fileURL(for: storeURL).path))
        }
        let rollback = MainSavedSearchRescue.rollbackDirectory(for: storeURL)
        #expect(FileManager.default.fileExists(atPath: rollback.path))
    }

    /// `true` is 67850e414, whose encoder left the language title NULL.
    @Test(arguments: [false, true])
    func languageTitleStoreOpensAndKeepsTheSearch(titleIsNull: Bool) throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        try writeLanguageTitleStore(at: storeURL)
        if titleIsNull {
            try execute("UPDATE ZSAVEDSEARCH SET ZTITLE1 = NULL", at: storeURL)
        }
        try expectColumn("ZTITLE1", type: "VARCHAR", in: "ZSAVEDSEARCH", at: storeURL)
        try expectIncompatible(storeURL)
        try expectSavedSearch(in: openedContainer(storeURL))
    }

    @Test func fandomUnionStoreOpensAndKeepsTheSearch() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        try writeFixture(types: [FandomUnionStoreSchema.SavedSearch.self], at: storeURL) {
            var filters = FandomUnionStoreSchema.Filters()
            filters.query = "slow burn"
            filters.title = "Lights"
            filters.rating = .teen
            filters.warnings = [.violence]
            filters.language = AO3SearchFilters.Language(id: "fr")
            $0.insert(FandomUnionStoreSchema.SavedSearch(name: "Mine", filters: filters))
        }
        try expectColumn("ZFANDOMUNION", type: "BLOB", in: "ZSAVEDSEARCH", at: storeURL)
        try expectIncompatible(storeURL)
        try expectSavedSearch(in: openedContainer(storeURL))
    }

    /// The same store opens without the added column
    /// (`languageTitleStoreOpensAndKeepsTheSearch`). An unknown name, a retired name
    /// with another type, and a retired name on another table are all a newer Kudos.
    @Test(arguments: [
        "ALTER TABLE ZSAVEDSEARCH ADD COLUMN ZUNKNOWN VARCHAR",
        "ALTER TABLE ZSAVEDSEARCH ADD COLUMN ZFANDOMUNION VARCHAR",
        "ALTER TABLE ZBOOKMARK ADD COLUMN ZFANDOMUNION BLOB"
    ])
    func columnThatIsNotRetiredIsRefusedWithBytesUnchanged(sql: String) throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        try writeLanguageTitleStore(at: storeURL)
        try execute(sql, at: storeURL)
        try expectIncompatible(storeURL)
        try expectRefusedUnchanged(storeURL, in: directory)
    }

    /// Two entities this schema has, joined by a relationship it lacks. No column
    /// is added anywhere. The names repeat the ones `SavedWork` and `Tag` use, so a
    /// check that only drops the number from `Z_<n>TAGS` misses it.
    @Test func addedManyToManyStoreIsRefusedWithBytesUnchanged() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        let model = try #require(
            NSManagedObjectModel.makeManagedObjectModel(for: LibraryStoreOpener.schema)?
                .copy() as? NSManagedObjectModel
        )
        let bookmark = try #require(model.entitiesByName["Bookmark"])
        let font = try #require(model.entitiesByName["CustomFont"])
        let (tags, works) = (NSRelationshipDescription(), NSRelationshipDescription())
        tags.name = "tags"
        tags.destinationEntity = font
        tags.inverseRelationship = works
        works.name = "works"
        works.destinationEntity = bookmark
        works.inverseRelationship = tags
        for relationship in [tags, works] {
            relationship.minCount = 0
            relationship.maxCount = 0
            relationship.isOptional = true
            relationship.deleteRule = .nullifyDeleteRule
        }
        bookmark.properties.append(tags)
        font.properties.append(works)
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        try coordinator.addPersistentStore(
            ofType: NSSQLiteStoreType, configurationName: nil, at: storeURL, options: nil
        )
        let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        let link = NSManagedObject(entity: bookmark, insertInto: context)
        link.setValue(Set([NSManagedObject(entity: font, insertInto: context)]), forKey: "tags")
        try context.save()

        try expectIncompatible(storeURL)
        try expectRefusedUnchanged(storeURL, in: directory)
    }

    /// The July library, already migrated once by a later Kudos that is still older
    /// than this one. Its entity numbers moved, and its join tables with them.
    @Test func storeMigratedOnceBeforeOpensAndKeepsItsLinks() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        try writeFixture(types: [
            IsDeletedStoreSchema.SavedWork.self, IsDeletedStoreSchema.Tag.self,
            IsDeletedStoreSchema.WorkCollection.self, IsDeletedStoreSchema.ReadingQueue.self,
            IsDeletedStoreSchema.ReadingQueueMembership.self
        ], at: storeURL) { context in
            let work = IsDeletedStoreSchema.SavedWork(title: "Old", author: "A")
            let tag = IsDeletedStoreSchema.Tag(name: "T")
            context.insert(work)
            context.insert(tag)
            work.tags = [tag]
        }
        let before = try joinTableNames(at: storeURL)
        // `Bookmark` sorts before `SavedWork`, so without it every later number is lower.
        try writeOlderAttributeStore(at: storeURL, without: Bookmark.self)
        let currentURL = directory.appendingPathComponent("Current.store")
        try writeCurrentStore(at: currentURL)
        let migrated = try joinTableNames(at: storeURL)
        #expect(migrated != before)
        #expect(try migrated != joinTableNames(at: currentURL))
        try expectIncompatible(storeURL)
        let context = try ModelContext(openedContainer(storeURL))
        let works = try context.fetch(FetchDescriptor<SavedWork>())
        #expect(works.first { $0.title == "Old" }?.tags.map(\.name) == ["T"])
    }

    private func joinTableNames(at url: URL) throws -> Set<String> {
        let db = try openSQLite(url)
        defer { sqlite3_close(db) }
        return Set(try sqliteTextColumn(db, "SELECT name FROM sqlite_master WHERE name GLOB 'Z_[0-9]*'"))
    }

    /// Any copy of the library throws here, so an open proves none was made. The
    /// second case is how the app is usually stopped: its last save still in the WAL.
    @Test(arguments: [false, true])
    func currentLibraryOpensWithoutACopy(saveIsInTheWAL: Bool) throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        try writeCurrentStore(at: storeURL)
        if saveIsInTheWAL { try leaveUncheckpointedFrame(at: storeURL) }
        guard case .opened(let container) = LibraryStoreOpener.open(storeURL: storeURL, copyStore: fullDisk) else {
            Issue.record("a current library needed a copy")
            return
        }
        let titles = try ModelContext(container).fetch(FetchDescriptor<SavedWork>()).map(\.title)
        #expect(titles == [saveIsInTheWAL ? "WALFRAME" : "Kept"])
    }

    /// The store file alone looks current. Only the WAL says a newer Kudos wrote it.
    @Test func newerVersionInTheWALIsRefusedWithBytesUnchanged() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let newerURL = directory.appendingPathComponent("Newer.store")
        try writeHigherVersionStore(at: newerURL)
        let db = try openSQLite(newerURL)
        let plist = try sqliteTextColumn(db, "SELECT hex(Z_PLIST) FROM Z_METADATA")
        sqlite3_close(db)
        let storeURL = directory.appendingPathComponent("Library.store")
        try writeCurrentStore(at: storeURL)
        try leaveUncheckpointedFrame(
            at: storeURL, extra: "UPDATE Z_METADATA SET Z_PLIST = X'\(try #require(plist.first))';"
        )
        try expectRefusedUnchanged(storeURL, in: directory)
    }

    /// An older library is only migrated after the check on a copy. With no room for
    /// the copy it stays closed and unchanged, and opens once there is room.
    @Test func olderLibraryWithNoRoomToCheckIsNotOpenedUntilThereIs() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        try writeOlderAttributeStore(at: storeURL)
        try expectNotOpenedUnchanged(storeURL, in: directory, copyStore: fullDisk)
        let context = try ModelContext(openedContainer(storeURL))
        #expect(try context.fetch(FetchDescriptor<SavedWork>()).map(\.title) == ["Kept"])
        #expect(try context.fetch(FetchDescriptor<ReadingSession>()).map(\.durationSeconds) == [600])
    }

    @Test func fileThatIsNotAStoreIsNotOpenedAndKeepsBytes() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        try Data(repeating: 7, count: 8192).write(to: storeURL)
        try expectNotOpenedUnchanged(storeURL, in: directory)
    }

    /// No library exists and none can be made: the folder's path is a file.
    @Test func firstLaunchThatCannotMakeALibraryIsNotOpened() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("file")
        try Data("x".utf8).write(to: file)
        try expectNotOpenedUnchanged(file.appendingPathComponent("Library.store"), in: directory)
    }

    /// What a first launch that ran out of space can leave: an empty file, or a
    /// database whose tables were never made. Trying again must work.
    @Test(arguments: [false, true])
    func leftoverOfAFailedFirstLaunchOpens(hasHeader: Bool) throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        try Data().write(to: storeURL)
        if hasHeader { try execute("PRAGMA journal_mode=WAL; PRAGMA user_version=1", at: storeURL) }
        #expect(try Data(contentsOf: storeURL).isEmpty == !hasHeader)
        try writeCurrentStore(at: storeURL)
        let works = try ModelContext(openedContainer(storeURL)).fetch(FetchDescriptor<SavedWork>())
        #expect(works.map(\.title) == ["Kept"])
    }

    /// Opening an empty store file makes SQLite delete the WAL beside it.
    @Test func emptyFileWithAWALIsNotOpenedAndKeepsBytes() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        try writeCurrentStore(at: storeURL)
        try leaveUncheckpointedFrame(at: storeURL)
        try Data().write(to: storeURL)
        try expectNotOpenedUnchanged(storeURL, in: directory)
    }

    enum StoppedFirstLaunch: CaseIterable {
        case makingTheHeaderPage, makingTheTables, tablesPartlyWritten
    }

    /// Core Data makes a store in two transactions, both under a rollback journal:
    /// the header page, then the tables. The files are copied while the transaction is
    /// open, which is what a killed app leaves. None may block Try Again.
    @Test(arguments: StoppedFirstLaunch.allCases)
    func firstLaunchStoppedHalfwayOpens(at stage: StoppedFirstLaunch) throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let liveURL = directory.appendingPathComponent("Library.store")
        try Data().write(to: liveURL)
        if stage != .makingTheHeaderPage { try execute("PRAGMA user_version=1", at: liveURL) }
        let db = try openSQLite(liveURL)
        defer { sqlite3_close(db) }
        let sql = "BEGIN;" + (0 ..< 20).map { "CREATE TABLE T\($0)(A);" }.joined()
        #expect(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        let left = directory.appendingPathComponent("left", isDirectory: true)
        try copyFixtureStore(from: liveURL, to: left)
        let url = left.appendingPathComponent("Library.store")
        if stage == .tablesPartlyWritten {
            // The commit first marks the journal as synced, with one saved page, and
            // then writes the store's pages in order. This stops it after ten.
            let journalURL = URL(fileURLWithPath: url.path + "-journal")
            var journal = try Data(contentsOf: journalURL)
            #expect(journal.count == 4616)
            journal.replaceSubrange(0 ..< 12, with: [0xD9, 0xD5, 0x05, 0xF9, 0x20, 0xA1, 0x63, 0xD7, 0, 0, 0, 1])
            try journal.write(to: journalURL)
            #expect(sqlite3_exec(db, "COMMIT", nil, nil, nil) == SQLITE_OK)
            try Data(contentsOf: liveURL).prefix(10 * 4096).write(to: url)
        }
        let size = try Data(contentsOf: url).count
        switch stage {
        case .makingTheHeaderPage: #expect(size == 0)
        case .makingTheTables: #expect(size == 4096)
        case .tablesPartlyWritten: #expect(size > 4096)
        }
        #expect(try !Data(contentsOf: URL(fileURLWithPath: url.path + "-journal")).isEmpty)
        try writeCurrentStore(at: url)
    }

    /// The tables are in neither file as SQLite reads them, but the WAL holds saves.
    @Test(arguments: [false, true])
    func headerOnlyStoreWithAnotherWALIsNotOpenedAndKeepsBytes(walHeaderIsDamaged: Bool) throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        try writeCurrentStore(at: storeURL)
        try leaveUncheckpointedFrame(at: storeURL)
        try writeHeaderOnlyStore(at: storeURL)
        if walHeaderIsDamaged {
            let walURL = URL(fileURLWithPath: storeURL.path + "-wal")
            var wal = try Data(contentsOf: walURL)
            wal[0] = 0
            try wal.write(to: walURL)
        }
        try expectNotOpenedUnchanged(storeURL, in: directory)
    }

    enum LibraryJournal: CaseIterable {
        case damaged, fivePagesBefore, morePagesThanItSays
    }

    @Test(arguments: LibraryJournal.allCases)
    func emptyStoreWithAJournalIsNotOpenedAndKeepsBytes(kind: LibraryJournal) throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        try Data().write(to: storeURL)
        // Magic number, saved pages, nonce, pages before, sector size, page size.
        var journal = Data([0xD9, 0xD5, 0x05, 0xF9, 0x20, 0xA1, 0x63, 0xD7, 0, 0, 0, 0, 0, 0, 0, 0])
        journal += Data([0, 0, 0, 0, 0, 0, 2, 0, 0, 0, 16, 0]) + Data(count: 484)
        switch kind {
        case .damaged: journal[0] = 7
        case .fivePagesBefore: journal[19] = 5
        case .morePagesThanItSays: journal += Data(repeating: 7, count: 4104)
        }
        try journal.write(to: URL(fileURLWithPath: storeURL.path + "-journal"))
        try expectNotOpenedUnchanged(storeURL, in: directory)
    }

    /// Making a new store file would delete the WAL.
    @Test func missingStoreWithAWALIsNotOpenedAndKeepsBytes() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        try writeCurrentStore(at: storeURL)
        try leaveUncheckpointedFrame(at: storeURL)
        try FileManager.default.removeItem(at: storeURL)
        try expectNotOpenedUnchanged(storeURL, in: directory)
    }

    /// A library whose first page was replaced by an empty one still has its rows.
    @Test func largeStoreWithNoTablesIsNotOpenedAndKeepsBytes() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        try writeHeaderOnlyStore(at: storeURL)
        try (Data(contentsOf: storeURL) + Data(repeating: 7, count: 8192)).write(to: storeURL)
        try expectNotOpenedUnchanged(storeURL, in: directory)
    }

    /// A name that cannot be read or queried says nothing about a newer Kudos, and
    /// must not be skipped. 0xFF is never UTF-8.
    @Test(arguments: [
        Array("ALTER TABLE ZBOOKMARK ADD COLUMN ZBAD".utf8) + [0xFF],
        Array("ALTER TABLE ZBOOKMARK ADD COLUMN ZBAD T".utf8) + [0xFF],
        Array("CREATE TABLE \"Z BAD\" (A)".utf8)
    ])
    func unreadableNameIsNotOpenedAndKeepsBytes(sql: [UInt8]) throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        try writeLanguageTitleStore(at: storeURL)
        let db = try openSQLite(storeURL)
        let result = sqlite3_exec(db, sql.map { CChar(bitPattern: $0) } + [0], nil, nil, nil)
        sqlite3_close(db)
        #expect(result == SQLITE_OK)
        try expectNotOpenedUnchanged(storeURL, in: directory)
    }

    private func writeHeaderOnlyStore(at url: URL) throws {
        let side = FileManager.default.temporaryDirectory
            .appendingPathComponent("kudos-header-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: side) }
        try FileManager.default.createDirectory(at: side, withIntermediateDirectories: true)
        let header = side.appendingPathComponent("Header.store")
        try Data().write(to: header)
        try execute("PRAGMA journal_mode=WAL; PRAGMA user_version=1", at: header)
        let page = try Data(contentsOf: header)
        #expect(page.count == 4096)
        try page.write(to: url)
    }

    #if os(iOS)
    /// Folder Sync's background task is registered before a retry can happen, so it
    /// asks for the library when it runs.
    @Test func backgroundSyncFindsTheLibraryOnlyOnceARetryOpensIt() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        try writeOlderAttributeStore(at: storeURL)
        var launch = LibraryStoreOpener.open(storeURL: storeURL, copyStore: fullDisk)
        var scheduled = 0
        func run() -> ModelContext? {
            FolderSyncBackgroundTask.begin(library: { launch.container }, scheduleNext: { scheduled += 1 })
        }
        let closed = try digest(directory)
        #expect(run() == nil)
        #expect(scheduled == 0)
        #expect(try digest(directory) == closed)

        launch = launch.retried { MyApp.openLaunchStore(storeURL: storeURL) }
        let context = try #require(run())
        #expect(scheduled == 1)
        #expect(try context.fetch(FetchDescriptor<SavedWork>()).map(\.title) == ["Kept"])

        let again = launch.retried {
            Issue.record("opened an open library again")
            return .notOpened
        }
        #expect(again.container === launch.container)
        #expect(LibraryStoreOpenOutcome.newerVersion.container == nil)
    }

    /// The window `MyApp` shows for each closed outcome, and a press on Try Again. The
    /// out-of-space screen offers it too; the newer-version screen does not.
    @Test func onlyTheScreensThatCanBeRetriedOfferToTryAgain() async throws {
        var retries = 0
        let failed = try SweepWindow(root: AnyView(LibraryStoreOpener.root(.notOpened) { retries += 1 }))
        do {
            defer { failed.close() }
            let screen = try await failed.read(until: LibraryNotOpenedScreen.title, attempts: 20)
            #expect(screen.contains(LibraryNotOpenedScreen.title))
            #expect(screen.contains(
                "Kudos hasn’t deleted anything you saved. "
                    + "If storage is almost full, free up some space, then try again."
            ))
            #expect(!screen.contains(LibraryNewerVersionScreen.title))
            #expect(try await failed.activate(LibraryNotOpenedScreen.retryTitle))
            #expect(retries == 1)
        }
        let full = try SweepWindow(root: AnyView(LibraryStoreOpener.root(.outOfSpace) { retries += 1 }))
        do {
            defer { full.close() }
            let screen = try await full.read(until: LibraryOutOfSpaceScreen.title, attempts: 20)
            #expect(!screen.contains(LibraryNewerVersionScreen.title))
            #expect(try await full.activate(LibraryNotOpenedScreen.retryTitle))
            #expect(retries == 2)
        }
        let newer = try SweepWindow(root: AnyView(LibraryStoreOpener.root(.newerVersion)))
        defer { newer.close() }
        let screen = try await newer.read(until: LibraryNewerVersionScreen.title, attempts: 20)
        #expect(screen.contains(LibraryNewerVersionScreen.title))
        #expect(!screen.contains(LibraryNotOpenedScreen.retryTitle))
    }
    #endif

    private func fullDisk(_: URL, _: URL) throws {
        throw CocoaError(.fileWriteOutOfSpace)
    }

    /// The T-536 lane's event table never landed. Its `postedDate` was text, which
    /// Core Data cannot turn into today's date, so its columns are not `retiredColumns`.
    @Test func unlandedChapterEventStoreIsRefusedWithBytesUnchanged() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        try writeFixture(types: [UnlandedChapterEventStoreSchema.ChapterUpdateEvent.self], at: storeURL) {
            $0.insert(UnlandedChapterEventStoreSchema.ChapterUpdateEvent(postedDate: "2026-11-21"))
        }
        try expectRefusedUnchanged(storeURL, in: directory)
    }

    /// A failure means a stored property reuses a retired column. Rename the
    /// property: an earlier build would open the store and drop its data.
    @Test func currentSchemaUsesNoRetiredColumn() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        _ = try openedContainer(storeURL)
        let db = try openSQLite(storeURL)
        defer { sqlite3_close(db) }
        let columns = Set(try sqliteTextColumn(db, """
        SELECT m.name || ' ' || c.name || ' ' || upper(c.type)
        FROM sqlite_master m JOIN pragma_table_info(m.name) c
        WHERE m.type = 'table' AND m.name GLOB 'Z[A-Z]*'
        """))
        // The query reads the names in the form compared below.
        #expect(columns.contains("ZSAVEDSEARCH ZID VARCHAR"))
        #expect(columns.intersection(retiredColumnNames) == [])
    }

    /// Add a line here with each new row. Never remove or change one.
    @Test func retiredColumnsOnlyGrow() {
        #expect(retiredColumnNames == [
            "ZSAVEDWORK ZISDELETED INTEGER",
            "ZWORKCOLLECTION ZISDELETED INTEGER",
            "ZREADINGQUEUE ZISDELETED INTEGER",
            "ZREADINGQUEUEMEMBERSHIP ZISDELETED INTEGER",
            "ZSAVEDSEARCH ZLANGUAGE VARCHAR",
            "ZSAVEDSEARCH ZID BLOB",
            "ZSAVEDSEARCH ZTITLE1 VARCHAR",
            "ZSAVEDSEARCH ZFANDOMUNION BLOB"
        ])
    }

    private var retiredColumnNames: Set<String> {
        Set(LibraryStoreOpener.retiredColumns.map { "\($0.table) \($0.name) \($0.type)" })
    }

    private func writeLanguageTitleStore(at url: URL) throws {
        try writeFixture(types: [LanguageTitleStoreSchema.SavedSearch.self, Kudos.Bookmark.self], at: url) {
            var filters = LanguageTitleStoreSchema.Filters()
            filters.query = "slow burn"
            filters.title = "Lights"
            filters.rating = .teen
            filters.warnings = [.violence]
            filters.language = .init(id: "fr", title: "Français")
            $0.insert(LanguageTitleStoreSchema.SavedSearch(name: "Mine", filters: filters))
        }
    }

    private func expectSavedSearch(in container: ModelContainer) throws {
        let context = ModelContext(container)
        let searches = try context.fetch(FetchDescriptor<SavedSearch>())
        #expect(searches.map(\.name) == ["Mine"])
        let filters = try #require(searches.first?.filters)
        #expect(filters.query == "slow burn")
        #expect(filters.title == "Lights")
        #expect(filters.rating == .teen)
        #expect(filters.warnings == [.violence])
        #expect(filters.language.id == "fr")
    }

    private func openedContainer(_ url: URL) throws -> ModelContainer {
        guard case .opened(let container) = MyApp.openLaunchStore(storeURL: url) else {
            throw StoreFixtureError("refused a store an older Kudos wrote")
        }
        return container
    }

    private func expectRefusedUnchanged(_ url: URL, in directory: URL) throws {
        let before = try digest(directory)
        let outcome = MyApp.openLaunchStore(storeURL: url)
        let after = try digest(directory)
        #expect(before == after)
        guard case .newerVersion = outcome else {
            Issue.record("\(url.lastPathComponent) was not refused as newer")
            return
        }
    }

    private func expectNotOpenedUnchanged(
        _ url: URL, in directory: URL, copyStore: ((URL, URL) throws -> Void)? = nil
    ) throws {
        let before = try digest(directory)
        let outcome = LibraryStoreOpener.open(storeURL: url, copyStore: copyStore)
        let after = try digest(directory)
        #expect(before == after)
        guard case .notOpened = outcome else {
            Issue.record("\(url.lastPathComponent) was opened, or called newer")
            return
        }
    }

    private func expectColumn(_ name: String, type: String, in table: String, at url: URL) throws {
        let db = try openSQLite(url)
        defer { sqlite3_close(db) }
        let types = try sqliteTextColumn(
            db, "SELECT type FROM pragma_table_info('\(table)') WHERE name = '\(name)'"
        )
        #expect(types == [type], "\(table).\(name)")
    }

    private func execute(_ sql: String, at url: URL) throws {
        let db = try openSQLite(url)
        defer { sqlite3_close(db) }
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
            throw StoreFixtureError(String(cString: sqlite3_errmsg(db)))
        }
    }
}

/// T-691: a library the public `main` build wrote, with saved searches Core Data cannot
/// migrate and links that all get one id.
extension LibraryStoreOpenerTests {
    private typealias Rescue = MainSavedSearchRescue

    @Test(arguments: [0, 1, 7])
    func mainLibraryOpensWithEverySavedSearch(count: Int) throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        let expected = try writeMainStore(at: storeURL, searches: count)
        try expectColumn("ZLANGUAGE", type: "VARCHAR", in: "ZSAVEDSEARCH", at: storeURL)
        try expectColumn("ZID", type: "BLOB", in: "ZSAVEDSEARCH", at: storeURL)
        let before = try digest(directory)
        var linkIDs: [String: UUID] = [:]
        // The second open must change nothing more.
        for launch in 1...2 {
            let container = try openedContainer(storeURL)
            let context = ModelContext(container)
            #expect(try savedSearches(in: container) == expected, "launch \(launch)")
            let works = try context.fetch(FetchDescriptor<SavedWork>())
            #expect(works.map(\.title).sorted() == ["Kept", "Other"])
            let work = try #require(works.first { $0.title == "Kept" })
            #expect(work.wordCount == 1234)
            #expect(work.tags.map(\.name) == ["T"])
            #expect(work.collections.map(\.name) == ["Shelf"])
            #expect(work.queueMemberships.map(\.note) == ["N"])
            #expect(work.queueMemberships.first?.queue?.name == "Queue")
            #expect(try context.fetch(FetchDescriptor<CustomFont>()).map(\.name) == ["Font"])
            #expect(try context.fetch(FetchDescriptor<SyncTombstone>()).map(\.sourceURL) == ["gone"])
            let links = try context.fetch(FetchDescriptor<Kudos.Bookmark>())
            #expect(links.map(\.urlString).sorted() == ["u0", "u1", "u2"])
            #expect(Set(links.map(\.id)).count == 3)
            let ids = Dictionary(uniqueKeysWithValues: links.map { ($0.urlString, $0.id) })
            if launch == 2 { #expect(ids == linkIDs) }
            linkIDs = ids
            #expect(!FileManager.default.fileExists(atPath: Rescue.fileURL(for: storeURL).path))
        }
        let copy = Rescue.rollbackDirectory(for: storeURL)
        #expect(FileManager.default.fileExists(atPath: copy.path) == (count > 0))
        if count > 0 { #expect(try digest(copy) == before) }
    }

    /// Core Data allows NULL in this column, and a NULL must not stop the launch.
    @Test func mainSearchWithNoLanguageValueOpensAsAnyLanguage() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        try writeMainStore(at: storeURL, searches: 1)
        try execute("UPDATE ZSAVEDSEARCH SET ZLANGUAGE = NULL", at: storeURL)
        let found = try savedSearches(in: openedContainer(storeURL))
        #expect(found.values.map(\.filters.language) == [.any])
    }

    /// The files as they are after each step, taken while the store is open, are what a
    /// killed app leaves behind.
    @Test func anInterruptionAfterAnyStepLosesAndRepeatsNoSearch() throws {
        let directory = try makeDirectory()
        let stops = try makeDirectory()
        defer {
            try? FileManager.default.removeItem(at: directory)
            try? FileManager.default.removeItem(at: stops)
        }
        let storeURL = directory.appendingPathComponent("Library.store")
        let expected = try writeMainStore(at: storeURL, searches: 3)
        var copied: [Rescue.Step: URL] = [:]
        let outcome = LibraryStoreOpener.open(storeURL: storeURL) { step in
            let stop = stops.appendingPathComponent("\(step)", isDirectory: true)
            do {
                try FileManager.default.copyItem(at: directory, to: stop)
                copied[step] = stop.appendingPathComponent("Library.store")
            } catch {
                Issue.record("copy at \(step): \(error)")
            }
        }
        guard case .opened = outcome else { throw StoreFixtureError("refused a main library") }
        #expect(copied.count == Rescue.Step.allCases.count)
        for (step, stoppedURL) in copied {
            for launch in 1...2 {
                let container = try openedContainer(stoppedURL)
                #expect(try savedSearches(in: container) == expected, "\(step), launch \(launch)")
            }
            #expect(!FileManager.default.fileExists(atPath: Rescue.fileURL(for: stoppedURL).path), "\(step)")
        }
    }

    @Test func mainLibraryWithUncheckpointedWalKeepsTheLatestSearch() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        try writeMainStore(at: storeURL, searches: 1)
        try leaveUncheckpointedFrame(at: storeURL, sql: "UPDATE ZSAVEDSEARCH SET ZNAME = 'WALFRAME';")
        let found = try savedSearches(in: openedContainer(storeURL))
        #expect(found.values.map(\.name) == ["WALFRAME"])
    }

    /// The trigger makes the row deletion fail, on the copy as it would on the library. A
    /// failed rehearsal says nothing about who wrote the library, so it is not the
    /// newer-version screen either.
    @Test func failedRehearsalOrNoRoomForTheCopyKeepsBytes() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        try writeMainStore(at: storeURL, searches: 2)
        let before = try digest(directory)
        // Not the newer-version screen: that would send the reader looking for an update.
        switch LibraryStoreOpener.open(storeURL: storeURL, freeBytes: 1) {
        case .outOfSpace:
            break
        case .opened:
            Issue.record("opened with no room for the rollback copy")
        case .newerVersion, .notOpened:
            Issue.record("did not say that the rescue's copies do not fit")
        }
        #expect(try digest(directory) == before)
        try execute(
            "CREATE TRIGGER KEEP BEFORE DELETE ON ZSAVEDSEARCH BEGIN SELECT RAISE(ABORT, 'kept'); END",
            at: storeURL
        )
        try expectNotOpenedUnchanged(storeURL, in: directory)
    }

    /// Reviewer's case: room for the rollback copy alone. The rehearsal's copies did not fit,
    /// and the reader was told a newer version wrote the library.
    @Test func noRoomForTheWholeRescueSaysSoAndKeepsBytes() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        try writeMainStore(at: storeURL, searches: 2)
        let size = try ["", "-wal", "-shm", "-journal"].map { storeURL.path + $0 }
            .filter(FileManager.default.fileExists)
            .reduce(0) { try $0 + (FileManager.default.attributesOfItem(atPath: $1)[.size] as? Int ?? 0) }
        let before = try digest(directory)
        let outcome = LibraryStoreOpener.open(storeURL: storeURL, freeBytes: 2 * size)
        switch outcome {
        case .outOfSpace:
            break
        case .opened:
            Issue.record("opened without room for the rehearsal")
        case .newerVersion, .notOpened:
            Issue.record("did not say that the rescue's copies do not fit")
        }
        #expect(try digest(directory) == before)
        // Try Again, with the room there now.
        let retried = outcome.retried { MyApp.openLaunchStore(storeURL: storeURL) }
        let container = try #require(retried.container)
        #expect(try savedSearches(in: container).count == 2)
    }

    /// The probe's copy failed: on a full disk, or for any other reason. That says nothing
    /// about who wrote the library, so it is neither the newer-version screen nor the
    /// out-of-space one, which is only for the rescue's own room check (T-677A's rule).
    @Test(arguments: [false, true])
    func aProbeCopyThatFailsIsNotOpenedAndKeepsBytes(asPOSIX: Bool) throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        try writeMainStore(at: storeURL, searches: 1)
        let error: any Error = asPOSIX ? POSIXError(.ENOSPC) : CocoaError(.fileWriteOutOfSpace)
        try expectNotOpenedUnchanged(storeURL, in: directory, copyStore: { _, _ in throw error })
        try expectNotOpenedUnchanged(
            storeURL, in: directory, copyStore: { _, _ in throw CocoaError(.fileReadNoPermission) }
        )
    }

    /// Reviewer's case: the base opened a library that needs no rescue with no copy at all,
    /// and a probe's copy that did not fit kept it closed. The live file decides instead,
    /// with the frame in the `-wal` and without. A current library's metadata is read
    /// without a copy, so that read is made to fail here, or the live read never runs.
    @Test(arguments: [false, true])
    func aCurrentLibraryOpensWhenTheProbeCopyDoesNotFit(withWalFrame: Bool) throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        try writeCurrentStore(at: storeURL)
        try execute("PRAGMA wal_checkpoint(TRUNCATE)", at: storeURL)
        if withWalFrame { try leaveUncheckpointedFrame(at: storeURL) }
        var copies = 0
        let outcome = LibraryStoreOpener.open(
            storeURL: storeURL,
            copyStore: { _, _ in
                copies += 1
                throw POSIXError(.ENOSPC)
            },
            readsWithoutCopy: false
        )
        #expect(copies == 1)
        switch outcome {
        case .opened(let container):
            let titles = try ModelContext(container).fetch(FetchDescriptor<SavedWork>()).map(\.title)
            #expect(titles == [withWalFrame ? "WALFRAME" : "Kept"])
        case .outOfSpace, .notOpened:
            Issue.record("a library that needs no copy stayed closed for want of space")
        case .newerVersion:
            Issue.record("told the reader a newer version wrote the library")
        }
    }

    /// T-677A's rule replaces T-691's in-place migration: an older library is never
    /// migrated without the check on a copy, so with no room for that copy it stays closed
    /// and unchanged, as one with a column this schema lacks does. Try Again can open it.
    @Test func anOlderLibraryStaysClosedWhenTheProbeCopyDoesNotFit() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        try writeOlderAttributeStore(at: storeURL)
        try execute("PRAGMA wal_checkpoint(TRUNCATE)", at: storeURL)
        try expectIncompatible(storeURL)
        try expectNotOpenedUnchanged(storeURL, in: directory, copyStore: fullDisk)

        let newerDirectory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: newerDirectory) }
        let newerURL = newerDirectory.appendingPathComponent("Library.store")
        try writeStoreWithExtraSavedWorkColumn(at: newerURL)
        try execute("PRAGMA wal_checkpoint(TRUNCATE)", at: newerURL)
        try expectSavedWorkColumn(at: newerURL)
        try expectNotOpenedUnchanged(newerURL, in: newerDirectory, copyStore: fullDisk)
        #expect(try savedWorkHasColumn(named: addedSavedWorkColumn, at: newerURL))
    }

    /// A killed app leaves a `-wal` of full size, checkpointed or not. An older library
    /// with one still stays closed and unchanged when the probe's copy does not fit.
    @Test(arguments: [false, true])
    func anOlderLibraryWithAFullWalStaysClosedWhenTheProbeCopyDoesNotFit(isCheckpointed: Bool) throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        try writeOlderAttributeStore(at: storeURL)
        try expectIncompatible(storeURL)
        try leaveUncheckpointedFrame(at: storeURL, checkpoint: isCheckpointed)
        let walSize = try FileManager.default.attributesOfItem(atPath: storeURL.path + "-wal")[.size] as? Int
        #expect((walSize ?? 0) > 32)
        try expectNotOpenedUnchanged(storeURL, in: directory, copyStore: fullDisk)
        let context = try ModelContext(openedContainer(storeURL))
        #expect(try context.fetch(FetchDescriptor<SavedWork>()).map(\.title) == ["WALFRAME"])
        #expect(try context.fetch(FetchDescriptor<ReadingSession>()).map(\.durationSeconds) == [600])
    }

    /// Reviewer's case: the probe's copy just fit, and then the empty store it is compared
    /// with did not. That failure was taken for a column this schema lacks, which shows
    /// the newer-version screen. It is thrown now, so the probe can tell a full disk.
    @Test func anEmptyStoreThatCannotBeWrittenIsAnError() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        // A file where the folder should be: nothing can be written inside it.
        let blocked = directory.appendingPathComponent("Blocked")
        try Data("file".utf8).write(to: blocked)
        #expect(throws: (any Error).self) {
            _ = try LibraryStoreOpener.columnsAddStructure([:], in: blocked)
        }
    }

    /// Reviewer's case: every launch that was killed left a whole copy of the store in tmp,
    /// and nothing removed it. The next open removes those of processes that are gone, and
    /// an older build's; a running process's folder stays.
    @Test func copiesThatKilledLaunchesLeftAreRemoved() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        try writeCurrentStore(at: storeURL)
        let temporary = FileManager.default.temporaryDirectory
        // No process has the id 99999999.
        let stale = [
            "kudos-store-probe-99999999-\(UUID().uuidString)",
            "kudos-main-searches-99999999-\(UUID().uuidString)",
            "kudos-store-probe-ABCDEF00-\(UUID().uuidString)"
        ].map { temporary.appendingPathComponent($0, isDirectory: true) }
        let running = temporary.appendingPathComponent(
            "kudos-store-probe-\(getpid())-\(UUID().uuidString)", isDirectory: true
        )
        defer {
            for folder in stale + [running] { try? FileManager.default.removeItem(at: folder) }
        }
        for folder in stale + [running] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("copy".utf8).write(to: folder.appendingPathComponent("Library.store"))
        }
        _ = try openedContainer(storeURL)
        for folder in stale {
            #expect(!FileManager.default.fileExists(atPath: folder.path), "\(folder.lastPathComponent)")
        }
        #expect(FileManager.default.fileExists(atPath: running.path))
    }

    /// SQLite's own full-disk error is told from a damaged file, as `FileManager`'s is. It
    /// decides whether a probe whose copy failed may read the live store instead.
    @Test func sqlitesFullDiskErrorCountsAsOutOfSpace() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("Full.sqlite")
        var handle: OpaquePointer?
        guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK,
              let db = handle else {
            sqlite3_close(handle)
            throw StoreFixtureError("sqlite open \(url.lastPathComponent)")
        }
        defer { sqlite3_close(db) }
        try Rescue.query("CREATE TABLE T (X BLOB)", db)
        // The file may not grow, as on a full disk: SQLite answers SQLITE_FULL.
        try Rescue.query("PRAGMA max_page_count = 1", db)
        do {
            try Rescue.query("INSERT INTO T VALUES (zeroblob(1000000))", db)
            Issue.record("a full database took the row")
        } catch {
            #expect(LibraryStoreOpener.isOutOfSpace(error), "\(error)")
        }
    }

    @Test func onlyShapesCoreDataCannotMigrateEnterTheRescue() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let currentURL = directory.appendingPathComponent("Current.store")
        try writeFixture(types: LibraryStoreOpener.modelTypes, at: currentURL) {
            $0.insert(SavedSearch(name: "Mine", filters: AO3SearchFilters(query: "q")))
        }
        let betweenURL = directory.appendingPathComponent("Between.store")
        try writeLanguageTitleStore(at: betweenURL)
        for url in [currentURL, betweenURL] {
            let outcome = LibraryStoreOpener.open(storeURL: url) { step in
                Issue.record("\(url.lastPathComponent) reached \(step)")
            }
            guard case .opened(let container) = outcome else { throw StoreFixtureError("refused \(url)") }
            #expect(try savedSearches(in: container).values.map(\.name) == ["Mine"])
            #expect(!FileManager.default.fileExists(atPath: Rescue.rollbackDirectory(for: url).path))
        }
        // `main`'s table with a column it never had: reading it with `main`'s shape would
        // lose that column's values, so it is refused as before.
        let mixedURL = directory.appendingPathComponent("Mixed.store")
        try writeMainStore(at: mixedURL, searches: 1)
        try execute("ALTER TABLE ZSAVEDSEARCH ADD COLUMN ZCREATORS VARCHAR", at: mixedURL)
        try expectRefusedUnchanged(mixedURL, in: directory)
    }

    @Test func anUnreadableFileBlocksNothingAndIsKept() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let garbage = Data("not json".utf8)
        let currentURL = directory.appendingPathComponent("Current.store")
        try writeCurrentStore(at: currentURL)
        try garbage.write(to: Rescue.fileURL(for: currentURL))
        _ = try openedContainer(currentURL)
        #expect(try Data(contentsOf: Rescue.fileURL(for: currentURL)) == garbage)

        let mainURL = directory.appendingPathComponent("Main.store")
        let expected = try writeMainStore(at: mainURL, searches: 2)
        try garbage.write(to: Rescue.fileURL(for: mainURL))
        #expect(try savedSearches(in: openedContainer(mainURL)) == expected)
        let aside = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("Main.store.saved-searches.json.unreadable-") }
        #expect(try aside.map { try Data(contentsOf: $0) } == [garbage])
    }

    /// Stopped after the rows were deleted, opened by a `main` build that saved another
    /// search, then updated again: the file has the only copy of the first ones.
    @Test func searchesInAFileFromAnEarlierRunJoinTheOnesInTheStore() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        let inStore = try writeMainStore(at: storeURL, searches: 1)
        let earlier = Rescue.Row(
            id: UUID(), name: "Earlier", dateAdded: Date(timeIntervalSince1970: 5),
            filters: AO3SearchFilters(query: "earlier")
        )
        try JSONEncoder().encode(Rescue.File(rows: [earlier])).write(to: Rescue.fileURL(for: storeURL))
        let found = try savedSearches(in: openedContainer(storeURL))
        #expect(found == inStore.merging([earlier.id: earlier]) { first, _ in first })
    }

    /// The new search is in neither the file nor the first launch's deletion.
    @Test func aSearchSavedAfterTheFileWasWrittenIsNotDeleted() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        var expected = try writeMainStore(at: storeURL, searches: 2)
        let outcome = LibraryStoreOpener.open(storeURL: storeURL) { step in
            guard step == .fileWritten, expected.count == 2 else { return }
            do {
                let late = try addMainSearch("Late", at: storeURL)
                expected[late.id] = late
            } catch {
                Issue.record("late search: \(error)")
            }
        }
        #expect(expected.count == 3)
        guard case .opened(let container) = outcome else { throw StoreFixtureError("refused a main library") }
        #expect(try savedSearches(in: container) == expected)
        #expect(try savedSearches(in: openedContainer(storeURL)) == expected)
    }

    /// Codex's case: another process changes an exported search before its row is deleted.
    @Test func aSearchChangedAfterTheFileWasWrittenKeepsTheChange() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        var expected = try writeMainStore(at: storeURL, searches: 2)
        let changed = try #require(expected.values.first { $0.name == "Search 0" })
        expected[changed.id]?.filters.language = .init(id: "zh")
        var isChanged = false
        let outcome = LibraryStoreOpener.open(storeURL: storeURL) { step in
            guard step == .fileWritten, !isChanged else { return }
            isChanged = true
            do {
                try execute("UPDATE ZSAVEDSEARCH SET ZLANGUAGE = 'zh' WHERE ZNAME = 'Search 0'", at: storeURL)
            } catch {
                Issue.record("change: \(error)")
            }
        }
        #expect(isChanged)
        guard case .opened(let container) = outcome else { throw StoreFixtureError("refused a main library") }
        #expect(try savedSearches(in: container) == expected)
    }

    /// Reviewer's case: a second copy of this build sets the searches aside while the first
    /// one is between writing its file and deleting the rows. The first one's retry finds
    /// the table empty, and wrote a file with no rows over the second one's.
    @Test func aSecondCopyOpeningAtTheSameTimeLosesNoSearch() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        let expected = try writeMainStore(at: storeURL, searches: 2)
        var isInterleaved = false
        let outcome = LibraryStoreOpener.open(storeURL: storeURL) { step in
            guard step == .fileWritten, !isInterleaved else { return }
            isInterleaved = true
            do {
                try Rescue.setAside(at: storeURL)
            } catch {
                Issue.record("second copy: \(error)")
            }
        }
        #expect(isInterleaved)
        guard case .opened(let container) = outcome else { throw StoreFixtureError("refused a main library") }
        #expect(try savedSearches(in: container) == expected)
    }

    /// Reviewer's case: a search deleted between this copy's write and its delete. The retry
    /// read the file this copy had just written as one from an earlier run, and the
    /// deleted search came back.
    @Test func aSearchDeletedAfterTheFileWasWrittenStaysDeleted() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        var expected = try writeMainStore(at: storeURL, searches: 2)
        let deleted = try #require(expected.values.first { $0.name == "Search 1" })
        expected[deleted.id] = nil
        var isDeleted = false
        let outcome = LibraryStoreOpener.open(storeURL: storeURL) { step in
            guard step == .fileWritten, !isDeleted else { return }
            isDeleted = true
            do {
                try execute("DELETE FROM ZSAVEDSEARCH WHERE ZNAME = 'Search 1'", at: storeURL)
            } catch {
                Issue.record("delete: \(error)")
            }
        }
        #expect(isDeleted)
        guard case .opened(let container) = outcome else { throw StoreFixtureError("refused a main library") }
        #expect(try savedSearches(in: container) == expected)
        #expect(try savedSearches(in: openedContainer(storeURL)) == expected)
    }

    /// Reviewer's case: two processes on macOS moved the same searches at once, and each
    /// put them back. A second open of the lock file stands in for the other process.
    @Test func everyStepOfTheRescueHoldsTheLockAndLetsItGo() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        let expected = try writeMainStore(at: storeURL, searches: 2)
        let lockPath = storeURL.path + ".rescue.lock"
        func isLockedElsewhere() -> Bool {
            let descriptor = Darwin.open(lockPath, O_RDWR)
            guard descriptor >= 0 else { return false }
            defer { close(descriptor) }
            return flock(descriptor, LOCK_EX | LOCK_NB) != 0
        }
        var locked: [Rescue.Step] = []
        let outcome = LibraryStoreOpener.open(storeURL: storeURL) { step in
            if isLockedElsewhere() { locked.append(step) }
        }
        guard case .opened(let container) = outcome else { throw StoreFixtureError("refused a main library") }
        #expect(locked == Rescue.Step.allCases)
        #expect(try savedSearches(in: container) == expected)
        #expect(FileManager.default.fileExists(atPath: lockPath))
        #expect(!isLockedElsewhere())
    }

    /// Reviewer's case: after the probe outside the lock, the probe under it copied and
    /// rehearsed the whole library again, on the main thread at launch, though nothing had
    /// changed. Only the probe's own copy goes through `copyStore`.
    @Test func anUnchangedLibraryIsProbedOnceBeforeItsSearchesMove() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        let expected = try writeMainStore(at: storeURL, searches: 2)
        var probeCopies = 0
        let outcome = LibraryStoreOpener.open(storeURL: storeURL, copyStore: { source, destination in
            probeCopies += 1
            try LibraryStoreOpener.copyStoreFiles(from: source, to: destination)
        })
        guard case .opened(let container) = outcome else { throw StoreFixtureError("refused a main library") }
        #expect(probeCopies == 1)
        #expect(try savedSearches(in: container) == expected)
    }

    /// Reviewer's case: another process moved the searches while this one waited for the
    /// lock. Without the probe under the lock, this one moved them again from a store that
    /// no longer has `main`'s table.
    @Test func searchesMovedWhileWaitingForTheLockAreNotMovedAgain() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        let expected = try writeMainStore(at: storeURL, searches: 2)
        var isMovedElsewhere = false
        let outcome = LibraryStoreOpener.open(
            storeURL: storeURL,
            step: { step in Issue.record("moved the searches again: \(step)") },
            beforeLock: {
                if case .opened = LibraryStoreOpener.open(storeURL: storeURL) { isMovedElsewhere = true }
            }
        )
        #expect(isMovedElsewhere)
        guard case .opened(let container) = outcome else { throw StoreFixtureError("refused a main library") }
        #expect(try savedSearches(in: container) == expected)
    }

    /// Reviewer's cases: the first probe ran outside the lock, so it could copy a store that
    /// another process was halfway through moving, and after the wait for the lock ran out
    /// the probe still ran. A library with a lock file waits for the lock before its first
    /// probe, and without it runs none: it stays closed and unchanged, and Try Again opens
    /// it once the lock is free. The wait is cut short here.
    @Test func aLibraryWithALockFileRunsNoProbeWithoutTheLock() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        try writeCurrentStore(at: storeURL)
        let descriptor = try holdRescueLock(beside: storeURL)
        var isHeld = true
        func release() {
            if isHeld { close(descriptor) }
            isHeld = false
        }
        defer { release() }
        let before = try digest(directory)
        let wait: TimeInterval = 0.5
        let start = Date()
        let outcome = LibraryStoreOpener.open(storeURL: storeURL, lockWait: wait)
        #expect(Date().timeIntervalSince(start) >= wait)
        #expect(try digest(directory) == before)
        guard case .notOpened = outcome else {
            Issue.record("a library whose lock was held elsewhere was probed")
            return
        }
        release()
        let retried = outcome.retried { LibraryStoreOpener.open(storeURL: storeURL, lockWait: wait) }
        guard case .opened = retried else { throw StoreFixtureError("Try Again refused a current library") }
    }

    /// Reviewer's cases: `flock` waited on the main thread with no limit, and then, given up
    /// on after the wait, the rescue ran without the lock while another process might be
    /// moving the same searches. Without the lock nothing is moved: a library that needs
    /// the move stays closed and unchanged, and the next launch with the lock moves them.
    @Test func aLockHeldElsewhereIsGivenUpOnAndNothingIsMoved() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        let expected = try writeMainStore(at: storeURL, searches: 2)
        let descriptor = try holdRescueLock(beside: storeURL)
        var isHeld = true
        func release() {
            if isHeld { close(descriptor) }
            isHeld = false
        }
        defer { release() }
        let before = try digest(directory)
        let start = Date()
        let outcome = LibraryStoreOpener.open(storeURL: storeURL, lockWait: 0.3) { step in
            Issue.record("moved the searches without the lock: \(step)")
        }
        #expect(Date().timeIntervalSince(start) >= 0.3)
        switch outcome {
        case .notOpened:
            break
        case .opened, .newerVersion, .outOfSpace:
            Issue.record("not the Try Again screen without the lock")
        }
        #expect(try digest(directory) == before)
        release()
        #expect(try savedSearches(in: openedContainer(storeURL)) == expected)
        #expect(!FileManager.default.fileExists(atPath: Rescue.fileURL(for: storeURL).path))
    }

    /// The other process has set the searches aside and holds the lock until it puts them
    /// back. Without the lock this one runs no probe: the library stays closed and their
    /// file is left alone, so they are not inserted twice. Try Again opens it with them.
    @Test func aSearchesFileIsLeftAloneWithoutTheLock() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        let expected = try writeMainStore(at: storeURL, searches: 2)
        try Rescue.setAside(at: storeURL)
        let file = Rescue.fileURL(for: storeURL)
        let written = try Data(contentsOf: file)
        let descriptor = try holdRescueLock(beside: storeURL)
        var isHeld = true
        func release() {
            if isHeld { close(descriptor) }
            isHeld = false
        }
        defer { release() }
        let before = try digest(directory)
        let outcome = LibraryStoreOpener.open(storeURL: storeURL, lockWait: 0.3) { step in
            Issue.record("moved the searches without the lock: \(step)")
        }
        switch outcome {
        case .notOpened:
            break
        case .opened, .newerVersion, .outOfSpace:
            Issue.record("not the Try Again screen without the lock")
        }
        #expect(try Data(contentsOf: file) == written)
        #expect(try digest(directory) == before)
        release()
        let retried = outcome.retried { MyApp.openLaunchStore(storeURL: storeURL) }
        let container = try #require(retried.container)
        #expect(try savedSearches(in: container) == expected)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    /// Another process's lock on `<store>.rescue.lock`. Closing the descriptor lets it go.
    private func holdRescueLock(beside storeURL: URL) throws -> Int32 {
        let descriptor = Darwin.open(storeURL.path + ".rescue.lock", O_RDWR | O_CREAT, 0o644)
        guard descriptor >= 0 else { throw StoreFixtureError("lock file") }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            close(descriptor)
            throw StoreFixtureError("lock")
        }
        return descriptor
    }

    /// Every export is out of date by the time its rows would go, so none of them go.
    @Test func searchesThatKeepChangingAreLeftInTheStore() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        var expected = try writeMainStore(at: storeURL, searches: 1)
        let id = try #require(expected.keys.first)
        var changes = 0
        let outcome = LibraryStoreOpener.open(storeURL: storeURL) { step in
            #expect(step == .copyKept || step == .fileWritten, "\(step)")
            guard step == .fileWritten else { return }
            changes += 1
            do {
                try execute("UPDATE ZSAVEDSEARCH SET ZQUERY = 'change \(changes)'", at: storeURL)
            } catch {
                Issue.record("change: \(error)")
            }
        }
        #expect(changes > 1)
        if case .opened = outcome { Issue.record("opened with searches left in the old shape") }
        expected[id]?.filters.query = "change \(changes)"
        #expect(try savedSearches(in: openedContainer(storeURL)) == expected)
    }

    /// Stopped after the rows were deleted, then a `main` build saved another search. The
    /// store no longer has the first ones, so a new copy would not be a rollback copy.
    @Test func aRetryKeepsTheFirstRollbackCopy() throws {
        let directory = try makeDirectory()
        let stop = FileManager.default.temporaryDirectory
            .appendingPathComponent("kudos-store-opener-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: directory)
            try? FileManager.default.removeItem(at: stop)
        }
        let storeURL = directory.appendingPathComponent("Library.store")
        var expected = try writeMainStore(at: storeURL, searches: 2)
        let original = try digest(directory)
        _ = LibraryStoreOpener.open(storeURL: storeURL) { step in
            guard step == .rowsDeleted else { return }
            do {
                try FileManager.default.copyItem(at: directory, to: stop)
            } catch {
                Issue.record("copy: \(error)")
            }
        }
        let stoppedURL = stop.appendingPathComponent("Library.store")
        let added = try addMainSearch("Added", at: stoppedURL)
        expected[added.id] = added
        #expect(try savedSearches(in: openedContainer(stoppedURL)) == expected)
        #expect(try digest(Rescue.rollbackDirectory(for: stoppedURL)) == original)
    }

    /// The folder is read-only when the file should go, so it cannot be removed. With the
    /// file read-only as well (Codex's case) it cannot be emptied either.
    @Test(arguments: [0o644, 0o444])
    func aDeletedSearchStaysDeletedWhenTheFileCouldNotBeRemoved(fileMode: Int) throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        try writeMainStore(at: storeURL, searches: 1)
        let file = Rescue.fileURL(for: storeURL)
        func setPermissions(_ mode: Int, _ url: URL) {
            do {
                try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
            } catch {
                Issue.record("permissions: \(error)")
            }
        }
        defer { setPermissions(0o755, directory) }
        let outcome = LibraryStoreOpener.open(storeURL: storeURL) { step in
            guard step == .searchesSaved else { return }
            setPermissions(fileMode, file)
            setPermissions(0o555, directory)
        }
        guard case .opened(let container) = outcome else { throw StoreFixtureError("refused a main library") }
        let left = try JSONDecoder().decode(Rescue.File.self, from: Data(contentsOf: file))
        #expect(left.rows.count == (fileMode == 0o444 ? 1 : 0))
        let context = ModelContext(container)
        let search = try #require(try context.fetch(FetchDescriptor<SavedSearch>()).first)
        context.delete(search)
        try context.save()
        // Still not removable on the second launch, removable on the third.
        #expect(try savedSearches(in: openedContainer(storeURL)).isEmpty)
        #expect(FileManager.default.fileExists(atPath: file.path))
        setPermissions(0o755, directory)
        #expect(try savedSearches(in: openedContainer(storeURL)).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    /// Two devices with the same links, stored in opposite orders.
    @Test func linksToOneAddressAreNumberedTheSameInAnyOrder() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let shared = UUID()
        let rows = [("Later", 200.0), ("Beta", 100.0), ("Alpha", 100.0)]
        var numbered: [[String: UUID]] = []
        for (index, order) in [rows, rows.reversed()].enumerated() {
            let storeURL = directory.appendingPathComponent("Library\(index).store")
            // One save each, so the rows are stored in this order.
            for (title, seconds) in order {
                try writeFixture(types: LibraryStoreOpener.modelTypes, at: storeURL) { context in
                    let link = Kudos.Bookmark(title: title, urlString: "a")
                    link.id = shared
                    link.dateAdded = Date(timeIntervalSince1970: seconds)
                    context.insert(link)
                }
            }
            let container = try openedContainer(storeURL)
            let links = try ModelContext(container).fetch(FetchDescriptor<Kudos.Bookmark>())
            numbered.append(Dictionary(uniqueKeysWithValues: links.map { ($0.title, $0.id) }))
        }
        #expect(numbered[0].count == 3)
        #expect(Set(numbered[0].values).count == 3)
        #expect(numbered[0] == numbered[1])
    }

    /// Codex's case: an older restore changed one link's date or title on the second device,
    /// so the two links sort the other way round there. The first device deletes "Alpha".
    @Test(arguments: [("Alpha", 300.0, 200.0), ("Zeta", 100.0, 100.0)])
    func aDeletionNeverRemovesTheOtherLinkOnADeviceWithOtherValues(
        title: String, seconds: Double, betaSeconds: Double
    ) throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let suite = "LibraryStoreOpenerTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let shared = UUID()
        func device(_ name: String, _ alpha: (String, Double)) throws -> ModelContainer {
            let storeURL = directory.appendingPathComponent("\(name).store")
            try writeFixture(types: LibraryStoreOpener.modelTypes, at: storeURL) { context in
                for (title, seconds) in [alpha, ("Beta", betaSeconds)] {
                    let link = Kudos.Bookmark(title: title, urlString: "a")
                    link.id = shared
                    link.dateAdded = Date(timeIntervalSince1970: seconds)
                    context.insert(link)
                }
            }
            return try openedContainer(storeURL)
        }
        let first = try device("First", ("Alpha", 100))
        let second = try device("Second", (title, seconds))
        let deleted = try #require(try ModelContext(first).fetch(FetchDescriptor<Kudos.Bookmark>())
            .first { $0.title == "Alpha" })
        let key = TombstoneSigning.makePrivateKey()
        #expect(TombstoneTrustStore.add(TombstoneSigning.publicKeyHex(of: key), defaults: defaults))
        let deletion = SyncTombstone(
            recordID: deleted.id, recordType: .bookmark, createdAt: Date(timeIntervalSince1970: 400)
        )
        TombstoneSigning.sign(deletion, key: key)
        let contents = try KudosBackupService.makeContents(
            works: [], bookmarks: [], fonts: [], readingQueues: [], tombstones: [deletion], defaults: defaults
        )
        let context = ModelContext(second)
        _ = try KudosBackupService.restore(contents, into: context, defaults: defaults, mode: .merge)
        // The changed link stays too: a missed deletion is the safe side.
        #expect(Set(try context.fetch(FetchDescriptor<Kudos.Bookmark>()).map(\.title)) == [title, "Beta"])
    }

    private func addMainSearch(_ name: String, at url: URL) throws -> Rescue.Row {
        var filters = LanguageEnumStoreSchema.Filters()
        filters.query = name
        let search = LanguageEnumStoreSchema.SavedSearch(name: name, filters: filters)
        let row = Rescue.Row(
            id: search.id, name: name, dateAdded: search.dateAdded, filters: AO3SearchFilters(query: name)
        )
        try writeFixture(types: MainStoreSchema.types, at: url) { $0.insert(search) }
        return row
    }

    @Test func rollbackCopyIsRemovedOnTheFirstLaunchAfterThirtyDays() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        try writeMainStore(at: storeURL, searches: 1)
        _ = try openedContainer(storeURL)
        let copy = Rescue.rollbackDirectory(for: storeURL)
        for (days, isKept) in [(29.0, true), (31.0, false)] {
            try FileManager.default.setAttributes(
                [.creationDate: Date().addingTimeInterval(-days * 86_400)], ofItemAtPath: copy.path
            )
            _ = try openedContainer(storeURL)
            #expect(FileManager.default.fileExists(atPath: copy.path) == isKept, "\(days) days")
        }
    }

    @Test func everyLinkOfASharedIDGetsItsOwnAndAUniqueIDStays() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        let shared = UUID()
        let unique = UUID()
        try writeFixture(types: LibraryStoreOpener.modelTypes, at: storeURL) { context in
            // "a" was saved twice.
            for (title, url, id) in [("1", "a", shared), ("2", "a", shared), ("3", "b", shared), ("4", "c", unique)] {
                let link = Kudos.Bookmark(title: title, urlString: url)
                link.id = id
                context.insert(link)
            }
        }
        let container = try openedContainer(storeURL)
        let links = try ModelContext(container).fetch(FetchDescriptor<Kudos.Bookmark>())
        #expect(links.count == 4)
        #expect(Set(links.map(\.id)).count == 4)
        #expect(!links.contains { $0.id == shared })
        #expect(links.first { $0.title == "4" }?.id == unique)
    }

    /// The loss itself: Replace Library drops one link of a migrated library and records
    /// a deletion for its id, and the next merge deleted every link that had that id.
    @Test func replaceThatDropsAMigratedLinkThenAMergeKeepsTheOthers() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        try writeMainStore(at: storeURL, searches: 0)
        let container = try openedContainer(storeURL)
        let context = ModelContext(container)
        let suite = "LibraryStoreOpenerTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let kept = try context.fetch(FetchDescriptor<Kudos.Bookmark>()).filter { $0.urlString != "u1" }
        let contents = try KudosBackupService.makeContents(
            works: [], bookmarks: kept, fonts: [], readingQueues: [], defaults: defaults
        )
        for mode in [BackupImportMode.replaceLibrary, .merge] {
            _ = try KudosBackupService.restore(contents, into: context, defaults: defaults, mode: mode)
            let left = try context.fetch(FetchDescriptor<Kudos.Bookmark>()).map(\.urlString).sorted()
            #expect(left == ["u0", "u2"], "\(mode)")
        }
    }

    /// Reviewer's case: on an older build two links shared an id and one was deleted, which
    /// recorded a deletion for that id. The link left keeps the id, and a merge took it too.
    @Test func aDeletionAnOlderBuildRecordedForASharedIDKeepsTheOtherLink() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let suite = "LibraryStoreOpenerTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let shared = UUID()
        let added = Date(timeIntervalSince1970: 100)
        func device(_ name: String, deleted: Bool) throws -> ModelContainer {
            let storeURL = directory.appendingPathComponent("\(name).store")
            try writeFixture(types: LibraryStoreOpener.modelTypes, at: storeURL) { context in
                let link = Kudos.Bookmark(title: "Two", urlString: "b")
                link.id = shared
                link.dateAdded = added
                context.insert(link)
                if deleted {
                    context.insert(SyncTombstone(
                        recordID: shared, recordType: .bookmark, createdAt: Date(timeIntervalSince1970: 400)
                    ))
                }
            }
            return try openedContainer(storeURL)
        }
        let deleting = try device("Deleting", deleted: true)
        // Another device that still lists the link under the shared id.
        let other = try device("Other", deleted: false)
        let contents = try KudosBackupService.makeContents(
            works: [], bookmarks: ModelContext(other).fetch(FetchDescriptor<Kudos.Bookmark>()),
            fonts: [], readingQueues: [], defaults: defaults
        )
        let context = ModelContext(deleting)
        _ = try KudosBackupService.restore(contents, into: context, defaults: defaults, mode: .merge)
        let links = try context.fetch(FetchDescriptor<Kudos.Bookmark>())
        #expect(links.map(\.title) == ["Two"])
        #expect(links.first?.id == BookmarkIdentity.ownID(
            for: "b", title: "Two", dateAdded: added, sharedID: shared
        ))
    }

    /// Reviewer's case: the same link's date rounds to another second on the second device,
    /// so the two devices renumber it to two ids of one group. A merge added it twice.
    @Test func aLinkTwoDevicesRenumberedApartIsNotAddedTwice() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let suite = "LibraryStoreOpenerTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let shared = UUID()
        func device(_ name: String, alphaSeconds: Double) throws -> ModelContainer {
            let storeURL = directory.appendingPathComponent("\(name).store")
            try writeFixture(types: LibraryStoreOpener.modelTypes, at: storeURL) { context in
                for (title, url, seconds) in [("Alpha", "a", alphaSeconds), ("Beta", "b", 50.0)] {
                    let link = Kudos.Bookmark(title: title, urlString: url)
                    link.id = shared
                    link.dateAdded = Date(timeIntervalSince1970: seconds)
                    context.insert(link)
                }
            }
            return try openedContainer(storeURL)
        }
        let first = try device("First", alphaSeconds: 100.9)
        let second = try device("Second", alphaSeconds: 101.2)
        let alphaIDs = try [first, second].map { container in
            try ModelContext(container).fetch(FetchDescriptor<Kudos.Bookmark>()).first { $0.title == "Alpha" }?.id
        }
        #expect(alphaIDs[0] != alphaIDs[1])
        let contents = try KudosBackupService.makeContents(
            works: [], bookmarks: ModelContext(first).fetch(FetchDescriptor<Kudos.Bookmark>()),
            fonts: [], readingQueues: [], defaults: defaults
        )
        let context = ModelContext(second)
        _ = try KudosBackupService.restore(contents, into: context, defaults: defaults, mode: .merge)
        #expect(try context.fetch(FetchDescriptor<Kudos.Bookmark>()).map(\.title).sorted() == ["Alpha", "Beta"])
    }

    /// Traps on a repeated id, so a search that came back twice cannot pass.
    private func savedSearches(in container: ModelContainer) throws -> [UUID: Rescue.Row] {
        let searches = try ModelContext(container).fetch(FetchDescriptor<SavedSearch>())
        return Dictionary(uniqueKeysWithValues: searches.map {
            ($0.id, Rescue.Row(id: $0.id, name: $0.name, dateAdded: $0.dateAdded, filters: $0.filters))
        })
    }

    @discardableResult
    private func writeMainStore(at url: URL, searches count: Int) throws -> [UUID: Rescue.Row] {
        var expected: [UUID: Rescue.Row] = [:]
        try writeFixture(types: MainStoreSchema.types, at: url) { context in
            let work = MainStoreSchema.SavedWork(title: "Kept", author: "A")
            work.wordCount = 1234
            let tag = MainStoreSchema.Tag(name: "T")
            let shelf = MainStoreSchema.WorkCollection(name: "Shelf")
            let queue = MainStoreSchema.ReadingQueue(name: "Queue")
            context.insert(work)
            context.insert(MainStoreSchema.SavedWork(title: "Other", author: "B"))
            context.insert(tag)
            context.insert(shelf)
            context.insert(queue)
            work.tags = [tag]
            work.collections = [shelf]
            context.insert(MainStoreSchema.ReadingQueueMembership(queue: queue, work: work, note: "N"))
            context.insert(MainStoreSchema.CustomFont(name: "Font"))
            context.insert(MainStoreSchema.SyncTombstone(sourceURL: "gone"))
            for index in 0..<3 {
                context.insert(MainStoreSchema.Bookmark(title: "Link \(index)", urlString: "u\(index)"))
            }
            for index in 0..<count {
                let (old, current) = mainFilters(index)
                let search = LanguageEnumStoreSchema.SavedSearch(name: "Search \(index)", filters: old)
                search.dateAdded = Date(timeIntervalSinceReferenceDate: 700_000_000.123_456 + Double(index))
                context.insert(search)
                expected[search.id] = Rescue.Row(
                    id: search.id, name: search.name, dateAdded: search.dateAdded, filters: current
                )
            }
        }
        return expected
    }

    /// The first search sets every field `main` had, the second none of them.
    private func mainFilters(_ index: Int) -> (LanguageEnumStoreSchema.Filters, AO3SearchFilters) {
        var old = LanguageEnumStoreSchema.Filters()
        if index == 1 { return (old, AO3SearchFilters()) }
        if index > 1 {
            let languages: [LanguageEnumStoreSchema.Language] = [.english, .portuguese, .filipino, .chinese]
            old.query = "query \(index)"
            old.language = languages[index % languages.count]
            return (old, AO3SearchFilters(query: old.query, language: .init(id: old.language.rawValue)))
        }
        old.query = "slow \"burn\" é"
        old.fandom = "Naruto,Bleach"
        old.characters = "c"
        old.relationships = "r"
        old.additionalTags = "t"
        old.excludedFandoms = "xf"
        old.excludedCharacters = "xc"
        old.excludedRelationships = "xr"
        old.excludedAdditionalTags = "xt"
        old.rating = .teen
        old.ratingMatch = .orHigher
        old.includeNotRated = false
        old.warnings = [.violence, .death]
        old.excludedWarnings = [.nonCon]
        old.categories = [.ff, .gen]
        old.excludedCategories = [.mm]
        old.crossover = .exclude
        old.completion = .complete
        old.wordsFrom = "100"
        old.wordsTo = "9,000"
        old.updated = .sixMonths
        old.language = .french
        old.sort = .kudos
        return (old, AO3SearchFilters(
            query: "slow \"burn\" é", fandom: "Naruto,Bleach", characters: "c", relationships: "r",
            additionalTags: "t", excludedFandoms: "xf", excludedCharacters: "xc",
            excludedRelationships: "xr", excludedAdditionalTags: "xt", rating: .teen,
            ratingMatch: .orHigher, includeNotRated: false, warnings: [.violence, .death],
            excludedWarnings: [.nonCon], categories: [.ff, .gen], excludedCategories: [.mm],
            crossover: .exclude, completion: .complete, wordsFrom: "100", wordsTo: "9,000",
            updated: .sixMonths, language: .init(id: "fr"), sort: .kudos
        ))
    }
}
