#if os(iOS)
import Foundation
import SwiftData
import SwiftUI
import Testing
@testable import Kudos

/// Files opened from outside the app, in the window that shows them. None of these
/// imports succeeds, so no test puts a file in the app's own folders or asks AO3.
@MainActor
@Suite(.serialized)
struct ExternalFileImportTests {
    @Test func incomingFilesAreQueuedBeforeInspectionStarts() {
        let importer = ExternalFileImport()
        let view = ContentView(externalImport: importer)
        let files = [URL(fileURLWithPath: "/tmp/first.txt"), URL(fileURLWithPath: "/tmp/second.txt")]
        view.openIncomingURLs(files)
        #expect(importer.waiting == files)
    }

    /// Three files at once, held while the library opened or opened while the first is
    /// asked about. Cancel the first, let the second fail, and the third is still asked
    /// about. Only the sheets drive this: each has to ask for the next file.
    @Test(arguments: [true, false])
    func everyFileIsAskedAboutOnItsOwn(held: Bool) async throws {
        let setup = try Setup()
        defer { setup.cleanUp() }
        let files = try ["First.txt", "Second.rar", "Third.txt"].map(setup.makeFile)
        let externalImport = ExternalFileImport()
        let host = try setup.host(externalImport, heldURLs: held ? files : [])
        defer { host.close() }
        if !held {
            try await host.waitForSheetDepth(0)
            for file in files { await externalImport.handle(file) }
        }

        try await wait("the first file") { externalImport.pendingImport?.url == files[0] }
        try await host.waitForSheetDepth(1)
        #expect(try await host.activate("Cancel"))

        try await wait("the second file") { externalImport.pendingImport?.url == files[1] }
        try await host.waitForSheetDepth(1)
        #expect(try await host.activate("Import"))
        try await wait("the failure") { externalImport.notice != nil }
        let failure = try await host.read(until: "Couldn't Import This File", attempts: 40, minimumSheetDepth: 1)
        #expect(failure.contains("Couldn't Import This File"))
        #expect(externalImport.pendingImport == nil, "the third file covered the result of the second")
        #expect(try await host.activate("Done"))

        try await wait("the third file") { externalImport.pendingImport?.url == files[2] }
        try await host.waitForSheetDepth(1)
        #expect(try await host.activate("Cancel"))
        try await host.waitForSheetDepth(0)
        #expect(externalImport.pendingImport == nil)
        #expect(try setup.context.fetch(FetchDescriptor<SavedWork>()).count == setup.worksBefore)
    }

    /// Read Now opens the book. A file that still waits is asked about once it is closed.
    @Test func aWaitingFileIsAskedAboutAfterTheBookReadNowOpened() async throws {
        let setup = try Setup()
        defer { setup.cleanUp() }
        let file = try setup.makeFile("Waiting.txt")
        let externalImport = ExternalFileImport()
        let host = try setup.host(externalImport)
        defer { host.close() }
        try await host.waitForSheetDepth(0)
        externalImport.notice = ExternalFileImport.successNotice(for: (.imported(setup.fixture.work), nil))
        await externalImport.handle(file)
        #expect(externalImport.pendingImport == nil, "the file covered the result before it")
        #expect(try await host.activate("Read Now"))
        let reader = try await host.readRevealedReaderChapter(ConcealedWorkSweepFixture.chapter)
        #expect(reader.contains(ConcealedWorkSweepFixture.chapter))
        #expect(externalImport.pendingImport == nil)
        // The reader's own bar, with its Close button, may have hidden itself by now.
        let book = try #require(host.window.rootViewController?.presentedViewController)
        book.dismiss(animated: false)
        try await wait("the file after the book") { externalImport.pendingImport?.url == file }
    }

    private func wait(_ what: String, until isReady: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !isReady(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(isReady(), "Waited ten seconds for \(what)")
    }

    @MainActor
    private struct Setup {
        let fixture: ConcealedWorkSweepFixture
        let worksBefore: Int
        private let directory: URL
        private let changelogKey = "lastSeenChangelogVersion"
        private let previousChangelog: Any?

        var context: ModelContext { fixture.container.mainContext }

        init() throws {
            fixture = try ConcealedWorkSweepFixture(screen: .importResult, mode: .hide)
            // A local file without a rating is not covered, so Read Now is offered.
            fixture.work.ao3WorkID = nil
            fixture.work.sourceURL = ""
            fixture.work.rating = ""
            try fixture.container.mainContext.save()
            worksBefore = try fixture.container.mainContext.fetch(FetchDescriptor<SavedWork>()).count
            directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("external-import-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            previousChangelog = UserDefaults.standard.object(forKey: changelogKey)
            Changelog.markSeen()
        }

        func makeFile(_ name: String) throws -> URL {
            let url = directory.appendingPathComponent(name)
            // A RAR archive is recognised and refused before anything is copied.
            try Data((name.hasSuffix(".rar") ? "Rar!" : "Some text").utf8).write(to: url)
            return url
        }

        func host(_ externalImport: ExternalFileImport, heldURLs: [URL] = []) throws -> SweepWindow {
            try SweepWindow(root: AnyView(fixture.appRoot(externalImport: externalImport, heldURLs: heldURLs)))
        }

        func cleanUp() {
            UserDefaults.standard.set(previousChangelog, forKey: changelogKey)
            try? FileManager.default.removeItem(at: directory)
            fixture.cleanUp()
        }
    }
}
#endif
