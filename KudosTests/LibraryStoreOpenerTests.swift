import CoreData
import CryptoKit
import Foundation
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
