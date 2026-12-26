import CoreData
import Foundation
import OSLog
import SQLite3
import SwiftData

/// `SavedSearch` as every `main` build stored it (bfd6b3d67 on). `filters.language`
/// was one code column and `filters` had no `title`, which Core Data cannot fill for a
/// row that exists. Frozen: never edit it to follow the app's models. `language` must
/// stay this enum: declared as `String?` it reads every language as nil, with no error.
enum MainStoreShape {
    nonisolated enum Language: String, Codable {
        case any = ""
        case english = "en"
        case spanish = "es"
        case french = "fr"
        case german = "de"
        case chinese = "zh"
        case japanese = "ja"
        case korean = "ko"
        case russian = "ru"
        case portuguese = "ptBR"
        case italian = "it"
        case arabic = "ar"
        case indonesian = "id"
        case dutch = "nl"
        case polish = "pl"
        case filipino = "fil"
        case hindi = "hi"
        case thai = "th"
        case vietnamese = "vi"
        case turkish = "tr"
    }

    @Model final class SavedSearch {
        var id: UUID = UUID()
        var name: String = ""
        var dateAdded: Date = Date()
        var filters: Filters = Filters()

        init() {}
    }

    nonisolated struct Filters: Codable {
        var query: String = ""
        var fandom: String = ""
        var characters: String = ""
        var relationships: String = ""
        var additionalTags: String = ""
        var excludedFandoms: String = ""
        var excludedCharacters: String = ""
        var excludedRelationships: String = ""
        var excludedAdditionalTags: String = ""
        var rating: AO3SearchFilters.Rating = .any
        var ratingMatch: AO3SearchFilters.RatingMatch = .exact
        var includeNotRated: Bool = true
        var warnings: Set<AO3SearchFilters.Warning> = []
        var excludedWarnings: Set<AO3SearchFilters.Warning> = []
        var categories: Set<AO3SearchFilters.Category> = []
        var excludedCategories: Set<AO3SearchFilters.Category> = []
        var crossover: AO3SearchFilters.Crossover = .any
        var completion: AO3SearchFilters.Completion = .any
        var wordsFrom: String = ""
        var wordsTo: String = ""
        var updated: AO3SearchFilters.Updated = .any
        var language: Language = .any
        var sort: AO3SearchFilters.Sort = .relevance

        var current: AO3SearchFilters {
            AO3SearchFilters(
                query: query, fandom: fandom, characters: characters, relationships: relationships,
                additionalTags: additionalTags, excludedFandoms: excludedFandoms,
                excludedCharacters: excludedCharacters, excludedRelationships: excludedRelationships,
                excludedAdditionalTags: excludedAdditionalTags, rating: rating, ratingMatch: ratingMatch,
                includeNotRated: includeNotRated, warnings: warnings, excludedWarnings: excludedWarnings,
                categories: categories, excludedCategories: excludedCategories, crossover: crossover,
                completion: completion, wordsFrom: wordsFrom, wordsTo: wordsTo, updated: updated,
                language: AO3SearchFilters.Language(id: language.rawValue), sort: sort
            )
        }
    }
}

/// `SavedSearch` as the redesign builds of 2026-08-05 and 06 stored it (0c71a7307 until
/// 5f0717763): `filters` had no `title`, and `Language` stored a title that its one-value
/// encoder left NULL, so that build could not read its own searches either. Frozen like
/// `MainStoreShape`. `title` is optional here only so the NULL reads: the columns are
/// the same.
enum TitleOnlyStoreShape {
    @Model final class SavedSearch {
        var id: UUID = UUID()
        var name: String = ""
        var dateAdded: Date = Date()
        var filters: Filters = Filters()

        init() {}
    }

    nonisolated struct Language: Codable {
        let id: String
        let title: String?

        init(id: String) {
            self.id = id
            self.title = nil
        }

        init(from decoder: Decoder) throws {
            self.init(id: try decoder.singleValueContainer().decode(String.self))
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            try container.encode(id)
        }
    }

