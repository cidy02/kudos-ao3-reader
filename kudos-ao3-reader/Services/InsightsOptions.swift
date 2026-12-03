import Foundation
import SwiftData

/// Persistent user configuration for Reading Insights (D5).
///
/// Stored locally in `UserDefaults` and optionally carried in `KudosBackupSettings`
/// so backups and Folder Sync can mirror choices without breaking older payloads.
nonisolated struct InsightsOptions: Equatable, Sendable {
    var discreetMode: Bool
    var hideReadingTime: Bool
    var countRereads: Bool
    var countReadAloud: Bool
    var askAboutUntouched: Bool
    var untouchedDays: Int
    var excludedFandoms: [String]
    var excludedTags: [String]
    var excludedWorkIDs: [String]

    init(
        discreetMode: Bool = false,
        hideReadingTime: Bool = false,
        countRereads: Bool = true,
        countReadAloud: Bool = true,
        askAboutUntouched: Bool = true,
        untouchedDays: Int = Self.defaultUntouchedDays,
        excludedFandoms: [String] = [],
        excludedTags: [String] = [],
        excludedWorkIDs: [String] = []
    ) {
        self.discreetMode = discreetMode
        self.hideReadingTime = hideReadingTime
        self.countRereads = countRereads
        self.countReadAloud = countReadAloud
        self.askAboutUntouched = askAboutUntouched
        self.untouchedDays = Self.clampUntouchedDays(untouchedDays)
        self.excludedFandoms = Self.normalizedNames(excludedFandoms)
        self.excludedTags = Self.normalizedNames(excludedTags)
        self.excludedWorkIDs = Self.normalizedWorkIDs(excludedWorkIDs)
    }

    static let defaultUntouchedDays = 21
    static let untouchedDaysRange = 1...365

    enum Keys {
        static let discreetMode = "kudos.insights.discreetMode"
        static let hideReadingTime = "kudos.insights.hideReadingTime"
        static let countRereads = "kudos.insights.countRereads"
        static let countReadAloud = "kudos.insights.countReadAloud"
        static let askAboutUntouched = "kudos.insights.askAboutUntouched"
        static let untouchedDays = "kudos.insights.untouchedDays"
        static let excludedFandoms = "kudos.insights.excludedFandoms"
        static let excludedTags = "kudos.insights.excludedTags"
        static let excludedWorkIDs = "kudos.insights.excludedWorkIDs"
    }

    var excludedCount: Int {
        excludedFandoms.count + excludedTags.count + excludedWorkIDs.count
    }

    var untouchedThresholdInterval: TimeInterval {
        TimeInterval(clampedUntouchedDays) * 86_400
    }

    var clampedUntouchedDays: Int {
        Self.clampUntouchedDays(untouchedDays)
    }

    static func clampUntouchedDays(_ value: Int) -> Int {
        min(untouchedDaysRange.upperBound, max(untouchedDaysRange.lowerBound, value))
    }

    static func normalizedNames(_ raw: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for entry in raw {
            let trimmed = entry.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            if seen.insert(key).inserted {
                result.append(trimmed)
            }
        }
        return result
    }

    static func normalizedWorkIDs(_ raw: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for entry in raw {
            let trimmed = entry.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let canonical = UUID(uuidString: trimmed)?.uuidString.lowercased() ?? trimmed.lowercased()
            if seen.insert(canonical).inserted {
                result.append(canonical)
            }
        }
        return result
    }

    static func load(from defaults: UserDefaults = .standard) -> InsightsOptions {
        let discreetMode = defaults.object(forKey: Keys.discreetMode) == nil
            ? false : defaults.bool(forKey: Keys.discreetMode)
        let hideReadingTime = defaults.object(forKey: Keys.hideReadingTime) == nil
            ? false : defaults.bool(forKey: Keys.hideReadingTime)
        let countRereads = defaults.object(forKey: Keys.countRereads) == nil
            ? true : defaults.bool(forKey: Keys.countRereads)
        let countReadAloud = defaults.object(forKey: Keys.countReadAloud) == nil
            ? true : defaults.bool(forKey: Keys.countReadAloud)
        let askAboutUntouched = defaults.object(forKey: Keys.askAboutUntouched) == nil
            ? true : defaults.bool(forKey: Keys.askAboutUntouched)
        let rawDays = defaults.object(forKey: Keys.untouchedDays) == nil
            ? defaultUntouchedDays : defaults.integer(forKey: Keys.untouchedDays)
        let excludedFandoms = normalizedNames(defaults.stringArray(forKey: Keys.excludedFandoms) ?? [])
        let excludedTags = normalizedNames(defaults.stringArray(forKey: Keys.excludedTags) ?? [])
        let excludedWorkIDs = normalizedWorkIDs(defaults.stringArray(forKey: Keys.excludedWorkIDs) ?? [])
        return InsightsOptions(
            discreetMode: discreetMode,
            hideReadingTime: hideReadingTime,
            countRereads: countRereads,
            countReadAloud: countReadAloud,
            askAboutUntouched: askAboutUntouched,
            untouchedDays: clampUntouchedDays(rawDays),
            excludedFandoms: excludedFandoms,
            excludedTags: excludedTags,
            excludedWorkIDs: excludedWorkIDs
        )
    }

    enum ExclusionKind: Sendable {
        case fandoms
        case tags
        case workIDs
        case all
    }

    func save(to defaults: UserDefaults = .standard, notifySync: Bool = true) {
        defaults.set(discreetMode, forKey: Keys.discreetMode)
        defaults.set(hideReadingTime, forKey: Keys.hideReadingTime)
        defaults.set(countRereads, forKey: Keys.countRereads)
        defaults.set(countReadAloud, forKey: Keys.countReadAloud)
        defaults.set(askAboutUntouched, forKey: Keys.askAboutUntouched)
        defaults.set(clampedUntouchedDays, forKey: Keys.untouchedDays)
        defaults.set(Self.normalizedNames(excludedFandoms), forKey: Keys.excludedFandoms)
        defaults.set(Self.normalizedNames(excludedTags), forKey: Keys.excludedTags)
        defaults.set(Self.normalizedWorkIDs(excludedWorkIDs), forKey: Keys.excludedWorkIDs)
        if notifySync {
            NotificationCenter.default.post(name: .kudosSyncRelevantSettingChanged, object: nil)
        }
    }

    /// Writes only the changed exclusion key(s) so untouched options stay absent
    /// in `UserDefaults` and `KudosBackupSettings` cannot clobber another device's
    /// toggles or other exclusion lists on Folder Sync / backup merge.
    @discardableResult
    static func saveExcludedFandoms(
        _ values: [String],
        to defaults: UserDefaults = .standard,
        notifySync: Bool = true
    ) -> [String] {
        let normalized = normalizedNames(values)
        defaults.set(normalized, forKey: Keys.excludedFandoms)
        if notifySync {
            NotificationCenter.default.post(name: .kudosSyncRelevantSettingChanged, object: nil)
        }
        return normalized
    }

    @discardableResult
    static func saveExcludedTags(
        _ values: [String],
        to defaults: UserDefaults = .standard,
        notifySync: Bool = true
    ) -> [String] {
        let normalized = normalizedNames(values)
        defaults.set(normalized, forKey: Keys.excludedTags)
        if notifySync {
            NotificationCenter.default.post(name: .kudosSyncRelevantSettingChanged, object: nil)
        }
        return normalized
    }

    @discardableResult
    static func saveExcludedWorkIDs(
        _ values: [String],
        to defaults: UserDefaults = .standard,
        notifySync: Bool = true
    ) -> [String] {
        let normalized = normalizedWorkIDs(values)
        defaults.set(normalized, forKey: Keys.excludedWorkIDs)
        if notifySync {
            NotificationCenter.default.post(name: .kudosSyncRelevantSettingChanged, object: nil)
        }
        return normalized
    }

    /// Clears only the exclusion keys already present in `defaults`, leaving unset
    /// keys omitted so sync never clobbers another device's untouched lists.
    static func clearAllExclusions(
        in defaults: UserDefaults = .standard,
        notifySync: Bool = true
    ) {
        if defaults.object(forKey: Keys.excludedFandoms) != nil {
            defaults.set([String](), forKey: Keys.excludedFandoms)
        }
        if defaults.object(forKey: Keys.excludedTags) != nil {
            defaults.set([String](), forKey: Keys.excludedTags)
        }
        if defaults.object(forKey: Keys.excludedWorkIDs) != nil {
            defaults.set([String](), forKey: Keys.excludedWorkIDs)
        }
        if notifySync {
            NotificationCenter.default.post(name: .kudosSyncRelevantSettingChanged, object: nil)
        }
    }

    // MARK: - Single Filter Function

    /// Computes normalized exclusion lookup sets once for a gather pass.
    private struct ExclusionMatchers {
        let excludedWorkIDs: Set<String>
        let excludedFandomKeys: Set<String>
        let excludedTagKeys: Set<String>

        init(options: InsightsOptions, aliases: TagAliasResolver) {
            excludedWorkIDs = Set(InsightsOptions.normalizedWorkIDs(options.excludedWorkIDs))

            var fandomKeys: Set<String> = []
            for name in options.excludedFandoms {
                let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                fandomKeys.insert(trimmed.lowercased())
                let resolved = aliases.resolve(trimmed, kind: .fandom)
                if !resolved.isEmpty { fandomKeys.insert(resolved.lowercased()) }
            }
            excludedFandomKeys = fandomKeys

            var tagKeys: Set<String> = []
            for name in options.excludedTags {
                let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                tagKeys.insert(trimmed.lowercased())
                for kind in TagAliasKind.allCases where kind != .fandom {
                    let resolved = aliases.resolve(trimmed, kind: kind)
                    if !resolved.isEmpty { tagKeys.insert(resolved.lowercased()) }
                }
            }
            excludedTagKeys = tagKeys
        }

        func containsFandom(_ candidates: [String], aliases: TagAliasResolver) -> Bool {
            guard !excludedFandomKeys.isEmpty else { return false }
            for raw in candidates {
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                if excludedFandomKeys.contains(trimmed.lowercased()) { return true }
                let resolved = aliases.resolve(trimmed, kind: .fandom)
                if !resolved.isEmpty && excludedFandomKeys.contains(resolved.lowercased()) { return true }
            }
            return false
        }

        func containsTag(_ candidates: [(String, TagAliasKind?)], aliases: TagAliasResolver) -> Bool {
            guard !excludedTagKeys.isEmpty else { return false }
            for (raw, kind) in candidates {
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                if excludedTagKeys.contains(trimmed.lowercased()) { return true }
                if let kind {
                    let resolved = aliases.resolve(trimmed, kind: kind)
                    if !resolved.isEmpty && excludedTagKeys.contains(resolved.lowercased()) { return true }
                }
            }
            return false
        }
    }

    /// **The single filter point** where Reading Insights and Export gather data.
    ///
    /// Applies work/fandom/tag exclusions (checking both live `SavedWork` and
    /// `ReadingSession` D1 snapshot fields), Read Aloud inclusion (`countReadAloud`),
    /// and reread exclusion (`countRereads`, keeping only first read-through sessions).
    /// `nonisolated` (like the rest of this struct) so the gather actor can filter on its own context.
    func filter(
        sessions: [ReadingSession],
        works: [SavedWork],
        aliases: TagAliasResolver = .empty
    ) -> InsightsFilteredData {
        let matchers = ExclusionMatchers(options: self, aliases: aliases)

        var excludedLiveWorkIDs: Set<UUID> = []
        var excludedAO3WorkIDs: Set<Int> = []
        var excludedSeriesParts: Set<ReadingLibraryInsights.SeriesPartKey> = []
        var includedWorks: [SavedWork] = []
        includedWorks.reserveCapacity(works.count)

        for work in works {
            let isWorkIDExcluded = !matchers.excludedWorkIDs.isEmpty
                && matchers.excludedWorkIDs.contains(work.id.uuidString.lowercased())
            if isWorkIDExcluded || isExcluded(work: work, matchers: matchers, aliases: aliases) {
                excludedLiveWorkIDs.insert(work.id)
                if let ao3ID = work.ao3WorkID ?? WorkTags.ao3WorkID(from: work.sourceURL) {
                    excludedAO3WorkIDs.insert(ao3ID)
                }
                if let seriesID = work.ao3SeriesID, work.seriesPosition > 0 {
                    excludedSeriesParts.insert(.init(seriesID: seriesID, position: work.seriesPosition))
                }
                continue
            }
            includedWorks.append(work)
        }

        var includedWorkSessions: [ReadingSession] = []
        includedWorkSessions.reserveCapacity(sessions.count)

        for session in sessions {
            let workID = session.workID
            let isWorkIDExcluded = !matchers.excludedWorkIDs.isEmpty
                && matchers.excludedWorkIDs.contains(workID.uuidString.lowercased())
            if isWorkIDExcluded || excludedLiveWorkIDs.contains(workID)
                || isExcluded(session: session, matchers: matchers, aliases: aliases) {
                if let ao3ID = session.ao3WorkID ?? WorkTags.ao3WorkID(from: session.sourceURL) {
                    excludedAO3WorkIDs.insert(ao3ID)
                }
                if let seriesID = session.ao3SeriesID, session.seriesPosition > 0 {
                    excludedSeriesParts.insert(.init(seriesID: seriesID, position: session.seriesPosition))
                }
                continue
            }
            includedWorkSessions.append(session)
        }

        // Compute read-through boundaries before dropping `.listen` rows so turning
        // off `countReadAloud` never turns a reread after an audio finish into read #1.
        let firstReadIDs: Set<UUID>? = countRereads
            ? nil
            : Self.firstReadThroughSessionIDs(from: includedWorkSessions)

        let filteredSessions = includedWorkSessions.filter { session in
            if !countReadAloud && session.mode == .listen {
                return false
            }
            if let firstReadIDs, !firstReadIDs.contains(session.id) {
                return false
            }
            return true
        }

        return InsightsFilteredData(
            works: includedWorks,
            sessions: filteredSessions,
            historySessions: includedWorkSessions,
            excludedAO3WorkIDs: excludedAO3WorkIDs,
            excludedSeriesParts: excludedSeriesParts
        )
    }

    private func isExcluded(work: SavedWork, matchers: ExclusionMatchers, aliases: TagAliasResolver) -> Bool {
        if !matchers.excludedFandomKeys.isEmpty {
            let fandoms = work.workFandoms
            if matchers.containsFandom(fandoms.isEmpty ? work.workTags : fandoms, aliases: aliases) {
                return true
            }
        }
        guard !matchers.excludedTagKeys.isEmpty else { return false }
        var tagCandidates: [(String, TagAliasKind?)] = []
        for entry in work.workFreeforms { tagCandidates.append((entry, .freeform)) }
        for entry in work.workTags { tagCandidates.append((entry, .freeform)) }
        for entry in work.workRelationships { tagCandidates.append((entry, .relationship)) }
        for entry in work.workCharacters { tagCandidates.append((entry, .character)) }
        for entry in work.workWarnings { tagCandidates.append((entry, nil)) }
        for tag in work.tags { tagCandidates.append((tag.name, nil)) }
        if !work.stopTag.isEmpty { tagCandidates.append((work.stopTag, .freeform)) }
        return matchers.containsTag(tagCandidates, aliases: aliases)
    }

    private func isExcluded(session: ReadingSession, matchers: ExclusionMatchers, aliases: TagAliasResolver) -> Bool {
        if !matchers.excludedFandomKeys.isEmpty, matchers.containsFandom(session.fandoms, aliases: aliases) {
            return true
        }
        guard !matchers.excludedTagKeys.isEmpty else { return false }
        var tagCandidates: [(String, TagAliasKind?)] = []
        for entry in session.freeformTags { tagCandidates.append((entry, .freeform)) }
        for entry in session.relationships { tagCandidates.append((entry, .relationship)) }
        for entry in session.characters { tagCandidates.append((entry, .character)) }
        for entry in session.warnings { tagCandidates.append((entry, nil)) }
        return matchers.containsTag(tagCandidates, aliases: aliases)
    }

    /// Returns the IDs of sessions belonging to each work's first read-through
    /// (`readThrough == 1`, matching `ReadingHistoryTimeline`'s reread boundary:
    /// every chronological sitting up to and including the first `didFinish == true`).
    static func firstReadThroughSessionIDs(from sessions: [ReadingSession]) -> Set<UUID> {
        var keep: Set<UUID> = []
        for group in Dictionary(grouping: sessions, by: { $0.workID }).values {
            let sorted = group.sorted {
                ($0.startedAt, $0.id.uuidString) < ($1.startedAt, $1.id.uuidString)
            }
            var finishes = 0
            for session in sorted {
                if finishes == 0 {
                    keep.insert(session.id)
                }
                if session.didFinish {
                    finishes += 1
                }
            }
        }
        return keep
    }
}

