import CoreData
import Foundation
import OSLog
import SQLite3
import SwiftData
import SwiftUI

/// What `MyApp` does with the on-disk library. `.newerVersion` is a store this
/// build will not open: one a newer Kudos wrote, or a file that cannot be
/// read. An older store opens, and SwiftData may lightweight-migrate it.
/// A newer store is not opened, so its bytes stay as they are. `.outOfSpace` is a
/// library that needs a rollback copy first, on a device without room for it.
enum LibraryStoreOpenOutcome {
    case opened(ModelContainer)
    case newerVersion
    case outOfSpace

    /// The opened library, nil when it stayed closed. What the background task gets.
    var container: ModelContainer? {
        if case .opened(let container) = self { return container }
        return nil
    }
}

/// The one store open. `MyApp`, the SwiftUI preview, and tests all call `open`
/// so a second `ModelContainer` construction cannot skip the downgrade refusal.
enum LibraryStoreOpener {
    static let modelTypes: [any PersistentModel.Type] = [
        SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
        WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self,
        SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self, ReadingAnnotation.self,
        ReadingSession.self, ReadingFavorite.self, FandomReadWatermark.self,
        ChapterUpdateEvent.self, OwnAO3ActionEvent.self, FollowedTag.self,
        TagAlias.self, SavedSeries.self
    ]

    static let schema = Schema(modelTypes)

