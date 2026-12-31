import CoreData
import Foundation
import OSLog
import SQLite3
import SwiftData
import SwiftUI

/// What `MyApp` does with the on-disk library. `.newerVersion` is a store a newer
/// Kudos wrote: a higher schema version, an entity, a table or a column this build
/// lacks. `.notOpened` says nothing about who wrote it: the check or the open failed
/// (a copy that failed, a lock not taken in time, a file that cannot be read, a failed
/// rehearsal, migration or `putBack`), and trying again can work. `.outOfSpace` is a
/// library whose saved searches must be moved (`MainSavedSearchRescue`), on a device
/// without room for that move's copies; trying again can work too. An older store
/// opens, and SwiftData may lightweight-migrate it. A store that was not checked is
/// never handed to the migrator.
enum LibraryStoreOpenOutcome {
    case opened(ModelContainer)
    case newerVersion
    case notOpened
    case outOfSpace

    /// The open library, if there is one. What the background task gets.
    var container: ModelContainer? {
        if case .opened(let container) = self { return container }
        return nil
    }

    /// `open` runs only after an open that can be tried again, so an open library is
    /// never opened twice, and a newer one is never opened.
    func retried(_ open: () -> LibraryStoreOpenOutcome) -> LibraryStoreOpenOutcome {
        switch self {
        case .notOpened, .outOfSpace: return open()
        case .opened, .newerVersion: return self
        }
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
    /// preview and any caller that must not touch a file. A newer store returns
    /// `.newerVersion`, and one that could not be checked `.notOpened`, before
    /// `ModelContainer` opens that file. An older store is opened, which
    /// lightweight-migrates it. The saved searches of a `main` library go around that
    /// migration (`MainSavedSearchRescue`), and are back before the container is
    /// returned. Only under `RescueLock`: a library with a lock or a searches file is
    /// not even probed without it, and nothing is moved without it. `freeBytes`,
    /// `lockWait`, `step`, `beforeLock` (run after a probe outside the lock found
    /// searches to move, before the lock is taken), `copyStore` (in place of the
    /// probe's copy: a full disk) and `readsWithoutCopy` (false: the copy-free metadata
    /// read fails, as with no room for the `-wal`'s copy) are for tests.
    static func open(
        storeURL: URL? = nil,
        inMemory: Bool = false,
        freeBytes: Int? = nil,
        lockWait: TimeInterval = 10,
        step: (MainSavedSearchRescue.Step) -> Void = { _ in },
        beforeLock: () -> Void = {},
        copyStore: ((URL, URL) throws -> Void)? = nil,
        readsWithoutCopy: Bool = true
    ) -> LibraryStoreOpenOutcome {
        let configuration = configuration(storeURL: storeURL, inMemory: inMemory)
        let onDisk = !configuration.isStoredInMemoryOnly
        if onDisk { removeStaleScratchDirectories() }
        var probe = Probe()
        /// True only on evidence that a newer Kudos wrote the store. Nil when the check
        /// could not tell.
        func refuses() -> Bool? {
            probe = Probe()
            do {
                return try refusesExistingStore(
                    configuration, freeBytes: freeBytes, copyStore: copyStore ?? copyStoreFiles,
                    readsWithoutCopy: readsWithoutCopy, probe: &probe
                )
            } catch {
                probe.lacksRoom = error is MainSavedSearchRescue.NoRoom
                return nil
            }
        }
        // On macOS a second process can open the library at the same time. Both would set
        // the searches aside, or put them back twice, and a probe that copies the store while
        // the other one moves them reads a store halfway through. The lock is only taken when
        // there is something to move, or was, so a library that needs nothing gets no lock file.
        // Without the lock another process may be moving the searches, so no probe runs and
        // nothing is moved: the library stays closed and unchanged, and Try Again can open it.
        let lockPath = configuration.url.path + ".rescue.lock"
        let searchesPath = MainSavedSearchRescue.fileURL(for: configuration.url).path
        var lock: RescueLock?
        defer { lock?.unlock() }
        func takeLock() -> Bool {
            lock = RescueLock(beside: configuration.url, wait: lockWait)
            return lock != nil
        }
        if onDisk, FileManager.default.fileExists(atPath: lockPath)
            || FileManager.default.fileExists(atPath: searchesPath) {
            guard takeLock() else { return notOpened() }
        }
        // Under the lock the first probe's answer stands unless another process wrote since.
        let firstProbeRead = onDisk ? fileStamps(of: configuration.url) : nil
        var answer = refuses()
        // Another process may have started moving the searches after the check above.
        if answer != false, onDisk, lock == nil, FileManager.default.fileExists(atPath: lockPath) {
            guard takeLock() else { return notOpened() }
            answer = refuses()
        }
        if answer == false, onDisk, lock == nil,
           probe.rescuesSearches || FileManager.default.fileExists(atPath: searchesPath) {
            beforeLock()
            guard takeLock() else { return notOpened() }
            // The other process may have moved the searches while this one waited. A second
            // probe copies and rehearses the whole library again, on the main thread.
            if firstProbeRead == nil || fileStamps(of: configuration.url) != firstProbeRead {
                answer = refuses()
            }
        }
        switch answer {
        case true?: return refused()
        case nil: return probe.lacksRoom ? outOfSpace() : notOpened()
        case false?: break
        }
        let rescuesSearches = probe.rescuesSearches
        // Never reached without the lock (above); kept so no change there can move them.
        if rescuesSearches, lock == nil { return notOpened() }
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
                if lock != nil {
                    try MainSavedSearchRescue.putBack(into: container, storeURL: configuration.url, step: step)
                    MainSavedSearchRescue.removeExpiredRollbackCopy(of: configuration.url)
                }
                BookmarkIdentity.separateSharedIDs(in: container)
            }
            return .opened(container)
        } catch {
            return error is MainSavedSearchRescue.NoRoom ? outOfSpace() : notOpened()
        }
    }

    /// What a probe found besides its answer.
    private struct Probe {
        /// Saved searches in `main`'s shape or the 2026-08-05/06 builds', rehearsed on the copy.
        var rescuesSearches = false
        /// The check failed on `MainSavedSearchRescue.requireRoom`, not on the store.
        var lacksRoom = false
    }

    /// A full disk, as `FileManager`, POSIX or SQLite reports it, here or underneath. Only
    /// decides whether a probe whose copy failed reads the live store instead.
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
    /// probe and no step of the rescue. The launch runs on the main thread, so it never
    /// waits longer.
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

    /// The window contents for `outcome`. The closed screens are not given a
    /// container, so they cannot read or write the library.
    @ViewBuilder
    static func root(_ outcome: LibraryStoreOpenOutcome, retry: @escaping () -> Void = {}) -> some View {
        switch outcome {
        case .opened(let container):
            ContentView()
                .modelContainer(container)
        case .newerVersion:
            LibraryNewerVersionScreen()
        case .notOpened:
            LibraryNotOpenedScreen(retry: retry)
        case .outOfSpace:
            LibraryOutOfSpaceScreen(retry: retry)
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
    /// cannot tell. `probe` gets what else was found.
    private static func refusesExistingStore(
        _ configuration: ModelConfiguration, freeBytes: Int?, copyStore: (URL, URL) throws -> Void,
        readsWithoutCopy: Bool, probe: inout Probe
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
        // Named with this process, so `removeStaleScratchDirectories` leaves it to this open.
        let directory = scratchDirectory("kudos-store-probe-")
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
        let uncopied = readsWithoutCopy ? metadataWithoutCopy(of: url, in: directory) : nil
        if uncopied == nil {
            do {
                try makeCopy()
            } catch let error where isOutOfSpace(error) && liveStoreIsCurrent(at: url, model: model) {
                // No room for the copy. A library this schema opens as it is needs neither
                // the copy nor a migration, so it opens. Any other one stays closed.
                return false
            }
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
        // is one an older Kudos is known to have written. With no room for the copy
        // an older library stays closed: it is never migrated unchecked.
        if uncopied != nil { try makeCopy() }
        return try !copyKeepsRows(copyURL, in: directory, storeURL: url, freeBytes: freeBytes, probe: &probe)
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
        if isMissingOrEmpty(url.path + "-wal") { return storeMetadata(atURI: url.absoluteString + "?immutable=1") }
        let cloneDirectory = directory.appendingPathComponent("clone", isDirectory: true)
        let clone = cloneDirectory.appendingPathComponent(url.lastPathComponent)
        do {
            try manager.createDirectory(at: cloneDirectory, withIntermediateDirectories: true)
            guard clonefile(url.path, clone.path, 0) == 0 else { return nil }
            try manager.copyItem(atPath: url.path + "-wal", toPath: clone.path + "-wal")
        } catch {
            return nil
        }
        return storeMetadata(atURI: clone.absoluteString)
    }

    /// The plain read-only read of the live store (`liveURI`), used only when the probe's
    /// copy does not fit, and only to say that the library is current: no newer version,
    /// and the hashes of this schema. Anything else, newer included, is for the copy to
    /// decide, so the library stays closed.
    private static func liveStoreIsCurrent(at url: URL, model: NSManagedObjectModel) -> Bool {
        guard isMissingOrEmpty(url.path + "-journal"), let uri = liveURI(for: url),
              let metadata = storeMetadata(atURI: uri), !metadataHasNewerSchemaVersion(metadata) else {
            return false
        }
        return model.isConfiguration(withName: nil, compatibleWithStoreMetadata: metadata)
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
    /// WAL on, so a WAL that is not empty means there was a library.
    private static func sidecarsHoldNoLibrary(_ storeURL: URL) -> Bool {
        isMissingOrEmpty(storeURL.path + "-wal") && journalIsFromCreation(storeURL.path + "-journal")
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
    /// or rehearsal that fails or loses rows on the copy throws, and is not tried on
    /// the store.
    private static func copyKeepsRows(
        _ copyURL: URL, in directory: URL, storeURL: URL, freeBytes: Int?, probe: inout Probe
    ) throws -> Bool {
        // A table or column this schema lacks would be dropped by the migration
        // below. Refuse before that, unless an older Kudos is what wrote it.
        if try storeAddsStructure(copyURL, in: directory) {
            return false
        }
        guard let before = sqliteEntityRowCount(at: copyURL) else { throw CocoaError(.fileReadUnknown) }
        probe.rescuesSearches = try MainSavedSearchRescue.isNeeded(at: copyURL, in: directory)
        if probe.rescuesSearches {
            // Besides this copy: the rehearsal's copy, then the rollback copy and the
            // copy the rows are read from. Without the room one of those copies fails
            // first, so `requireRoom` says so before any of them.
            try MainSavedSearchRescue.requireRoom(2, for: storeURL, freeBytes: freeBytes)
            try MainSavedSearchRescue.rehearse(at: copyURL)
        } else {
            try withExtendedLifetime(currentContainer(at: copyURL)) {}
        }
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
        guard let store = sqliteColumns(at: copyURL), let joins = sqliteJoinTables(at: copyURL) else {
            throw CocoaError(.fileReadUnknown)
        }
        return try columnsAddStructure(store, joins: joins, in: directory)
    }

    /// `storeAddsStructure` for tables already read. The empty store it compares with is
    /// written in `directory`. When that write fails its error is thrown, so a full disk is
    /// not taken for a newer library. Internal for tests.
    static func columnsAddStructure(
        _ store: [String: [SQLiteColumn]], joins: Set<String> = [], in directory: URL
    ) throws -> Bool {
        let referenceURL = directory.appendingPathComponent("Reference.store")
        try withExtendedLifetime(currentContainer(at: referenceURL)) {}
        guard let reference = sqliteColumns(at: referenceURL),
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

    /// Returns; it does not trap, delete, or migrate.
    private static func refused() -> LibraryStoreOpenOutcome {
        Log.library.error("Library store was written by a newer Kudos. Leaving it unchanged.")
        return .newerVersion
    }

    private static func notOpened() -> LibraryStoreOpenOutcome {
        Log.library.error("Library store could not be checked or opened. Leaving it unchanged.")
        return .notOpened
    }

    /// Not "a newer version": that sends the reader looking for an update that does not
    /// exist.
    private static func outOfSpace() -> LibraryStoreOpenOutcome {
        Log.library.error("No room to move the library's saved searches. Leaving it unchanged.")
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

    /// Size and modification date of the store, its `-wal` and the searches file, or nil
    /// when one that is there cannot be read. "none" for a file that is not there.
    private static func fileStamps(of storeURL: URL) -> [String]? {
        var stamps: [String] = []
        for path in [storeURL.path, storeURL.path + "-wal", MainSavedSearchRescue.fileURL(for: storeURL).path] {
            guard FileManager.default.fileExists(atPath: path) else {
                stamps.append("none")
                continue
            }
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
                  let size = attributes[.size] as? Int,
                  let date = attributes[.modificationDate] as? Date else { return nil }
            stamps.append("\(size) \(date.timeIntervalSinceReferenceDate)")
        }
        return stamps
    }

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

    static func sqliteColumns(at url: URL) -> [String: [SQLiteColumn]]? {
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

/// The library could not be checked or opened, which says nothing about its
/// version. `retry` runs the whole launch check again. The text says only what Kudos
/// did, which holds on every path here: a damaged library (Kudos cannot know what it
/// held), a first launch (the attempt may leave an empty file), and a failure after
/// `setAside`, the migration or `putBack` (the searches wait in their file, beside a
/// rollback copy). So not "nothing was lost" and not "nothing was changed".
struct LibraryNotOpenedScreen: View {
    static let title = "Kudos couldn’t open your library"
    static let explanation = """
    Kudos hasn’t deleted anything you saved. If storage is almost full, \
    free up some space, then try again.
    """
    static let retryTitle = "Try Again"

    var retry: () -> Void

    var body: some View {
        LibraryClosedScreen(title: Self.title, explanation: Self.explanation, retry: retry)
    }
}

/// A `main` library whose saved searches must be moved before it opens, and the copies
/// that move keeps do not fit (`MainSavedSearchRescue.requireRoom`). Not "a newer
/// version": that sends the reader looking for an update that does not exist.
struct LibraryOutOfSpaceScreen: View {
    static let title = "There is not enough free space to open this library"
    static let explanation = """
    Kudos keeps a copy of this library before it updates it, and the copy does not fit. \
    Nothing was changed. Free up some space, then try again.
    """

    var retry: () -> Void

    var body: some View {
        LibraryClosedScreen(title: Self.title, explanation: Self.explanation, retry: retry)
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
