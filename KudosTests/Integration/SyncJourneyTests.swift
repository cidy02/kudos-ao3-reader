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

                #expect(try tablet.facts() == facts)
                #expect(tablet.defaults.double(forKey: "readerFontPt") == 23)
                #expect(try tablet.liveWorks().allSatisfy { $0.epubDigest == Storage.fileDigest(at: $0.fileURL) })
                // Another round with nothing new changes nothing on either side.
                try await sync(phone)
                try await sync(tablet)
                #expect(try phone.facts() == facts)
                #expect(try tablet.facts() == facts)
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

        /// What was deleted on one device goes on the other, and a device that still
        /// had it does not bring it back, not even to a third one.
        @Test func aDeletedWorkDoesNotComeBack() async throws {
            try await twoDevices { phone, tablet in
                try await phone.stockLibrary()
                try await sync(phone)
                try await sync(tablet)
                try await nextSecond()

                let short = try phone.work(Work.short)
                PreservedWorkService.softDelete(short, in: phone.context)
                PreservedWorkService.deletePermanently(short, in: phone.context)
                #expect(try phone.works().count == 1)
                try await sync(phone)
                try await sync(tablet)
                try await sync(phone)

                for device in [phone, tablet] {
                    let facts = try device.facts()
                    #expect(Array(facts.books.keys) == [Work.threeChapters])
                    #expect(facts.queues["Rainy days"] == [Work.threeChapters])
                }
                let third = try Phone()
                try FolderSyncService.connect(to: sharedFolder(of: phone), defaults: third.defaults)
                try await sync(third)
                #expect(try Array(third.facts().books.keys) == [Work.threeChapters])
                await third.wipe()
            }
        }

        /// Both devices were used before they shared a folder. Everything of both
        /// is kept, and the work they both had is there once.
        @Test func twoLibrariesBecomeOne() async throws {
            try await twoDevices { phone, tablet in
                #expect(try await phone.download(Work.short, Work.threeChapters) == [.done, .done])
                #expect(try await tablet.download(Work.short, Work.moderated) == [.done, .done])
                try await sync(phone)
                try await sync(tablet)
                try await sync(phone)

                // `facts` also checks that no work is there twice.
                let all: Set = [Work.short, Work.threeChapters, Work.moderated]
                #expect(try Set(phone.facts().books.keys) == all)
                #expect(try Set(tablet.facts().books.keys) == all)
                #expect(try phone.facts().books.values.allSatisfy { $0.file != nil })
                #expect(try tablet.facts().books.values.allSatisfy { $0.file != nil })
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
                    try await steps(phone, tablet)
                } catch {
                    await tablet.wipe()
                    throw error
                }
                await tablet.wipe()
            }
        }

        private func sharedFolder(of phone: Phone) -> URL {
            phone.folder.appendingPathComponent("Shared folder", isDirectory: true)
        }

        private func sync(_ device: Phone) async throws {
            try device.context.save()
            _ = try await FolderSyncService.syncNow(in: device.context, defaults: device.defaults)
        }

        /// Both "devices" are this one simulator and keep a book under the same
        /// name, so a book on the second only proves something if it was gone.
        private func takeAwayFiles(of device: Phone) throws {
            for work in try device.works() { try FileManager.default.removeItem(at: work.fileURL) }
        }

        /// Two moments of reading that no clock can confuse.
        private func nextSecond() async throws { try await Task.sleep(for: .milliseconds(1100)) }
    }
}
