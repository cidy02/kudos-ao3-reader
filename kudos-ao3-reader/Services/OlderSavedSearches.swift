import Foundation
import SQLite3
import SwiftData

/// Carries the saved searches of an older library over to today's.
///
/// SwiftData gives every filter of a saved search a column of its own. The library of the version on `main` before the
/// redesign has none for the filters that came later (title, creator, hits, ...). They aren't optional, so Core Data
/// finds no value for them in a row and refuses to open the whole library, and the app would stop at every launch.
///
/// So the rows are written to a file first and taken out of the store, the store is opened, and the searches go back in
/// through the model. A library without such rows opens as it is. The file goes only after the searches are saved, so
/// an app that is stopped halfway finds them again at the next launch.
nonisolated enum OlderSavedSearches {
    struct Search: Codable, Equatable {
        var id: UUID
        var name: String
        var dateAdded: Date
        var filters: AO3SearchFilters
    }

    struct StoreError: LocalizedError {
        let errorDescription: String?
    }

    /// Beside the store, until the searches are back. Each store has its own.
    static func file(beside store: URL) -> URL {
        store.appendingPathExtension("SavedSearchesFromOlderVersion.json")
    }

    // MARK: Before the store is opened

    /// Takes the searches out of a store whose saved searches lack today's filters. Any other store isn't touched.
    static func setAside(
        from store: URL, write: (Data, URL) throws -> Void = OlderSavedSearches.writeToDisk
    ) throws {
        guard FileManager.default.fileExists(atPath: store.path) else { return }
        var database: OpaquePointer?
        defer { sqlite3_close(database) }
        // Not read-only, though most stores are only looked at: without its journal beside it (`-wal`) this kind of
        // store can't be opened so on Apple's systems.
        guard sqlite3_open_v2(store.path, &database, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else {
            throw error(of: database)
        }
        let columns = try rows(of: "PRAGMA table_info(ZSAVEDSEARCH)", in: database).compactMap { $0["name"] as? String }
        // One of the newer filters, and the one name among them that no other column can have.
        guard !columns.isEmpty, !columns.contains("ZSORTDIRECTION") else { return }

        // Until the end nobody else can write to the store: a search saved after the copy and before the removal would
        // be lost. Closing the store without the `COMMIT` leaves everything in it.
        sqlite3_busy_timeout(database, 2000)
        _ = try rows(of: "BEGIN IMMEDIATE", in: database)
        let searches = try rows(of: "SELECT * FROM ZSAVEDSEARCH ORDER BY Z_PK", in: database).map(search(from:))
        // None left: a launch before this one took them out and was stopped. Its file still has them.
        guard !searches.isEmpty else { return }
        let kept = file(beside: store)
        let waiting = try leftByAnEarlierLaunch(in: kept)
        let all = searches + waiting.filter { search in !searches.contains { $0.id == search.id } }
        try write(JSONEncoder().encode(all), kept)
        guard try JSONDecoder().decode([Search].self, from: Data(contentsOf: kept)) == all else {
            throw StoreError(errorDescription: "The saved searches weren't written down as they are.")
        }
        _ = try rows(of: "DELETE FROM ZSAVEDSEARCH", in: database)
        _ = try rows(of: "COMMIT", in: database)
    }

    /// What an earlier launch left in `file`. A file that can't be read may be the last trace of a reader's searches, so
    /// it's kept as it is, under another name.
    private static func leftByAnEarlierLaunch(in file: URL) throws -> [Search] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        let data = try Data(contentsOf: file)
        if let searches = try? JSONDecoder().decode([Search].self, from: data) { return searches }
        try FileManager.default.moveItem(at: file, to: file.appendingPathExtension("unreadable-\(UUID().uuidString)"))
        return []
    }

    /// On the disk itself, before the searches leave the store.
    static func writeToDisk(_ data: Data, to file: URL) throws {
        try data.write(to: file, options: .atomic)
        let written = try FileHandle(forWritingTo: file)
        defer { try? written.close() }
        try written.synchronize()
    }

    private static func error(of database: OpaquePointer?) -> StoreError {
        StoreError(errorDescription: String(cString: sqlite3_errmsg(database)))
    }

    /// Runs a statement and returns its rows by column name.
    private static func rows(of sql: String, in database: OpaquePointer?) throws -> [[String: Any]] {
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else { throw error(of: database) }
        var found: [[String: Any]] = []
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE { return found }
            guard step == SQLITE_ROW else { throw error(of: database) }
            var row: [String: Any] = [:]
            for column in 0..<sqlite3_column_count(statement) {
                guard let name = sqlite3_column_name(statement, column) else { continue }
                row[String(cString: name)] = value(at: column, of: statement)
            }
            found.append(row)
        }
    }

    private static func value(at column: Int32, of statement: OpaquePointer?) -> Any? {
        switch sqlite3_column_type(statement, column) {
        case SQLITE_TEXT:
            return sqlite3_column_text(statement, column).map { String(cString: $0) }
        case SQLITE_INTEGER, SQLITE_FLOAT:
            return sqlite3_column_double(statement, column)
        case SQLITE_BLOB:
            guard let bytes = sqlite3_column_blob(statement, column) else { return nil }
            return Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, column)))
        default:
            return nil
        }
    }

    private static func search(from row: [String: Any]) -> Search {
        // In builds from between two versions the language has the column ZID, and the search's identity the next one.
        Search(
            id: (row["ZID"] as? Data ?? row["ZID1"] as? Data).flatMap(identity) ?? UUID(),
            name: row["ZNAME"] as? String ?? "",
            dateAdded: Date(timeIntervalSinceReferenceDate: row["ZDATEADDED"] as? Double ?? 0),
            filters: filters(from: row)
        )
    }

    private static func identity(from bytes: Data) -> UUID? {
        bytes.count == 16 ? NSUUID(uuidBytes: [UInt8](bytes)) as UUID : nil
    }

    /// The filters an older saved search has, by their names in `AO3SearchFilters`. Newer ones take their defaults.
    private static let words = [
        "query", "fandom", "characters", "relationships", "additionalTags", "excludedFandoms", "excludedCharacters",
        "excludedRelationships", "excludedAdditionalTags", "rating", "ratingMatch", "crossover", "completion",
        "chapterCount", "wordsFrom", "wordsTo", "updated", "language", "sort"
    ]
    private static let lists = ["warnings", "excludedWarnings", "categories", "excludedCategories"]

    private static func filters(from row: [String: Any]) -> AO3SearchFilters {
        var values: [String: Any] = [:]
        for name in words { values[name] = row["Z" + name.uppercased()] as? String }
        if values["language"] == nil { values["language"] = row["ZID"] as? String }
        for name in lists {
            guard let data = row["Z" + name.uppercased()] as? Data else { continue }
            values[name] = try? JSONSerialization.jsonObject(with: data)
        }
        values["includeNotRated"] = (row["ZINCLUDENOTRATED"] as? Double).map { $0 != 0 }
        // A value that today's app doesn't know costs its own filter, not the search.
        let known = values.filter { decoded([$0.key: $0.value]) != nil }
        return decoded(known) ?? AO3SearchFilters()
    }

    private static func decoded(_ values: [String: Any]) -> AO3SearchFilters? {
        guard let data = try? JSONSerialization.data(withJSONObject: values) else { return nil }
        return try? JSONDecoder().decode(AO3SearchFilters.self, from: data)
    }

    // MARK: Once it is open

    /// Puts the searches back that `setAside` took out, now or at a launch that was stopped before it got this far.
    @MainActor
    static func putBack(into container: ModelContainer, from store: URL) throws {
        let kept = file(beside: store)
        guard FileManager.default.fileExists(atPath: kept.path) else { return }
        let searches = try JSONDecoder().decode([Search].self, from: Data(contentsOf: kept))
        let context = ModelContext(container)
        let present = try context.fetch(FetchDescriptor<SavedSearch>()).map(\.id)
        let deleted = try context.fetch(FetchDescriptor<SyncTombstone>()).filter { $0.recordType == .savedSearch }
        let settled = Set(present + deleted.map(\.recordID))
        for search in searches where !settled.contains(search.id) {
            let saved = SavedSearch(name: search.name, filters: search.filters)
            saved.id = search.id
            saved.dateAdded = search.dateAdded
            context.insert(saved)
        }
        try context.save()
        try FileManager.default.removeItem(at: kept)
    }
}