    nonisolated struct Filters: Codable {
        var query: String = ""
        var fandom: String = ""
        var characters: String = ""
        var relationships: String = ""
        var additionalTags: String = ""
        var excludedFandoms: String = ""
        var excludedCharacters: String = ""
        var excludedRelationships: String = ""
        var excludedAdditionalTags: String = ""
        var rating: AO3SearchFilters.Rating = .any
        var ratingMatch: AO3SearchFilters.RatingMatch = .exact
        var includeNotRated: Bool = true
        var warnings: Set<AO3SearchFilters.Warning> = []
        var excludedWarnings: Set<AO3SearchFilters.Warning> = []
        var categories: Set<AO3SearchFilters.Category> = []
        var excludedCategories: Set<AO3SearchFilters.Category> = []
        var crossover: AO3SearchFilters.Crossover = .any
        var completion: AO3SearchFilters.Completion = .any
        var chapterCount: AO3SearchFilters.ChapterCount = .any
        var wordsFrom: String = ""
        var wordsTo: String = ""
        var updated: AO3SearchFilters.Updated = .any
        var language: Language = Language(id: "")
        var sort: AO3SearchFilters.Sort = .relevance

        var current: AO3SearchFilters {
            AO3SearchFilters(
                query: query, fandom: fandom, characters: characters, relationships: relationships,
                additionalTags: additionalTags, excludedFandoms: excludedFandoms,
                excludedCharacters: excludedCharacters, excludedRelationships: excludedRelationships,
                excludedAdditionalTags: excludedAdditionalTags, rating: rating, ratingMatch: ratingMatch,
                includeNotRated: includeNotRated, warnings: warnings, excludedWarnings: excludedWarnings,
                categories: categories, excludedCategories: excludedCategories, crossover: crossover,
                completion: completion, chapterCount: chapterCount, wordsFrom: wordsFrom, wordsTo: wordsTo,
                updated: updated, language: AO3SearchFilters.Language(id: language.id), sort: sort
            )
        }
    }
}

/// Carries the saved searches of a `main` library, or of the 2026-08-05/06 redesign builds
/// (`TitleOnlyStoreShape`), over a migration Core Data refuses (T-691).
/// `LibraryStoreOpener.open` is the only caller: it runs `rehearse` on a copy, then
/// `keepRollbackCopy`, `setAside`, the normal open and `putBack` on the library.
/// Between `setAside` and `putBack` the searches live in a small file beside the store,
/// and `putBack` runs on every launch, so an interrupted run finishes on the next one.
enum MainSavedSearchRescue {
    /// What is already on disk when a test's `step` closure is called.
    enum Step: CaseIterable {
        case copyKept, fileWritten, rowsDeleted, storeMigrated, searchesSaved
    }

    nonisolated struct Row: Codable, Equatable {
        var id: UUID
        var name: String
        var dateAdded: Date
        var filters: AO3SearchFilters
    }

    /// `id` lets the library record that this file was used, see `markUsed`.
    nonisolated struct File: Codable, Equatable {
        var id = UUID()
        var rows: [Row]
    }

    static let rollbackLifetime: TimeInterval = 30 * 24 * 60 * 60

    static func fileURL(for storeURL: URL) -> URL {
        URL(fileURLWithPath: storeURL.path + ".saved-searches.json")
    }

    static func rollbackDirectory(for storeURL: URL) -> URL {
        URL(fileURLWithPath: storeURL.path + ".before-saved-searches", isDirectory: true)
    }

    /// True for exactly the table of one `OldShape`, with at least one row in it. A store
    /// between the shapes has other columns, which a frozen shape would drop without a word.
    static func isNeeded(at copyURL: URL, in directory: URL) throws -> Bool {
        guard let columns = LibraryStoreOpener.sqliteColumns(at: copyURL)?["ZSAVEDSEARCH"],
              try execute("SELECT 1 FROM ZSAVEDSEARCH LIMIT 1", at: copyURL) else { return false }
        let referenceURL = directory.appendingPathComponent("OldSavedSearch.store")
        try withExtendedLifetime(oldContainer(OldShape(columns).model, at: referenceURL)) {}
        let reference = LibraryStoreOpener.sqliteColumns(at: referenceURL)?["ZSAVEDSEARCH"]
        return reference.map(Set.init) == Set(columns)
    }

    /// The two frozen shapes whose rows Core Data cannot migrate. Only `main`'s has a
    /// `ZLANGUAGE` column. `isNeeded` checks the whole table before either is read.
    private enum OldShape {
        case main, titleOnly

        init(_ columns: [LibraryStoreOpener.SQLiteColumn]) {
            self = columns.contains(where: { $0.name == "ZLANGUAGE" }) ? .main : .titleOnly
        }

        var model: any PersistentModel.Type {
            switch self {
            case .main: return MainStoreShape.SavedSearch.self
            case .titleOnly: return TitleOnlyStoreShape.SavedSearch.self
            }
        }
    }