/// Result of `InsightsOptions.filter(sessions:works:aliases:)`.
nonisolated struct InsightsFilteredData {
    var works: [SavedWork]
    var sessions: [ReadingSession]
    /// Sessions of included works before mode (`countReadAloud`) and reread
    /// (`countRereads`) filtering — passed as `history:` to `wordsRead` so
    /// excluding `.listen` never inflates a following nil-start visual sitting.
    var historySessions: [ReadingSession]
    var excludedAO3WorkIDs: Set<Int>
    var excludedSeriesParts: Set<ReadingLibraryInsights.SeriesPartKey>

    init(
        works: [SavedWork],
        sessions: [ReadingSession],
        historySessions: [ReadingSession]? = nil,
        excludedAO3WorkIDs: Set<Int> = [],
        excludedSeriesParts: Set<ReadingLibraryInsights.SeriesPartKey> = []
    ) {
        self.works = works
        self.sessions = sessions
        self.historySessions = historySessions ?? sessions
        self.excludedAO3WorkIDs = excludedAO3WorkIDs
        self.excludedSeriesParts = excludedSeriesParts
    }
}

// MARK: - Discreet Mode Masker

/// Produces stable Discreet Mode placeholders (`"Fandom A"`, `"Ship B"`,
/// `"Character C"`, `"Tag D"`, `"Work E"`, `"Author F"`) within a single
/// Insights screen snapshot or a single Export run.
nonisolated struct InsightsDiscreetMasker: Equatable, Sendable {
    enum Category: Sendable {
        case fandom
        case ship
        case character
        case tag
        case work
        case author
        case series

        var prefix: String {
            switch self {
            case .fandom: return "Fandom"
            case .ship: return "Ship"
            case .character: return "Character"
            case .tag: return "Tag"
            case .work: return "Work"
            case .author: return "Author"
            case .series: return "Series"
            }
        }
    }

    private let fandomMap: [String: String]
    private let shipMap: [String: String]
    private let characterMap: [String: String]
    private let tagMap: [String: String]
    private let workByIDMap: [UUID: String]
    private let workByTitleMap: [String: String]
    private let authorMap: [String: String]
    private let seriesMap: [String: String]
    private let aliases: TagAliasResolver

    static let empty = InsightsDiscreetMasker(
        fandomMap: [:],
        shipMap: [:],
        characterMap: [:],
        tagMap: [:],
        workByIDMap: [:],
        workByTitleMap: [:],
        authorMap: [:],
        seriesMap: [:],
        aliases: .empty
    )

    static func letterCode(for index: Int) -> String {
        var value = max(0, index)
        var result = ""
        repeat {
            let remainder = value % 26
            if let scalar = UnicodeScalar(65 + remainder) {
                result = String(Character(scalar)) + result
            }
            value = (value / 26) - 1
        } while value >= 0
        return result
    }

    private static func normalizedKey(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Accumulates real entities in deterministic presentation order and emits
    /// stable alphabetical labels per category.
    struct Builder {
        private let aliases: TagAliasResolver
        private var fandoms: [String: String] = [:]
        private var ships: [String: String] = [:]
        private var characters: [String: String] = [:]
        private var tags: [String: String] = [:]
        private var worksByID: [UUID: String] = [:]
        private var worksByTitle: [String: String] = [:]
        private var authors: [String: String] = [:]
        private var series: [String: String] = [:]

        init(aliases: TagAliasResolver = .empty) {
            self.aliases = aliases
        }

        mutating func registerFandom(_ raw: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed != ReadingInsights.remainderName else { return }
            let resolved = aliases.resolve(trimmed, kind: .fandom)
            let key = resolved.lowercased()
            guard fandoms[key] == nil else { return }
            fandoms[key] = "\(Category.fandom.prefix) \(letterCode(for: fandoms.count))"
        }

        mutating func registerShip(_ raw: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            let resolved = aliases.resolve(trimmed, kind: .relationship)
            let key = resolved.lowercased()
            guard ships[key] == nil else { return }
            ships[key] = "\(Category.ship.prefix) \(letterCode(for: ships.count))"
        }

        mutating func registerCharacter(_ raw: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            let resolved = aliases.resolve(trimmed, kind: .character)
            let key = resolved.lowercased()
            guard characters[key] == nil else { return }
            characters[key] = "\(Category.character.prefix) \(letterCode(for: characters.count))"
        }

        mutating func registerTag(_ raw: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            let resolved = aliases.resolve(trimmed, kind: .freeform)
            let key = resolved.lowercased()
            guard tags[key] == nil else { return }
            tags[key] = "\(Category.tag.prefix) \(letterCode(for: tags.count))"
        }

        mutating func registerWork(id: UUID, title: String) {
            if worksByID[id] == nil {
                worksByID[id] = "\(Category.work.prefix) \(letterCode(for: worksByID.count))"
            }
            let titleKey = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !titleKey.isEmpty, worksByTitle[titleKey] == nil {
                worksByTitle[titleKey] = worksByID[id]
            }
        }

        mutating func registerAuthor(_ raw: String) {
            let key = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !key.isEmpty else { return }
            guard authors[key] == nil else { return }
            authors[key] = "\(Category.author.prefix) \(letterCode(for: authors.count))"
        }

        mutating func registerSeries(_ raw: String) {
            let key = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !key.isEmpty else { return }
            guard series[key] == nil else { return }
            series[key] = "\(Category.series.prefix) \(letterCode(for: series.count))"
        }

        func build() -> InsightsDiscreetMasker {
            InsightsDiscreetMasker(
                fandomMap: fandoms,
                shipMap: ships,
                characterMap: characters,
                tagMap: tags,
                workByIDMap: worksByID,
                workByTitleMap: worksByTitle,
                authorMap: authors,
                seriesMap: series,
                aliases: aliases
            )
        }
    }

    func fandom(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == ReadingInsights.remainderName { return trimmed }
        guard !trimmed.isEmpty else { return Category.fandom.prefix }
        let resolved = aliases.resolve(trimmed, kind: .fandom)
        return fandomMap[resolved.lowercased()]
            ?? fandomMap[trimmed.lowercased()]
            ?? Category.fandom.prefix
    }

    func ship(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return Category.ship.prefix }
        let resolved = aliases.resolve(trimmed, kind: .relationship)
        return shipMap[resolved.lowercased()]
            ?? shipMap[trimmed.lowercased()]
            ?? Category.ship.prefix
    }

    func character(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return Category.character.prefix }
        let resolved = aliases.resolve(trimmed, kind: .character)
        return characterMap[resolved.lowercased()]
            ?? characterMap[trimmed.lowercased()]
            ?? Category.character.prefix
    }

    func tag(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return Category.tag.prefix }
        let resolved = aliases.resolve(trimmed, kind: .freeform)
        return tagMap[resolved.lowercased()]
            ?? tagMap[trimmed.lowercased()]
            ?? Category.tag.prefix
    }

    func work(id: UUID, title: String = "") -> String {
        if let mapped = workByIDMap[id] { return mapped }
        let key = Self.normalizedKey(title)
        if !key.isEmpty, let byTitle = workByTitleMap[key] { return byTitle }
        return Category.work.prefix
    }

    func author(_ raw: String) -> String {
        let key = Self.normalizedKey(raw)
        guard !key.isEmpty else { return Category.author.prefix }
        return authorMap[key] ?? Category.author.prefix
    }

    func series(_ raw: String) -> String {
        let key = Self.normalizedKey(raw)
        guard !key.isEmpty else { return Category.series.prefix }
        return seriesMap[key] ?? Category.series.prefix
    }


    /// Snapshot inputs used to seed deterministic Discreet Mode labels.
    struct ScreenSeed {
        var insights: ReadingInsights
        var taste: ReadingTasteInsights?
        var habits: ReadingHabitsInsights?
        var library: ReadingLibraryInsights?
        var stats: ReadingStatistics?
        var finishedWorks: [SavedWork]
        var finishedCompletions: [ReadingInsights.FinishedCompletion] = []
        var works: [SavedWork]
        var sessions: [ReadingSession]
    }

    /// Standalone single-work masker used when `InsightsStoppedSheet` opens outside Insights
    /// (from Work Detail or a context menu) while Discreet Mode is on.
    static func forWork(
        _ work: SavedWork,
        aliases: TagAliasResolver = .empty
    ) -> InsightsDiscreetMasker {
        var builder = Builder(aliases: aliases)
        builder.registerWork(id: work.id, title: work.title)
        builder.registerAuthor(work.author)
        work.verifiedAuthorIdentities.compactMap(\.username).forEach { builder.registerAuthor($0) }
        if !work.seriesTitle.isEmpty { builder.registerSeries(work.seriesTitle) }
        work.workFandoms.forEach { builder.registerFandom($0) }
        work.workRelationships.forEach { builder.registerShip($0) }
        work.workCharacters.forEach { builder.registerCharacter($0) }
        let sortedStopChoices = Array(
            Set(
                (work.workWarnings + ReadingInsights.freeformTags(of: work))
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
            )
        ).sorted()
        sortedStopChoices.forEach { builder.registerTag($0) }
        (work.workFreeforms + work.workTags + work.workWarnings).forEach { builder.registerTag($0) }
        if !work.stopTag.isEmpty { builder.registerTag(work.stopTag) }
        return builder.build()
    }

    /// Builds a screen-wide masker seeded in visible card order, then falls back
    /// through remaining filtered works and sessions so every entity on every tab
    /// gets a stable alphabetical placeholder.
    static func forScreen(
        _ seed: ScreenSeed,
        aliases: TagAliasResolver = .empty
    ) -> InsightsDiscreetMasker {
        var builder = Builder(aliases: aliases)
        registerOverview(
            seed.insights,
            finishedWorks: seed.finishedWorks,
            finishedCompletions: seed.finishedCompletions,
            into: &builder
        )
        registerTaste(seed.taste, into: &builder)
        registerHabits(seed.habits, into: &builder)
        registerLibrary(seed.library, stats: seed.stats, into: &builder)
        registerRemaining(works: seed.works, sessions: seed.sessions, into: &builder)
        return builder.build()
    }

    private static func registerOverview(
        _ insights: ReadingInsights,
        finishedWorks: [SavedWork],
        finishedCompletions: [ReadingInsights.FinishedCompletion],
        into builder: inout Builder
    ) {
        for item in insights.fandomWordsShares where !item.isRemainder {
            builder.registerFandom(item.name)
        }
        for item in insights.byFandom where !item.isRemainder {
            builder.registerFandom(item.name)
        }
        for completion in finishedCompletions {
            builder.registerWork(id: completion.workID, title: completion.title)
            if !completion.fandom.isEmpty { builder.registerFandom(completion.fandom) }
        }
        for work in finishedWorks {
            builder.registerWork(id: work.id, title: work.title)
            work.workFandoms.forEach { builder.registerFandom($0) }
            work.workTags.forEach { builder.registerTag($0) }
        }
    }

    private static func registerTaste(_ taste: ReadingTasteInsights?, into builder: inout Builder) {
        guard let taste else { return }
        for fandom in taste.fandoms where !fandom.isRemainder {
            builder.registerFandom(fandom.name)
        }
        for tally in taste.allFandoms.sorted(by: { (lhs: ReadingTasteInsights.FandomTally, rhs: ReadingTasteInsights.FandomTally) -> Bool in
            if lhs.words != rhs.words { return lhs.words > rhs.words }
            return lhs.name < rhs.name
        }) {
            builder.registerFandom(tally.name)
        }
        let sortedAllRelationships = taste.allRelationships.sorted { (lhs: RelationshipShare, rhs: RelationshipShare) -> Bool in
            if lhs.words != rhs.words { return lhs.words > rhs.words }
            if lhs.worksCount != rhs.worksCount { return lhs.worksCount > rhs.worksCount }
            return lhs.name < rhs.name
        }
        for rel in taste.relationships + sortedAllRelationships {
            builder.registerShip(rel.name)
            if !rel.fandom.isEmpty { builder.registerFandom(rel.fandom) }
        }
        for conc in taste.shipConcentrations where !conc.fandom.isEmpty {
            builder.registerFandom(conc.fandom)
        }
        for charItem in taste.characters {
            builder.registerCharacter(charItem.name)
            if !charItem.fandom.isEmpty { builder.registerFandom(charItem.fandom) }
        }
        let sortedAllTags = taste.allTags.sorted { (lhs: ReadingTasteInsights.TagShare, rhs: ReadingTasteInsights.TagShare) -> Bool in
            if lhs.words != rhs.words { return lhs.words > rhs.words }
            if lhs.count != rhs.count { return lhs.count > rhs.count }
            return lhs.name < rhs.name
        }
        (taste.tags + sortedAllTags).forEach { builder.registerTag($0.name) }
        for pair in taste.oftenTogether {
            builder.registerTag(pair.tagA)
            builder.registerTag(pair.tagB)
        }
    }

    private static func registerHabits(_ habits: ReadingHabitsInsights?, into builder: inout Builder) {
        guard let habits else { return }
        for reread in habits.rereads {
            builder.registerWork(id: reread.id, title: reread.title)
            if !reread.fandom.isEmpty { builder.registerFandom(reread.fandom) }
        }
        habits.fandomTimeline.forEach { builder.registerFandom($0.name) }
        habits.commonStopTags.forEach { builder.registerTag($0.name) }
    }

    private static func registerLibrary(
        _ library: ReadingLibraryInsights?,
        stats: ReadingStatistics?,
        into builder: inout Builder
    ) {
        if let candidate = library?.stillReadingCandidate {
            builder.registerWork(id: candidate.id, title: candidate.title)
            if !candidate.fandom.isEmpty { builder.registerFandom(candidate.fandom) }
        }
        if let example = library?.foundEarlyExampleItem {
            builder.registerWork(id: example.workID, title: example.title)
        }
        if let series = library?.longestFinishedSeries {
            builder.registerSeries(series.title)
        }
        if let items = library?.drillDownItems[.nextPartWaiting] {
            for item in items {
                if case let .remoteNextPart(_, seriesTitle, _) = item, !seriesTitle.isEmpty {
                    builder.registerSeries(seriesTitle)
                }
            }
        }
        library?.authors.forEach { author in
            builder.registerAuthor(author.name)
            for item in library?.drillDownItems[.author(author.name)] ?? [] {
                if case let .historical(work) = item {
                    builder.registerWork(id: work.workID, title: work.title)
                    if !work.author.isEmpty { builder.registerAuthor(work.author) }
                    if !work.fandom.isEmpty { builder.registerFandom(work.fandom) }
                }
            }
        }
        stats?.topFandoms.forEach { builder.registerFandom($0.name) }
    }

    private static func registerRemaining(
        works: [SavedWork],
        sessions: [ReadingSession],
        into builder: inout Builder
    ) {
        let sortedWorks = works.sorted {
            ($0.title, $0.id.uuidString) < ($1.title, $1.id.uuidString)
        }
        for work in sortedWorks {
            builder.registerWork(id: work.id, title: work.title)
            builder.registerAuthor(work.author)
            work.verifiedAuthorIdentities.compactMap(\.username).forEach { builder.registerAuthor($0) }
            if !work.seriesTitle.isEmpty { builder.registerSeries(work.seriesTitle) }
            work.workFandoms.forEach { builder.registerFandom($0) }
            work.workRelationships.forEach { builder.registerShip($0) }
            work.workCharacters.forEach { builder.registerCharacter($0) }
            (work.workFreeforms + work.workTags + work.workWarnings).forEach { builder.registerTag($0) }
            if !work.stopTag.isEmpty { builder.registerTag(work.stopTag) }
        }

        let sortedSessions = sessions.sorted {
            ($0.startedAt, $0.id.uuidString) < ($1.startedAt, $1.id.uuidString)
        }
        for session in sortedSessions {
            builder.registerWork(id: session.workID, title: session.workTitle)
            session.authorAccounts.forEach { builder.registerAuthor($0) }
            session.fandoms.forEach { builder.registerFandom($0) }
            session.relationships.forEach { builder.registerShip($0) }
            session.characters.forEach { builder.registerCharacter($0) }
            (session.freeformTags + session.warnings).forEach { builder.registerTag($0) }
        }
    }
}
