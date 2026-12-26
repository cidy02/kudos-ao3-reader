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
        let onDisk = !configuration.isStoredInMemoryOnly
        if onDisk { removeStaleScratchDirectories() }
        var probe = Probe()
        func refuses() -> Bool {
            probe = Probe()
            return refusesExistingStore(
                configuration, freeBytes: freeBytes, probeCopyError: probeCopyError, probe: &probe
            )
        }
        // On macOS a second process can open the library at the same time. Both would set
        // the searches aside, or put them back twice, and a probe that copies the store while
        // the other one moves them reads a store halfway through. The lock is only taken when
        // there is something to move, or was, so a library that needs nothing gets no lock file.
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
            return probe.lacksSpace ? outOfSpace() : refused()
        }
        if onDisk, !isLockTried, probe.rescuesSearches || FileManager.default.fileExists(atPath: searchesPath) {
            beforeLock()
            takeLock()
            // The other process may have moved the searches while this one waited.
            if refuses() {
                return probe.lacksSpace ? outOfSpace() : refused()
            }
        }
        let rescuesSearches = probe.rescuesSearches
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
            if onDisk {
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

    /// What a probe found besides its answer.
    private struct Probe {
        /// A `main` library with saved searches, rehearsed on the copy.
        var rescuesSearches = false
        /// The refusal is a full disk, not the store.
        var lacksSpace = false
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
    /// store is not a refusal: SwiftData lightweight-migrates it. `probe` gets what else
    /// was found.
    private static func refusesExistingStore(
        _ configuration: ModelConfiguration, freeBytes: Int?, probeCopyError: (any Error)?,
        probe: inout Probe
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
        let directory = scratchDirectory("kudos-store-probe-")
        defer { try? FileManager.default.removeItem(at: directory) }
        let copyURL = directory.appendingPathComponent(url.lastPathComponent)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if let probeCopyError { throw probeCopyError }
            try copyStoreFiles(from: url, to: copyURL)
        } catch {
            guard isOutOfSpace(error) else { return true }
            // No room for the copy. A library this schema opens as it is needs neither the
            // copy nor a rescue, so the live file decides, read without the copy
            // (`liveURI`). Only a library that needs the copy stays closed for want of space.
            if let metadata = liveMetadata(at: url) {
                if let refuses = refusesByMetadata(metadata, model: model) {
                    return refuses
                }
                // Same names, other hashes: an older library, which the base migrated in
                // place. It still opens in place when its tables say it needs no rescue.
                if liveStoreOnlyNeedsMigration(at: url, in: directory) {
                    return false
                }
            }
            probe.lacksSpace = true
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
        return !copyKeepsRows(copyURL, in: directory, storeURL: url, freeBytes: freeBytes, probe: &probe)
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

    /// The live store's metadata, read without the probe's copy (`liveURI`). Nil when it
    /// cannot be read, or a rollback journal holds what the store does not have yet.
    private static func liveMetadata(at url: URL) -> [String: Any]? {
        guard sideFileSize(of: url, "-journal") == 0, let uri = liveURI(for: url) else { return nil }
        return storeMetadata(atURI: uri)
    }

    /// Bytes in `<store><suffix>`, 0 when there is no such file.
    private static func sideFileSize(of url: URL, _ suffix: String) -> Int {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path + suffix)
        return attributes?[.size] as? Int ?? 0
    }

    /// An older live store with no table or column this schema lacks (`columnsAddStructure`)
    /// and no `main` saved searches table, which the rescue and its copies would need. Read
    /// as `liveMetadata` reads it. Anything else stays closed.
    private static func liveStoreOnlyNeedsMigration(at url: URL, in directory: URL) -> Bool {
        guard sideFileSize(of: url, "-journal") == 0,
              let columns = sqliteColumns(at: url, live: true) else { return false }
        if columns["ZSAVEDSEARCH"]?.contains(where: { $0.name == "ZLANGUAGE" }) == true {
            return false
        }
        return (try? columnsAddStructure(columns, in: directory)) == false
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
        _ copyURL: URL, in directory: URL, storeURL: URL, freeBytes: Int?, probe: inout Probe
    ) -> Bool {
        do {
            // A table or column this schema lacks would be dropped by the migration
            // below. Refuse before that, unless an older Kudos is what wrote it.
            if try storeAddsStructure(copyURL, in: directory) {
                return false
            }
            guard let before = sqliteEntityRowCount(at: copyURL) else { return false }
            probe.rescuesSearches = try MainSavedSearchRescue.isNeeded(at: copyURL, in: directory)
            if probe.rescuesSearches {
                // Besides this copy: the rehearsal's copy, then the rollback copy and the
                // copy the rows are read from. Without the room one of those copies fails
                // first, and the reader would be told a newer version wrote the library.
                try MainSavedSearchRescue.requireRoom(2, for: storeURL, freeBytes: freeBytes)
                try MainSavedSearchRescue.rehearse(at: copyURL)
            } else {
                try withExtendedLifetime(currentContainer(at: copyURL)) {}
            }
            guard let after = sqliteEntityRowCount(at: copyURL), after >= before else { return false }
            return true
        } catch {
            // The empty store `storeAddsStructure` writes can be what did not fit.
            probe.lacksSpace = isOutOfSpace(error)
            return false
        }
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
    private static func storeAddsStructure(_ copyURL: URL, in directory: URL) throws -> Bool {
        guard let store = sqliteColumns(at: copyURL) else { return true }
        return try columnsAddStructure(store, in: directory)
    }

    /// `storeAddsStructure` for columns already read. The empty store it compares with is
    /// written in `directory`. When that write fails its error is thrown, so a full disk is
    /// not taken for a newer library. Internal for tests.
    static func columnsAddStructure(_ store: [String: [SQLiteColumn]], in directory: URL) throws -> Bool {
        let referenceURL = directory.appendingPathComponent("Reference.store")
        try withExtendedLifetime(currentContainer(at: referenceURL)) {}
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

/// The probe's scratch folders and its SQLite reads.
extension LibraryStoreOpener {
    /// A folder in tmp for one copy of the store, named with this process so that a later
    /// launch can tell a killed launch's folder from a running one's.
    static func scratchDirectory(_ prefix: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)\(getpid())-\(UUID().uuidString)", isDirectory: true)
    }

    /// Removes the probe's and the export's folders of processes that no longer run. Each
    /// holds a whole copy of the store, and every launch that was killed leaves its own. A
    /// name with no process id is an older build's, left behind the same way.
    static func removeStaleScratchDirectories() {
        let manager = FileManager.default
        let temporary = manager.temporaryDirectory
        guard let names = try? manager.contentsOfDirectory(atPath: temporary.path) else { return }
        for name in names {
            guard let prefix = scratchPrefixes.first(where: { name.hasPrefix($0) }) else { continue }
            let owner = name.dropFirst(prefix.count).prefix { $0 != "-" }
            // `kill` with no signal only asks whether the process is there.
            if let pid = pid_t(owner), pid == getpid() || kill(pid, 0) == 0 || errno != ESRCH {
                continue
            }
            try? manager.removeItem(at: temporary.appendingPathComponent(name))
        }
    }

    private static let scratchPrefixes = ["kudos-store-probe-", "kudos-main-searches-"]

    /// The SQLite URI that reads the live store read-only with the commits in its `-wal`,
    /// as the app would see them: a killed app leaves a `-wal` of full size, often with
    /// frames that are not in the main file yet. That read writes neither the store nor
    /// its `-wal`; SQLite may rebuild `-shm`, its index of the `-wal`. With no `-wal` the
    /// main file is the whole store, and it is read `immutable`, which writes nothing: a
    /// read-only open could create a `-wal` and a `-shm` beside it.
    private static func liveURI(for url: URL) -> String? {
        var components = URLComponents()
        components.scheme = "file"
        components.path = url.path
        if !FileManager.default.fileExists(atPath: url.path + "-wal") {
            components.query = "immutable=1"
        }
        return components.string
    }

    /// `Z_METADATA`, where Core Data keeps the store's metadata as a property list.
    private static func storeMetadata(atURI uri: String) -> [String: Any]? {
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

    struct SQLiteColumn: Hashable {
        var name: String
        var type: String
    }

    /// `live` reads a live store without writing it (`liveURI`).
    static func sqliteColumns(at url: URL, live: Bool = false) -> [String: [SQLiteColumn]]? {
        var path = url.path
        var flags = SQLITE_OPEN_READWRITE
        if live {
            guard let uri = liveURI(for: url) else { return nil }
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