    /// The whole move on a copy. Throws unless every search comes back the same.
    static func rehearse(at copyURL: URL) throws {
        let expected = try setAside(at: copyURL)
        let container = try LibraryStoreOpener.currentContainer(at: copyURL)
        try putBack(into: container, storeURL: copyURL)
        let found = try withExtendedLifetime(container) {
            try ModelContext(container).fetch(FetchDescriptor<SavedSearch>())
                .map { Row(id: $0.id, name: $0.name, dateAdded: $0.dateAdded, filters: $0.filters) }
        }
        guard found.count == expected.count, expected.allSatisfy(found.contains) else {
            throw CocoaError(.coderInvalidValue)
        }
    }

    /// One full copy of the untouched store. It gets its final name only when complete.
    /// A later attempt keeps it: by then the store may have lost its searches.
    static func keepRollbackCopy(of storeURL: URL, freeBytes: Int? = nil) throws {
        if let age = rollbackCopyAge(of: storeURL), age < rollbackLifetime { return }
        let manager = FileManager.default
        try requireRoom(1, for: storeURL, freeBytes: freeBytes)
        let final = rollbackDirectory(for: storeURL)
        let partial = URL(fileURLWithPath: final.path + ".partial", isDirectory: true)
        try? manager.removeItem(at: partial)
        do {
            try manager.createDirectory(at: partial, withIntermediateDirectories: false)
            try LibraryStoreOpener.copyStoreFiles(
                from: storeURL, to: partial.appendingPathComponent(storeURL.lastPathComponent)
            )
            if manager.fileExists(atPath: final.path) { try manager.removeItem(at: final) }
            try manager.moveItem(at: partial, to: final)
        } catch {
            try? manager.removeItem(at: partial)
            throw error
        }
    }

    /// What `requireRoom` throws. The one failure `LibraryStoreOpener` shows as
    /// `.outOfSpace`: any other full disk is `.notOpened`.
    nonisolated struct NoRoom: Error {}

    /// Throws `NoRoom` unless more than `copies` times the store's size is free beside
    /// it. The free space counts what iOS would clear for it, as the plain capacity key
    /// does not.
    static func requireRoom(_ copies: Int, for storeURL: URL, freeBytes: Int? = nil) throws {
        let manager = FileManager.default
        let size = try ["", "-wal", "-shm", "-journal"].map { storeURL.path + $0 }
            .filter(manager.fileExists)
            .reduce(0) { try $0 + (manager.attributesOfItem(atPath: $1)[.size] as? Int ?? 0) }
        let free = try freeBytes ?? Int(storeURL.deletingLastPathComponent()
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage ?? 0)
        guard free > copies * size else { throw NoRoom() }
    }

    static func removeExpiredRollbackCopy(of storeURL: URL) {
        guard let age = rollbackCopyAge(of: storeURL), age >= rollbackLifetime else { return }
        try? FileManager.default.removeItem(at: rollbackDirectory(for: storeURL))
    }

    /// Nil when there is no copy.
    private static func rollbackCopyAge(of storeURL: URL) -> TimeInterval? {
        let path = rollbackDirectory(for: storeURL).path
        let created = try? FileManager.default.attributesOfItem(atPath: path)[.creationDate] as? Date
        return created.map { Date().timeIntervalSince($0) }
    }

    /// Writes the old rows to the file, checks the file, then deletes the rows. When the
    /// table changed after it was read, the rows stay and are exported again. A table that
    /// keeps changing is refused with every row still in it. The file is read again after
    /// the table on each try: another copy of Kudos opening the library at the same time
    /// writes its file before it deletes the rows, so a table found empty has them there.
    /// The file this call wrote is not read back: it holds what this call read, and a
    /// search deleted from the table since would come back.
    @discardableResult
    static func setAside(at storeURL: URL, step: (Step) -> Void = { _ in }) throws -> [Row] {
        var earlier: [Row] = []
        var written: UUID?
        for _ in 1...3 {
            let exported = try oldRows(at: storeURL)
            if let found = try earlierFile(beside: storeURL), found.id != written {
                let known = Set(earlier.map(\.id))
                earlier += found.rows.filter { !known.contains($0.id) }
            }
            var rows = exported.rows
            let ids = Set(rows.map(\.id))
            rows += earlier.filter { !ids.contains($0.id) }
            let contents = File(rows: rows)
            try write(contents, to: fileURL(for: storeURL))
            written = contents.id
            step(.fileWritten)
            if try deleteRows(ifStill: exported.raw, at: storeURL) {
                step(.rowsDeleted)
                return rows
            }
        }
        throw CocoaError(.fileWriteUnknown)
    }

