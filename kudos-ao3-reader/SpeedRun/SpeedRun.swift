#if KUDOS_SPEED && os(iOS)
import CryptoKit
import Foundation
import SwiftData
import SwiftUI

/// The launch arguments of a speed build, and what each kind of launch does:
///
///     -KudosSpeed warm      quit at once: the first launch after an install is the system's, not the app's
///     -KudosSpeed seed      fill the empty store with an invented library, then quit
///     -KudosSpeed prepare   let the app's own upkeep finish and its caches fill, then quit
///     -KudosSpeed tour      time the app, write times.json and pictures, then quit
///     -KudosSpeed check     write a fingerprint of everything saved, then quit
///
/// A speed build has its own bundle id, so its store is never the one a reader's library is in.
@MainActor
enum SpeedRun {
    enum Mode: String { case off, warm, seed, prepare, tour, check }

    static let mode = Mode(rawValue: UserDefaults.standard.string(forKey: "KudosSpeed") ?? "") ?? .off
    static let works = max(
        SpeedLibrary.smallestLibrary, UserDefaults.standard.integer(forKey: "KudosSpeedWorks")
    )
    static let label = UserDefaults.standard.string(forKey: "KudosSpeedLabel") ?? ""
    /// Run only the steps whose names start with one of these, comma separated.
    static let only = (UserDefaults.standard.string(forKey: "KudosSpeedOnly") ?? "")
        .split(separator: ",").map(String.init)
    static let marksSteps = UserDefaults.standard.bool(forKey: "KudosSpeedMarks")
    static let takesPictures = UserDefaults.standard.bool(forKey: "KudosSpeedPictures")

    static let folder: URL = {
        let folder = URL.documentsDirectory.appendingPathComponent("speed", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }()

    /// First thing in the app's `init`.
    static func start() {
        if mode == .warm { exit(0) }
        // A recording needs time to attach: the app sleeps until speed.sh says it is under way (two minutes at most).
        if UserDefaults.standard.bool(forKey: "KudosSpeedHold") {
            let go = folder.appendingPathComponent("go")
            for _ in 0..<600 where !FileManager.default.fileExists(atPath: go.path) {
                Thread.sleep(forTimeInterval: 0.2)
            }
        }
        SpeedMonitor.shared.start()
        SpeedNetwork.installGlobally()
        // The welcome, sync-folder and What's New sheets would cover the screens being timed.
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: "hasCompletedOnboarding")
        defaults.set(true, forKey: FolderSyncOnboardingState.permanentlyDismissedKey)
        defaults.set(AppTab.home.rawValue, forKey: "selectedAppTab")
        Changelog.markSeen()
        guard mode == .tour else { return }
        for file in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
            try? FileManager.default.removeItem(at: file)
        }
    }

    static func write(_ data: Data, named name: String) {
        try? data.write(to: folder.appendingPathComponent(name), options: .atomic)
    }

    /// Steps that take minutes run only when they are asked for by their exact name.
    static func asks(for name: String) -> Bool { only.contains(name) }

    static func finish(writing data: Data, named name: String) -> Never {
        write(data, named: name)
        exit(0)
    }

    /// What the app still has to catch up on. A timed run that finds anything here times the catching up, and
    /// compare.py leaves it out.
    static func upkeep(in context: ModelContext) -> String {
        let state = PersistenceStatusStore.snapshot().migrationState
        let unhashed = FetchDescriptor<SavedWork>(predicate: #Predicate { $0.hasEPUB && $0.epubDigest == "" })
        let uncovered = FetchDescriptor<SavedWork>(predicate: #Predicate { $0.coverRecipeJSON == nil })
        let hashing = (try? context.fetchCount(unhashed)) ?? -1
        let covers = (try? context.fetchCount(uncovered)) ?? -1
        let operation = PersistenceOperationGate.active?.title
        guard state == .completed, hashing == 0, covers == 0, operation == nil else {
            return "\(state.rawValue), \(hashing) unhashed, \(covers) without a cover, \(operation ?? "idle")"
        }
        return "done"
    }
}

/// Shows the app, or for a launch that only works on the store, a line of progress in its place.
struct SpeedRoot<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @State private var progress = "Starting"

    var body: some View {
        switch SpeedRun.mode {
        case .seed:
            Text(progress).monospacedDigit().task { await seed() }
        case .check:
            Text("Checking").task { check() }
        case .off, .warm, .prepare, .tour:
            content()
        }
    }

    private func seed() async {
        do {
            let container = MyApp.sharedModelContainer
            let present = try container.mainContext.fetchCount(FetchDescriptor<SavedWork>())
            guard present == 0 else {
                SpeedRun.finish(
                    writing: Data("The store already holds \(present) works\n".utf8), named: "seed-failed.txt"
                )
            }
            let started = SpeedMonitor.now()
            try await SpeedLibrary.seed(works: SpeedRun.works, in: container) { progress = $0 }
            // The rows are written as the app's one-time upgrade leaves them (see SpeedLibrary), so it is done.
            PersistenceStatusStore.setState(.completed)
            let seconds = Int((SpeedMonitor.now() - started) / 1_000)
            SpeedRun.finish(writing: Data("\(SpeedRun.works) works in \(seconds) s\n".utf8), named: "seeded.txt")
        } catch {
            SpeedRun.finish(writing: Data("\(error)\n".utf8), named: "seed-failed.txt")
        }
    }

    private func check() {
        let text = (try? SpeedCheck.fingerprint(of: MyApp.sharedModelContainer)) ?? "unreadable\n"
        SpeedRun.finish(writing: Data(text.utf8), named: "check.txt")
    }
}

