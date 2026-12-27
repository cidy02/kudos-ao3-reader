import CoreData
import CryptoKit
import Foundation
import os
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

/// Calls `MyApp.openLaunchStore`, which `LibraryLaunch.shared` calls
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
        case .opened, .newerVersion, .outOfSpace, .cannotMoveSavedSearch:
            Issue.record("opened a directory, or called it newer")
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
        case .opened, .notOpened, .outOfSpace, .cannotMoveSavedSearch:
            Issue.record("opened a store written with a newer schema")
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
        case .opened, .notOpened, .outOfSpace, .cannotMoveSavedSearch:
            Issue.record("opened a store that has a column this schema lacks")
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
        case .opened, .notOpened, .outOfSpace, .cannotMoveSavedSearch:
            Issue.record("opened a newer store that still had a WAL frame")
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
        case .newerVersion, .notOpened, .outOfSpace, .cannotMoveSavedSearch:
            Issue.record("refused an older store because it had a WAL frame")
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
        case .newerVersion, .notOpened, .outOfSpace, .cannotMoveSavedSearch:
            Issue.record("refused a store this schema just wrote")
        case .opened(let container):
            let titles = try ModelContext(container).fetch(FetchDescriptor<SavedWork>()).map(\.title)
            #expect(titles == ["Kept"])
        }
    }

    @Test func olderAttributeStoreOpensAndKeepsRows() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        try writeOlderAttributeStore(at: storeURL)
        try expectIncompatible(storeURL)
        switch MyApp.openLaunchStore(storeURL: storeURL) {
        case .newerVersion, .notOpened, .outOfSpace, .cannotMoveSavedSearch:
            Issue.record("refused a store whose ReadingSession lacks a later attribute")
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
        case .newerVersion, .notOpened, .outOfSpace, .cannotMoveSavedSearch:
            Issue.record("refused a store that only lacks an entity this schema adds")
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
    /// copy taken while that connection was still open.
    private func leaveUncheckpointedFrame(at url: URL, extra: String = "") throws {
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
        try exec("UPDATE ZSAVEDWORK SET ZTITLE = 'WALFRAME';")
        guard sqlite3_changes(db) > 0 else {
            throw StoreFixtureError("update matched no SavedWork row")
        }
        try exec(extra)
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

    /// KNOWN LIMIT, not a wish. Before 5f0717763 `filters` had no `title`, and Core
    /// Data cannot fill that mandatory column for a row that exists, so SwiftData
    /// throws. The app before T-677 trapped here. The store must stay unchanged until
    /// a real migration exists; when one does, this test should fail and be replaced.
    @Test func searchesSavedBeforeFilterTitleCannotMigrateAndKeepBytes() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let enumURL = directory.appendingPathComponent("Enum.store")
        try writeFixture(types: [LanguageEnumStoreSchema.SavedSearch.self], at: enumURL) {
            var filters = LanguageEnumStoreSchema.Filters()
            filters.query = "slow burn"
            filters.language = .french
            $0.insert(LanguageEnumStoreSchema.SavedSearch(name: "Mine", filters: filters))
        }
        try expectClosed(.cannotMoveSavedSearch, try expectNotOpenedUnchanged(enumURL, in: directory))
        let titleURL = directory.appendingPathComponent("TitleOnly.store")
        try writeFixture(types: [LanguageTitleOnlyStoreSchema.SavedSearch.self], at: titleURL) {
            var filters = LanguageTitleOnlyStoreSchema.Filters()
            filters.query = "slow burn"
            $0.insert(LanguageTitleOnlyStoreSchema.SavedSearch(name: "Mine", filters: filters))
        }
        try expectClosed(.cannotMoveSavedSearch, try expectNotOpenedUnchanged(titleURL, in: directory))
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
        try expectClosed(
            .outOfSpace, try expectNotOpenedUnchanged(storeURL, in: directory, copyStore: fullDisk)
        )
        let context = try ModelContext(openedContainer(storeURL))
        #expect(try context.fetch(FetchDescriptor<SavedWork>()).map(\.title) == ["Kept"])
        #expect(try context.fetch(FetchDescriptor<ReadingSession>()).map(\.durationSeconds) == [600])
    }

    @Test func fileThatIsNotAStoreIsNotOpenedAndKeepsBytes() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        try Data(repeating: 7, count: 8192).write(to: storeURL)
        try expectClosed(.notOpened, try expectNotOpenedUnchanged(storeURL, in: directory))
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

    /// Stop a first launch, start it, stop it again during the commit. The WAL
    /// then has frames and no commit record. A kill that rewrites the header salt
    /// first makes those frames' salts disagree. SQLite ignores them. Try Again opens.
    @Test(arguments: [false, true])
    func firstLaunchStoppedTwiceOpens(saltMismatches: Bool) throws {
        let (url, directory) = try twiceStoppedFirstLaunch(saltMismatches: saltMismatches, dropCommit: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(try tableCount(url) == 0)
        try writeCurrentStore(at: url)
    }

    /// The same two stops, but the commit record was written. Salt mismatch does
    /// not make that a first launch: the WAL may be the only copy of the library.
    @Test func twiceStoppedLaunchWithACommitMarkIsNotOpenedAndKeepsBytes() throws {
        let (url, directory) = try twiceStoppedFirstLaunch(saltMismatches: true, dropCommit: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        try expectNotOpenedUnchanged(url, in: directory)
    }

    /// `LibraryLaunch` is what `MyApp` opens with. On the main thread this fails.
    @Test func launchCheckLeavesTheMainThread() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        let onMain = OSAllocatedUnfairLock(initialState: true)
        let launch = LibraryLaunch {
            onMain.withLock { $0 = Thread.isMainThread }
            return MyApp.openLaunchStore(storeURL: storeURL)
        }
        guard case .opened = await launch.start().value else {
            Issue.record("the launch check did not open a new library")
            return
        }
        #expect(!onMain.withLock { $0 })
    }

    /// `init`, a window and the background sync, then two Try Again presses: one
    /// open each time. An open that is never let go gives up after ten seconds.
    @Test func oneOpenServesTheFirstLaunchAndTheRetry() async {
        let opens = OSAllocatedUnfairLock(initialState: 0)
        let release = DispatchSemaphore(value: 0)
        let launch = LibraryLaunch {
            opens.withLock { $0 += 1 }
            _ = release.wait(timeout: .now() + 10)
            return .notOpened
        }
        for round in 1 ... 2 {
            let first = launch.start(retrying: round == 2)
            let second = launch.start(retrying: round == 2)
            let background = launch.start()
            release.signal()
            #expect(await first.value.failure == .notOpened)
            #expect(await second.value.failure == .notOpened)
            #expect(await background.value.failure == .notOpened)
            #expect(opens.withLock { $0 } == round)
        }
        #expect(await launch.container() == nil)
        #expect(opens.withLock { $0 } == 2)
    }

    /// Two windows show the closed screen and one Try Again opens the library. The
    /// other window's Try Again gets that library: no second open, no second migration.
    @Test func aSecondTryAgainShowsTheLibraryTheFirstOneOpened() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        try writeOlderAttributeStore(at: storeURL)
        let opens = OSAllocatedUnfairLock(initialState: 0)
        let launch = LibraryLaunch {
            let count = opens.withLock { count -> Int in
                count += 1
                return count
            }
            return count == 1 ? .notOpened : MyApp.openLaunchStore(storeURL: storeURL)
        }
        #expect(await launch.start().value.failure == .notOpened)
        let first = try #require(await launch.start(retrying: true).value.container)
        let again = launch.start(retrying: true)
        #expect(launch.outcome?.container === first, "the open library left the screen")
        let second = try #require(await again.value.container)
        #expect(second === first)
        #expect(await launch.container() === first)
        #expect(opens.withLock { $0 } == 2)
        #expect(try ModelContext(second).fetch(FetchDescriptor<SavedWork>()).map(\.title) == ["Kept"])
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
    @Test func backgroundSyncFindsTheLibraryOnlyOnceARetryOpensIt() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        try writeOlderAttributeStore(at: storeURL)
        let diskIsFull = OSAllocatedUnfairLock(initialState: true)
        let launch = LibraryLaunch {
            guard diskIsFull.withLock({ $0 }) else { return MyApp.openLaunchStore(storeURL: storeURL) }
            return LibraryStoreOpener.open(storeURL: storeURL) { _, _ in throw CocoaError(.fileWriteOutOfSpace) }
        }
        var scheduled = 0
        func run() async -> ModelContext? {
            await FolderSyncBackgroundTask.begin(
                library: { await launch.container() }, scheduleNext: { scheduled += 1 }
            )
        }
        #expect(await launch.start().value.failure == .outOfSpace)
        let closed = try digest(directory)
        #expect(await run() == nil)
        #expect(scheduled == 0)
        #expect(try digest(directory) == closed)

        diskIsFull.withLock { $0 = false }
        launch.start(retrying: true)
        let context = try #require(await run())
        #expect(scheduled == 1)
        #expect(try context.fetch(FetchDescriptor<SavedWork>()).map(\.title) == ["Kept"])

        #expect(LibraryStoreOpenOutcome.newerVersion.container == nil)
        #expect(LibraryStoreOpenOutcome.notOpened.container == nil)
        #expect(LibraryStoreOpenOutcome.outOfSpace.container == nil)
        #expect(LibraryStoreOpenOutcome.cannotMoveSavedSearch.container == nil)
    }

    /// Both windows show the retry opening, even after the first result is awaited.
    @Test func retryShowsOpeningInBothWindowsUntilSecondOpenEnds() async throws {
        let opens = OSAllocatedUnfairLock(initialState: 0)
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let launch = LibraryLaunch {
            let count = opens.withLock { count -> Int in
                count += 1
                return count
            }
            guard count > 1 else { return .notOpened }
            _ = release.wait(timeout: .now() + 20)
            return .outOfSpace
        }
        let firstOpen = launch.start()
        let one = try SweepWindow(root: AnyView(LibraryWindow(launch: launch)))
        defer { one.close() }
        let other = try SweepWindow(root: AnyView(LibraryWindow(launch: launch)))
        defer { other.close() }
        for window in [one, other] {
            let closed = try await window.read(until: LibraryNotOpenedScreen.title, attempts: 20)
            #expect(closed.contains(LibraryNotOpenedScreen.title))
        }
        #expect(try await other.activate(LibraryNotOpenedScreen.retryTitle))
        #expect(await firstOpen.value.failure == .notOpened)
        for window in [one, other] {
            let opening = try await window.read(until: LibraryOpeningScreen.title, attempts: 20)
            #expect(opening.contains(LibraryOpeningScreen.title))
            #expect(!opening.contains(LibraryNotOpenedScreen.title))
        }
        release.signal()
        for window in [one, other] {
            let full = try await window.read(until: "out of space", attempts: 20)
            #expect(full.contains("out of space"))
        }
        #expect(opens.withLock { $0 } == 2)
    }

    /// Two windows open the same library. The file one of them got before is asked
    /// about there and nowhere else. A file, because opening a link contacts AO3.
    @Test func aHeldURLOpensOnlyInTheWindowThatGotIt() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("Held.txt")
        try Data("A held file".utf8).write(to: file)
        let suite = "LibraryStoreOpenerTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "hasCompletedOnboarding")
        defaults.set(true, forKey: FolderSyncOnboardingState.permanentlyDismissedKey)
        let changelogKey = "lastSeenChangelogVersion"
        let previousChangelog = UserDefaults.standard.object(forKey: changelogKey)
        Changelog.markSeen()
        defer { UserDefaults.standard.set(previousChangelog, forKey: changelogKey) }
        let release = DispatchSemaphore(value: 0)
        let launch = LibraryLaunch {
            _ = release.wait(timeout: .now() + 20)
            return MyApp.openLaunchStore(inMemory: true)
        }
        let opening = launch.start()
        var receive: ((URL) -> Void)?
        // The window that got the file is shown last, so the other has every chance to take it.
        let other = try SweepWindow(root: AnyView(LibraryWindow(launch: launch).defaultAppStorage(defaults)))
        defer { other.close() }
        let receiver = try SweepWindow(
            root: AnyView(LibraryWindow(launch: launch, registerURLReceiver: { receive = $0 })
                .defaultAppStorage(defaults))
        )
        defer { receiver.close() }
        let screen = try await receiver.read(until: LibraryOpeningScreen.title, attempts: 20)
        #expect(screen.contains(LibraryOpeningScreen.title))
        let deliver = try #require(receive)
        deliver(file)
        release.signal()
        #expect(await opening.value.container != nil)
        let asked = try await receiver.read(until: "Confirm Import", attempts: 40, minimumSheetDepth: 1)
        #expect(asked.contains("Confirm Import"))
        let quiet = try await other.read(attempts: 5)
        #expect(quiet.sheetDepth == 0)
        #expect(!quiet.contains("Confirm Import"))
        #expect(try await receiver.activate("Cancel"))
        try await receiver.waitForSheetDepth(0)
        let after = try await receiver.read(attempts: 5)
        #expect(!after.contains("Confirm Import"))
    }

    /// The window `MyApp` shows for each closed outcome, and a press on Try Again.
    @Test func onlyTheNotOpenedScreenOffersToTryAgain() async throws {
        var retries = 0
        let failed = try SweepWindow(root: AnyView(LibraryStoreOpener.root(.notOpened) { retries += 1 }))
        do {
            defer { failed.close() }
            let screen = try await failed.read(until: LibraryNotOpenedScreen.title, attempts: 20)
            #expect(screen.contains(LibraryNotOpenedScreen.title))
            #expect(screen.contains(LibraryStoreOpenOutcome.notOpened.closedExplanation ?? ""))
            #expect(!screen.contains("free"))
            #expect(!screen.contains("space"))
            #expect(!screen.contains(LibraryNewerVersionScreen.title))
            #expect(try await failed.activate(LibraryNotOpenedScreen.retryTitle))
            #expect(retries == 1)
        }
        let full = try SweepWindow(root: AnyView(LibraryStoreOpener.root(.outOfSpace) { retries += 1 }))
        do {
            defer { full.close() }
            let screen = try await full.read(until: "out of space", attempts: 20)
            #expect(screen.contains(LibraryStoreOpenOutcome.outOfSpace.closedExplanation ?? ""))
            #expect(try await full.activate(LibraryNotOpenedScreen.retryTitle))
            #expect(retries == 2)
        }
        let search = try SweepWindow(root: AnyView(LibraryStoreOpener.root(.cannotMoveSavedSearch) { retries += 1 }))
        do {
            defer { search.close() }
            let screen = try await search.read(until: "saved search", attempts: 20)
            #expect(screen.contains(LibraryStoreOpenOutcome.cannotMoveSavedSearch.closedExplanation ?? ""))
            #expect(!screen.contains("free"))
            #expect(!screen.contains("space"))
            #expect(!screen.contains("Mine"))
            #expect(!screen.contains(LibraryNotOpenedScreen.retryTitle))
            #expect(retries == 2)
        }
        let opening = try SweepWindow(root: AnyView(LibraryOpeningScreen()))
        do {
            defer { opening.close() }
            let screen = try await opening.read(until: LibraryOpeningScreen.title, attempts: 20)
            #expect(screen.contains(LibraryOpeningScreen.title))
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

    /// A first launch stopped during its rollback journal, started again, and stopped
    /// during the commit of the next transaction. This SQLite writes WAL frames at
    /// commit, so the copy is taken then and, when `dropCommit` is set, cut before
    /// the frame that carries the commit size. What remains never committed.
    /// `saltMismatches` rewrites the header salt, which a kill can do before that
    /// commit survives. The `-shm` is dropped: SQLite rebuilds it, and the one taken
    /// mid-commit is not durable.
    private func twiceStoppedFirstLaunch(saltMismatches: Bool, dropCommit: Bool) throws -> (URL, URL) {
        let directory = try makeDirectory()
        let liveURL = directory.appendingPathComponent("Library.store")
        try Data().write(to: liveURL)
        let db = try openSQLite(liveURL)
        defer { sqlite3_close(db) }
        guard sqlite3_exec(db, "BEGIN; CREATE TABLE T(A);", nil, nil, nil) == SQLITE_OK else {
            throw StoreFixtureError(String(cString: sqlite3_errmsg(db)))
        }
        let first = directory.appendingPathComponent("first", isDirectory: true)
        try copyFixtureStore(from: liveURL, to: first)
        let restarted = first.appendingPathComponent("Library.store")
        let db2 = try openSQLite(restarted)
        defer { sqlite3_close(db2) }
        func exec(_ sql: String) throws {
            guard sqlite3_exec(db2, sql, nil, nil, nil) == SQLITE_OK else {
                throw StoreFixtureError("\(String(cString: sqlite3_errmsg(db2))): \(sql)")
            }
        }
        try exec("PRAGMA journal_mode=WAL;")
        guard try pragma(db2, "PRAGMA journal_mode") == "wal" else {
            throw StoreFixtureError("second launch did not turn WAL on")
        }
        try exec("PRAGMA wal_autocheckpoint=0;")
        let rolledBack = try Data(contentsOf: restarted)
        guard rolledBack.count <= 4096 else {
            throw StoreFixtureError("rolled-back store is \(rolledBack.count) bytes")
        }
        try exec("BEGIN;")
        for index in 0 ..< 4 {
            try exec("CREATE TABLE U\(index)(A);")
            try exec("INSERT INTO U\(index) VALUES (zeroblob(20000));")
        }
        try exec("COMMIT;")
        let second = directory.appendingPathComponent("second", isDirectory: true)
        try copyFixtureStore(from: restarted, to: second)
        let url = second.appendingPathComponent("Library.store")
        try rolledBack.write(to: url)
        let shm = URL(fileURLWithPath: url.path + "-shm")
        if FileManager.default.fileExists(atPath: shm.path) {
            try FileManager.default.removeItem(at: shm)
        }
        if dropCommit { try dropWALCommitFrames(at: url) }
        let commits = try walCommitSizes(url)
        if dropCommit {
            guard commits.allSatisfy({ $0 == 0 }) else {
                throw StoreFixtureError("commit record survived \(commits)")
            }
        } else {
            guard commits.contains(where: { $0 != 0 }) else {
                throw StoreFixtureError("wal has no commit record \(commits)")
            }
        }
        if saltMismatches { try mismatchWALSalt(at: url) }
        return (url, directory)
    }

    /// Cut the WAL at the first frame whose commit size is not 0. Earlier frames
    /// are what a commit had written when the process was killed.
    private func dropWALCommitFrames(at url: URL) throws {
        let walURL = URL(fileURLWithPath: url.path + "-wal")
        var wal = try Data(contentsOf: walURL)
        let pageSize = Int(bigEndian(wal, 8))
        var frame = 32
        var end = 32
        while frame + 24 + pageSize <= wal.count {
            if bigEndian(wal, frame + 4) != 0 { break }
            frame += 24 + pageSize
            end = frame
        }
        guard end > 32 else { throw StoreFixtureError("no frame before the commit record") }
        wal.removeSubrange(end ..< wal.count)
        try wal.write(to: walURL)
    }

    private func pragma(_ db: OpaquePointer, _ sql: String) throws -> String {
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement,
              sqlite3_step(statement) == SQLITE_ROW, let text = sqlite3_column_text(statement, 0) else {
            throw StoreFixtureError("no result for \(sql)")
        }
        return String(cString: text)
    }

    private func walCommitSizes(_ url: URL) throws -> [UInt32] {
        let wal = try Data(contentsOf: URL(fileURLWithPath: url.path + "-wal"))
        guard wal.count >= 32 else { throw StoreFixtureError("wal is \(wal.count) bytes") }
        let magic = bigEndian(wal, 0) & ~1
        guard magic == 0x377F_0682 else { throw StoreFixtureError("wal magic \(magic)") }
        let pageSize = Int(bigEndian(wal, 8))
        guard pageSize >= 512, pageSize <= 65536, pageSize & (pageSize - 1) == 0 else {
            throw StoreFixtureError("wal page \(pageSize)")
        }
        var sizes: [UInt32] = []
        var frame = 32
        while frame + 24 + pageSize <= wal.count {
            sizes.append(bigEndian(wal, frame + 4))
            frame += 24 + pageSize
        }
        guard !sizes.isEmpty else { throw StoreFixtureError("wal has no full frame (\(wal.count) bytes)") }
        return sizes
    }

    private func bigEndian(_ data: Data, _ offset: Int) -> UInt32 {
        data[offset ..< offset + 4].reduce(0) { $0 << 8 | UInt32($1) }
    }

    private func mismatchWALSalt(at url: URL) throws {
        let walURL = URL(fileURLWithPath: url.path + "-wal")
        var wal = try Data(contentsOf: walURL)
        wal[16] ^= 0xFF
        try wal.write(to: walURL)
    }

    private func tableCount(_ url: URL) throws -> Int {
        var db: OpaquePointer?
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
            if db != nil { sqlite3_close(db) }
            throw StoreFixtureError("readonly open \(url.lastPathComponent)")
        }
        defer { sqlite3_close(db) }
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(
            db, "SELECT count(*) FROM sqlite_master WHERE type = 'table'", -1, &statement, nil
        ) == SQLITE_OK, let statement, sqlite3_step(statement) == SQLITE_ROW else {
            throw StoreFixtureError(String(cString: sqlite3_errmsg(db)))
        }
        return Int(sqlite3_column_int(statement, 0))
    }

    private func expectClosed(
        _ failure: LibraryStoreOpenOutcome.Failure,
        _ outcome: LibraryStoreOpenOutcome
    ) {
        #expect(outcome.failure == failure)
        #expect(outcome.container == nil)
        let text = outcome.closedExplanation ?? ""
        switch failure {
        case .outOfSpace:
            #expect(text.contains("Free"))
            #expect(text.contains("space"))
            #expect(outcome.offersRetry)
        case .cannotMoveSavedSearch:
            #expect(!text.contains("free") && !text.contains("Free") && !text.contains("space"))
            #expect(!outcome.offersRetry)
        case .notOpened:
            #expect(!text.contains("free") && !text.contains("Free") && !text.contains("space"))
            #expect(outcome.offersRetry)
        }
    }

    @discardableResult
    private func expectNotOpenedUnchanged(
        _ url: URL, in directory: URL, copyStore: ((URL, URL) throws -> Void)? = nil
    ) throws -> LibraryStoreOpenOutcome {
        let before = try digest(directory)
        let outcome = LibraryStoreOpener.open(storeURL: url, copyStore: copyStore)
        let after = try digest(directory)
        #expect(before == after)
        if outcome.failure == nil {
            Issue.record("\(url.lastPathComponent) was opened, or called newer")
        }
        return outcome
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
