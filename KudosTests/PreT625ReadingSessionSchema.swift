import Foundation
import SwiftData

/// Frozen stored attributes from the schema immediately before T-625.
enum PreT625ReadingSessionSchema {
    @Model final class ReadingSession {
        var id: UUID = UUID()
        var workID: UUID = UUID()
        var ao3WorkID: Int?
        var sourceURL: String = ""
        var workTitle: String = ""
        var startedAt: Date = Date()
        var endedAt: Date = Date()
        var durationSeconds: Double = 0
        var tzOffsetSeconds: Int? = nil
        var startProgress: Double? = nil
        var startSpineIndex: Int? = nil
        var modeRaw: String = "read"
        var playbackRate: Double? = nil
        var activeSeconds: Double? = nil
        var deviceID: String = ""
        var rulesVersion: Int = 0
        var lastSpineIndex: Int = 0
        var chapterTitle: String = ""
        var endingProgress: Double = 0
        var wordCount: Int = 0
        var chapterCountAtVisit: Int = 0
        var didFinish: Bool = false
        var fandoms: [String] = []
        var relationships: [String] = []
        var characters: [String] = []
        var freeformTags: [String] = []
        var rating: String = ""
        var warnings: [String] = []
        var categories: [String] = []
        var authorAccounts: [String] = []
        var language: String = ""
        var isCompleteAtVisit: Bool = false
        var metadataSnapshotRecorded: Bool = false
        var ao3SeriesID: Int? = nil
        var seriesPosition: Int = 0
        var publishedYear: Int? = nil
        var chapterSecondsJSON: String? = nil
        var chapterWordsJSON: String? = nil
        var skimmedChaptersJSON: String? = nil
        var endedAtChapterEnd: Bool? = nil
        var peekedAtEnding: Bool? = nil
        var skimmedStoryChaptersJSON: String? = nil
        var lastModifiedAt: Date = Date()

        init() {}
    }
}
