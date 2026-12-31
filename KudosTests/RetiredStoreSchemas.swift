import Foundation
import SwiftData
@testable import Kudos

// Frozen stored attributes of older Kudos stores that had a column today's schema
// lacks. `LibraryStoreOpenerTests` writes real stores with them. Entity names match
// the app's, so the version hashes differ the way a real old store's do.
// Never edit a shape to follow the app's models.

/// The library graph from 56adb3a38 (2026-07-03) until d808a5e38 (2026-07-05), when
/// `isDeleted` became `isPendingDeletion`.
enum IsDeletedStoreSchema {
    @Model final class SavedWork {
        var id: UUID = UUID()
        var title: String = ""
        var author: String = ""
        var summary: String = ""
        var sourceURL: String = ""
        var dateAdded: Date = Date()
        var createdAt: Date = Date()
        var lastModifiedAt: Date = Date()
        var deletedAt: Date?
        var isDeleted: Bool = false
        var assetIdentifier: String = ""
        var syncStatusRaw: String = "localOnly"
        var lastSyncAttemptAt: Date?
        var lastSyncError: String = ""
        var isFavorite: Bool = false
        var isSaved: Bool = false
        var isFinished: Bool = false
        var hasEPUB: Bool = true
        var isComplete: Bool = false
        var isQueuedForLater: Bool = false
        var epubPreservationStatusRaw: String = "notPreserved"
        var metadataSyncStatusRaw: String = "unknown"
        var preservedAt: Date?
        var lastPreservationAttemptAt: Date?
        var lastAvailabilityCheck: Date?
        var ao3WorkID: Int?
        var rating: String = ""
        var language: String = ""
        var wordCount: Int = 0
        var datePublished: String = ""
        var dateUpdated: String = ""
        var chapters: String = ""
        var kudos: Int = 0
        var comments: Int = 0
        var hits: Int = 0
        var workWarnings: [String] = []
        var workCategories: [String] = []
        var seriesTitle: String = ""
        var seriesPosition: Int = 0
        var seriesURL: String = ""
        var ao3SeriesID: Int?
        var lastSpineIndex: Int = 0
        var lastScrollFraction: Double = 0
        var readiumLocator: String = ""
        var progressModifiedAt: Date?
        var lastReadDate: Date?
        var knownChapterCount: Int = 0
        var lastUpdateCheck: Date?
        var workTags: [String] = []
        var workFandoms: [String] = []
        var workCharacters: [String] = []
        var workRelationships: [String] = []
        var workFreeforms: [String] = []
        var workTagsFetched: Bool = false
        var ao3Unavailable: Bool = false
        @Relationship(inverse: \Tag.works) var tags: [Tag] = []
        @Relationship(inverse: \WorkCollection.works) var collections: [WorkCollection] = []
        @Relationship(deleteRule: .cascade, inverse: \ReadingQueueMembership.work)
        var queueMemberships: [ReadingQueueMembership] = []

        init(title: String, author: String) {
            self.title = title
            self.author = author
        }
    }

    @Model final class Tag {
        @Attribute(.unique) var name: String = ""
        var works: [SavedWork] = []

        init(name: String) { self.name = name }
    }

    @Model final class WorkCollection {
        var id: UUID = UUID()
        var name: String = ""
        var dateAdded: Date = Date()
        var createdAt: Date = Date()
        var lastModifiedAt: Date = Date()
        var deletedAt: Date?
        var isDeleted: Bool = false
        var syncStatusRaw: String = "localOnly"
        var lastSyncAttemptAt: Date?
        var lastSyncError: String = ""
        var works: [SavedWork] = []

        init(name: String) { self.name = name }
    }

    @Model final class ReadingQueue {
        var id: UUID = UUID()
        var name: String = ""
        var kindRaw: String = "custom"
        var sortOrder: Int = 0
        var dateCreated: Date = Date()
        var dateUpdated: Date = Date()
        var lastMembershipChangedAt: Date = Date()
        var deletedAt: Date?
        var isDeleted: Bool = false
        var syncStatusRaw: String = "localOnly"
        var lastSyncAttemptAt: Date?
        var lastSyncError: String = ""
        @Relationship(deleteRule: .cascade, inverse: \ReadingQueueMembership.queue)
        var memberships: [ReadingQueueMembership] = []

