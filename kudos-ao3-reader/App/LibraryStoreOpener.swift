import CoreData
import Foundation
import OSLog
import os
import SQLite3
import SwiftData
import SwiftUI

/// What `MyApp` does with the on-disk library. `.newerVersion` is a store a newer
/// Kudos wrote. `.notOpened` says nothing about who wrote it: the check or the open
/// failed. Why, and whether trying again can work, is `LibraryStoreOpener.notOpenedReason`:
/// a short disk, a saved search this version cannot move, or a failure another try
/// might clear. An older store opens, and SwiftData may lightweight-migrate it.
/// A store that was not checked is never handed to the migrator.
nonisolated enum LibraryStoreOpenOutcome: Sendable {
    case opened(ModelContainer)
    case newerVersion
    case notOpened

    /// The open library, if there is one.
    var container: ModelContainer? {
        if case .opened(let container) = self { return container }
        return nil
    }

    /// `open` runs only after a failed open, so an open library is never opened twice.
    func retried(_ open: () -> LibraryStoreOpenOutcome) -> LibraryStoreOpenOutcome {
        if case .notOpened = self { return open() }
        return self
    }
}

/// Why `.notOpened` was returned. The screen says this and nothing else: free space
/// only when the disk is short, and no Try Again when another try cannot open it.
enum LibraryNotOpenedReason: Equatable, Sendable {
    /// The check could not copy or write because the disk is short. Freeing space
    /// can make Try Again work.
    case storageFull
    /// A saved search from before `filters` had a title. This version cannot fill
    /// that mandatory column. T-691 moves the row; Try Again here cannot.
    case savedSearch
    /// The check failed, and it was not the disk and not that search. Another try
    /// might work. The screen does not guess that storage is the cause.
    case unavailable

    var explanation: String {
        switch self {
        case .storageFull:
            return """
            Nothing you saved in Kudos was changed. This device is out of space. \
            Free up some space, then try again.
            """
        case .savedSearch:
            return """
            Nothing you saved in Kudos was changed. A saved search from an earlier \
            version of Kudos is keeping this library closed. This version of Kudos \
            cannot open it.
            """
        case .unavailable:
            return "Nothing you saved in Kudos was changed. Try again."
        }
    }

    /// A saved search this version cannot move stays closed. The button would
    /// promise a try that cannot succeed.
    var offersRetry: Bool { self != .savedSearch }
}

