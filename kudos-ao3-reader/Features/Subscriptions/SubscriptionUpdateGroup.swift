import Foundation

/// One Home row standing for every new-chapter update of the same work.
///
/// Owner, from the Kudos Next screenshot (2026-12-15): a work that posted three chapters
/// in an evening filled three of Home's four Subscriptions rows, one per chapter. Home
/// now shows one row per work, at the newest update's place, with the chapters counted
/// on the badge ("+3 · Ch. 630–632") and the same "new" dot.
///
/// Only updates that state their chapter on AO3's own word are merged: a work
/// subscription (`pinsTheWork`), confirmed, a new chapter with a number. Anything that
/// hedges (an author or series notification, a contested preface, a followed tag's batch,
/// a new work) keeps its own row, so a merged row never claims more than each of its
/// updates did. Waiting keeps one row per update; this is Home's summary of it.
struct SubscriptionUpdateGroup: Identifiable, Equatable {
    /// The newest update: its row's place, time, title, symbols and destination.
    let latest: SubscriptionUpdate
    /// Every update this row stands for, newest first (just `latest` when alone).
    let members: [SubscriptionUpdate]

    var id: String { latest.id }

    /// The distinct chapter numbers the members name, lowest first. Empty for a row that
    /// was not merged by chapter.
    var chapters: [Int] {
        Array(Set(members.compactMap(Self.chapterNumber))).sorted()
    }

    /// What the row shows in place of the single update's chapter, when it stands for
    /// more than one chapter. Nil for an ordinary row.
    var summary: Summary? {
        let chapters = chapters
        guard chapters.count > 1 else { return nil }
        return Summary(
            chapters: chapters,
            extraCreations: members.reduce(0) { $0 + $1.extraCreations }
        )
    }

    struct Summary: Equatable {
        /// Distinct chapter numbers, lowest first; at least two.
        let chapters: [Int]
        /// AO3 batch mails' unparsed creations, summed over the members.
        let extraCreations: UInt64

        var count: Int { chapters.count }
        var lowest: Int { chapters.first ?? 0 }
        var highest: Int { chapters.last ?? 0 }
        /// True when no chapter between the lowest and highest is missing.
        var isContiguous: Bool { highest - lowest + 1 == count }
    }

    /// The chapter an update may be merged by, or nil when it must keep its own row.
    static func chapterNumber(_ update: SubscriptionUpdate) -> Int? {
        guard update.pinsTheWork,
              update.certainty == .confirmed,
              update.canDeepLinkToChapter,
              update.workID > 0,
              case let .newChapter(number) = update.change
        else { return nil }
        return number
    }

    /// Merges `updates` (already filtered for privacy and sorted newest first) into one
    /// group per work. A group sits where its newest update sat; updates that cannot be
    /// merged stay as their own groups, in order.
    static func grouped(_ updates: [SubscriptionUpdate]) -> [SubscriptionUpdateGroup] {
        var order: [Key] = []
        var membersByKey: [Key: [SubscriptionUpdate]] = [:]
        for update in updates {
            let key: Key = chapterNumber(update) == nil ? .single(update.id) : .work(update.workID)
            if membersByKey[key] == nil { order.append(key) }
            membersByKey[key, default: []].append(update)
        }
        return order.compactMap { key in
            guard let members = membersByKey[key], let latest = members.first else { return nil }
            return SubscriptionUpdateGroup(latest: latest, members: members)
        }
    }

    private enum Key: Hashable {
        case work(UInt64)
        case single(String)
    }
}