        init(name: String) { self.name = name }
    }

    @Model final class ReadingQueueMembership {
        var id: UUID = UUID()
        var queuedAt: Date = Date()
        var lastModifiedAt: Date = Date()
        var deletedAt: Date?
        var isDeleted: Bool = false
        var sortOrderInQueue: Int = 0
        var note: String = ""
        var syncStatusRaw: String = "localOnly"
        var lastSyncAttemptAt: Date?
        var lastSyncError: String = ""
        var queue: ReadingQueue?
        var work: SavedWork?

        init(queue: ReadingQueue, work: SavedWork, note: String) {
            self.queue = queue
            self.work = work
            self.note = note
        }
    }
}

/// The library graph at c878800e1, the tip of `main`. `SavedSearch` is
/// `LanguageEnumStoreSchema`'s. `Bookmark` had no `id` (T-691).
enum MainStoreSchema {
    static var types: [any PersistentModel.Type] {
        [
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self, WorkCollection.self,
            ReadingQueue.self, ReadingQueueMembership.self, LanguageEnumStoreSchema.SavedSearch.self,
            SyncTombstone.self
        ]
    }

    @Model final class SyncTombstone {
        var id: UUID = UUID()
        var recordID: UUID = UUID()
        var recordTypeRaw: String = "savedWork"
        var createdAt: Date = Date()
        var lastModifiedAt: Date = Date()
        var sourceURL: String = ""
        var ao3WorkID: Int?
        var deletedOnDeviceID: String = ""
        var deletionReason: String = ""

        init(sourceURL: String) { self.sourceURL = sourceURL }
    }

    @Model final class SavedWork {
        var id: UUID = UUID()
        var title: String = ""
        var author: String = ""
        var authorIdentitiesJSON: String = ""
        var summary: String = ""
        var sourceURL: String = ""
        var dateAdded: Date = Date()
        var createdAt: Date = Date()
        var lastModifiedAt: Date = Date()
        var deletedAt: Date?
        var isPendingDeletion: Bool = false
        var permanentDeletionScheduledAt: Date?
        var searchText: String = ""
        var searchIndexVersion: Int = 0
        var assetIdentifier: String = ""
        var syncStatusRaw: String = "localOnly"
        var lastSyncAttemptAt: Date?
        var lastSyncError: String = ""
        var isFavorite: Bool = false
        var isSaved: Bool = false
        var isFinished: Bool = false
        var hasEPUB: Bool = true
        var isComplete: Bool = false
        var isQueuedForLater: Bool = false
        var epubPreservationStatusRaw: String = "notPreserved"
        var metadataSyncStatusRaw: String = "unknown"
        var preservedAt: Date?
        var lastPreservationAttemptAt: Date?
        var lastAvailabilityCheck: Date?
        var ao3WorkID: Int?
        var rating: String = ""
        var language: String = ""
        var wordCount: Int = 0
        var datePublished: String = ""
        var dateUpdated: String = ""
        var chapters: String = ""
        var kudos: Int = 0
        var comments: Int = 0
        var hits: Int = 0
        var workWarnings: [String] = []
        var workCategories: [String] = []
        var seriesTitle: String = ""
        var seriesPosition: Int = 0
        var seriesURL: String = ""
        var ao3SeriesID: Int?
        var lastSpineIndex: Int = 0
        var lastScrollFraction: Double = 0
        var readiumLocator: String = ""
        var progressModifiedAt: Date?
        var lastReadDate: Date?
        var knownChapterCount: Int = 0
        var lastUpdateCheck: Date?
        var workTags: [String] = []
        var workFandoms: [String] = []
        var workCharacters: [String] = []
        var workRelationships: [String] = []
        var workFreeforms: [String] = []
        var workTagsFetched: Bool = false
        var lastTagRefreshAttemptAt: Date?
        var ao3Unavailable: Bool = false
        @Relationship(inverse: \Tag.works) var tags: [Tag] = []
        @Relationship(inverse: \WorkCollection.works) var collections: [WorkCollection] = []
        @Relationship(deleteRule: .cascade, inverse: \ReadingQueueMembership.work)
        var queueMemberships: [ReadingQueueMembership] = []

