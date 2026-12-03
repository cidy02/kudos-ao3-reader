import CryptoKit
import Foundation
import SwiftData

/// AO3 IDs identify observations across devices. A local UUID is provenance only:
/// the work may not have been saved when AO3 returned the observation.
@Model final class ChapterUpdateEvent: InsightsEventRecord {
    var id: UUID = UUID()
    var workID: UUID?
    var ao3WorkID: Int = 0
    var previousChapterCount: Int = 0
    var chapterCount: Int = 0
    var detectedAt: Date = Date()
    var postedDate: Date?
    var lastModifiedAt: Date = Date()

    static var tombstoneType: SyncTombstoneRecordType { .chapterUpdateEvent }

    init(_ snapshot: ChapterUpdateObservation) {
        id = snapshot.id
        apply(snapshot)
    }

    var snapshot: ChapterUpdateObservation {
        ChapterUpdateObservation(
            workID: workID, ao3WorkID: ao3WorkID, previousChapterCount: previousChapterCount,
            chapterCount: chapterCount, detectedAt: detectedAt, postedDate: postedDate,
            lastModifiedAt: lastModifiedAt
        )
    }

    func apply(_ snapshot: ChapterUpdateObservation) {
        workID = snapshot.workID
        ao3WorkID = snapshot.ao3WorkID
        previousChapterCount = snapshot.previousChapterCount
        chapterCount = snapshot.chapterCount
        detectedAt = snapshot.detectedAt
        postedDate = snapshot.postedDate
        lastModifiedAt = snapshot.lastModifiedAt
    }
}

@Model final class OwnAO3ActionEvent: InsightsEventRecord {
    var id: UUID = UUID()
    var ao3WorkID: Int = 0
    var account: String = ""
    var kindRaw: String = ""
    var bookmarkIsPrivate: Bool?
    var lastModifiedAt: Date = Date()

    static var tombstoneType: SyncTombstoneRecordType { .ownAO3ActionEvent }

    init(_ snapshot: OwnAO3ActionObservation) {
        id = snapshot.id
        apply(snapshot)
    }

    var snapshot: OwnAO3ActionObservation {
        OwnAO3ActionObservation(
            ao3WorkID: ao3WorkID, account: account, kindRaw: kindRaw,
            bookmarkIsPrivate: bookmarkIsPrivate, lastModifiedAt: lastModifiedAt
        )
    }

    func apply(_ snapshot: OwnAO3ActionObservation) {
        ao3WorkID = snapshot.ao3WorkID
        account = snapshot.account
        kindRaw = snapshot.kindRaw
        bookmarkIsPrivate = snapshot.bookmarkIsPrivate
        lastModifiedAt = snapshot.lastModifiedAt
    }
}

nonisolated protocol InsightsEventSnapshot: Codable, Equatable, Sendable {
    var id: UUID { get }
    var lastModifiedAt: Date { get set }
    var isValid: Bool { get }
    func merged(with incoming: Self) -> Self
    func replacing(with incoming: Self) -> Self
}

extension InsightsEventSnapshot {
    nonisolated func replacing(with incoming: Self) -> Self { incoming }
}

nonisolated protocol InsightsEventRecord: PersistentModel {
    associatedtype Snapshot: InsightsEventSnapshot

    static var tombstoneType: SyncTombstoneRecordType { get }
    var id: UUID { get }
    var snapshot: Snapshot { get }

    init(_ snapshot: Snapshot)
    func apply(_ snapshot: Snapshot)
}

nonisolated struct ChapterUpdateObservation: InsightsEventSnapshot {
    var workID: UUID?
    var ao3WorkID: Int
    var previousChapterCount: Int
    var chapterCount: Int
    var detectedAt: Date
    /// When available, this dates the last chapter in the range only.
    var postedDate: Date?
    var lastModifiedAt: Date

    var id: UUID {
        InsightsEventIdentity.id("chapter|\(ao3WorkID)|\(previousChapterCount)|\(chapterCount)")
    }

    var isValid: Bool {
        ao3WorkID > 0 && previousChapterCount > 0 && chapterCount > previousChapterCount
            && (postedDate.map { $0 <= detectedAt } ?? true)
    }

    func replacing(with incoming: Self) -> Self {
        var result = merged(with: incoming)
        result.lastModifiedAt = incoming.lastModifiedAt
        return result
    }

    func merged(with incoming: Self) -> Self {
        let postedDate = switch (postedDate, incoming.postedDate) {
        case let (local?, remote?): min(local, remote)
        case let (local?, nil): local
        case let (nil, remote): remote
        }
        let workIDs = [workID, incoming.workID].compactMap { $0 }
        let firstDetection = min(detectedAt, incoming.detectedAt)
        return Self(
            workID: workIDs.min { $0.uuidString < $1.uuidString },
            ao3WorkID: ao3WorkID,
            previousChapterCount: previousChapterCount,
            chapterCount: chapterCount,
            detectedAt: max(firstDetection, postedDate ?? firstDetection),
            postedDate: postedDate,
            lastModifiedAt: max(lastModifiedAt, incoming.lastModifiedAt)
        )
    }
}

nonisolated enum OwnAO3ActionKind: String, Sendable {
    case kudos, bookmark, comment
}

nonisolated struct OwnAO3ActionObservation: InsightsEventSnapshot {
    var ao3WorkID: Int
    var account: String
    var kindRaw: String
    var bookmarkIsPrivate: Bool?
    var lastModifiedAt: Date

    var id: UUID { InsightsEventIdentity.id("action|\(ao3WorkID)|\(kindRaw)|\(account)") }

    var isValid: Bool {
        ao3WorkID > 0 && InsightsEventIdentity.account(account) == account
            && OwnAO3ActionKind(rawValue: kindRaw) != nil
    }

    func merged(with incoming: Self) -> Self {
        if lastModifiedAt == incoming.lastModifiedAt {
            // At equal times retain the more private claim so both devices converge.
            if bookmarkIsPrivate == true { return self }
            if incoming.bookmarkIsPrivate == nil { return self }
        }
        return SyncMerge.shouldApplyIncoming(
            localModifiedAt: lastModifiedAt, incomingModifiedAt: incoming.lastModifiedAt
        ) ? incoming : self
    }
}

nonisolated enum InsightsEventIdentity {
    static func account(_ username: String?) -> String? {
        guard let name = username?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !name.isEmpty, name != "ao3 account" else { return nil }
        return name
    }

    static func ao3ID(for work: SavedWork) -> Int? {
        ao3ID(sourceURL: work.sourceURL, storedID: work.ao3WorkID)
    }

    static func ao3ID(sourceURL: String, storedID: Int?) -> Int? {
        if sourceURL.isEmpty { return storedID }
        guard let url = URL(string: sourceURL), AO3RequestDefaults.isTrustedURL(url) else { return nil }
        return WorkTags.ao3WorkID(from: sourceURL) ?? storedID
    }

    static func id(_ key: String) -> UUID {
        let digest = Array(SHA256.hash(data: Data(key.utf8)).prefix(16))
        return UUID(uuid: (
            digest[0], digest[1], digest[2], digest[3], digest[4], digest[5], digest[6], digest[7],
            digest[8], digest[9], digest[10], digest[11], digest[12], digest[13], digest[14], digest[15]
        ))
    }
}