    /// `storeURL == nil` is the app's default library file. `inMemory` is the
    /// preview and any caller that must not touch a file. A newer or unreadable
    /// store returns `.newerVersion` before `ModelContainer` opens that file.
    /// An older store is opened, which lightweight-migrates it. The saved searches of a
    /// `main` library go around that migration (`MainSavedSearchRescue`), and are back
    /// before the container is returned. Only under `RescueLock`: without it nothing is
    /// moved, and a library that needs the move stays closed. `freeBytes`,
    /// `probeCopyError` (thrown in place of the probe's copy), `lockWait`, `beforeLock`
    /// (run after a probe outside the lock found searches to move, before the lock is
    /// taken) and `step` are for tests.
    static func open(
        storeURL: URL? = nil,
        inMemory: Bool = false,
        freeBytes: Int? = nil,
        probeCopyError: (any Error)? = nil,
        lockWait: TimeInterval = 10,
        step: (MainSavedSearchRescue.Step) -> Void = { _ in },
        beforeLock: () -> Void = {}
    ) -> LibraryStoreOpenOutcome {
        let configuration = configuration(storeURL: storeURL, inMemory: inMemory)
        var rescuesSearches = false
        var lacksSpace = false
        func refuses() -> Bool {
            rescuesSearches = false
            lacksSpace = false
            return refusesExistingStore(
                configuration, freeBytes: freeBytes, probeCopyError: probeCopyError,
                rescuesSearches: &rescuesSearches, lacksSpace: &lacksSpace
            )
        }
        // On macOS a second process can open the library at the same time. Both would set
        // the searches aside, or put them back twice, and a probe that copies the store while
        // the other one moves them reads a store halfway through. The lock is only taken when
        // there is something to move, or was, so a library that needs nothing gets no lock file.
        let onDisk = !configuration.isStoredInMemoryOnly
        let lockPath = configuration.url.path + ".rescue.lock"
        let searchesPath = MainSavedSearchRescue.fileURL(for: configuration.url).path
        var lock: RescueLock?
        var isLockTried = false
        defer { lock?.unlock() }
        func takeLock() {
            isLockTried = true
            lock = RescueLock(beside: configuration.url, wait: lockWait)
        }
        if onDisk, FileManager.default.fileExists(atPath: lockPath)
            || FileManager.default.fileExists(atPath: searchesPath) {
            takeLock()
        }
        var isRefused = refuses()
        // Another process may have started moving the searches after the check above.
        if isRefused, onDisk, !isLockTried, FileManager.default.fileExists(atPath: lockPath) {
            takeLock()
            isRefused = refuses()
        }
        if isRefused {
            return lacksSpace ? outOfSpace() : refused()
        }
        if onDisk, !isLockTried, rescuesSearches || FileManager.default.fileExists(atPath: searchesPath) {
            beforeLock()
            takeLock()
            // The other process may have moved the searches while this one waited.
            if refuses() {
                return lacksSpace ? outOfSpace() : refused()
            }
        }
        // Without the lock another process may be moving the searches, so this one moves
        // nothing: no rollback copy, no `setAside`, no `putBack`. A library that needs the
        // move stays closed and unchanged until a launch that gets the lock moves them.
        let holdsLock = lock != nil
        if rescuesSearches, !holdsLock {
            Log.library.error("Library searches need moving and the rescue lock was not taken.")
            return refused()
        }
        do {
            if rescuesSearches {
                try MainSavedSearchRescue.keepRollbackCopy(of: configuration.url, freeBytes: freeBytes)
                step(.copyKept)
                try MainSavedSearchRescue.setAside(at: configuration.url, step: step)
            }
            let container = try ModelContainer(for: schema, configurations: [configuration])
            if rescuesSearches { step(.storeMigrated) }
            if !configuration.isStoredInMemoryOnly {
                // A searches file left without the lock is put back by a later launch.
                if holdsLock {
                    try MainSavedSearchRescue.putBack(into: container, storeURL: configuration.url, step: step)
                    MainSavedSearchRescue.removeExpiredRollbackCopy(of: configuration.url)
                }
                BookmarkIdentity.separateSharedIDs(in: container)
            }
            return .opened(container)
        } catch {
            return isOutOfSpace(error) ? outOfSpace() : refused()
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

    /// `flock` on `<store>.rescue.lock`, from the probe under it through `putBack`. Nil when
    /// the file cannot be opened, or not locked within `wait` seconds: the open then runs no
    /// step of the rescue. The launch runs on the main thread, so it never waits longer.
    private struct RescueLock {
        private let descriptor: Int32

        init?(beside storeURL: URL, wait: TimeInterval) {
            let descriptor = Darwin.open(storeURL.path + ".rescue.lock", O_RDWR | O_CREAT, 0o644)
            guard descriptor >= 0 else {
                Log.library.error("Library rescue lock could not be opened. Moving no searches.")
                return nil
            }
            let deadline = Date().addingTimeInterval(wait)
            var isLocked = false
            while true {
                if flock(descriptor, LOCK_EX | LOCK_NB) == 0 {
                    isLocked = true
                    break
                }
                let failure = errno
                guard failure == EWOULDBLOCK || failure == EINTR, Date() < deadline else { break }
                usleep(20_000)
            }
            guard isLocked else {
                Log.library.error("Library rescue lock could not be taken in time. Moving no searches.")
                close(descriptor)
                return nil
            }
            self.descriptor = descriptor
        }

        /// Closing the file releases the lock.
        func unlock() {
            close(descriptor)
        }
    }

    /// The window contents for `outcome`. The newer-version screen is not given
    /// a container, so it cannot read or write the library.
    @ViewBuilder
    static func root(_ outcome: LibraryStoreOpenOutcome) -> some View {
        switch outcome {
        case .opened(let container):
            ContentView()
                .modelContainer(container)
        case .newerVersion:
            LibraryNewerVersionScreen()
        case .outOfSpace:
            LibraryNewerVersionScreen(isOutOfSpace: true)
        }
    }

    /// Used only when something asks for `MyApp.sharedModelContainer` after the
    /// on-disk library was refused. It is not attached to the window.
    static func memoryContainerForSchemaAccess() -> ModelContainer {
        if case .opened(let container) = open(inMemory: true) {
            return container
        }
        preconditionFailure("In-memory library container failed")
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
    /// store is not a refusal: SwiftData lightweight-migrates it. `rescuesSearches`
    /// becomes true for a `main` library with saved searches, rehearsed on the copy.
    /// `lacksSpace` becomes true when a refusal is a full disk, not the store.
    private static func refusesExistingStore(
        _ configuration: ModelConfiguration, freeBytes: Int?, probeCopyError: (any Error)?,
        rescuesSearches: inout Bool, lacksSpace: inout Bool
    ) -> Bool {
        guard !configuration.isStoredInMemoryOnly else { return false }
        let url = configuration.url
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            return false
        }
        // A directory is not a store file. Opening it would create one inside.
        if isDirectory.boolValue { return true }
        guard let model = NSManagedObjectModel.makeManagedObjectModel(for: schema) else {
            return true
        }
        // Opening the live sqlite rewrites its `-shm` when a WAL frame is still
        // uncheckpointed, including a read-only metadata read. Inspect a copy.
        // `open` is what touches the live file, and only after this returns false.
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kudos-store-probe-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let copyURL = directory.appendingPathComponent(url.lastPathComponent)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if let probeCopyError { throw probeCopyError }
            try copyStoreFiles(from: url, to: copyURL)
        } catch {
            guard isOutOfSpace(error) else { return true }
            // No room for the copy. A library this schema opens as it is needs neither the
            // copy nor a rescue, so its metadata is read from the live file instead. Only a
            // library that needs the copy stays closed for want of space.
            if let metadata = liveMetadata(at: url, model: model) {
                if let refuses = refusesByMetadata(metadata, model: model) {
                    return refuses
                }
                // Same names, other hashes: an older library, which the base migrated in
                // place. It still opens in place when its tables say it needs no rescue.
                if liveStoreOnlyNeedsMigration(at: url, in: directory) {
                    return false
                }
            }
            lacksSpace = true
            return true
        }
        let metadata: [String: Any]
        do {
            metadata = try NSPersistentStoreCoordinator.metadataForPersistentStore(
                ofType: NSSQLiteStoreType, at: copyURL
            )
        } catch {
            // Unreadable metadata. Do not hand the file to the migrator.
            return true
        }
        if let refuses = refusesByMetadata(metadata, model: model) {
            return refuses
        }
        // Same names, different hashes. An added column is still a newer store:
        // lightweight migration drops it. Compare a copy with this schema, and
        // migrate that copy only when every table and column is already here or
        // is one an older Kudos is known to have written.
        return !copyKeepsRows(
            copyURL, in: directory, storeURL: url, freeBytes: freeBytes,
            rescuesSearches: &rescuesSearches, lacksSpace: &lacksSpace
        )
    }

    /// What the metadata alone decides: true to refuse, false to open. Nil when the
    /// entities match by name and not by hash, which only a copy can decide.
    private static func refusesByMetadata(_ metadata: [String: Any], model: NSManagedObjectModel) -> Bool? {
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
            return true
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
        return nil
    }

    /// The live store's metadata, read without the probe's copy, or nil to leave the
    /// decision to that copy. The main file is read `immutable`, which writes nothing, not
    /// even `-wal` or `-shm`. With frames in the `-wal` that read can be out of date, so a
    /// main file that says this schema can open it is read again by Core Data, read-only and
    /// through the `-wal`. That read never writes the rows or the `-wal`; SQLite may rebuild
    /// `-shm`, its index of the `-wal`, and only for a library the main file says is current.
    private static func liveMetadata(at url: URL, model: NSManagedObjectModel) -> [String: Any]? {
        func size(_ suffix: String) -> Int { sideFileSize(of: url, suffix) }
        // A rollback journal left behind is not in the main file yet.
        guard size("-journal") == 0, let main = immutableMetadata(at: url) else { return nil }
        // 32 bytes is the `-wal` header alone.
        guard size("-wal") > 32 else { return main }
        guard refusesByMetadata(main, model: model) == false,
              let live = try? NSPersistentStoreCoordinator.metadataForPersistentStore(
                  ofType: NSSQLiteStoreType, at: url, options: [NSReadOnlyPersistentStoreOption: true]
              ),
              refusesByMetadata(live, model: model) == false else { return nil }
        return live
    }

    /// Bytes in `<store><suffix>`, 0 when there is no such file.
    private static func sideFileSize(of url: URL, _ suffix: String) -> Int {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path + suffix)
        return attributes?[.size] as? Int ?? 0
    }