        init(title: String, author: String) {
            self.title = title
            self.author = author
        }
    }

    @Model final class Tag {
        @Attribute(.unique) var name: String = ""
        var works: [SavedWork] = []

        init(name: String) { self.name = name }
    }

    @Model final class Bookmark {
        var title: String = ""
        var urlString: String = ""
        var dateAdded: Date = Date()

        init(title: String, urlString: String) {
            self.title = title
            self.urlString = urlString
        }
    }

    @Model final class CustomFont {
        var name: String = ""
        var fileName: String = ""
        var dateAdded: Date = Date()

        init(name: String) { self.name = name }
    }

    @Model final class WorkCollection {
        var id: UUID = UUID()
        var name: String = ""
        var dateAdded: Date = Date()
        var createdAt: Date = Date()
        var lastModifiedAt: Date = Date()
        var deletedAt: Date?
        var isPendingDeletion: Bool = false
        var permanentDeletionScheduledAt: Date?
        var syncStatusRaw: String = "localOnly"
        var lastSyncAttemptAt: Date?
        var lastSyncError: String = ""
        var works: [SavedWork] = []

        init(name: String) { self.name = name }
    }

    @Model final class ReadingQueue {
        var id: UUID = UUID()
        var name: String = ""
        var kindRaw: String = "custom"
        var sortOrder: Int = 0
        var dateCreated: Date = Date()
        var dateUpdated: Date = Date()
        var lastMembershipChangedAt: Date = Date()
        var deletedAt: Date?
        var isPendingDeletion: Bool = false
        var permanentDeletionScheduledAt: Date?
        var syncStatusRaw: String = "localOnly"
        var lastSyncAttemptAt: Date?
        var lastSyncError: String = ""
        @Relationship(deleteRule: .cascade, inverse: \ReadingQueueMembership.queue)
        var memberships: [ReadingQueueMembership] = []

        init(name: String) { self.name = name }
    }

    @Model final class ReadingQueueMembership {
        var id: UUID = UUID()
        var queuedAt: Date = Date()
        var lastModifiedAt: Date = Date()
        var deletedAt: Date?
        var isPendingDeletion: Bool = false
        var sortOrderInQueue: Int = 0
        var note: String = ""
        var syncStatusRaw: String = "localOnly"
        var lastSyncAttemptAt: Date?
        var lastSyncError: String = ""
        var queue: ReadingQueue?
        var work: SavedWork?

        init(queue: ReadingQueue, work: SavedWork, note: String) {
            self.queue = queue
            self.work = work
            self.note = note
        }
    }
}

/// `SavedSearch` from bfd6b3d67 (2026-06-24) until 0c71a7307 (2026-08-05): `language`
/// was a raw `String` enum.
enum LanguageEnumStoreSchema {
    @Model final class SavedSearch {
        var id: UUID = UUID()
        var name: String = ""
        var dateAdded: Date = Date()
        var filters: Filters = Filters()

        init(name: String, filters: Filters) {
            self.name = name
            self.filters = filters
        }
    }

    nonisolated enum Language: String, Codable {
        case any = ""
        case english = "en"
        case french = "fr"
        // Three more of the twenty it had; the column is text either way.
        case portuguese = "ptBR"
        case filipino = "fil"
        case chinese = "zh"
    }

    nonisolated struct Filters: Codable {
        var query: String = ""
        var fandom: String = ""
        var characters: String = ""
        var relationships: String = ""
        var additionalTags: String = ""
        var excludedFandoms: String = ""
        var excludedCharacters: String = ""
        var excludedRelationships: String = ""
        var excludedAdditionalTags: String = ""
        var rating: AO3SearchFilters.Rating = .any
        var ratingMatch: AO3SearchFilters.RatingMatch = .exact
        var includeNotRated: Bool = true
        var warnings: Set<AO3SearchFilters.Warning> = []
        var excludedWarnings: Set<AO3SearchFilters.Warning> = []
        var categories: Set<AO3SearchFilters.Category> = []
        var excludedCategories: Set<AO3SearchFilters.Category> = []
        var crossover: AO3SearchFilters.Crossover = .any
        var completion: AO3SearchFilters.Completion = .any
        var wordsFrom: String = ""
        var wordsTo: String = ""
        var updated: AO3SearchFilters.Updated = .any
        var language: Language = .any
        var sort: AO3SearchFilters.Sort = .relevance
    }
}

