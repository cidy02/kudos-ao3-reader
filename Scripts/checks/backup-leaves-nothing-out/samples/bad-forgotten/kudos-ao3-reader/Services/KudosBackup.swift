enum KudosBackupService {
    static func makeContents(
        works: [SavedWork],
        annotations: [ReadingAnnotation] = [],
        chapterUpdateEvents: [ChapterUpdateObservation]? = nil,
        additionalWorkRecords: [KudosBackupWork] = [],
        defaults: UserDefaults = .standard
    ) throws -> KudosBackupContents { KudosBackupContents() }

    static func makeExportPlan(
        works: [SavedWork],
        annotations: [ReadingAnnotation] = []
    ) throws -> KudosBackupExportPlan { KudosBackupExportPlan() }
}