    /// A file from an earlier run or another copy of Kudos. Nil for none, or a used one.
    private static func earlierFile(beside storeURL: URL) throws -> File? {
        let file = fileURL(for: storeURL)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        // An earlier run stopped, and a `main` build may have saved searches since.
        // The file can hold the only copy of the earlier ones. Known limit: one deleted
        // in that `main` build comes back once. One too many is the safe side.
        if let earlier = try? load(file) { return isUsed(earlier.id, at: storeURL) ? nil : earlier }
        let aside = URL(fileURLWithPath: file.path + ".unreadable-\(UUID().uuidString)")
        try FileManager.default.moveItem(at: file, to: aside)
        return nil
    }

    private static func write(_ contents: File, to file: URL) throws {
        try JSONEncoder().encode(contents).write(to: file, options: .atomic)
        let handle = try FileHandle(forUpdating: file)
        defer { try? handle.close() }
        try handle.synchronize()
        guard try load(file) == contents else { throw CocoaError(.fileWriteUnknown) }
    }

    /// Empties the table in one write transaction, only while it holds exactly `exported`.
    /// A row added, changed or removed since makes this false and changes nothing.
    private static func deleteRows(ifStill exported: [[Data]], at storeURL: URL) throws -> Bool {
        try withDatabase(at: storeURL) { db in
            try query("BEGIN IMMEDIATE", db)
            guard try query(allRows, db) == exported else {
                try query("ROLLBACK", db)
                return false
            }
            try query("DELETE FROM ZSAVEDSEARCH", db)
            try query("COMMIT", db)
            return true
        }
    }

    /// Inserts what the file has and the library lacks, then removes the file. A file
    /// that cannot be read stays where it is and does not keep the library closed.
    static func putBack(
        into container: ModelContainer, storeURL: URL, step: (Step) -> Void = { _ in }
    ) throws {
        let file = fileURL(for: storeURL)
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        let contents: File
        do {
            contents = try load(file)
        } catch {
            Log.library.error("Saved searches file could not be read. Leaving it in place.")
            return
        }
        if !isUsed(contents.id, at: storeURL) {
            let context = ModelContext(container)
            let present = Set(try context.fetch(FetchDescriptor<SavedSearch>()).map(\.id))
            for row in contents.rows where !present.contains(row.id) {
                let search = SavedSearch(name: row.name, filters: row.filters)
                search.id = row.id
                search.dateAdded = row.dateAdded
                context.insert(search)
            }
            try context.save()
            step(.searchesSaved)
        }
        do {
            try FileManager.default.removeItem(at: file)
        } catch {
            // A search deleted later would return on every launch. Either of these stops it.
            Log.library.error("Saved searches file could not be removed.")
            try? markUsed(contents.id, at: storeURL)
            try? JSONEncoder().encode(File(id: contents.id, rows: [])).write(to: file)
        }
    }

    /// A finished file that stays is named in a small table of its own inside the store,
    /// which Core Data does not look at. The searches are saved first, in the same store,
    /// so a file is never marked while its searches are missing. When the app stops
    /// between the two, the next launch finds every search present and adds none: nobody
    /// has seen the library yet, so nothing can have been deleted.
    private static func markUsed(_ id: UUID, at storeURL: URL) throws {
        try execute("CREATE TABLE IF NOT EXISTS KUDOS_USED_SEARCH_FILE (ID TEXT PRIMARY KEY)", at: storeURL)
        try execute("INSERT OR IGNORE INTO KUDOS_USED_SEARCH_FILE VALUES ('\(id.uuidString)')", at: storeURL)
    }

    /// False when nothing was ever marked: the table is not there.
    private static func isUsed(_ id: UUID, at storeURL: URL) -> Bool {
        let sql = "SELECT 1 FROM KUDOS_USED_SEARCH_FILE WHERE ID = '\(id.uuidString)'"
        return (try? execute(sql, at: storeURL)) ?? false
    }

    private static func load(_ file: URL) throws -> File {
        try JSONDecoder().decode(File.self, from: Data(contentsOf: file))
    }

