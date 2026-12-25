import CryptoKit
import Foundation
import OSLog
import SwiftData

/// `Bookmark.id` arrived on 2026-08-16, and the migration gave every link that already
/// existed the same default id (T-691). A deletion recorded for that id then named all
/// of them. An id shared by links to different addresses identifies none of them.
enum BookmarkIdentity {
    /// The id a link gets instead of a shared one. Derived, so every device and every
    /// older archive that had the same shared id arrives at the same new one, and a
    /// deletion recorded for it still travels. `copy` tells apart rows with one address.
    static func ownID(for urlString: String, sharedID: UUID, copy: Int = 0) -> UUID {
        let source = "bookmark|\(sharedID.uuidString.lowercased())|\(copy)|\(urlString)"
        let digest = Array(SHA256.hash(data: Data(source.utf8)).prefix(16))
        return UUID(uuid: (
            digest[0], digest[1], digest[2], digest[3], digest[4], digest[5], digest[6], digest[7],
            digest[8], digest[9], digest[10], digest[11], digest[12], digest[13], digest[14], digest[15]
        ))
    }

    /// Runs on every open, before anything else sees the library. All links of a group
    /// change, not all but one: a deletion for the shared id may already be recorded.
    static func separateSharedIDs(in container: ModelContainer) {
        let context = ModelContext(container)
        do {
            let groups = Dictionary(grouping: try context.fetch(FetchDescriptor<Bookmark>()), by: \.id)
                .filter { $0.value.count > 1 }
            guard !groups.isEmpty else { return }
            for (sharedID, links) in groups {
                var copies: [String: Int] = [:]
                // Not in fetch order: two devices must number one address the same way.
                for link in links.sorted(by: { ($0.dateAdded, $0.title) < ($1.dateAdded, $1.title) }) {
                    let copy = copies[link.urlString, default: 0]
                    copies[link.urlString] = copy + 1
                    link.id = ownID(for: link.urlString, sharedID: sharedID, copy: copy)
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
