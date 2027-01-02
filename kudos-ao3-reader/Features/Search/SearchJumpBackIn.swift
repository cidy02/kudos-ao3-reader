import SwiftData
import SwiftUI

/// Jump Back In on the Search tab, under Saved Searches. It reads only what this device
/// already holds: the library, the fandoms opened from Browse and the cached fandom
/// lists, so it asks AO3 for nothing.
struct SearchJumpBackIn: View {
    let onSelect: (String) -> Void

    @Query(filter: #Predicate<SavedWork> { !$0.isPendingDeletion }) private var library: [SavedWork]
    @Query private var visits: [FandomReadWatermark]
    @Environment(PrivacyGate.self) private var gate
    @AppStorage("hideMatureContent") private var hideMature = true
    @State private var picks: [MediaBrowserView.JumpBackInPick] = []
    /// The privacy state `picks` were made under: a relock hides them until they are remade.
    @State private var picksKey = ""

    private var catalog: FandomCatalog { .shared }

    private var privacyKey: String {
        "\(hideMature):\(gate.revealGeneration):\(gate.revealAll):\(gate.revealedIDs.count)"
    }

    private var contentKey: String {
        let read = library.compactMap(\.lastReadDate).max()?.timeIntervalSince1970 ?? 0
        // A rating, favourite or fandom change counts too, as on Browse.
        let changed = library.map(\.lastModifiedAt).max()?.timeIntervalSince1970 ?? 0
        let visited = visits.map(\.lastVisitedAt).max()?.timeIntervalSince1970 ?? 0
        return "\(privacyKey):\(library.count):\(changed):\(read):\(visits.count):\(visited):\(catalog.revision)"
    }

    var body: some View {
        // A line of no height while there is nothing to show, so the task still runs.
        VStack(spacing: 0) {
            Color.clear.frame(height: 0)
            if picksKey == privacyKey {
                JumpBackInShelf(picks: picks, onSelect: onSelect)
            }
        }
        .task(id: contentKey) { await recompute() }
    }

    private func recompute() async {
        await catalog.warmCache()
        let key = privacyKey
        let works = MediaBrowserView.librarySnapshots(from: library, gate: gate, hideMature: hideMature)
        let opened = visits.map { MediaBrowserView.FandomVisit(fandom: $0.fandomName, at: $0.lastVisitedAt) }
        let lists = catalog.fandomsByCategory
        let computed = await Task.detached(priority: .userInitiated) {
            Self.picks(works: works, visits: opened, lists: lists)
        }.value
        guard !Task.isCancelled, key == privacyKey else { return }
        picks = computed
        picksKey = key
    }

    /// Browse's picks, with the cached lists standing in for AO3's category page: a
    /// fandom in two categories takes the first by name, "Uncategorized" last, which
    /// is AO3's order.
    nonisolated static func picks(
        works: [MediaBrowserView.LibraryWorkSnapshot],
        visits: [MediaBrowserView.FandomVisit],
        lists: [String: [AO3Fandom]]
    ) -> [MediaBrowserView.JumpBackInPick] {
        let wanted = Set(works.filter(\.hasBeenRead).flatMap(\.fandomsLower))
            .union(visits.map { $0.fandom.lowercased() })
        guard !wanted.isEmpty else { return [] }
        let names = lists.keys.sorted {
            let last = ($0.hasPrefix("Uncategorized"), $1.hasPrefix("Uncategorized"))
            return last.0 == last.1 ? $0 < $1 : last.1
        }
        var category: [String: String] = [:]
        var count: [String: Int] = [:]
        for name in names {
            for fandom in lists[name] ?? [] {
                let lower = fandom.name.lowercased()
                guard wanted.contains(lower), category[lower] == nil else { continue }
                category[lower] = name
                count[lower] = fandom.workCount
            }
        }
        return MediaBrowserView.jumpBackInFandoms(
            works: works, visits: visits,
            categoryFor: { category[$0] }, workCountFor: { count[$0] },
            limit: 10
        )
    }
}
