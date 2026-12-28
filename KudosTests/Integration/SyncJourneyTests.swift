import Foundation
import SwiftData
import Testing
@testable import Kudos

extension IntegrationSuites {
    /// Two devices of one reader that share a folder and never talk to each other.
    @MainActor
    struct SyncJourneyTests {
        private typealias Work = FakeAO3.Work

        /// A new device gets the whole library from the folder, the books themselves included.
        @Test func aSecondDeviceGetsEverything() async throws {
            try await twoDevices { phone, tablet in
                try await phone.stockLibrary()
                let facts = try phone.facts()
                try await sync(phone)
                try takeAwayFiles(of: phone)

                try await sync(tablet)

                try expectSame(tablet.facts(), facts)
                #expect(tablet.defaults.double(forKey: "readerFontPt") == 23)
                #expect(try tablet.liveWorks().allSatisfy { $0.epubDigest == Storage.fileDigest(at: $0.fileURL) })
                // Another round with nothing new changes nothing on either side.
                try await sync(phone)
                try await sync(tablet)
                try expectSame(phone.facts(), facts)
                try expectSame(tablet.facts(), facts)
            }
        }

        /// The place read last wins on both devices, whichever device reached the
        /// folder last, and also when it is earlier in the book.
        @Test func thePlaceReadLastWins() async throws {
            try await twoDevices { phone, tablet in
                #expect(try await phone.download(Work.threeChapters) == [.done])
                try await sync(phone)
                try await sync(tablet)

                phone.read(try phone.work(Work.threeChapters), toChapter: 1, of: 3)
                try await nextSecond()
                tablet.read(try tablet.work(Work.threeChapters), toChapter: 3, of: 3)
                try await sync(tablet)
                try await sync(phone)
                try await sync(tablet)
                let third = Phone.place(inChapter: 3, of: 3)
                #expect(try phone.work(Work.threeChapters).readiumLocator == third)
                #expect(try tablet.work(Work.threeChapters).readiumLocator == third)

                try await nextSecond()
                phone.read(try phone.work(Work.threeChapters), toChapter: 2, of: 3)
                try await sync(phone)
                try await sync(tablet)
                let second = Phone.place(inChapter: 2, of: 3)
                #expect(try phone.work(Work.threeChapters).readiumLocator == second)
                #expect(try tablet.work(Work.threeChapters).readiumLocator == second)
            }
        }

        /// What was deleted on one device is in Recently Deleted on the other, its book included. Deleting it for good
        /// then doesn't let the other device bring it back, not even to a third one.
        @Test func aDeletedWorkDoesNotComeBack() async throws {
            try await twoDevices { phone, tablet in
                try await phone.stockLibrary()
                try await sync(phone)
                try await sync(tablet)
                try await nextSecond()

                try await delete(Work.short, on: phone)
                try await deleteSearchesAndNotes(on: phone)
                try await sync(phone)
                try await sync(tablet)
                let there = try tablet.work(Work.short)
                #expect(there.isPendingDeletion)
                #expect(there.hasEPUB && FileManager.default.fileExists(atPath: there.fileURL.path))
                try await nextSecond()
                try await deleteForGood(Work.short, on: phone)
                try await sync(phone)
                try await sync(tablet)
                try await sync(phone)

                #expect(try phone.works().count == 1)
                for device in [phone, tablet] {
                    let facts = try device.facts()
                    #expect(Array(facts.books.keys) == [Work.threeChapters])
                    #expect(facts.queues["Rainy days"] == [Work.threeChapters])
                    #expect(facts.searches.isEmpty)
                    #expect(facts.notes.isEmpty)
                }
                let third = try Phone()
                try FolderSyncService.connect(to: sharedFolder(of: phone), defaults: third.defaults)
                try await sync(third)
                #expect(try Array(third.facts().books.keys) == [Work.threeChapters])
                await third.wipe()
            }
        }

