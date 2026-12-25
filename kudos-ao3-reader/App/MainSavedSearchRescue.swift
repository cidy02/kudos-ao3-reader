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

/// Carries the saved searches of a `main` library over a migration Core Data refuses
/// (T-691). `LibraryStoreOpener.open` is the only caller: it runs `rehearse` on a copy,
/// then `keepRollbackCopy`, `setAside`, the normal open and `putBack` on the library.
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

    static let rollbackLifetime: TimeInterval = 30 * 24 * 60 * 60

    static func fileURL(for storeURL: URL) -> URL {
        URL(fileURLWithPath: storeURL.path + ".saved-searches.json")
    }

    static func rollbackDirectory(for storeURL: URL) -> URL {
        URL(fileURLWithPath: storeURL.path + ".before-saved-searches", isDirectory: true)
    }

    /// True for exactly `main`'s table with at least one row in it. A store between the
    /// two shapes has other columns, which the frozen shape would drop without a word.
    static func isNeeded(at copyURL: URL, in directory: URL) throws -> Bool {
        guard let columns = LibraryStoreOpener.sqliteColumns(at: copyURL)?["ZSAVEDSEARCH"],
              columns.contains(where: { $0.name == "ZLANGUAGE" }),
              try execute("SELECT 1 FROM ZSAVEDSEARCH LIMIT 1", at: copyURL) else { return false }
        let referenceURL = directory.appendingPathComponent("MainSavedSearch.store")
        try withExtendedLifetime(mainContainer(at: referenceURL)) {}
        let reference = LibraryStoreOpener.sqliteColumns(at: referenceURL)?["ZSAVEDSEARCH"]
        return reference.map(Set.init) == Set(columns)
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
        let size = try ["", "-wal", "-shm", "-journal"].map { storeURL.path + $0 }
            .filter(manager.fileExists)
            .reduce(0) { try $0 + (manager.attributesOfItem(atPath: $1)[.size] as? Int ?? 0) }
        let free = try freeBytes ?? storeURL.deletingLastPathComponent()
            .resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity ?? 0
        guard free > size else { throw CocoaError(.fileWriteOutOfSpace) }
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

    /// Writes the old rows to the file, checks the file, then deletes the rows.
    @discardableResult
    static func setAside(at storeURL: URL, step: (Step) -> Void = { _ in }) throws -> [Row] {
        var rows = try oldRows(at: storeURL)
        let file = fileURL(for: storeURL)
        if FileManager.default.fileExists(atPath: file.path) {
            // An earlier run stopped, and a `main` build may have saved searches since.
            // The file can hold the only copy of the earlier ones. Known limit: one deleted
            // in that `main` build comes back once. One too many is the safe side.
            if let earlier = try? load(file) {
                let ids = Set(rows.map(\.id))
                rows += earlier.filter { !ids.contains($0.id) }
            } else {
                let aside = URL(fileURLWithPath: file.path + ".unreadable-\(UUID().uuidString)")
                try FileManager.default.moveItem(at: file, to: aside)
            }
        }
        try JSONEncoder().encode(rows).write(to: file, options: .atomic)
        let handle = try FileHandle(forUpdating: file)
        defer { try? handle.close() }
        try handle.synchronize()
        guard try load(file) == rows else { throw CocoaError(.fileWriteUnknown) }
        step(.fileWritten)
        // Only what the file holds, in one statement. A search saved since stays, and this
        // launch refuses before the migration. The next one carries it over.
        let ids = rows.map { "X'\($0.id.uuidString.replacingOccurrences(of: "-", with: ""))'" }
        try execute("DELETE FROM ZSAVEDSEARCH WHERE ZID IN (\(ids.joined(separator: ",")))", at: storeURL)
        guard try !execute("SELECT 1 FROM ZSAVEDSEARCH LIMIT 1", at: storeURL) else {
            throw CocoaError(.fileWriteUnknown)
        }
        step(.rowsDeleted)
        return rows
    }

    /// Inserts what the file has and the library lacks, then removes the file. A file
    /// that cannot be read stays where it is and does not keep the library closed.
    static func putBack(
        into container: ModelContainer, storeURL: URL, step: (Step) -> Void = { _ in }
    ) throws {
        let file = fileURL(for: storeURL)
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        let rows: [Row]
        do {
            rows = try load(file)
        } catch {
            Log.library.error("Saved searches file could not be read. Leaving it in place.")
            return
        }
        let context = ModelContext(container)
        let present = Set(try context.fetch(FetchDescriptor<SavedSearch>()).map(\.id))
        for row in rows where !present.contains(row.id) {
            let search = SavedSearch(name: row.name, filters: row.filters)
            search.id = row.id
            search.dateAdded = row.dateAdded
            context.insert(search)
        }
        try context.save()
        step(.searchesSaved)
        do {
            try FileManager.default.removeItem(at: file)
        } catch {
            // Emptied in place, or a search deleted later would return on every launch.
            try? Data("[]".utf8).write(to: file)
            Log.library.error("Saved searches file could not be removed.")
        }
    }

    private static func load(_ file: URL) throws -> [Row] {
        try JSONDecoder().decode([Row].self, from: Data(contentsOf: file))
    }

    /// Opening the frozen shape drops every other table, so it only ever sees a
    /// throwaway copy.
    private static func oldRows(at storeURL: URL) throws -> [Row] {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kudos-main-searches-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let copyURL = directory.appendingPathComponent(storeURL.lastPathComponent)
        try LibraryStoreOpener.copyStoreFiles(from: storeURL, to: copyURL)
        // The column allows NULL, the enum does not.
        try execute("UPDATE ZSAVEDSEARCH SET ZLANGUAGE = '' WHERE ZLANGUAGE IS NULL", at: copyURL)
        let container = try mainContainer(at: copyURL)
        // A context does not keep its container alive.
        return try withExtendedLifetime(container) {
            try ModelContext(container).fetch(FetchDescriptor<MainStoreShape.SavedSearch>())
                .map { Row(id: $0.id, name: $0.name, dateAdded: $0.dateAdded, filters: $0.filters.current) }
        }
    }

    private static func mainContainer(at url: URL) throws -> ModelContainer {
        let schema = Schema([MainStoreShape.SavedSearch.self])
        let configuration = ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
        return try ModelContainer(for: schema, configurations: [configuration])
    }

    /// Runs one statement. True when it returned a row.
    @discardableResult
    private static func execute(_ sql: String, at url: URL) throws -> Bool {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        var statement: OpaquePointer?
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
              sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let result = sqlite3_step(statement)
        // Finalized before the close above, or the close does nothing.
        sqlite3_finalize(statement)
        guard result == SQLITE_ROW || result == SQLITE_DONE else { throw CocoaError(.fileWriteUnknown) }
        return result == SQLITE_ROW
    }
}
