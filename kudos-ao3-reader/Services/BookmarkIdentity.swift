import CryptoKit
import Foundation
import OSLog
import SwiftData

/// `Bookmark.id` arrived on 2026-08-16, and the migration gave every link that already
/// existed the same default id (T-691). A deletion recorded for that id then named all
/// of them. An id shared by links to different addresses identifies none of them.
enum BookmarkIdentity {
    /// The id a link gets instead of a shared one. Derived, so every device and every older
    /// archive that has the same link arrives at the same id, and a deletion of it travels.
    ///
    /// The first half comes from the shared id and the address. It says "one of the links
    /// that shared this id here", whatever their title or date is now. The second half
    /// comes from what the link holds, and `copy` counts only links equal in all of it. A
    /// device where the title or date differs gets another id and misses the deletion. It
    /// can never get the id of a different link. The date counts in whole seconds: an
    /// archive does not keep more than milliseconds.
    static func ownID(
        for urlString: String, title: String, dateAdded: Date, sharedID: UUID, copy: Int = 0
    ) -> UUID {
        let group = "bookmark|\(sharedID.uuidString.lowercased())|\(urlString)"
        let seconds = dateAdded.timeIntervalSince1970.rounded(.down)
        let first = Array(SHA256.hash(data: Data(group.utf8)).prefix(8))
        let link = "\(group)|\(seconds)|\(copy)|\(title)"
        let second = Array(SHA256.hash(data: Data(link.utf8)).prefix(8))
        return UUID(uuid: (
            first[0], first[1], first[2], first[3], first[4], first[5], first[6], first[7],
            second[0], second[1], second[2], second[3], second[4], second[5], second[6], second[7]
        ))
    }

    /// The first half of an id. Equal for two different ids only when both came from
    /// `ownID`, for links that shared one id and one address.
    static func group(of id: UUID) -> [UInt8] {
        withUnsafeBytes(of: id.uuid) { Array($0.prefix(8)) }
    }

    /// Runs on every open, before anything else sees the library. All links of a group
    /// change, not all but one: a deletion for the shared id may already be recorded.
    /// A link alone with an id that has a deletion recorded changes too. An older build
    /// recorded that deletion for another link that shared the id, and the next merge
    /// would apply it to this one. A missed deletion is better than losing the link.
    static func separateSharedIDs(in container: ModelContainer) {
        let context = ModelContext(container)
        do {
            let deleted = Set(try context.fetch(FetchDescriptor<SyncTombstone>())
                .filter { $0.recordType == .bookmark }
                .map(\.recordID))
            let groups = Dictionary(grouping: try context.fetch(FetchDescriptor<Bookmark>()), by: \.id)
                .filter { $0.value.count > 1 || deleted.contains($0.key) }
            guard !groups.isEmpty else { return }
            for (sharedID, links) in groups {
                var used: Set<UUID> = []
                for link in links {
                    var copy = 0
                    repeat {
                        link.id = ownID(
                            for: link.urlString, title: link.title, dateAdded: link.dateAdded,
                            sharedID: sharedID, copy: copy
                        )
                        copy += 1
                    } while !used.insert(link.id).inserted
                }
            }
            try context.save()
        } catch {
            Log.library.error("Saved links still share an id. The next launch tries again.")
        }
    }

    /// Ids that name more than one address across an archive and this library.
    static func sharedIDs(archived: [KudosBackupBookmark], existing: [Bookmark]) -> Set<UUID> {
        var addresses: [UUID: Set<String>] = [:]
        for link in archived { addresses[link.id, default: []].insert(link.urlString) }
        for link in existing { addresses[link.id, default: []].insert(link.urlString) }
        return Set(addresses.filter { $0.value.count > 1 }.keys)
    }
}