        /// A work taken out of Recently Deleted, on whichever device, is back on both with all that belongs to it.
        @Test func aRestoredWorkIsBackOnBothDevices() async throws {
            try await twoDevices { phone, tablet in
                try await phone.stockLibrary()
                let facts = try phone.facts()
                try await sync(phone)
                try await sync(tablet)
                try await nextSecond()
                try await delete(Work.short, on: phone)
                try await sync(phone)
                try await sync(tablet)
                #expect(try tablet.liveWorks().count == 1)

                try await nextSecond()
                let work = try tablet.work(Work.short)
                let isBack = await tablet.asItself { PreservedWorkService.restore(work, in: tablet.context) }
                #expect(isBack)
                try await sync(tablet)
                try await sync(phone)
                try expectSame(tablet.facts(), facts)
                try expectSame(phone.facts(), facts)
            }
        }

        /// Delete Permanently, and the deletes that have no Recently Deleted, count only from a paired device.
        /// (The plain Delete isn't held to that yet: T-242.)
        @Test func aPermanentDeleteFromAnUnpairedDeviceTakesNothing() async throws {
            try await twoDevices { phone, tablet in
                try await phone.stockLibrary()
                let facts = try phone.facts()
                try await sync(phone)
                let stranger = try Phone()
                try FolderSyncService.connect(to: sharedFolder(of: phone), defaults: stranger.defaults)
                try await sync(stranger)
                try await nextSecond()
                try await delete(Work.short, on: stranger)
                try await deleteForGood(Work.short, on: stranger)
                try await deleteSearchesAndNotes(on: stranger)
                let left = try stranger.facts()
                #expect(left.books.count == 1 && left.searches.isEmpty && left.notes.isEmpty)
                try await sync(stranger)
                try await sync(phone)
                try await sync(tablet)
                try expectSame(phone.facts(), facts)
                try expectSame(tablet.facts(), facts)
                await stranger.wipe()
            }
        }

        /// Clearing finished downloads makes room on one device. The other keeps its book. (Remove Download only stops
        /// keeping a work, and leaves the file.)
        @Test func aClearedDownloadStaysOnTheOtherDevice() async throws {
            try await twoDevices { phone, tablet in
                try await phone.stockLibrary()
                try await sync(phone)
                try await sync(tablet)
                try await nextSecond()
                let freed = try phone.work(Work.short)
                let book = try Data(contentsOf: freed.fileURL)
                WorkLifecycle.freeEPUB(freed)
                try phone.context.save()
                try book.write(to: freed.fileURL) // the tablet's, which has the same name on this simulator
                try await sync(phone)
                try await sync(tablet)

                let kept = try tablet.work(Work.short)
                #expect(kept.hasEPUB)
                #expect(try Data(contentsOf: kept.fileURL) == book)
                // A book that was already there gets its fingerprint at the next launch. A wrong one would stay wrong.
                await PersistenceMigrationService.backfillEPUBDigests(in: tablet.context)
                #expect(kept.epubDigest == Storage.fileDigest(at: kept.fileURL))
            }
        }

        /// Both devices were used before they shared a folder. Everything of both
        /// is kept, and the work they both had is there once.
        @Test func twoLibrariesBecomeOne() async throws {
            try await twoDevices { phone, tablet in
                #expect(try await phone.download(Work.short, Work.threeChapters) == [.done, .done])
                #expect(try await tablet.download(Work.short, Work.moderated) == [.done, .done])
                // The work they both have is a different record on each. What hangs on it has to find the one that stays.
                try leaveTraces("Phone", chapters: 1, on: phone)
                try leaveTraces("Tablet", chapters: 2, on: tablet)
                try await sync(phone)
                try await sync(tablet)
                try await sync(phone)

                // `facts` also checks that no work is there twice.
                let facts = try phone.facts()
                let books = facts.books
                #expect(Set(books.keys) == [Work.short, Work.threeChapters, Work.moderated])
                for device in ["Phone", "Tablet"] {
                    #expect(facts.queues[device] == [Work.short])
                    #expect(facts.collections[device] == [Work.short])
                }
                #expect(facts.notes == ["\(Work.short): Phone / seen", "\(Work.short): Tablet / seen"])
                try expectSame(tablet.facts(), facts)

                // A third device has only the folder to get them from.
                for device in [phone, tablet] { try takeAwayFiles(of: device) }
                let third = try Phone()
                try FolderSyncService.connect(to: sharedFolder(of: phone), defaults: third.defaults)
                try await sync(third)
                try expectSame(third.facts(), facts)
                await third.wipe()
            }
        }

