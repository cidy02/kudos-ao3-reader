import CoreData
import CryptoKit
import Foundation
import SQLite3
import SwiftData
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
    @Test func unloadableDirectoryReturnsNewerVersionAndKeepsBytes() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data("do not touch".utf8).write(to: directory.appendingPathComponent("marker.txt"))
        let before = try digest(directory)
        let outcome = MyApp.openLaunchStore(storeURL: directory)
        let after = try digest(directory)
        #expect(before == after)
        switch outcome {
        case .newerVersion:
            break
        case .opened:
            Issue.record("opened a directory that is not a store")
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
        case .opened:
            Issue.record("opened a store written with a newer schema")
        }
    }

    /// Release B adds defaulted attributes on existing entities and no new
    /// entity. This store is Release A's schema plus one such column on
    /// `SavedWork`. The pre-fix opener lightweight-migrates that column away.
    @Test func addedAttributeStoreReturnsNewerVersionAndKeepsTheColumn() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        try writeStoreWithExtraSavedWorkColumn(at: storeURL)
        try expectIncompatible(storeURL)
        let before = try digest(directory)
        let outcome = MyApp.openLaunchStore(storeURL: storeURL)
        let after = try digest(directory)
        #expect(before == after)
        #expect(try savedWorkHasColumn(named: addedSavedWorkColumn, at: storeURL))
        switch outcome {
        case .newerVersion:
            break
        case .opened:
            Issue.record("opened a store that has a column this schema lacks")
        }
    }

    @Test func normalStoreOpensAndReopens() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Library.store")
        try writeCurrentStore(at: storeURL)
        switch MyApp.openLaunchStore(storeURL: storeURL) {
        case .newerVersion:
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
        case .newerVersion:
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
        case .newerVersion:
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
    private func writeOlderAttributeStore(at url: URL) throws {
        let types: [any PersistentModel.Type] = LibraryStoreOpener.modelTypes.map { type in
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

    /// A store this schema just wrote, then one extra defaulted column and a
    /// different `SavedWork` version hash. The hash has to differ: a matching
    /// hash takes the compatible path and never looks at columns.
    private func writeStoreWithExtraSavedWorkColumn(at url: URL) throws {
        try writeReleaseARows(at: url)
        try addColumnToSavedWork(at: url)
        try flipSavedWorkModelHash(at: url)
    }

    private func writeReleaseARows(at url: URL) throws {
        let schema = LibraryStoreOpener.schema
        let configuration = ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)
        context.insert(SavedWork(title: "Kept", author: "A"))
        try context.save()
    }

    private func addColumnToSavedWork(at url: URL) throws {
        let db = try openSQLite(url)
        defer { sqlite3_close(db) }
        try sqliteExecute(db, "PRAGMA wal_checkpoint(TRUNCATE)")
        let table = try savedWorkTable(db)
        try sqliteExecute(
            db,
            "ALTER TABLE \"\(table)\" ADD COLUMN \(addedSavedWorkColumn) INTEGER DEFAULT 0"
        )
    }

    private func flipSavedWorkModelHash(at url: URL) throws {
        var metadata = try NSPersistentStoreCoordinator.metadataForPersistentStore(
            ofType: NSSQLiteStoreType, at: url
        )
        guard var hashes = hashDictionary(metadata[NSStoreModelVersionHashesKey]) else {
            throw StoreFixtureError("version hashes were \(String(describing: metadata[NSStoreModelVersionHashesKey]))")
        }
        let key = try #require(
            hashes.keys.first { $0 == "SavedWork" },
            "SavedWork hash missing from \(hashes.keys.sorted())"
        )
        guard var data = hashes[key] as? Data, !data.isEmpty else {
            throw StoreFixtureError("SavedWork hash was \(String(describing: hashes[key]))")
        }
        data[0] ^= 0xFF
        hashes[key] = data
        metadata[NSStoreModelVersionHashesKey] = hashes
        try NSPersistentStoreCoordinator.setMetadata(
            metadata, forPersistentStoreOfType: NSSQLiteStoreType, at: url
        )
    }

    private func hashDictionary(_ raw: Any?) -> [String: Any]? {
        if let hashes = raw as? [String: Any] { return hashes }
        if let hashes = raw as? [String: Data] {
            return hashes.reduce(into: [:]) { $0[$1.key] = $1.value }
        }
        return nil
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
            if columns.contains("ZTITLE"), columns.contains("ZWORDCOUNT") {
                return table
            }
        }
        throw StoreFixtureError("no SavedWork table in \(tables)")
    }

    private func columnNames(_ db: OpaquePointer, table: String) throws -> [String] {
        guard sqliteIdentifier(table) else { throw CocoaError(.fileReadCorruptFile) }
        return try sqliteTextColumn(db, "PRAGMA table_info(\"\(table)\")", column: 1)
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

    private func sqliteExecute(_ db: OpaquePointer, _ sql: String) throws {
        var error: UnsafeMutablePointer<CChar>?
        let status = sqlite3_exec(db, sql, nil, nil, &error)
        if status != SQLITE_OK {
            let message = error.map { String(cString: $0) } ?? "sqlite \(status)"
            sqlite3_free(error)
            throw StoreFixtureError(message)
        }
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