/// `SavedSearch` at 0c71a7307 (2026-08-05) until 5f0717763 (2026-08-06): `Language`
/// stored a title, and `filters` had no `title` of its own. The encoder wrote one bare
/// string, so the title column is NULL.
enum LanguageTitleOnlyStoreSchema {
    @Model final class SavedSearch {
        var id: UUID = UUID()
        var name: String = ""
        var dateAdded: Date = Date()
        var filters: Filters = Filters()

        init(name: String, filters: Filters) {
            self.name = name
            self.filters = filters
        }
    }

    nonisolated struct Language: Codable {
        let id: String
        let title: String

        init(id: String, title: String) {
            self.id = id
            self.title = title
        }

        init(from decoder: Decoder) throws {
            let code = try decoder.singleValueContainer().decode(String.self)
            self.init(id: code, title: code)
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            try container.encode(id)
        }
    }

    nonisolated struct Filters: Codable {
        var query: String = ""
        var fandom: String = ""
        var characters: String = ""
        var relationships: String = ""
        var additionalTags: String = ""
        var excludedFandoms: String = ""
        var excludedCharacters: String = ""
        var excludedRelationships: String = ""
        var excludedAdditionalTags: String = ""
        var rating: AO3SearchFilters.Rating = .any
        var ratingMatch: AO3SearchFilters.RatingMatch = .exact
        var includeNotRated: Bool = true
        var warnings: Set<AO3SearchFilters.Warning> = []
        var excludedWarnings: Set<AO3SearchFilters.Warning> = []
        var categories: Set<AO3SearchFilters.Category> = []
        var excludedCategories: Set<AO3SearchFilters.Category> = []
        var crossover: AO3SearchFilters.Crossover = .any
        var completion: AO3SearchFilters.Completion = .any
        var chapterCount: AO3SearchFilters.ChapterCount = .any
        var wordsFrom: String = ""
        var wordsTo: String = ""
        var updated: AO3SearchFilters.Updated = .any
        var language: Language = Language(id: "", title: "Any language")
        var sort: AO3SearchFilters.Sort = .relevance
    }
}

/// `SavedSearch` at 95e02e7c7 (2026-08-06) until c3f1b5667 the same day: `filters` and
/// `Language` both stored a title. 67850e414 had the same columns, but its encoder left
/// the language title NULL.
enum LanguageTitleStoreSchema {
    @Model final class SavedSearch {
        var id: UUID = UUID()
        var name: String = ""
        var dateAdded: Date = Date()
        var filters: Filters = Filters()

        init(name: String, filters: Filters) {
            self.name = name
            self.filters = filters
        }
    }

    nonisolated struct Language: Codable {
        let id: String
        let title: String
    }

    nonisolated struct Filters: Codable {
        var query: String = ""
        var title: String = ""
        var creators: String = ""
        var fandom: String = ""
        var characters: String = ""
        var relationships: String = ""
        var additionalTags: String = ""
        var excludedFandoms: String = ""
        var excludedCharacters: String = ""
        var excludedRelationships: String = ""
        var excludedAdditionalTags: String = ""
        var rating: AO3SearchFilters.Rating = .any
        var ratingMatch: AO3SearchFilters.RatingMatch = .exact
        var includeNotRated: Bool = true
        var warnings: Set<AO3SearchFilters.Warning> = []
        var excludedWarnings: Set<AO3SearchFilters.Warning> = []
        var categories: Set<AO3SearchFilters.Category> = []
        var excludedCategories: Set<AO3SearchFilters.Category> = []
        var crossover: AO3SearchFilters.Crossover = .any
        var completion: AO3SearchFilters.Completion = .any
        var chapterCount: AO3SearchFilters.ChapterCount = .any
        var wordsFrom: String = ""
        var wordsTo: String = ""
        var hitsFrom: String = ""
        var hitsTo: String = ""
        var kudosFrom: String = ""
        var kudosTo: String = ""
        var commentsFrom: String = ""
        var commentsTo: String = ""
        var bookmarksFrom: String = ""
        var bookmarksTo: String = ""
        var updated: AO3SearchFilters.Updated = .any
        var dateFrom: Date?
        var dateTo: Date?
        var language: Language = Language(id: "", title: "Any language")
        var sort: AO3SearchFilters.Sort = .relevance
        var sortDirection: AO3SearchFilters.SortDirection = .descending
    }
}