/// A fingerprint of what is saved, one line to a table. The same steps must leave the same library behind,
/// whichever build took them: a build that skips a save is quick too.
///
/// Times of day are left out, since two runs never share them. They are counted instead: how many works
/// moved after the library was made.
@MainActor
private enum SpeedCheck {
    /// Fields that hold the moment something happened.
    private static let clocks: Set<String> = [
        "lastModifiedAt", "lastReadDate", "progressModifiedAt", "lastUpdateCheck", "lastAvailabilityCheck",
        "lastPreservationAttemptAt", "statusChangedAt", "readiumLocator"
    ]

    static func fingerprint(of container: ModelContainer) throws -> String {
        let context = ModelContext(container)
        var lines: [String] = []
        let works = try context.fetch(FetchDescriptor<SavedWork>(sortBy: [SortDescriptor(\.id)]))
        let today = Calendar.current.startOfDay(for: .now)
        try lines.append("works \(works.count) \(hash(works.map { try fields(of: $0) }))")
        lines.append("search text \(hash(works.map(\.searchText)))")
        lines.append("changed today \(works.filter { $0.lastModifiedAt > today }.count)")
        lines.append("favorites \(works.filter(\.isFavorite).count), on device \(works.filter(\.hasEPUB).count)")
        if let book = works.first(where: { $0.id == SpeedLibrary.id(for: SpeedLibrary.readingOrdinal) }) {
            let progress = String(format: "%.3f", book.publicationProgress ?? -1)
            let isRead = (book.lastReadDate ?? .distantPast) > today
            lines.append("open book: spine \(book.lastSpineIndex), progress \(progress), read today \(isRead)")
        }
        let sessions = try context.fetch(FetchDescriptor<ReadingSession>(sortBy: [SortDescriptor(\.id)]))
        let old = sessions.filter { $0.startedAt < today }.map {
            "\($0.id) \($0.workID) \($0.durationSeconds) \($0.endingProgress) \($0.didFinish) \($0.fandoms)"
        }
        lines.append("sittings \(old.count) \(hash(old)), new \(sessions.count - old.count)")
        let queues = try context.fetch(FetchDescriptor<ReadingQueue>(sortBy: [SortDescriptor(\.sortOrder)])).map {
            "\($0.name) " + ReadingQueueService.orderedWorks(in: $0).map(\.id.uuidString).joined(separator: ",")
        }
        lines.append("queues \(queues.count) \(hash(queues))")
        let shelves = try context.fetch(FetchDescriptor<WorkCollection>(sortBy: [SortDescriptor(\.name)])).map {
            "\($0.name) " + $0.works.map(\.id.uuidString).sorted().joined(separator: ",")
        }
        lines.append("collections \(shelves.count) \(hash(shelves))")
        let marks = try context.fetch(FetchDescriptor<ReadingAnnotation>(sortBy: [SortDescriptor(\.id)])).map {
            "\($0.id) \($0.work?.id.uuidString ?? "no work") \($0.selectedText) \($0.note) \($0.locatorString)"
        }
        lines.append("highlights \(marks.count) \(hash(marks))")
        let tags = try context.fetchCount(FetchDescriptor<Tag>())
        let searches = try context.fetchCount(FetchDescriptor<SavedSearch>())
        let removals = try context.fetchCount(FetchDescriptor<SyncTombstone>())
        lines.append("tags \(tags), searches \(searches), removals \(removals)")
        let others = try [
            context.fetchCount(FetchDescriptor<Bookmark>()), context.fetchCount(FetchDescriptor<FollowedTag>()),
            context.fetchCount(FetchDescriptor<TagAlias>()), context.fetchCount(FetchDescriptor<SavedSeries>()),
            context.fetchCount(FetchDescriptor<ReadingFavorite>()),
            context.fetchCount(FetchDescriptor<QueueSavedSearchLink>()),
            context.fetchCount(FetchDescriptor<FandomReadWatermark>()),
            context.fetchCount(FetchDescriptor<ChapterUpdateEvent>()),
            context.fetchCount(FetchDescriptor<OwnAO3ActionEvent>())
        ]
        lines.append("other tables \(others.map(String.init).joined(separator: " "))")
        let files = try FileManager.default.contentsOfDirectory(
            at: Storage.worksDirectory, includingPropertiesForKeys: [.fileSizeKey]
        )
        let bytes = files.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        lines.append("files \(files.count), \(bytes) bytes")
        return lines.joined(separator: "\n") + "\n"
    }

    /// Everything a backup would hold for the work, less the clocks.
    private static func fields(of work: SavedWork) throws -> String {
        let data = try JSONEncoder().encode(KudosBackupWork(work: work))
        var object = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        for name in clocks { object[name] = nil }
        let sorted = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        return String(bytes: sorted, encoding: .utf8) ?? ""
    }

    private static func hash(_ rows: [String]) -> String {
        var hasher = SHA256()
        for row in rows { hasher.update(data: Data(row.utf8) + Data([10])) }
        return hasher.finalize().prefix(6).map { String(format: "%02x", $0) }.joined()
    }
}
#endif