    /// An older live store with no table or column this schema lacks (`storeAddsStructure`
    /// on the live file) and no `main` saved searches table, which the rescue and its
    /// copies would need. Read `immutable`, so only with nothing outside the main file: no
    /// rollback journal and no frames in the `-wal`. Anything else stays closed.
    private static func liveStoreOnlyNeedsMigration(at url: URL, in directory: URL) -> Bool {
        guard sideFileSize(of: url, "-journal") == 0, sideFileSize(of: url, "-wal") <= 32,
              let columns = sqliteColumns(at: url, immutable: true) else { return false }
        if columns["ZSAVEDSEARCH"]?.contains(where: { $0.name == "ZLANGUAGE" }) == true {
            return false
        }
        return !columnsAddStructure(columns, in: directory)
    }

    /// The SQLite URI that opens `url` read-only and `immutable`: nothing is written, not
    /// even `-wal` or `-shm`, and the `-wal` is not read.
    private static func immutableURI(for url: URL) -> String? {
        var components = URLComponents()
        components.scheme = "file"
        components.path = url.path
        components.query = "immutable=1"
        return components.string
    }

    /// `Z_METADATA`, where Core Data keeps the store's metadata as a property list.
    private static func immutableMetadata(at url: URL) -> [String: Any]? {
        guard let uri = immutableURI(for: url) else { return nil }
        var db: OpaquePointer?
        guard sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK, let db else {
            if db != nil { sqlite3_close(db) }
            return nil
        }
        defer { sqlite3_close(db) }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT Z_PLIST FROM Z_METADATA", -1, &statement, nil) == SQLITE_OK,
              let statement else { return nil }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW, let bytes = sqlite3_column_blob(statement, 0) else {
            return nil
        }
        let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 0)))
        var decoded = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
        if decoded?["$archiver"] != nil {
            let classes: [AnyClass] = [NSDictionary.self, NSArray.self, NSString.self, NSData.self, NSNumber.self]
            decoded = (try? NSKeyedUnarchiver.unarchivedObject(ofClasses: classes, from: data)) as? [String: Any]
        }
        guard let metadata = decoded, metadata[NSStoreModelVersionHashesKey] != nil else { return nil }
        return metadata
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
    /// opens the live store.
    private static func copyKeepsRows(
        _ copyURL: URL, in directory: URL, storeURL: URL, freeBytes: Int?,
        rescuesSearches: inout Bool, lacksSpace: inout Bool
    ) -> Bool {
        // A table or column this schema lacks would be dropped by the migration
        // below. Refuse before that, unless an older Kudos is what wrote it.
        if storeAddsStructure(copyURL, in: directory) {
            return false
        }
        guard let before = sqliteEntityRowCount(at: copyURL) else { return false }
        do {
            rescuesSearches = try MainSavedSearchRescue.isNeeded(at: copyURL, in: directory)
            if rescuesSearches {
                // Besides this copy: the rehearsal's copy, then the rollback copy and the
                // copy the rows are read from. Without the room one of those copies fails
                // first, and the reader would be told a newer version wrote the library.
                try MainSavedSearchRescue.requireRoom(2, for: storeURL, freeBytes: freeBytes)
                try MainSavedSearchRescue.rehearse(at: copyURL)
            } else {
                try withExtendedLifetime(currentContainer(at: copyURL)) {}
            }
        } catch {
            lacksSpace = isOutOfSpace(error)
            return false
        }
        guard let after = sqliteEntityRowCount(at: copyURL), after >= before else { return false }
        return true
    }

    nonisolated private struct RetiredColumn: Hashable {
        var table: String
        var name: String
        var type: String
    }

    /// Every column an older Kudos wrote that this schema lacks or types
    /// differently. The names are Core Data's own, read from stores written with
    /// the old shapes (`RetiredStoreSchemas.swift` in KudosTests). Match all three
    /// fields: anything else unknown was written by a newer Kudos. Add a row
    /// whenever a stored property is removed, renamed or retyped.
    private static let retiredColumns: Set<RetiredColumn> = [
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

    /// True when `copyURL` has an entity table or column that an empty store of
    /// this schema does not, or a shared column whose declared type differs,
    /// unless it is one of `retiredColumns`.
    /// Unreadable sqlite is treated as newer so the live file stays closed.
    private static func storeAddsStructure(_ copyURL: URL, in directory: URL) -> Bool {
        guard let store = sqliteColumns(at: copyURL) else { return true }
        return columnsAddStructure(store, in: directory)
    }

    /// `storeAddsStructure` for columns already read. The empty store it compares with is
    /// written in `directory`; when that fails, this is true.
    private static func columnsAddStructure(_ store: [String: [SQLiteColumn]], in directory: URL) -> Bool {
        let referenceURL = directory.appendingPathComponent("Reference.store")
        do {
            try writeEmptyReference(at: referenceURL)
        } catch {
            return true
        }
        guard let reference = sqliteColumns(at: referenceURL) else {
            return true
        }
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
        try withExtendedLifetime(currentContainer(at: url)) {}
    }

    struct SQLiteColumn: Hashable {
        var name: String
        var type: String
    }

    /// `immutable` reads a live store without writing to it (`immutableURI`).
    static func sqliteColumns(at url: URL, immutable: Bool = false) -> [String: [SQLiteColumn]]? {
        var path = url.path
        var flags = SQLITE_OPEN_READWRITE
        if immutable {
            guard let uri = immutableURI(for: url) else { return nil }
            path = uri
            flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI
        }
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, flags, nil) == SQLITE_OK, let db else {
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

    private static func sqliteTableInfo(_ db: OpaquePointer, table: String) -> [SQLiteColumn]? {
        guard sqliteIdentifier(table) else { return nil }
        var statement: OpaquePointer?
        let sql = "PRAGMA table_info(\"\(table)\")"
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            return nil
        }
        defer { sqlite3_finalize(statement) }
        var columns: [SQLiteColumn] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let name = sqliteColumnText(statement, 1) else { continue }
            let type = (sqliteColumnText(statement, 2) ?? "").uppercased()
            columns.append(SQLiteColumn(name: name, type: type))
        }
        return columns
    }

    /// Opens a copy or a scratch file with this schema, which migrates it.
    static func currentContainer(at url: URL) throws -> ModelContainer {
        let configuration = ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
        return try ModelContainer(for: schema, configurations: [configuration])
    }

    static func copyStoreFiles(from source: URL, to destination: URL) throws {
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
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let text = sqliteColumnText(statement, 0) else { continue }
            if text.hasPrefix("Z") && !text.hasPrefix("Z_") && sqliteIdentifier(text) {
                names.append(text)
            }
        }
        return names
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

    private static func sqliteColumnText(_ statement: OpaquePointer, _ column: Int32) -> String? {
        guard let bytes = sqlite3_column_text(statement, column) else { return nil }
        let count = Int(sqlite3_column_bytes(statement, column))
        let buffer = UnsafeBufferPointer(start: bytes, count: count)
        return String(decoding: buffer, as: UTF8.self)
    }

    private static func sqliteIdentifier(_ name: String) -> Bool {
        !name.isEmpty && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }
    }

    /// The replacement for `fatalError` in `MyApp`. Returns; it does not trap,
    /// delete, or migrate.
    private static func refused() -> LibraryStoreOpenOutcome {
        Log.library.error("Library store did not open. Leaving it unchanged.")
        return .newerVersion
    }

    /// Not "a newer version": that sends the reader looking for an update that does not
    /// exist.
    private static func outOfSpace() -> LibraryStoreOpenOutcome {
        Log.library.error("No room to open the library. Leaving it unchanged.")
        return .outOfSpace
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
    static let outOfSpaceTitle = "There is not enough free space to open this library"
    static let outOfSpaceExplanation = """
    Kudos keeps a copy of this library before it updates it, and the copy does not fit. \
    Nothing was changed. Free up some space, then open Kudos again.
    """

    /// The same screen for a library that needs a rollback copy there is no room for.
    let isOutOfSpace: Bool

    @State private var theme = ThemeManager()

    init(isOutOfSpace: Bool = false) {
        self.isOutOfSpace = isOutOfSpace
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text(isOutOfSpace ? Self.outOfSpaceTitle : Self.title)
                    .font(.title2.bold())
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text(isOutOfSpace ? Self.outOfSpaceExplanation : Self.explanation)
                    .font(.body)
                    .foregroundStyle(.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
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