/// `SavedSearch` at ad4685c4e (2026-09-11) until dc9374309 the same day: `fandomUnion`
/// was stored but missing from `CodingKeys`, so its column was never written.
enum FandomUnionStoreSchema {
    @Model final class SavedSearch {
        var id: UUID = UUID()
        var name: String = ""
        var dateAdded: Date = Date()
        var filters: Filters = Filters()

        init(name: String, filters: Filters) {
            self.name = name
            self.filters = filters
        }
    }

    nonisolated struct Filters: Codable {
        var query: String = ""
        var title: String = ""
        var creators: String = ""
        var fandom: String = ""
        var characters: String = ""
        var relationships: String = ""
        var additionalTags: String = ""
        var excludedFandoms: String = ""
        var excludedCharacters: String = ""
        var excludedRelationships: String = ""
        var excludedAdditionalTags: String = ""
        var rating: AO3SearchFilters.Rating = .any
        var ratingMatch: AO3SearchFilters.RatingMatch = .exact
        var includeNotRated: Bool = true
        var warnings: Set<AO3SearchFilters.Warning> = []
        var excludedWarnings: Set<AO3SearchFilters.Warning> = []
        var categories: Set<AO3SearchFilters.Category> = []
        var excludedCategories: Set<AO3SearchFilters.Category> = []
        var crossover: AO3SearchFilters.Crossover = .any
        var completion: AO3SearchFilters.Completion = .any
        var chapterCount: AO3SearchFilters.ChapterCount = .any
        var wordsFrom: String = ""
        var wordsTo: String = ""
        var hitsFrom: String = ""
        var hitsTo: String = ""
        var kudosFrom: String = ""
        var kudosTo: String = ""
        var commentsFrom: String = ""
        var commentsTo: String = ""
        var bookmarksFrom: String = ""
        var bookmarksTo: String = ""
        var updated: AO3SearchFilters.Updated = .any
        var dateFrom: Date?
        var dateTo: Date?
        var language: AO3SearchFilters.Language = .any
        var sort: AO3SearchFilters.Sort = .relevance
        var sortDirection: AO3SearchFilters.SortDirection = .descending
        var fandomUnion: [String] = []

        private enum CodingKeys: CodingKey {
            case query, title, creators, fandom, characters, relationships, additionalTags,
                excludedFandoms, excludedCharacters, excludedRelationships, excludedAdditionalTags,
                rating, ratingMatch, includeNotRated, warnings, excludedWarnings,
                categories, excludedCategories, crossover, completion, chapterCount,
                wordsFrom, wordsTo, hitsFrom, hitsTo, kudosFrom, kudosTo,
                commentsFrom, commentsTo, bookmarksFrom, bookmarksTo,
                updated, dateFrom, dateTo, language, sort, sortDirection
        }
    }
}

/// `ChapterUpdateEvent` in the T-536 lane (23d57a458 to 41d6a2d5b, 2026-11-22). It never
/// landed. `postedDate` was a `String`; the landed entity (T-625) stores a `Date`.
enum UnlandedChapterEventStoreSchema {
    @Model final class ChapterUpdateEvent {
        var id: UUID = UUID()
        var workID: UUID = UUID()
        var ao3WorkID: Int?
        var chapterCount: Int = 0
        var previousChapterCount: Int = 0
        var detectedAt: Date = Date()
        var postedDate: String = ""
        var rating: String = ""
        var lastModifiedAt: Date = Date()

        init(postedDate: String) { self.postedDate = postedDate }
    }
}
