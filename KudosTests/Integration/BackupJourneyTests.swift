import Foundation
import SwiftData
import Testing
@testable import Kudos

extension IntegrationSuites {
    /// A backup made by the settings page's own steps, and what comes back out of it.
    @MainActor
    struct BackupJourneyTests {
        private typealias Work = FakeAO3.Work

        /// A new phone gets back everything: books byte for byte, places, queues in
        /// order, collections, searches, notes and settings.
        @Test func aNewPhoneGetsEverythingBack() async throws {
            try await twoPhones { old, new in
                try await old.stockLibrary()
                let facts = try old.facts()
                let backup = try await backUp(old)
                for work in try old.works() { try FileManager.default.removeItem(at: work.fileURL) }

                let summary = try restore(backup, on: new)

                try expectSame(new.facts(), facts)
                #expect(facts.books.count == 2)
                #expect(facts.queues == ["Rainy days": [Work.short, Work.threeChapters]])
                #expect(facts.notes.count == 1)
                #expect(new.defaults.double(forKey: "readerFontPt") == 23)
                #expect(summary.works == 2)
                #expect(summary.worksMissingPromisedEPUB == 0)
                #expect(summary.skippedInvalidEPUBs == 0)

                // Bringing the same backup in again adds nothing.
                _ = try restore(backup, on: new)
                try expectSame(new.facts(), facts)
                try new.relaunch()
                try expectSame(new.facts(), facts)
            }
        }

        /// An old backup does not take back what happened since.
        @Test func anOldBackupDoesNotUndoNewerReading() async throws {
            try await journey { phone in
                try await phone.stockLibrary()
                let backup = try await backUp(phone)
                try await Task.sleep(for: .milliseconds(1100))
                phone.read(try phone.work(Work.threeChapters), toChapter: 3, of: 3)
                #expect(try await phone.download(Work.moderated) == [.done])
                let facts = try phone.facts()

                _ = try restore(backup, on: phone)

                try expectSame(phone.facts(), facts)
            }
        }

        /// A file that was cut short, or is no backup at all, is refused before anything is touched.
        @Test func aFileThatIsNoWholeBackupTouchesNothing() async throws {
            try await journey { phone in
                try await phone.stockLibrary()
                let facts = try phone.facts()
                let whole = try Data(contentsOf: try await backUp(phone))
                let damaged = phone.folder.appendingPathComponent("Damaged.kudosbackup")
                let files = [
                    whole.prefix(whole.count / 2), whole.dropLast(30), Data("<html>Not a backup</html>".utf8), Data()
                ]
                for bytes in files {
                    try bytes.write(to: damaged)
                    #expect(throws: (any Error).self, "\(bytes.count) bytes") { try restore(damaged, on: phone) }
                    try expectSame(phone.facts(), facts)
                }
            }
        }

        /// One book in the backup is damaged. The good copy on the old phone stays,
        /// and a new phone gets the other book whole and is told about this one,
        /// never a broken book that claims to be there.
        @Test func aDamagedBookInsideABackupIsNeverInstalled() async throws {
            try await twoPhones { old, new in
                try await old.stockLibrary()
                let facts = try old.facts()
                let backup = try await backUp(old)
                let short = try old.work(Work.short)
                var bytes = try Data(contentsOf: backup)
                let name = try #require(bytes.range(of: Data("Works/\(short.id.uuidString).epub".utf8)))
                // In the middle, where its text is: the book's own list of files stays whole, so only the backup's
                // checksum can tell.
                bytes[name.upperBound + (try Data(contentsOf: short.fileURL)).count / 2] ^= 0xFF
                try bytes.write(to: backup)

                _ = try restore(backup, on: old)
                try expectSame(old.facts(), facts)

                for work in try old.works() { try FileManager.default.removeItem(at: work.fileURL) }
                let summary = try restore(backup, on: new)
                #expect(summary.worksMissingPromisedEPUB + summary.skippedInvalidEPUBs == 1)
                #expect(try new.facts().books[Work.threeChapters] == facts.books[Work.threeChapters])
                let restored = try new.work(Work.short)
                #expect(restored.title == short.title)
                #expect(!FileManager.default.fileExists(atPath: restored.fileURL.path))
                #expect(!restored.hasEPUB)
            }
        }

        // MARK: Helpers

        private func twoPhones(_ steps: (Phone, Phone) async throws -> Void) async throws {
            try await journey { old in
                let new = try Phone()
                do {
                    try await steps(old, new)
                } catch {
                    await new.wipe()
                    throw error
                }
                await new.wipe()
            }
        }

        /// The steps of `exportBackup()` in SettingsBackupPage.
        private func backUp(_ phone: Phone) async throws -> URL {
            try phone.context.save()
            let context = phone.context
            let plan = try KudosBackupService.makeExportPlan(
                works: phone.all(SavedWork.self),
                bookmarks: phone.all(Bookmark.self),
                fonts: phone.all(CustomFont.self),
                collections: phone.all(WorkCollection.self),
                readingQueues: phone.all(ReadingQueue.self),
                annotations: phone.all(ReadingAnnotation.self),
                savedSearches: phone.all(SavedSearch.self),
                readingSessions: phone.all(ReadingSession.self),
                readingFavorites: phone.all(ReadingFavorite.self),
                fandomReadWatermarks: phone.all(FandomReadWatermark.self),
                followedTags: phone.all(FollowedTag.self),
                tagAliases: phone.all(TagAlias.self),
                chapterUpdateEvents: InsightsEventStore.snapshot(ChapterUpdateEvent.self, in: context),
                ownAO3ActionEvents: InsightsEventStore.snapshot(OwnAO3ActionEvent.self, in: context),
                tombstones: phone.all(SyncTombstone.self),
                defaults: phone.defaults
            )
            let file = phone.folder.appendingPathComponent("Kudos Backup.kudosbackup")
            let result = try await Task.detached { try KudosBackupService.writeArchive(plan, to: file) }.value
            #expect(result.skippedEntries.isEmpty)
            return file
        }

        /// The steps of `importBackup` and `restorePendingBackup` there.
        @discardableResult
        private func restore(_ file: URL, on phone: Phone) throws -> KudosBackupRestoreSummary {
            let manifest = try KudosBackupContents.preConfirmManifest(from: file)
            let identity = try KudosBackupContents.sourceIdentity(of: file, manifest: manifest)
            let backup = try KudosBackupContents.readForConfirmedImport(
                from: file, expectedIdentity: identity, manifest: manifest
            )
            return try KudosBackupService.restore(backup, into: phone.context, defaults: phone.defaults, mode: .merge)
        }
    }
}