        // MARK: Helpers

        private func twoDevices(_ steps: (Phone, Phone) async throws -> Void) async throws {
            try await journey { phone in
                let tablet = try Phone()
                let folder = sharedFolder(of: phone)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                do {
                    for device in [phone, tablet] {
                        try FolderSyncService.connect(to: folder, defaults: device.defaults)
                    }
                    phone.pair(with: tablet)
                    tablet.pair(with: phone)
                    try await steps(phone, tablet)
                } catch {
                    await tablet.wipe()
                    throw error
                }
                await tablet.wipe()
            }
        }

        /// A queue, a collection and a note of this name, all on the work that both devices have.
        private func leaveTraces(_ name: String, chapters: Int, on device: Phone) throws {
            let work = try device.work(Work.short)
            let queue = ReadingQueueService.createQueue(named: name, in: device.context)
            ReadingQueueService.add(work, to: queue, in: device.context)
            let collection = WorkCollection(name: name)
            device.context.insert(collection)
            CollectionWorkPicker.add([work], to: collection, in: device.context)
            // Two notes on one passage would become one, so each has a place of its own.
            device.context.insert(ReadingAnnotation(
                work: work, kind: .highlight, locatorString: Phone.place(inChapter: 1, of: chapters),
                selectedText: name, note: "seen"
            ))
            try device.context.save()
        }

        private func sharedFolder(of phone: Phone) -> URL {
            phone.folder.appendingPathComponent("Shared folder", isDirectory: true)
        }

        private func sync(_ device: Phone) async throws {
            try device.context.save()
            _ = try await device.asItself {
                try await FolderSyncService.syncNow(in: device.context, defaults: device.defaults)
            }
        }

        /// What the library's own Delete does.
        private func delete(_ id: Int, on device: Phone) async throws {
            let work = try device.work(id)
            await device.asItself { PreservedWorkService.softDelete(work, in: device.context) }
        }

        /// Delete Permanently, in Recently Deleted. The other device's book has the same name on this simulator and
        /// stays.
        private func deleteForGood(_ id: Int, on device: Phone) async throws {
            let work = try device.work(id)
            let file = work.fileURL
            let book = try Data(contentsOf: file)
            await device.asItself { PreservedWorkService.deletePermanently(work, in: device.context) }
            #expect(try !device.works().contains { $0.ao3WorkID == id })
            try book.write(to: file)
        }

        /// Notes go the way the reader deletes them. The search screen has no function to call, so its two steps are
        /// repeated here (`SearchView.deleteSavedSearches`).
        private func deleteSearchesAndNotes(on device: Phone) async throws {
            try await device.asItself {
                for search in try device.all(SavedSearch.self) {
                    SyncTombstones.recordDeletion(of: search, in: device.context)
                    device.context.delete(search)
                }
                for note in try device.all(ReadingAnnotation.self) {
                    ReadiumReaderPersistence.deleteAnnotation(note, in: device.context)
                }
                try device.context.save()
            }
        }

        /// Both "devices" are this one simulator and keep a book under the same
        /// name, so a book on the second only proves something if it was gone.
        private func takeAwayFiles(of device: Phone) throws {
            for work in try device.works() where FileManager.default.fileExists(atPath: work.fileURL.path) {
                try FileManager.default.removeItem(at: work.fileURL)
            }
        }

        /// Two moments of reading that no clock can confuse.
        private func nextSecond() async throws { try await Task.sleep(for: .milliseconds(1100)) }
    }
}