/// The one store open. `MyApp`, the SwiftUI preview, and tests all call `open`
/// so a second `ModelContainer` construction cannot skip the downgrade refusal.
/// The check itself is `nonisolated`: launch runs it off the main thread.
nonisolated enum LibraryStoreOpener {
    static let modelTypes: [any PersistentModel.Type] = [
        SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
        WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self,
        SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self, ReadingAnnotation.self,
        ReadingSession.self, ReadingFavorite.self, FandomReadWatermark.self,
        ChapterUpdateEvent.self, OwnAO3ActionEvent.self, FollowedTag.self,
        TagAlias.self, SavedSeries.self
    ]

    static let schema = Schema(modelTypes)

    /// Set before `open` returns `.notOpened`, read by `root` on the main thread
    /// after that return. The lock is the only shared mutable state in the check.
    private static let notOpenedReasonLock = OSAllocatedUnfairLock(
        initialState: LibraryNotOpenedReason.unavailable
    )

    /// Whether the last `open` ran on the main thread. `MyApp.loadLaunchStore`
    /// is what launch calls, and it must be false there.
    private static let openThreadLock = OSAllocatedUnfairLock(initialState: true)

    static var openRanOnMainThread: Bool {
        openThreadLock.withLock { $0 }
    }

    static var notOpenedReason: LibraryNotOpenedReason {
        get { notOpenedReasonLock.withLock { $0 } }
        set { notOpenedReasonLock.withLock { $0 = newValue } }
    }

    private struct CouldNotOpen: Error {
        var reason: LibraryNotOpenedReason
    }

    /// `storeURL == nil` is the app's default library file. `inMemory` is the
    /// preview and any caller that must not touch a file. A newer store returns
    /// `.newerVersion`, and one that could not be checked `.notOpened`, before
    /// `ModelContainer` opens that file.
    /// An older store is opened, which lightweight-migrates it.
    /// `copyStore` is for tests: it stands in for a full disk.
    static func open(
        storeURL: URL? = nil,
        inMemory: Bool = false,
        copyStore: ((URL, URL) throws -> Void)? = nil
    ) -> LibraryStoreOpenOutcome {
        openThreadLock.withLock { $0 = Thread.isMainThread }
        let configuration = configuration(storeURL: storeURL, inMemory: inMemory)
        do {
            if try refusesExistingStore(configuration, copyStore: copyStore ?? copyStoreFiles) {
                return refused()
            }
            let container = try ModelContainer(for: schema, configurations: [configuration])
            return .opened(container)
        } catch {
            let reason: LibraryNotOpenedReason
            if let couldNot = error as? CouldNotOpen {
                reason = couldNot.reason
            } else if isOutOfSpace(error) {
                reason = .storageFull
            } else {
                reason = .unavailable
            }
            notOpenedReason = reason
            Log.library.error("Library store could not be checked or opened.")
            return .notOpened
        }
    }

    /// A full disk, as `FileManager`, POSIX or SQLite reports it, here or underneath.
    static func isOutOfSpace(_ error: any Error) -> Bool {
        let nsError = error as NSError
        switch (nsError.domain, nsError.code) {
        case (NSCocoaErrorDomain, CocoaError.Code.fileWriteOutOfSpace.rawValue),
             (NSPOSIXErrorDomain, Int(ENOSPC)),
             (NSSQLiteErrorDomain, Int(SQLITE_FULL)):
            return true
        default:
            guard let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError else { return false }
            return isOutOfSpace(underlying)
        }
    }

    /// The window contents for `outcome`. The two closed screens are not given
    /// a container, so they cannot read or write the library.
    @MainActor @ViewBuilder
    static func root(_ outcome: LibraryStoreOpenOutcome, retry: @escaping () -> Void = {}) -> some View {
        switch outcome {
        case .opened(let container):
            ContentView()
                .modelContainer(container)
        case .newerVersion:
            LibraryNewerVersionScreen()
        case .notOpened:
            LibraryNotOpenedScreen(reason: notOpenedReason, retry: retry)
        }
    }

    private static func configuration(storeURL: URL?, inMemory: Bool) -> ModelConfiguration {
        if inMemory {
            return ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        }
        if let storeURL {
            return ModelConfiguration(schema: schema, url: storeURL, cloudKitDatabase: .none)
        }
        // Same defaults `ModelContainer(for:)` uses when no configuration is passed:
        // the Application Support store, CloudKit automatic.
        return ModelConfiguration(schema: schema)
    }

    /// True when a file is already at the store URL and this schema must not
    /// open it. A missing file is a first launch, not a refusal. An older
    /// store is not a refusal: SwiftData lightweight-migrates it. Throws when it
    /// cannot tell.
    private static func refusesExistingStore(
        _ configuration: ModelConfiguration, copyStore: (URL, URL) throws -> Void
    ) throws -> Bool {
        guard !configuration.isStoredInMemoryOnly else { return false }
        let url = configuration.url
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            // Making a store file here would delete a WAL that still holds a library.
            guard sidecarsHoldNoLibrary(url) else { throw CocoaError(.fileReadCorruptFile) }
            return false
        }
        // A directory is not a store file. Opening it would create one inside.
        if isDirectory.boolValue { throw CocoaError(.fileReadCorruptFile) }
        guard let model = NSManagedObjectModel.makeManagedObjectModel(for: schema) else {
            throw CocoaError(.fileReadUnknown)
        }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kudos-store-probe-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let copyURL = directory.appendingPathComponent(url.lastPathComponent)
        // Opening the live sqlite rewrites its `-shm` when a WAL frame is still
        // uncheckpointed, including a read-only metadata read. Inspect a copy.
        // `open` is what touches the live file, and only after this returns false.
        func makeCopy() throws {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try copyStore(url, copyURL)
        }
        // A library is only copied when it has to be migrated, or when its metadata
        // cannot be read without a write. Every other answer comes from this.
        let uncopied = metadataWithoutCopy(of: url, in: directory)
        if uncopied == nil {
            try makeCopy()
            // A first launch that failed can leave a database with no table in it.
            // That is still a first launch. Refusing it would fail every retry.
            if holdsNoTables(copyURL, storeURL: url) { return false }
        }
        // Unreadable metadata throws. Do not hand the file to the migrator.
        let metadata = try uncopied ?? NSPersistentStoreCoordinator.metadataForPersistentStore(
            ofType: NSSQLiteStoreType, at: copyURL
        )
        // A higher schema version was written by a newer Kudos, even when the
        // entity hashes happen to match.
        if metadataHasNewerSchemaVersion(metadata) {
            return true
        }
        // Hash equality. True for this schema. False for an older store and a
        // newer one, so it is not itself the refusal.
        if model.isConfiguration(withName: nil, compatibleWithStoreMetadata: metadata) {
            return false
        }
        guard let storeHashes = metadata[NSStoreModelVersionHashesKey] as? [String: Any] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let modelHashes = model.entityVersionHashesByName
        // An entity this schema does not have was written by a newer model.
        if storeHashes.keys.contains(where: { modelHashes[$0] == nil }) {
            return true
        }
        // Same hashes, fewer entities: this schema only adds entities.
        if storeOnlyLacksEntities(storeHashes, modelHashes: modelHashes) {
            return false
        }
        // Same names, different hashes. An added column is still a newer store:
        // lightweight migration drops it. Compare a copy with this schema, and
        // migrate that copy only when every table and column is already here or
        // is one an older Kudos is known to have written.
        if uncopied != nil { try makeCopy() }
        let keeps: Bool
        do {
            keeps = try copyKeepsRows(copyURL, in: directory)
        } catch {
            // Out of space first: freeing it can let the next try reach the search.
            if isOutOfSpace(error) { throw CouldNotOpen(reason: .storageFull) }
            if savedSearchFromBeforeTitle(at: copyURL) { throw CouldNotOpen(reason: .savedSearch) }
            throw error
        }
        return !keeps
    }

    /// A row saved before `filters.title` existed. That column is mandatory now, so
    /// the migration cannot fill it, and Try Again runs the same migration. T-691
    /// moves the row. No title here, and no name: a search can name a concealed work.
    private static func savedSearchFromBeforeTitle(at url: URL) -> Bool {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, let db else {
            return false
        }
        var master: OpaquePointer?
        defer { sqlite3_finalize(master) }
        guard sqlite3_prepare_v2(
            db,
            "SELECT count(*) FROM sqlite_master WHERE type = 'table' AND name = 'ZSAVEDSEARCH'",
            -1, &master, nil
        ) == SQLITE_OK, sqlite3_step(master) == SQLITE_ROW, sqlite3_column_int(master, 0) == 1 else {
            return false
        }
        guard let rows = sqliteRowCount(db, table: "ZSAVEDSEARCH"), rows > 0,
              let columns = sqliteTableInfo(db, table: "ZSAVEDSEARCH") else { return false }
        guard columns.contains(where: { $0.name == "ZTITLE" }) else { return true }
        var filled: OpaquePointer?
        defer { sqlite3_finalize(filled) }
        guard sqlite3_prepare_v2(
            db, "SELECT count(*) FROM ZSAVEDSEARCH WHERE ZTITLE IS NOT NULL", -1, &filled, nil
        ) == SQLITE_OK, sqlite3_step(filled) == SQLITE_ROW else { return false }
        return sqlite3_column_int(filled, 0) == 0
    }

    /// What Core Data wrote about the store, read without copying the library and
    /// without a write beside it. `immutable` makes SQLite ignore the WAL and touch
    /// no other file, so it is used only when the WAL is empty. The app is usually
    /// stopped with one that is not: then an APFS clone of the store, which takes no
    /// time or space, is read with a copy of the WAL. Not a hard link: SQLite shares
    /// `-shm` by inode, so a link can write to the live one. Nil when neither works,
    /// or a rollback journal is waiting; the caller then copies.
    private static func metadataWithoutCopy(of url: URL, in directory: URL) -> [String: Any]? {
        let manager = FileManager.default
        guard isMissingOrEmpty(url.path + "-journal") else { return nil }
        if isMissingOrEmpty(url.path + "-wal") { return storedMetadata(url.absoluteString + "?immutable=1") }
        let cloneDirectory = directory.appendingPathComponent("clone", isDirectory: true)
        let clone = cloneDirectory.appendingPathComponent(url.lastPathComponent)
        do {
            try manager.createDirectory(at: cloneDirectory, withIntermediateDirectories: true)
            guard clonefile(url.path, clone.path, 0) == 0 else { return nil }
            try manager.copyItem(atPath: url.path + "-wal", toPath: clone.path + "-wal")
        } catch {
            return nil
        }
        return storedMetadata(clone.absoluteString)
    }

    private static func isMissingOrEmpty(_ path: String) -> Bool {
        guard FileManager.default.fileExists(atPath: path) else { return true }
        return (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) == 0
    }

    /// True only for what an unfinished first launch leaves: once SQLite has undone the
    /// unfinished transaction in the copy, at most a header page and no table. SQLite
    /// ignores a damaged WAL or journal, so a damaged library can also look like it has
    /// no table, and opening it would write over the sidecar. That is false, as is a
    /// larger file or one that is not a database.
    private static func holdsNoTables(_ copyURL: URL, storeURL: URL) -> Bool {
        guard sidecarsHoldNoLibrary(storeURL) else { return false }
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(copyURL.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, let db,
              sqliteRowCount(db, table: "sqlite_master") == 0 else { return false }
        let size = try? FileManager.default.attributesOfItem(atPath: copyURL.path)[.size] as? Int
        return size.map { $0 <= 4096 } ?? false
    }

    /// Core Data makes the tables under a rollback journal and only then turns the
    /// WAL on. A WAL holds a library only when a frame committed one. A first launch
    /// that is stopped, started and stopped again rewrites the header salt before
    /// that commit, and the old frames no longer match it. SQLite ignores those
    /// frames. They are not a library. A commit mark is, even when the salt does
    /// not match: that WAL may be the only copy of a damaged library, and opening
    /// would write over it.
    private static func sidecarsHoldNoLibrary(_ storeURL: URL) -> Bool {
        walHoldsNoCommit(storeURL.path + "-wal") && journalIsFromCreation(storeURL.path + "-journal")
    }

    /// True when nothing SQLite would keep was committed. An empty file, a header
    /// with no commit frame, and frames whose commit size is 0 (the salt may
    /// already be the next generation's). False when a frame's commit size is not
    /// 0, or the header is not a WAL: a damaged file stays unopened.
    /// Format: sqlite.org/fileformat2.html#walformat
    private static func walHoldsNoCommit(_ path: String) -> Bool {
        if isMissingOrEmpty(path) { return true }
        guard let wal = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe),
              wal.count >= 32, bigEndian(wal, 0) & ~1 == 0x377F_0682 else { return false }
        let pageSize = Int(bigEndian(wal, 8))
        guard pageSize >= 512, pageSize <= 65536, pageSize & (pageSize - 1) == 0 else { return false }
        var frame = 32
        while frame + 24 <= wal.count {
            if bigEndian(wal, frame + 4) != 0 { return false }
            let next = frame + 24 + pageSize
            if next > wal.count { break }
            frame = next
        }
        return true
    }

    /// A rollback journal records how many pages the database had before the unfinished
    /// transaction, and saves those it changes. Core Data makes the header page first and
    /// the tables second, so that is none or one. A library has more. The magic number
    /// is zero until the first sync. Format: sqlite.org/fileformat2.html#rollbackjournal
    private static func journalIsFromCreation(_ path: String) -> Bool {
        if isMissingOrEmpty(path) { return true }
        guard let journal = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe),
              journal.count >= 28 else { return false }
        let magic = [bigEndian(journal, 0), bigEndian(journal, 4)]
        let pages = Int(bigEndian(journal, 16))
        guard magic == [0xD9D5_05F9, 0x20A1_63D7] || magic == [0, 0], pages <= 1 else { return false }
        // Header sector, then each saved page with its number and checksum.
        return journal.count <= Int(bigEndian(journal, 20)) + pages * (Int(bigEndian(journal, 24)) + 8)
    }

    private static func bigEndian(_ data: Data, _ offset: Int) -> UInt32 {
        data[offset ..< offset + 4].reduce(0) { $0 << 8 | UInt32($1) }
    }

    private static func storedMetadata(_ uri: String) -> [String: Any]? {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else {
            return nil
        }
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, "SELECT Z_PLIST FROM Z_METADATA", -1, &statement, nil) == SQLITE_OK,
              sqlite3_step(statement) == SQLITE_ROW, let bytes = sqlite3_column_blob(statement, 0) else {
            return nil
        }
        let plist = Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 0)))
        let metadata = try? PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any]
        return metadata?[NSStoreModelVersionHashesKey] == nil ? nil : metadata
    }

    /// True when `NSStoreModelVersionIdentifiers` contains a `Schema.Version`
    /// newer than this build. Unparseable identifiers are ignored.
    private static func metadataHasNewerSchemaVersion(_ metadata: [String: Any]) -> Bool {
        let current = schema.version
        for text in versionIdentifierStrings(metadata[NSStoreModelVersionIdentifiersKey]) {
            guard let found = schemaVersion(parsing: text), found > current else { continue }
            return true
        }
        return false
    }

    private static func versionIdentifierStrings(_ raw: Any?) -> [String] {
        if let texts = raw as? [String] { return texts }
        if let texts = raw as? [Any] { return texts.compactMap { $0 as? String } }
        if let text = raw as? String { return [text] }
        return []
    }

    private static func schemaVersion(parsing text: String) -> Schema.Version? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let body: String
        if trimmed.hasPrefix("Version("), trimmed.hasSuffix(")") {
            body = String(trimmed.dropFirst("Version(".count).dropLast())
        } else if trimmed.allSatisfy({ $0.isNumber || $0 == "." }) {
            body = trimmed
        } else {
            return nil
        }
        let numbers = body.split { $0 == "." || $0 == "," || $0.isWhitespace }.compactMap { Int($0) }
        guard numbers.count == 3, numbers.allSatisfy({ $0 >= 0 }) else { return nil }
        return Schema.Version(numbers[0], numbers[1], numbers[2])
    }

    private static func storeOnlyLacksEntities(
        _ storeHashes: [String: Any],
        modelHashes: [String: Data]
    ) -> Bool {
        guard modelHashes.count > storeHashes.count, !storeHashes.isEmpty else { return false }
        for (name, value) in storeHashes {
            guard let storeHash = value as? Data, let modelHash = modelHashes[name],
                  storeHash == modelHash else { return false }
        }
        return true
    }

    /// `copyURL` is the copy `refusesExistingStore` already made. This never
    /// opens the live store. False means a newer Kudos wrote the store. A migration
    /// that fails or loses rows on the copy throws, and is not tried on the store.
    private static func copyKeepsRows(_ copyURL: URL, in directory: URL) throws -> Bool {
        // A table or column this schema lacks would be dropped by the migration
        // below. Refuse before that, unless an older Kudos is what wrote it.
        if try storeAddsStructure(copyURL, in: directory) {
            return false
        }
        guard let before = sqliteEntityRowCount(at: copyURL) else { throw CocoaError(.fileReadUnknown) }
        try migrateCopy(at: copyURL)
        guard let after = sqliteEntityRowCount(at: copyURL), after >= before else {
            throw CocoaError(.fileReadUnknown)
        }
        return true
    }

    nonisolated struct RetiredColumn: Hashable {
        var table: String
        var name: String
        var type: String
    }

    /// Every column an older Kudos wrote that this schema lacks or types
    /// differently. The names are Core Data's own, read from stores written with
    /// the old shapes (`RetiredStoreSchemas.swift` in KudosTests). Match all three
    /// fields: anything else unknown was written by a newer Kudos. Add a row
    /// whenever a stored property is removed, renamed or retyped.
    ///
    /// No later build may store anything in a (table, name, type) listed here, and
    /// a row never leaves the list. A build that has the row takes such a store for
    /// an old one and drops the column's data. Give the new property another name.
    static let retiredColumns: Set<RetiredColumn> = [
        // `isDeleted`, 56adb3a38 to d808a5e38. Now `isPendingDeletion`.
        RetiredColumn(table: "ZSAVEDWORK", name: "ZISDELETED", type: "INTEGER"),
        RetiredColumn(table: "ZWORKCOLLECTION", name: "ZISDELETED", type: "INTEGER"),
        RetiredColumn(table: "ZREADINGQUEUE", name: "ZISDELETED", type: "INTEGER"),
        RetiredColumn(table: "ZREADINGQUEUEMEMBERSHIP", name: "ZISDELETED", type: "INTEGER"),
        // `filters.language` as a raw String enum, bfd6b3d67 to 0c71a7307. With no
        // `Language.id` column, ZID was the search's own UUID. Today that is ZID1,
        // and ZID is the language code.
        RetiredColumn(table: "ZSAVEDSEARCH", name: "ZLANGUAGE", type: "VARCHAR"),
        RetiredColumn(table: "ZSAVEDSEARCH", name: "ZID", type: "BLOB"),
        // `filters.language.title`, 5f0717763 to c3f1b5667.
        RetiredColumn(table: "ZSAVEDSEARCH", name: "ZTITLE1", type: "VARCHAR"),
        // `filters.fandomUnion`, ad4685c4e to dc9374309.
        RetiredColumn(table: "ZSAVEDSEARCH", name: "ZFANDOMUNION", type: "BLOB")
    ]

    /// True when `copyURL` has an entity table, many-to-many table or column that
    /// an empty store of this schema does not, or a shared column whose declared type differs,
    /// unless it is one of `retiredColumns`.
    /// Throws on unreadable sqlite, so the live file stays closed.
    private static func storeAddsStructure(_ copyURL: URL, in directory: URL) throws -> Bool {
        let referenceURL = directory.appendingPathComponent("Reference.store")
        try writeEmptyReference(at: referenceURL)
        guard let store = sqliteColumns(at: copyURL), let reference = sqliteColumns(at: referenceURL),
              let joins = sqliteJoinTables(at: copyURL),
              let referenceJoins = sqliteJoinTables(at: referenceURL) else {
            throw CocoaError(.fileReadUnknown)
        }
        if !joins.isSubset(of: referenceJoins) { return true }
        for (table, columns) in store {
            guard let referenceColumns = reference[table] else { return true }
            var referenceTypes: [String: String] = [:]
            for column in referenceColumns {
                referenceTypes[column.name] = column.type
            }
            for column in columns where referenceTypes[column.name] != column.type {
                let found = RetiredColumn(table: table, name: column.name, type: column.type)
                if !retiredColumns.contains(found) { return true }
            }
        }
        return false
    }

    private static func writeEmptyReference(at url: URL) throws {
        let configuration = ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        withExtendedLifetime(container) {}
    }

    private struct SQLiteColumn {
        var name: String
        var type: String
    }

    private static func sqliteColumns(at url: URL) -> [String: [SQLiteColumn]]? {
        var db: OpaquePointer?
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, let db else {
            if db != nil { sqlite3_close(db) }
            return nil
        }
        defer { sqlite3_close(db) }
        guard let tables = sqliteEntityTables(db) else { return nil }
        var columns: [String: [SQLiteColumn]] = [:]
        for table in tables {
            guard let info = sqliteTableInfo(db, table: table) else { return nil }
            columns[table] = info
        }
        return columns
    }

    /// Many-to-many tables. `Z_12TAGS` is entity 12's `tags`, and the number moves
    /// when a schema gains an entity, so this returns `SavedWork TAGS`. A number no
    /// entity has keeps the raw name, which matches nothing.
    private static func sqliteJoinTables(at url: URL) -> Set<String>? {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else { return nil }
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        let sql = """
        SELECT coalesce(p.Z_NAME || ' ' || substr(m.name, length('Z_' || p.Z_ENT) + 1), m.name)
        FROM sqlite_master m LEFT JOIN Z_PRIMARYKEY p ON m.name GLOB 'Z_' || p.Z_ENT || '[^0-9]*'
        WHERE m.type = 'table' AND m.name GLOB 'Z_[0-9]*'
        """
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return nil }
        var names: Set<String> = []
        var result = sqlite3_step(statement)
        while result == SQLITE_ROW {
            guard let name = sqliteColumnText(statement, 0) else { return nil }
            names.insert(name)
            result = sqlite3_step(statement)
        }
        return result == SQLITE_DONE ? names : nil
    }

    private static func sqliteTableInfo(_ db: OpaquePointer, table: String) -> [SQLiteColumn]? {
        guard sqliteIdentifier(table) else { return nil }
        var statement: OpaquePointer?
        let sql = "PRAGMA table_info(\"\(table)\")"
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            return nil
        }
        defer { sqlite3_finalize(statement) }
        var columns: [SQLiteColumn] = []
        var result = sqlite3_step(statement)
        while result == SQLITE_ROW {
            guard let name = sqliteColumnText(statement, 1),
                  let type = sqliteColumnText(statement, 2) else { return nil }
            columns.append(SQLiteColumn(name: name, type: type.uppercased()))
            result = sqlite3_step(statement)
        }
        return result == SQLITE_DONE ? columns : nil
    }

    private static func migrateCopy(at url: URL) throws {
        let configuration = ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        withExtendedLifetime(container) {}
    }

    private static func copyStoreFiles(from source: URL, to destination: URL) throws {
        let manager = FileManager.default
        try manager.copyItem(at: source, to: destination)
        for suffix in ["-wal", "-shm", "-journal"] {
            let side = URL(fileURLWithPath: source.path + suffix)
            guard manager.fileExists(atPath: side.path) else { continue }
            try manager.copyItem(at: side, to: URL(fileURLWithPath: destination.path + suffix))
        }
    }

    /// Rows in entity tables (`ZSAVEDWORK`, not `Z_PRIMARYKEY`). Nil when the
    /// file cannot be read. Used only to tell a migration from an emptied copy.
    private static func sqliteEntityRowCount(at url: URL) -> Int? {
        var db: OpaquePointer?
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, let db else {
            if db != nil { sqlite3_close(db) }
            return nil
        }
        defer { sqlite3_close(db) }
        guard let names = sqliteEntityTables(db) else { return nil }
        var total = 0
        for name in names {
            guard let count = sqliteRowCount(db, table: name) else { return nil }
            total += count
        }
        return total
    }

    private static func sqliteEntityTables(_ db: OpaquePointer) -> [String]? {
        var statement: OpaquePointer?
        let sql = "SELECT name FROM sqlite_master WHERE type = 'table' AND name LIKE 'Z%'"
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            return nil
        }
        defer { sqlite3_finalize(statement) }
        var names: [String] = []
        var result = sqlite3_step(statement)
        while result == SQLITE_ROW {
            guard let text = sqliteColumnText(statement, 0) else { return nil }
            if text.hasPrefix("Z") && !text.hasPrefix("Z_") {
                // A name this cannot query is not skipped: the check would miss it.
                guard sqliteIdentifier(text) else { return nil }
                names.append(text)
            }
            result = sqlite3_step(statement)
        }
        return result == SQLITE_DONE ? names : nil
    }

    private static func sqliteRowCount(_ db: OpaquePointer, table: String) -> Int? {
        guard sqliteIdentifier(table) else { return nil }
        var statement: OpaquePointer?
        let sql = "SELECT count(*) FROM \"\(table)\""
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            return nil
        }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        return Int(sqlite3_column_int(statement, 0))
    }

    /// Nil for text that is not UTF-8, so a damaged name fails the check.
    private static func sqliteColumnText(_ statement: OpaquePointer, _ column: Int32) -> String? {
        guard let bytes = sqlite3_column_text(statement, column) else { return nil }
        let count = Int(sqlite3_column_bytes(statement, column))
        let buffer = UnsafeBufferPointer(start: bytes, count: count)
        return String(bytes: buffer, encoding: .utf8)
    }

    private static func sqliteIdentifier(_ name: String) -> Bool {
        !name.isEmpty && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }
    }

    /// Returns; it does not trap, delete, or migrate.
    private static func refused() -> LibraryStoreOpenOutcome {
        Log.library.error("Library store was written by a newer Kudos. Leaving it unchanged.")
        return .newerVersion
    }
}