    /// Opening the frozen shape drops every other table, so it only ever sees a
    /// throwaway copy. `raw` is the same rows as SQLite stores them.
    private static func oldRows(at storeURL: URL) throws -> (rows: [Row], raw: [[Data]]) {
        let directory = LibraryStoreOpener.scratchDirectory("kudos-main-searches-")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let copyURL = directory.appendingPathComponent(storeURL.lastPathComponent)
        try LibraryStoreOpener.copyStoreFiles(from: storeURL, to: copyURL)
        let raw = try withDatabase(at: copyURL) { try query(allRows, $0) }
        guard let columns = LibraryStoreOpener.sqliteColumns(at: copyURL)?["ZSAVEDSEARCH"] else {
            throw CocoaError(.fileReadUnknown)
        }
        let rows: [Row]
        switch OldShape(columns) {
        case .main:
            // The column allows NULL, the enum does not.
            try execute("UPDATE ZSAVEDSEARCH SET ZLANGUAGE = '' WHERE ZLANGUAGE IS NULL", at: copyURL)
            rows = try fetch(MainStoreShape.SavedSearch.self, at: copyURL) {
                Row(id: $0.id, name: $0.name, dateAdded: $0.dateAdded, filters: $0.filters.current)
            }
        case .titleOnly:
            rows = try fetch(TitleOnlyStoreShape.SavedSearch.self, at: copyURL) {
                Row(id: $0.id, name: $0.name, dateAdded: $0.dateAdded, filters: $0.filters.current)
            }
        }
        return (rows, raw)
    }

    private static func fetch<Old: PersistentModel>(
        _ type: Old.Type, at url: URL, _ row: (Old) -> Row
    ) throws -> [Row] {
        let container = try oldContainer(type, at: url)
        // A context does not keep its container alive.
        return try withExtendedLifetime(container) {
            try ModelContext(container).fetch(FetchDescriptor<Old>()).map(row)
        }
    }

    private static func oldContainer(_ type: any PersistentModel.Type, at url: URL) throws -> ModelContainer {
        let schema = Schema([type])
        let configuration = ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
        return try ModelContainer(for: schema, configurations: [configuration])
    }

    /// Runs one statement. True when it returned a row.
    @discardableResult
    private static func execute(_ sql: String, at url: URL) throws -> Bool {
        try withDatabase(at: url) { try !query(sql, $0).isEmpty }
    }

    private static let allRows = "SELECT * FROM ZSAVEDSEARCH ORDER BY Z_PK"

    /// Closing rolls back a transaction that was not committed.
    private static func withDatabase<Result>(
        at url: URL, _ body: (OpaquePointer) throws -> Result
    ) throws -> Result {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        let opened = sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE, nil)
        guard opened == SQLITE_OK, let db else {
            throw sqliteError(opened)
        }
        sqlite3_busy_timeout(db, 2_000)
        return try body(db)
    }

    /// Every value of every row, type first, so two equal results hold the same bytes.
    /// Internal for tests.
    @discardableResult
    static func query(_ sql: String, _ db: OpaquePointer) throws -> [[Data]] {
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        let prepared = sqlite3_prepare_v2(db, sql, -1, &statement, nil)
        guard prepared == SQLITE_OK else {
            throw sqliteError(prepared)
        }
        var rows: [[Data]] = []
        var result = sqlite3_step(statement)
        while result == SQLITE_ROW {
            rows.append((0..<sqlite3_column_count(statement)).map { column in
                let type = sqlite3_column_type(statement, column)
                switch type {
                case SQLITE_NULL: return Data("null".utf8)
                case SQLITE_INTEGER: return Data("integer \(sqlite3_column_int64(statement, column))".utf8)
                case SQLITE_FLOAT:
                    return Data("real \(sqlite3_column_double(statement, column).bitPattern)".utf8)
                default:
                    var value = Data((type == SQLITE_TEXT ? "text " : "blob ").utf8)
                    if let bytes = sqlite3_column_blob(statement, column) {
                        value.append(Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, column))))
                    }
                    return value
                }
            })
            result = sqlite3_step(statement)
        }
        guard result == SQLITE_DONE else { throw sqliteError(result) }
        return rows
    }

    /// As Core Data reports SQLite, so `LibraryStoreOpener.isOutOfSpace` sees `SQLITE_FULL`.
    private static func sqliteError(_ result: Int32) -> NSError {
        NSError(domain: NSSQLiteErrorDomain, code: Int(result & 0xFF))
    }
}