/// Blocking launch screen for a library this build will not open. No delete,
/// no retry, and no control. The library is left as it was.
struct LibraryNewerVersionScreen: View {
    static let title = "This library was written by a newer version of Kudos"
    static let explanation = """
    Kudos will not open this library. Nothing was changed. \
    Open the newer version of Kudos that wrote this library.
    """

    var body: some View {
        LibraryClosedScreen(title: Self.title, explanation: Self.explanation)
    }
}

/// Shown while `open` runs off the main thread. It does not read the library:
/// there is no container yet, and the text names nothing that was saved.
struct LibraryOpeningScreen: View {
    static let title = "Opening your library"

    @State private var theme = ThemeManager()

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            ProgressView()
                .accessibilityHidden(true)
            Text(Self.title)
                .font(.title2.bold())
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(24)
        .accentTint(theme.effectiveTint, on: theme.appTheme)
        .preferredColorScheme(theme.appTheme.colorScheme)
        .appScreenSurface(.content)
        .environment(theme)
    }
}

/// The library could not be checked or opened, which says nothing about its
/// version. `reason` is what `open` decided. `retry` runs the whole launch check
/// again, and is omitted when that cannot succeed. The text must hold on a
/// first launch too: there is no library yet, and the failed attempt may leave an
/// empty file, so it does not say that nothing on the device changed.
struct LibraryNotOpenedScreen: View {
    static let title = "Kudos couldn’t open your library"
    static let retryTitle = "Try Again"

    var reason: LibraryNotOpenedReason
    var retry: () -> Void

    var body: some View {
        LibraryClosedScreen(
            title: Self.title,
            explanation: reason.explanation,
            retry: reason.offersRetry ? retry : nil
        )
    }
}

private struct LibraryClosedScreen: View {
    var title: String
    var explanation: String
    var retry: (() -> Void)?

    @State private var theme = ThemeManager()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text(title)
                    .font(.title2.bold())
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text(explanation)
                    .font(.body)
                    .foregroundStyle(.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
                if let retry {
                    Button(LibraryNotOpenedScreen.retryTitle, action: retry)
                        .buttonStyle(.kudosSecondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .accentTint(theme.effectiveTint, on: theme.appTheme)
        .preferredColorScheme(theme.appTheme.colorScheme)
        .appScreenSurface(.content)
        .environment(theme)
    }
}
