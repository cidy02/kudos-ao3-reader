#if DEBUG
import Foundation
import SwiftData
import SwiftUI

/// Simulator-only sample library for design review: launch with
/// `-KudosDemoLibrary YES -hasCompletedOnboarding YES` and Home, Library,
/// Queues and Collections have something to draw. Each gets a placeholder file
/// so the on-device checks treat it as downloaded.
///
/// Two seeded works carry a FABRICATED AO3 id (`sentinelWorkIDs`) so the
/// end-of-work card and the Recently Deleted row can be photographed. Those ids
/// belong to no real work, and this store is the same one a non-demo launch
/// opens, so `clearSentinelIDs` strips them whenever the demo flag is off —
/// otherwise Library's `backfillFilterMetadata` would refresh them against AO3,
/// get a 404, and mark them unavailable.
/// Seeds once per install; a work titled like the first sample means done.
@MainActor
enum DemoLibrary {
    /// AO3 work ids that exist only in this demo seed. AO3's real ids are ~7×10^7,
    /// so these cannot collide.
    /// shortcut: matches on the id alone, no source-URL check — revisit if AO3 ever reaches 999M works.
    static let sentinelWorkIDs: Set<Int> = [999_000_001, 999_000_002]

    /// Strips the fabricated ids when the demo flag is off. The demo seeds into the
    /// same on-disk store a normal debug launch opens, so without this a developer
    /// who runs demo mode once leaves two works that later refresh against AO3 —
    /// `DemoNetworkBlock` only intercepts while the flag is on.
    static func clearSentinelIDs(in context: ModelContext) {
        guard !UserDefaults.standard.bool(forKey: "KudosDemoLibrary") else { return }
        let works = (try? context.fetch(FetchDescriptor<SavedWork>())) ?? []
        var changed = false
        for work in works where work.ao3WorkID.map(sentinelWorkIDs.contains) == true {
            work.ao3WorkID = nil
            changed = true
        }
        // Demo queue sources are stamped `.distantFuture` (never due for a count);
        // outside demo mode they are fabricated rows, so they go.
        for link in (try? context.fetch(FetchDescriptor<QueueSavedSearchLink>())) ?? []
        where link.lastCheckedAt == .distantFuture {
            context.delete(link)
            changed = true
        }
        if changed { try? context.save() }
    }

    private static func backfillDemoMetadata(existing: [SavedWork], in context: ModelContext) {
        var changed = false
        for sample in samples {
            guard let work = existing.first(where: { $0.title == sample.title && $0.author == sample.author }) else {
                continue
            }
            if work.summary.isEmpty && !sample.summary.isEmpty {
                work.summary = sample.summary
                changed = true
            }
            if work.seriesTitle.isEmpty && !sample.seriesTitle.isEmpty {
                work.seriesTitle = sample.seriesTitle
                work.seriesPosition = sample.seriesPosition
                changed = true
            }
            if work.workRelationships.isEmpty && work.workCharacters.isEmpty && work.workFreeforms.isEmpty {
                applyWorkTags(from: sample, to: work)
                changed = true
            }
            if let ao3ID = sample.ao3WorkID, work.ao3WorkID != ao3ID {
                work.ao3WorkID = ao3ID
                changed = true
            }
        }
        if changed { try? context.save() }
    }

    static func seedIfRequested(in context: ModelContext) {
        guard UserDefaults.standard.bool(forKey: "KudosDemoLibrary") else { return }
        let existing = (try? context.fetch(FetchDescriptor<SavedWork>())) ?? []
        backfillDemoMetadata(existing: existing, in: context)
        guard !existing.contains(where: { $0.title == samples[0].title }) else {
            seedRecentlyDeleted(in: context)
            seedReadingHistory(in: context)
            return
        }

        let now = Date()
        var works: [SavedWork] = []
        for (index, sample) in samples.enumerated() {
            let work = SavedWork(title: sample.title, author: sample.author, summary: sample.summary)
            work.workFandoms = sample.fandoms
            work.rating = sample.rating
            work.workWarnings = sample.warnings
            work.workCategories = sample.categories
            work.wordCount = sample.words
            work.chapters = sample.chapters
            work.isComplete = sample.chapters.split(separator: "/").last.map(String.init) != "?"
                && sample.chapters.split(separator: "/").first == sample.chapters.split(separator: "/").last
            work.kudos = sample.words / 40
            work.hits = sample.words / 4
            work.language = "English"
            work.dateAdded = now.addingTimeInterval(-Double(index) * 86_400 * 3)
            work.isFavorite = sample.favorite
            work.isSaved = sample.kept
            if let progress = sample.progress {
                work.legacyReaderProgress = progress
                work.lastReadDate = now.addingTimeInterval(-Double(index) * 3_600 * 7)
                work.lastSpineIndex = 1
            }
            work.isFinished = sample.finished
            work.ao3WorkID = sample.ao3WorkID
            if let seen = sample.seenChapters { work.knownChapterCount = seen }
            work.seriesTitle = sample.seriesTitle
            work.seriesPosition = sample.seriesPosition
            applyWorkTags(from: sample, to: work)
            context.insert(work)
            if sample.onDevice {
                writePlaceholder(for: work)
            } else {
                work.hasEPUB = false
            }
            works.append(work)
        }

        let queues: [DemoQueue] = [
            DemoQueue(name: "Neon reread", hue: 0.78, tags: ["Rereads", "Long fic"], works: [0, 3, 5, 8, 11]),
            DemoQueue(name: "Slow burns", hue: 0.07, tags: ["Comfort", "Long fic"], works: [1, 4, 9, 12]),
            DemoQueue(name: "Case fic pile", hue: 0.52, tags: [], works: [2, 6, 10])
        ]
        var tags: [String: Tag] = [:]
        for (order, entry) in queues.enumerated() {
            let queue = ReadingQueue(name: entry.name, sortOrder: order)
            queue.hue = entry.hue
            queue.keepsWorksOffline = order != 2
            context.insert(queue)
            for name in entry.tags {
                let tag = tags[name] ?? {
                    let made = Tag(name: name)
                    context.insert(made)
                    tags[name] = made
                    return made
                }()
                queue.tags.append(tag)
            }
            for index in entry.works where index < works.count {
                _ = ReadingQueueService.add(works[index], to: queue, in: context)
            }
            if order == 0 { seedSources(for: queue, in: context) }
        }
        let saved = ReadingQueueService.ensureSavedForLaterQueue(in: context)
        for index in [7, 13] where index < works.count {
            _ = ReadingQueueService.add(works[index], to: saved, in: context)
        }

        let shelf = WorkCollection(name: "Comfort reads")
        shelf.hue = 0.33
        shelf.showsOnHome = true
        context.insert(shelf)
        let archive = WorkCollection(name: "To recommend")
        archive.hue = 0.62
        context.insert(archive)
        for index in [1, 4, 7] where index < works.count { works[index].collections.append(shelf) }
        for index in [0, 2] where index < works.count { works[index].collections.append(archive) }

        try? context.save()
        seedRecentlyDeleted(in: context)
        seedReadingHistory(in: context)
    }

    /// One work and one collection in Recently Deleted, so that screen has rows.
    /// Separate from the main seed so an already-seeded simulator gets it too.
    private static func seedRecentlyDeleted(in context: ModelContext) {
        let title = "Lanterns Over Ba Sing Se"
        let summary = "A festival night in the Lower Ring, where small paper lanterns float down the canal "
            + "carrying wishes no one says aloud."
        let all = (try? context.fetch(FetchDescriptor<SavedWork>())) ?? []
        seedHeldCopy(in: context, existing: all)
        if let work = all.first(where: { $0.title == title }), work.summary.isEmpty {
            work.summary = summary
            try? context.save()
        }
        guard !all.contains(where: { $0.title == title }) else { return }
        let work = SavedWork(title: title, author: "paperlantern", summary: summary)
        work.workFandoms = ["Avatar: The Last Airbender"]
        work.rating = "General Audiences"
        work.wordCount = 4_310
        work.chapters = "1/1"
        context.insert(work)
        PreservedWorkService.softDelete(work, in: context)
        let shelf = WorkCollection(name: "Summer 2025")
        context.insert(shelf)
        PreservedWorkService.softDelete(shelf, in: context)
        try? context.save()
    }

    /// A finished, un-kept work whose copy waits in Recently Deleted's "Finished,
    /// not kept" section — the only demo work with an AO3 id, because that
    /// section holds AO3 works only (an import is always kept). The id is a
    /// placeholder; the demo blocks AO3 anyway.
    private static func seedHeldCopy(in context: ModelContext, existing: [SavedWork]) {
        let title = "Tea in the Jasmine Dragon"
        let summary = "Uncle Iroh brews ginseng tea on a rainy afternoon and listens to the troubles "
            + "of anyone who walks through the door."
        if let work = existing.first(where: { $0.title == title }), work.summary.isEmpty {
            work.summary = summary
            try? context.save()
        }
        guard !existing.contains(where: { $0.title == title }) else { return }
        let work = SavedWork(title: title, author: "uncle_iroh_fan", summary: summary)
        work.workFandoms = ["Avatar: The Last Airbender"]
        work.rating = "General Audiences"
        work.wordCount = 8_120
        work.chapters = "3/3"
        work.ao3WorkID = 999_000_001
        context.insert(work)
        writePlaceholder(for: work)
        work.isFinished = true
        work.freedAt = Date().addingTimeInterval(-9 * 86_400)
        try? context.save()
    }

    private static func writePlaceholder(for work: SavedWork) {
        let url = work.fileURL
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try? Data(repeating: 0, count: 2_048).write(to: url)
    }

    /// Sources on the first demo queue for the Queue-Sources shots. Each is stamped
    /// `.distantFuture`, so no count is ever due (and `clearSentinelIDs` removes them outside demo mode).
    private static func seedSources(for queue: ReadingQueue, in context: ModelContext) {
        var filters = AO3SearchFilters()
        filters.sort = .dateUpdated
        filters.sortDirection = AO3SearchFilters.Sort.dateUpdated.naturalDirection
        let search = SavedSearch(name: "Slow burn, complete", filters: filters)
        search.lastOpenedAt = Date().addingTimeInterval(-86_400 * 3)
        context.insert(search)
        ReadingQueueService.addSavedSearchSource(search, to: queue, in: context)
        let drafts = [
            QueueSourceDraft.author(username: "kestrel", pseud: "alt"),
            QueueSourceDraft.author(username: "marrowbone"),
            QueueSourceDraft.series(id: 9876, title: "Starfall Arc"),
            QueueSourceDraft.tag(name: "Found Family", category: "Freeform"),
            QueueSourceDraft.tag(name: "Time Loop", category: "Freeform")
        ].compactMap { $0 }
        for draft in drafts { ReadingQueueService.addSource(draft, to: queue, in: context) }
        let counts = [3, 20, 0, 7, 1, 0]
        for (link, count) in zip(queue.searchLinks.sorted { $0.effectiveDisplayName < $1.effectiveDisplayName }, counts) {
            link.lastCheckedAt = .distantFuture
            link.newResultCount = count
        }
    }

    private struct DemoQueue {
        let name: String
        let hue: Double
        let tags: [String]
        let works: [Int]
    }

    private struct Sample {
        let title: String
        let author: String
        var summary = ""
        let fandoms: [String]
        let rating: String
        var warnings: [String] = ["No Archive Warnings Apply"]
        var categories: [String] = ["Gen"]
        var relationships: [String] = []
        var characters: [String] = []
        var additionalTags: [String] = []
        var seriesTitle = ""
        var seriesPosition = 0
        let words: Int
        let chapters: String
        var progress: Double?
        var finished = false
        var favorite = false
        var kept = false
        var onDevice = true
        /// The chapter count last seen; lower than posted means "new chapters".
        var seenChapters: Int?
        var ao3WorkID: Int?
    }

    private static func applyWorkTags(from sample: Sample, to work: SavedWork) {
        guard !sample.relationships.isEmpty || !sample.characters.isEmpty || !sample.additionalTags.isEmpty else {
            return
        }
        work.workRelationships = sample.relationships
        work.workCharacters = sample.characters
        work.workFreeforms = sample.additionalTags
        work.workTags = sample.fandoms + sample.relationships + sample.characters + sample.additionalTags
        work.workTagsFetched = true
        WorkSearchIndex.reindex(work)
    }

    private static let samples: [Sample] = [
        Sample(title: "Sodium Lights", author: "nine_of_wands",
               summary: "The TARDIS lands in a city that never switches its streetlamps off.",
               fandoms: ["Doctor Who (2005)", "Doctor Who"], rating: "Teen And Up Audiences",
               relationships: ["Tenth Doctor & Donna Noble"],
               characters: ["Tenth Doctor", "Donna Noble"],
               additionalTags: ["Atmospheric", "Sodium Vapor", "Night Walks", "Friendship", "No Beta"],
               words: 62_004, chapters: "1/1", progress: 0.42, favorite: true),
        Sample(title: "Unanswered Is Not Unread", author: "poknn",
               summary: "A stack of letters sits beneath the floorboards in Republic City, tied with blue silk ribbon. "
                   + "Zuko never burned a single one.",
               fandoms: ["Avatar: The Last Airbender", "The Legend of Korra"], rating: "Teen And Up Audiences",
               categories: ["M/M"],
               relationships: ["Sokka/Zuko (Avatar)"],
               characters: ["Zuko (Avatar)", "Sokka (Avatar)", "Katara (Avatar)"],
               additionalTags: ["Epistolary", "Slow Burn", "Post-Canon", "Found Family", "Correspondence"],
               words: 8_970, chapters: "2/?", progress: 0.2, seenChapters: 1),
        Sample(title: "Burn my heart, heed my eyes", author: "Kuuakuu",
               summary: "The Sharingan does not forget what the heart wishes to put down. Sasuke returns to Konoha in "
                   + "the rain and finds the village has learned to breathe without him.",
               fandoms: ["NARUTO (Anime & Manga)"], rating: "Teen And Up Audiences",
               characters: ["Uchiha Sasuke", "Uzumaki Naruto", "Haruno Sakura"],
               additionalTags: ["Post-Canon", "Angst", "Homecoming", "Healing", "Rain"],
               words: 4_820, chapters: "1/?"),
        Sample(title: "Happy Birthday Diya!!", author: "runsonmatcha",
               summary: "Gift fic for Diya! Bakugou gets dragged to an underground fighting ring on his night off and "
                   + "runs into someone who doesn’t care about his temper. Rated E for a reason, mind the tags.",
               fandoms: ["僕のヒーローアカデミア | Boku no Hero Academia | My Hero Academia"],
               rating: "Explicit", warnings: ["Graphic Depictions Of Violence"], categories: ["F/M"],
               relationships: ["Bakugou Katsuki/Original Female Character(s)"],
               characters: ["Bakugou Katsuki", "Kirishima Eijirou", "Original Characters"],
               additionalTags: [
                   "Gift Fic", "Underground Fighting", "Enemies to Lovers", "Rough", "Established Bad Temper"
               ],
               words: 3_150, chapters: "1/1", progress: 0.0),
        Sample(title: "Ashfall", author: "TempusFugit",
               summary: "The 212th is pinned down in the burning ruins of the lower districts when the comms go dead. "
                   + "Cody counts the men he has left and tries not to look at Obi-Wan’s hands.",
               fandoms: ["Star Wars - All Media Types", "Star Wars: The Clone Wars (2008) - All Media Types"],
               rating: "Mature", categories: ["M/M"],
               relationships: ["CC-2224 | Cody/Obi-Wan Kenobi"],
               characters: ["CC-2224 | Cody", "Obi-Wan Kenobi", "Rex (Star Wars)"],
               additionalTags: ["War", "Hurt/Comfort", "Dust and Blood", "Canon Compliant", "Military Protocol"],
               seriesTitle: "The Siege Chronicles", seriesPosition: 2,
               words: 41_780, chapters: "9/?", progress: 0.63,
               kept: true, seenChapters: 7),
        Sample(title: "The Long Way Down", author: "velvetstatic",
               summary: "Night City doesn’t give second chances; it just gives you more rope to hang yourself with. "
                   + "When an extraction in Watson goes sideways, Valerie is left holding a shard with corporate "
                   + "telemetry that half the badges in Heywood would kill to bury. River warns her to drop it down "
                   + "the nearest incinerator chute. Instead, she rents a room above a noodle shop, counts her "
                   + "remaining rounds, and waits for the rain to stop.",
               fandoms: ["Cyberpunk 2077 (Video Game)"], rating: "Mature",
               relationships: ["River Ward/Female V"],
               characters: ["Female V (Cyberpunk)", "River Ward", "Johnny Silverhand", "Viktor Vektor"],
               additionalTags: ["Night City", "Detective Work", "Corporate Intrigue", "Slow Burn", "Noir"],
               words: 84_120, chapters: "7/18", progress: 0.35),
        Sample(title: "Lighthouse Hours", author: "keeper_of_lamps",
               summary: "John buys a keeper's cottage in Sussex with salt-stained windows and too many rooms. "
                   + "Sherlock arrives three weeks later with three violins, no luggage, and an unconvincing "
                   + "excuse about air quality.",
               fandoms: ["Sherlock (TV)"], rating: "General Audiences",
               relationships: ["Sherlock Holmes & John Watson"],
               characters: ["Sherlock Holmes", "John Watson", "Mrs. Hudson"],
               additionalTags: ["Retirement", "Beekeeping", "Sussex", "Domestic", "Comfort"],
               words: 12_400, chapters: "5/5", finished: true),
        Sample(title: "Paper Cranes", author: "origamist",
               summary: "Paper cranes left on an empty gym bench.",
               fandoms: ["Haikyuu!!"], rating: "General Audiences",
               relationships: ["Kageyama Tobio & Hinata Shouyou"],
               characters: ["Kageyama Tobio", "Hinata Shouyou"],
               additionalTags: ["Drabble", "Quiet Mornings", "Teamwork", "Paper Cranes"],
               words: 2_210, chapters: "1/1"),
        Sample(title: "Winter Garden", author: "frostbitten",
               summary: "The Enchanted Forest does not obey the seasons of Arendelle, but the snowdrops push through "
                   + "the permafrost anyway. Honeymaren teaches Elsa what grows when you stop freezing the ground "
                   + "beneath your feet.",
               fandoms: ["Frozen (Disney Movies)"], rating: "General Audiences", categories: ["F/F"],
               relationships: ["Elsa/Honeymaren (Disney)"],
               characters: ["Elsa (Disney)", "Honeymaren (Disney)", "Anna (Disney)"],
               additionalTags: ["Post-Frozen II", "Slow Burn", "Magical Realism", "Gardening"],
               words: 18_020, chapters: "4/6", progress: 0.71, favorite: true, seenChapters: 3),
        Sample(title: "What the River Keeps", author: "undertow",
               summary: "The Seine does not care whose blood it carries to the sea, nor does it ask what uniform a "
                   + "drowned man wore before the barricades fell. In the damp cellar beneath the Rue de l'Homme Armé, "
                   + "Jean Valjean tends to a boy whose breathing rattles like dry leaves in winter, while beyond the "
                   + "shuttered window the National Guard marches through streets still smelling of gunpowder and "
                   + "lime.\n\n"
                   + "Across the river, Inspector Javert sits in his office at the Prefecture with a report he cannot "
                   + "sign and a key to a cell he cannot lock. Some debts are paid in coin, others in silence, and the "
                   + "rest belong to the water. An exhaustive study of the days following June 1832, the men who "
                   + "survived the cobblestones, and the fragile peace built on things unsaid.",
               fandoms: ["Les Misérables - Victor Hugo"], rating: "Teen And Up Audiences",
               characters: ["Jean Valjean", "Javert", "Marius Pontmercy", "Cosette"],
               additionalTags: [
                   "Post-Barricades", "Canon Divergence", "Historical Accuracy", "Redemption",
                   "Whump", "Slow Healing", "Barricade Survival"
               ],
               words: 132_500, chapters: "30/30", finished: true, kept: true,
               ao3WorkID: 999_000_002),
        Sample(title: "Static on Channel Nine", author: "lowfreq",
               summary: "A dead frequency in northern Indiana starts broadcasting weather reports from twenty years "
                   + "ago. Dean wants to skip it, but Sam finds an obituary from next Thursday with their names on it.",
               fandoms: ["Supernatural"], rating: "Mature",
               relationships: ["Dean Winchester & Sam Winchester"],
               characters: ["Dean Winchester", "Sam Winchester", "Castiel"],
               additionalTags: ["Case Fic", "Motel Rooms", "Radio", "Time Travel", "Brothers", "Creepy"],
               words: 27_600, chapters: "3/?", onDevice: false),
        Sample(title: "Every Door in Hades", author: "zagreus_fan",
               summary: "Dying is easy; it's the walk through the Great Hall past his father's ledger that takes the "
                   + "wind out of Zagreus. Thanatos meets him at the riverbank with quiet fury and clean bandages.",
               fandoms: ["Hades (Video Game 2018)"], rating: "Teen And Up Audiences", categories: ["M/M"],
               relationships: ["Thanatos/Zagreus (Hades Video Game)"],
               characters: [
                   "Zagreus (Hades Video Game)", "Thanatos (Hades Video Game)",
                   "Hades (Hades Video Game)", "Megaera (Hades Video Game)"
               ],
               additionalTags: [
                   "Slow Burn", "Underworld Politics", "Canon Compliant", "Escape Attempts", "Blood and Darkness"
               ],
               seriesTitle: "Songs of the Underworld", seriesPosition: 1,
               words: 56_300, chapters: "12/20", progress: 0.55),
        Sample(title: "Night Market", author: "lanternlight",
               summary: "Between the steamed bun stalls and the fishmongers in Sendai, Megumi tracks a curse that "
                   + "smells like sweet incense and old burnt paper. Gojo shows up late with sour plum candy and "
                   + "no plan.",
               fandoms: ["呪術廻戦 | Jujutsu Kaisen (Manga)"], rating: "Teen And Up Audiences",
               relationships: ["Gojou Satoru & Fushiguro Megumi"],
               characters: ["Fushiguro Megumi", "Gojou Satoru", "Itadori Yuuji"],
               additionalTags: ["Curse Hunting", "Street Food", "Sendai", "Mentor and Student", "Humor and Angst"],
               words: 9_870, chapters: "2/3"),
        Sample(title: "Stars Over Tatooine", author: "binarysun",
               summary: "The moisture vaporators hum in the dusk while Luke cleans the carbon scoring off the "
                   + "skyhopper. Uncle Owen is quiet at dinner, and the twin suns sink like embers into the Dune Sea.",
               fandoms: ["Star Wars - All Media Types"], rating: "General Audiences",
               relationships: ["Luke Skywalker & Owen Lars"],
               characters: ["Luke Skywalker", "Owen Lars", "Beru Lars"],
               additionalTags: ["Pre-Canon", "Tatooine", "Binary Sunset", "Growing Up", "Farm Life", "Quiet"],
               seriesTitle: "The Siege Chronicles", seriesPosition: 1,
               words: 6_540, chapters: "1/1", onDevice: false)
    ]
}

extension DemoLibrary {
    /// Plausible reading history across the last 3-4 months so Reading Insights
    /// (Overview, Habits, Taste) and Reading History timeline have realistic data.
    static func seedReadingHistory(in context: ModelContext) {
        guard context.container.schema.entities.contains(where: { $0.name == "ReadingSession" }) else { return }
        let existingSessions = (try? context.fetch(FetchDescriptor<ReadingSession>())) ?? []
        guard existingSessions.isEmpty else { return }

        let works = (try? context.fetch(FetchDescriptor<SavedWork>())) ?? []
        guard !works.isEmpty else { return }
        let worksByTitle = Dictionary(works.map { ($0.title, $0) }, uniquingKeysWith: { first, _ in first })

        let calendar = Calendar.current
        let now = Date()

        for spec in historySpecs {
            guard let work = worksByTitle[spec.title] else { continue }
            guard let startedAt = sessionDate(for: spec, now: now, calendar: calendar) else { continue }
            let duration = Double(spec.duration * 60)
            let endedAt = startedAt.addingTimeInterval(duration)
            let session = ReadingSession(
                id: UUID(),
                workID: work.id,
                ao3WorkID: work.ao3WorkID,
                sourceURL: work.sourceURL,
                workTitle: work.title,
                startedAt: startedAt,
                endedAt: endedAt,
                durationSeconds: duration,
                lastSpineIndex: spec.spine,
                chapterTitle: spec.chapter,
                endingProgress: spec.progress,
                wordCount: work.wordCount,
                chapterCountAtVisit: work.postedChapterCount,
                didFinish: spec.finished,
                lastModifiedAt: endedAt
            )
            context.insert(session)
        }
        try? context.save()
    }

    private static func sessionDate(
        for spec: DemoSessionSpec,
        now: Date,
        calendar: Calendar
    ) -> Date? {
        if spec.monthOffset == 0 {
            guard let monthInterval = calendar.dateInterval(of: .month, for: now) else { return nil }
            let currentDay = calendar.component(.day, from: now)
            let slotDays: [Int] = {
                if currentDay <= 1 { return [1, 1, 1, 1] }
                if currentDay == 2 { return [1, 1, 2, 2] }
                if currentDay == 3 { return [1, 2, 3, 3] }
                if currentDay == 4 { return [1, 2, 3, 4] }
                return [
                    max(1, currentDay / 5),
                    max(2, (currentDay * 2) / 5),
                    max(3, (currentDay * 4) / 5),
                    currentDay
                ]
            }()
            let targetDay = slotDays[min(slotDays.count - 1, max(0, spec.day - 1))]
            guard let baseDate = calendar.date(byAdding: .day, value: targetDay - 1, to: monthInterval.start) else {
                return nil
            }
            if targetDay == currentDay {
                let offsetHours = Double(4 - spec.day) * 1.5 + 0.5
                return now.addingTimeInterval(-Double(spec.duration * 60) - offsetHours * 3600)
            } else {
                return calendar.date(bySettingHour: spec.hour, minute: spec.minute, second: 0, of: baseDate) ?? baseDate
            }
        } else {
            guard let targetMonth = calendar.date(byAdding: .month, value: spec.monthOffset, to: now),
                  let monthInterval = calendar.dateInterval(of: .month, for: targetMonth) else { return nil }
            let daysInMonth = calendar.range(of: .day, in: .month, for: targetMonth)?.count ?? 28
            let targetDay = min(daysInMonth, max(1, spec.day))
            guard let baseDate = calendar.date(byAdding: .day, value: targetDay - 1, to: monthInterval.start) else {
                return nil
            }
            return calendar.date(bySettingHour: spec.hour, minute: spec.minute, second: 0, of: baseDate) ?? baseDate
        }
    }

    private struct DemoSessionSpec {
        let title: String
        let monthOffset: Int
        let day: Int
        let hour: Int
        let minute: Int
        let duration: Int
        let progress: Double
        var spine: Int = 1
        var chapter: String = ""
        var finished: Bool = false
    }

    private static let historySpecs: [DemoSessionSpec] = [
        // Month -3 (3 months ago)
        DemoSessionSpec(
            title: "What the River Keeps", monthOffset: -3, day: 2, hour: 19, minute: 30, duration: 75,
            progress: 0.18, spine: 5, chapter: "Chapter 5: The Water Gate"
        ),
        DemoSessionSpec(
            title: "Winter Garden", monthOffset: -3, day: 5, hour: 21, minute: 15, duration: 30,
            progress: 0.30, spine: 2, chapter: "Chapter 2: Frost"
        ),
        DemoSessionSpec(
            title: "What the River Keeps", monthOffset: -3, day: 8, hour: 20, minute: 15, duration: 80,
            progress: 0.36, spine: 11, chapter: "Chapter 11: Rue Plumet"
        ),
        DemoSessionSpec(
            title: "Winter Garden", monthOffset: -3, day: 11, hour: 20, minute: 45, duration: 35,
            progress: 0.65, spine: 4, chapter: "Chapter 4: Thaw"
        ),
        DemoSessionSpec(
            title: "The Long Way Down", monthOffset: -3, day: 12, hour: 22, minute: 30, duration: 46,
            progress: 0.12, spine: 2, chapter: "Chapter 2: Neon Haze"
        ),
        DemoSessionSpec(
            title: "Winter Garden", monthOffset: -3, day: 15, hour: 22, minute: 0, duration: 40,
            progress: 1.0, spine: 6, chapter: "Chapter 6: Spring Bloom", finished: true
        ),
        DemoSessionSpec(
            title: "What the River Keeps", monthOffset: -3, day: 17, hour: 21, minute: 0, duration: 90,
            progress: 0.54, spine: 16, chapter: "Chapter 16: The Barricade"
        ),
        DemoSessionSpec(
            title: "Burn my heart, heed my eyes", monthOffset: -3, day: 19, hour: 18, minute: 45, duration: 19,
            progress: 1.0, finished: true
        ),
        DemoSessionSpec(
            title: "The Long Way Down", monthOffset: -3, day: 22, hour: 20, minute: 0, duration: 51,
            progress: 0.24, spine: 4, chapter: "Chapter 4: Chrome Dreams"
        ),
        DemoSessionSpec(
            title: "Stars Over Tatooine", monthOffset: -3, day: 26, hour: 21, minute: 30, duration: 25,
            progress: 1.0, finished: true
        ),

        // Month -2 (2 months ago)
        DemoSessionSpec(
            title: "What the River Keeps", monthOffset: -2, day: 3, hour: 20, minute: 0, duration: 70,
            progress: 0.72, spine: 22, chapter: "Chapter 22: In the Shadows"
        ),
        DemoSessionSpec(
            title: "Sodium Lights", monthOffset: -2, day: 6, hour: 22, minute: 0, duration: 45, progress: 0.15
        ),
        DemoSessionSpec(
            title: "Ashfall", monthOffset: -2, day: 8, hour: 19, minute: 0, duration: 40,
            progress: 0.22, spine: 2, chapter: "Chapter 2: Smoke"
        ),
        DemoSessionSpec(
            title: "Lighthouse Hours", monthOffset: -2, day: 10, hour: 18, minute: 15, duration: 31,
            progress: 0.45, spine: 2, chapter: "Chapter 2: The Fog"
        ),
        DemoSessionSpec(
            title: "What the River Keeps", monthOffset: -2, day: 13, hour: 21, minute: 30, duration: 75,
            progress: 0.88, spine: 26, chapter: "Chapter 26: Dawn"
        ),
        DemoSessionSpec(
            title: "Lighthouse Hours", monthOffset: -2, day: 15, hour: 19, minute: 45, duration: 38,
            progress: 1.0, spine: 5, chapter: "Chapter 5: Morning Light", finished: true
        ),
        DemoSessionSpec(
            title: "Sodium Lights", monthOffset: -2, day: 17, hour: 20, minute: 30, duration: 40, progress: 0.28
        ),
        DemoSessionSpec(
            title: "Ashfall", monthOffset: -2, day: 20, hour: 21, minute: 0, duration: 45,
            progress: 0.44, spine: 4, chapter: "Chapter 4: The Citadel"
        ),
        DemoSessionSpec(
            title: "Static on Channel Nine", monthOffset: -2, day: 22, hour: 22, minute: 15, duration: 35,
            progress: 0.35, spine: 1, chapter: "Chapter 1: White Noise"
        ),
        DemoSessionSpec(
            title: "What the River Keeps", monthOffset: -2, day: 24, hour: 19, minute: 0, duration: 60,
            progress: 1.0, spine: 30, chapter: "Chapter 30: What the River Keeps", finished: true
        ),
        DemoSessionSpec(
            title: "Static on Channel Nine", monthOffset: -2, day: 27, hour: 20, minute: 45, duration: 36,
            progress: 0.70, spine: 2, chapter: "Chapter 2: Frequency"
        ),

        // Month -1 (previous month)
        DemoSessionSpec(
            title: "Paper Cranes", monthOffset: -1, day: 2, hour: 17, minute: 30, duration: 11,
            progress: 1.0, finished: true
        ),
        DemoSessionSpec(
            title: "Every Door in Hades", monthOffset: -1, day: 4, hour: 21, minute: 0, duration: 43,
            progress: 0.18, spine: 4, chapter: "Chapter 4: Tartarus"
        ),
        DemoSessionSpec(
            title: "Winter Garden", monthOffset: -1, day: 7, hour: 18, minute: 30, duration: 25,
            progress: 0.35, spine: 2, chapter: "Chapter 2: Frost"
        ),
        DemoSessionSpec(
            title: "Every Door in Hades", monthOffset: -1, day: 9, hour: 20, minute: 0, duration: 46,
            progress: 0.38, spine: 8, chapter: "Chapter 8: Asphodel"
        ),
        DemoSessionSpec(
            title: "Sodium Lights", monthOffset: -1, day: 11, hour: 21, minute: 15, duration: 35, progress: 0.36
        ),
        DemoSessionSpec(
            title: "Ashfall", monthOffset: -1, day: 14, hour: 22, minute: 30, duration: 41,
            progress: 0.63, spine: 6, chapter: "Chapter 6: Ember"
        ),
        DemoSessionSpec(
            title: "Night Market", monthOffset: -1, day: 16, hour: 19, minute: 15, duration: 26,
            progress: 0.60, spine: 2, chapter: "Chapter 2: Lanterns"
        ),
        DemoSessionSpec(
            title: "Winter Garden", monthOffset: -1, day: 18, hour: 21, minute: 0, duration: 30,
            progress: 0.55, spine: 3, chapter: "Chapter 3: Sun on Snow"
        ),
        DemoSessionSpec(
            title: "The Long Way Down", monthOffset: -1, day: 21, hour: 20, minute: 30, duration: 48,
            progress: 0.35, spine: 7, chapter: "Chapter 7: Night City Skyline"
        ),
        DemoSessionSpec(
            title: "Every Door in Hades", monthOffset: -1, day: 23, hour: 22, minute: 0, duration: 41,
            progress: 0.55, spine: 12, chapter: "Chapter 12: Elysium"
        ),
        DemoSessionSpec(
            title: "Night Market", monthOffset: -1, day: 25, hour: 21, minute: 45, duration: 22,
            progress: 1.0, spine: 3, chapter: "Chapter 3: Midnight", finished: true
        ),
        DemoSessionSpec(
            title: "Happy Birthday Diya!!", monthOffset: -1, day: 28, hour: 16, minute: 30, duration: 14,
            progress: 1.0, finished: true
        ),

        // Month 0 (current month)
        DemoSessionSpec(
            title: "Winter Garden", monthOffset: 0, day: 1, hour: 19, minute: 0, duration: 25,
            progress: 0.71, spine: 4, chapter: "Chapter 4: Thaw"
        ),
        DemoSessionSpec(
            title: "Sodium Lights", monthOffset: 0, day: 2, hour: 20, minute: 30, duration: 30, progress: 0.42
        ),
        DemoSessionSpec(
            title: "Paper Cranes", monthOffset: 0, day: 3, hour: 14, minute: 15, duration: 10,
            progress: 1.0, finished: true
        ),
        DemoSessionSpec(
            title: "Unanswered Is Not Unread", monthOffset: 0, day: 4, hour: 21, minute: 45, duration: 14,
            progress: 0.20, spine: 1, chapter: "Chapter 1: Letters"
        )
    ]
}

/// One step Browse takes for a `shot:` route. Interpreted only inside `BrowseView`,
/// because `FandomRoute` is private there.
enum DebugBrowseStep: Equatable {
    /// Push a media category's fandom index (`AO3MediaCategory`).
    case media(name: String, fandomsURL: String)
    /// Push that fandom's works, the way a row tap does.
    case fandom(names: [String], title: String)
    /// Push a tag's works page.
    case tag(url: String, title: String)
}

/// `-KudosDebugRoute shot:<name>` (A82). `route` is an existing page route.
/// `sheets` and `pushes` open on top once that page is up. With nothing pending,
/// no screen reads these.
struct DebugShot {
    var route: String
    var sheets: [String] = []
    var pushes: [String] = []
    var manageRow: String?
    var browse: [DebugBrowseStep] = []
    var query: String? = nil
}

/// The A82 names, in that audit's order. One map; views only ask `takeSheet` / `takePush`.
enum DebugShots {
    private static let tvShows = DebugBrowseStep.media(
        name: "TV Shows", fandomsURL: "https://archiveofourown.org/media/TV%20Shows/fandoms"
    )
    private static let doctorWho = DebugBrowseStep.fandom(names: ["Doctor Who"], title: "Doctor Who")
    private static let starWars = DebugBrowseStep.tag(
        url: "https://archiveofourown.org/tags/Star%20Wars/works", title: "Star Wars"
    )
    private static let neon = "queue:Neon reread"
    private static let neonDetails = "queue-details:Neon reread"
    private static let sodium = "work:Sodium Lights"
    private static let river = "work:What the River Keeps"
    private static let readSodium = "read:Sodium Lights"
    private static let readRiver = "read:What the River Keeps"
    private static let winter = "acct:ao3collection:winter_exchange"
    private static let posted = "acct:workedit:1001"
    private static let starSearch = "tagsearch:Star Wars"

    static let ordered: [(name: String, shot: DebugShot)] = [
        ("libpicker", DebugShot(route: "library", sheets: ["libpicker"])),
        ("queuesettings", DebugShot(route: neonDetails)),
        ("newqueue", DebugShot(route: "queues", sheets: ["newqueue"])),
        ("editqueue", DebugShot(route: neon, sheets: ["editqueue"])),
        ("queuesources", DebugShot(route: neon, sheets: ["queuesources"])),
        ("addsource", DebugShot(route: neon, sheets: ["queuesources", "addsource"])),
        ("addworks", DebugShot(route: neon, sheets: ["addworks"])),
        // T-529 Sort New over the queue page (the demo has no New works, so it sorts them all).
        ("sortnew", DebugShot(route: neon, sheets: ["sortnew"])),
        ("queuetag", DebugShot(route: neonDetails, sheets: ["queuetag"])),
        ("queuetags", DebugShot(route: neonDetails, pushes: ["queuetags"])),
        ("queuetagedit", DebugShot(route: neonDetails, pushes: ["queuetags", "queuetagedit"])),
        ("bulktag", DebugShot(route: "library", sheets: ["bulktag"])),
        ("addtoqueue", DebugShot(route: sodium, sheets: ["addtoqueue"])),
        ("queuestorage", DebugShot(route: "acct:settings:readingQueues", pushes: ["queuestorage"])),
        ("collectiondetails", DebugShot(route: "collection:Comfort reads", sheets: ["collectiondetails"])),
        ("newcollection", DebugShot(route: "library", sheets: ["newcollection"])),
        ("collectionreorder", DebugShot(route: "collection:Comfort reads", sheets: ["collectionreorder"])),
        ("addtocollection", DebugShot(route: sodium, sheets: ["addtocollection"])),
        ("fandomlist", DebugShot(route: "browse", browse: [tvShows])),
        ("fandomworks", DebugShot(route: "browse", browse: [tvShows, doctorWho])),
        ("tagworks", DebugShot(route: "browse", browse: [starWars])),
        ("fandomfilter", DebugShot(route: "browse", sheets: ["fandomfilter"], browse: [tvShows])),
        ("savesearch", DebugShot(route: starSearch, sheets: ["savesearch"])),
        ("pagejump", DebugShot(route: starSearch, sheets: ["pagejump"])),
        ("languagepicker", DebugShot(route: starSearch, pushes: ["languagepicker"])),
        ("tagpicker", DebugShot(route: starSearch, sheets: ["tagpicker"])),
        ("downloaddate", DebugShot(route: sodium, sheets: ["downloaddate"])),
        ("seriespreserve", DebugShot(route: sodium, sheets: ["seriespreserve"])),
        ("bookmarkform", DebugShot(route: river, sheets: ["bookmarkform"])),
        ("readercontents", DebugShot(route: readSodium, sheets: ["readercontents"])),
        ("readerfind", DebugShot(route: readSodium, sheets: ["readerfind"], query: "lights")),
        ("readerdisplay", DebugShot(route: readSodium, sheets: ["readerdisplay"])),
        ("readernote", DebugShot(route: readSodium, sheets: ["readernote"])),
        ("pronunciations", DebugShot(route: "acct:settings:listening", pushes: ["pronunciations"])),
        ("pronunciationedit", DebugShot(
            route: "acct:settings:listening", sheets: ["pronunciationedit"], pushes: ["pronunciations"]
        )),
        ("customizetheme", DebugShot(route: "acct:settings:appearance", sheets: ["customizetheme"])),
        ("formattingtray", DebugShot(route: "compose:Sodium Lights", sheets: ["formattingtray"])),
        ("chapterpicker", DebugShot(route: "comments:Sodium Lights", sheets: ["chapterpicker"])),
        ("inboxfilter", DebugShot(route: "acct:inbox", sheets: ["inboxfilter"])),
        ("authorabout", DebugShot(route: "acct:dashboard", sheets: ["authorabout"])),
        // Two screens Android lacked until 3gu (A81 rows 63 and 85); not in A82's list.
        ("authorbookmarks", DebugShot(route: "acct:dashboard", sheets: ["authorbookmarks"])),
        ("readerspeech", DebugShot(route: readSodium, sheets: ["readerspeech"])),
        ("seriesdetail", DebugShot(route: "acct:series", pushes: ["seriesdetail"])),
        ("seriesedit", DebugShot(route: "acct:seriesedit")),
        ("seriesreorder", DebugShot(route: "acct:series", sheets: ["seriesreorder"])),
        ("seriesremove", DebugShot(route: "acct:seriesedit", pushes: ["seriesremove"])),
        ("authorworksfilter", DebugShot(route: "acct:works", sheets: ["authorworksfilter"])),
        ("colitems", DebugShot(route: "acct:collections", sheets: ["colitems"])),
        ("colsfilter", DebugShot(route: "acct:collections", sheets: ["colsfilter"])),
        ("chsettings", DebugShot(route: winter, manageRow: "Challenge Settings")),
        ("chsettingsedit", DebugShot(route: winter, pushes: ["chsettingsedit"], manageRow: "Challenge Settings")),
        ("chsignupdetail", DebugShot(route: winter, pushes: ["chsignupdetail"], manageRow: "Sign-Ups")),
        ("prompttags", DebugShot(route: winter, sheets: ["prompttags"], manageRow: "Your Sign-Up")),
        ("tagset", DebugShot(route: winter, pushes: ["tagset"], manageRow: "Challenge Settings")),
        ("tagseteditor", DebugShot(
            route: winter, pushes: ["tagset", "tagseteditor"], manageRow: "Challenge Settings"
        )),
        ("challenge", DebugShot(route: winter, manageRow: "Challenge Settings")),
        ("writingpreview", DebugShot(route: "acct:workedit:1002", sheets: ["writingpreview"])),
        ("writingrequests", DebugShot(route: "writing", pushes: ["writingrequests"])),
        ("orphansheet", DebugShot(route: posted, sheets: ["orphansheet"])),
        ("importwork", DebugShot(route: "writing", sheets: ["importwork"])),
        ("chapters", DebugShot(route: posted, pushes: ["chapters"])),
        ("chapterform", DebugShot(route: posted, pushes: ["chapterform"])),
        ("edittags", DebugShot(route: posted, pushes: ["edittags"])),
        ("tagseditor", DebugShot(route: posted, pushes: ["edittags", "tagseditor"])),
        ("texteditor", DebugShot(route: posted, pushes: ["texteditor"])),
        ("studiopostchapter", DebugShot(route: "writing", sheets: ["studiopostchapter"], pushes: ["newdocument"])),
        ("studiopostnew", DebugShot(route: "writing", sheets: ["studiopostnew"], pushes: ["newdocument"])),
        ("studioeditor", DebugShot(route: "writing", pushes: ["newdocument"])),
        ("recovery", DebugShot(route: posted, pushes: ["recovery"])),
        ("seriespicker", DebugShot(route: posted, pushes: ["seriespicker"])),
        ("collectionsgifts", DebugShot(route: posted, pushes: ["collectionsgifts"])),
        ("creatorspicker", DebugShot(route: posted, pushes: ["creatorspicker"])),
        ("parentpicker", DebugShot(route: posted, pushes: ["parentpicker"])),
        ("bulkedit", DebugShot(route: "acct:works", sheets: ["bulkedit"])),
        ("bulktagstate", DebugShot(route: "acct:works", sheets: ["bulkedit"], pushes: ["bulktagstate"])),
        ("bulknames", DebugShot(route: "acct:works", sheets: ["bulkedit"], pushes: ["bulknames"])),
        ("prefhelp", DebugShot(route: "acct:preferences", sheets: ["prefhelp"])),
        ("privacydata", DebugShot(route: "acct:settings:privacy")),
        ("availability", DebugShot(route: "acct:settings:preservation", sheets: ["availability"])),
        ("pairing", DebugShot(route: "acct:settings:syncFolder", sheets: ["pairing"])),
        ("revokedevice", DebugShot(route: "acct:settings:syncFolder", sheets: ["revokedevice"])),
        ("backupimport", DebugShot(route: "acct:settings:backup", sheets: ["backupimport"])),
        ("aboutkudos", DebugShot(route: "acct:settings:about")),
        ("libfilter", DebugShot(route: "library", sheets: ["libfilter"])),
        ("libselect", DebugShot(route: "section:readingNow", sheets: ["libselect"])),
        ("remoteselect", DebugShot(route: "tagsearch:Star Wars", sheets: ["remoteselect"])),
        ("expandrow", DebugShot(route: "query:Winter Garden")),
        ("searchfilters", DebugShot(route: "search", sheets: ["searchfilters"])),
        ("collectionaddworks", DebugShot(route: "collection:Comfort reads", sheets: ["collectionaddworks"])),
        ("libedit", DebugShot(route: "library", sheets: ["libedit"])),
        ("sortby", DebugShot(route: starSearch, pushes: ["sortby"])),
        ("readerend", DebugShot(route: readRiver, sheets: ["readerend"])),
        ("readercaughtup", DebugShot(route: readRiver, sheets: ["readercaughtup"])),
        ("readerchapterend", DebugShot(route: readRiver, sheets: ["readerchapterend"])),
        // Chapter 1 of this shot carries an AO3 end note the shared demo EPUB does not.
        ("readerchapterendnote", DebugShot(route: readRiver, sheets: ["readerchapterendnote"])),
        ("welcome", DebugShot(route: "welcome")),
        ("protectlibrary", DebugShot(route: "protectlibrary")),
        ("recentlydeleted", DebugShot(route: "recentlyDeleted", sheets: ["recentlydeleted"])),
    ]

    static var names: [String] { ordered.map(\.name) }
    static let byName: [String: DebugShot] = Dictionary(
        uniqueKeysWithValues: ordered.map { ($0.name, $0.shot) }
    )
}

/// Identity for a debug-only `navigationDestination(item:)`.
struct DebugPresented: Hashable, Identifiable {
    var id: String
}

/// Simulator-only: `-KudosDebugRoute <route>` opens a screen at launch for
/// design review. `library`, `browse`, `account`, `search`,
/// `section:<LibrarySectionKind>`, and on Home `home:<section>` or its stack `queues`,
/// `queue:<name>`, `queue-details:<name>`. `shot:<name>` is an A82 screen:
/// the same page route, plus the sheet or child page named in `DebugShots`.
@MainActor
enum DebugLaunchRoute {
    #if os(iOS)
    /// `-KudosDebugRotate "8 landscape 16 portrait"`: turns the window at those seconds after launch, so
    /// a shot can catch a screen after a change of size (the Simulator has no rotate command).
    @MainActor static func runRotations() async {
        let steps = (UserDefaults.standard.string(forKey: "KudosDebugRotate") ?? "").split(separator: " ")
        var elapsed = 0.0
        for index in stride(from: 0, to: steps.count - 1, by: 2) {
            guard let seconds = Double(steps[index]) else { return }
            try? await Task.sleep(for: .seconds(max(0, seconds - elapsed)))
            elapsed = seconds
            let mask: UIInterfaceOrientationMask = steps[index + 1] == "portrait" ? .portrait : .landscapeRight
            ReaderOrientationLock.activeScene?.requestGeometryUpdate(.iOS(interfaceOrientations: mask))
        }
    }
    #endif

    static var value: String? { UserDefaults.standard.string(forKey: "KudosDebugRoute") }
    static var opensLogin: Bool { value == "login" }
    /// `-KudosDebugOpenFilters YES`: the routed screen opens its filter panel.
    static var opensFilters: Bool { UserDefaults.standard.bool(forKey: "KudosDebugOpenFilters") }

    static var shotName: String? {
        guard let value, value.hasPrefix("shot:") else { return nil }
        let name = String(value.dropFirst("shot:".count))
        return name.isEmpty ? nil : name
    }

    static var shot: DebugShot? { shotName.flatMap { DebugShots.byName[$0] } }

    /// The page an existing helper should open. A shot uses its mapped route;
    /// every other launch is unchanged.
    static var pageRoute: String? { shot?.route ?? value }

    /// `insights-hidden`: Insights opens scrolled to Overview's Hidden section.
    static var opensInsightsHidden: Bool { pageRoute == "insights-hidden" }

    /// Scrolls Home to a named section for design-review screenshots.
    static var homeAnchor: String? {
        guard let pageRoute, pageRoute.hasPrefix("home:") else { return nil }
        return String(pageRoute.dropFirst("home:".count))
    }

    /// `-KudosDebugManageRow <label>`, or the row a shot names.
    static var manageRow: String? {
        if let row = shot?.manageRow { return row }
        return UserDefaults.standard.string(forKey: "KudosDebugManageRow")
    }

    /// True while this id is still pending. Does not consume it, so a parent
    /// can stay open while a child takes a different id.
    private static var taken: Set<String> = []

    static func wantsSheet(_ id: String) -> Bool {
        if id == "libpicker" && shot?.sheets.contains("libfilter") == true {
            return !taken.contains("s:libfilter")
        }
        if id == "bulktag" && shot?.sheets.contains("libselect") == true {
            return !taken.contains("s:libselect")
        }
        return shot?.sheets.contains(id) == true && !taken.contains("s:\(id)")
    }

    static func takeSheet(_ id: String) -> Bool {
        guard shot?.sheets.contains(id) == true, wantsSheet(id) else { return false }
        taken.insert("s:\(id)")
        return true
    }

    static func wantsPush(_ id: String) -> Bool {
        shot?.pushes.contains(id) == true && !taken.contains("p:\(id)")
    }

    static func takePush(_ id: String) -> Bool {
        guard wantsPush(id) else { return false }
        taken.insert("p:\(id)")
        return true
    }

    /// The first still-pending push among `ids`, consumed.
    static func takeFirstPush(_ ids: [String]) -> String? {
        guard let id = ids.first(where: wantsPush) else { return nil }
        taken.insert("p:\(id)")
        return id
    }

    static func takeBrowse() -> [DebugBrowseStep] {
        guard let steps = shot?.browse, !steps.isEmpty, taken.insert("browse").inserted else { return [] }
        return steps
    }

    /// Search filters, for the shots whose sheet or picker lives on that panel.
    static var opensSearchFilters: Bool { opensFilters || wantsSearchFilters }

    /// `query:<text>`: the text Search types and submits for a results screenshot.
    static var searchQuery: String? {
        guard let value = pageRoute, value.hasPrefix("query:") else { return nil }
        return String(value.dropFirst("query:".count))
    }

    static var wantsSearchFilters: Bool {
        wantsSheet("savesearch") || wantsSheet("tagpicker") || wantsPush("languagepicker") || wantsPush("sortby")
            || wantsSheet("searchfilters")
    }

    /// Active search term for `shot:readerfind`.
    /// The query `shot:readerfind` seeds. A constant so a test can pin the same
    /// string the route uses — reading `findInWorkQuery` itself returns nil in a
    /// test host, which has no launch route.
    static let defaultFindQuery = "lights"

    static var findInWorkQuery: String? {
        if let query = shot?.query { return query }
        if shotName == "readerfind" { return defaultFindQuery }
        return nil
    }

    /// A recovery copy for the notes field of work 1001, only for `shot:recovery`.
    /// The chapter text editor (`shot:texteditor`) finds nothing. Both account keys:
    /// the editor uses `auth.username ?? ""`.
    static func prepareShot() {
        guard shotName == "recovery" else { return }
        var store = WritingTextRecovery()
        let text = "Demo recovery copy for the notes field."
        for account in ["AO3_Reader", ""] {
            // The posted fixture form (`ao3_work_edit.html`) is work 424242, whatever the route names.
            let key = store.fileURL(account: account, target: "work:424242", field: "notes")
            let url = key.deletingPathExtension()
                .appendingPathExtension("shot-recovery")
                .appendingPathExtension("json")
            if (try? store.load(from: url))?.text == text { continue }
            try? store.save(text: text, original: "form", to: url)
        }
    }

    /// A paired "Demo reading tablet" trusted far enough ago that Revoke shows.
    /// When the keychain will not take the key, the sheet still has a device to name.
    static func revokedDevice() -> TrustedDevice {
        let key = String(repeating: "ab", count: 32)
        let past = Date().addingTimeInterval(-(TombstoneTrustStore.undoTrustWindow + 3_600))
        // Only the demo's own trust store gets the made-up key (A83); elsewhere the sheet still
        // has a device to name.
        if DemoNetworkBlock.isActive {
            let clock = TombstoneSigning.now
            TombstoneSigning.now = { past }
            _ = TombstoneTrustStore.add(key, label: "Demo reading tablet")
            TombstoneSigning.now = clock
        }
        if let stored = TombstoneTrustStore.trustedDevices().first(where: { $0.label == "Demo reading tablet" }) {
            return stored
        }
        return TrustedDevice(publicKeyHex: key, label: "Demo reading tablet", trustedAt: past)
    }

    static func applyTab(_ router: AppRouter) {
        guard let value = pageRoute else { return }
        if value == "queues" || value.hasPrefix("home:") || homePrefixRoutes.contains(where: value.hasPrefix) {
            router.selection = .home
        } else if libraryRoutes.contains(where: value.hasPrefix) {
            router.selection = .library
        } else if value.hasPrefix("acct:") {
            let target = String(value.dropFirst("acct:".count))
            if target.hasPrefix("settings:") {
                router.showAccount()
            } else if target.hasPrefix("ao3collection:") || target.hasPrefix("workedit:") {
                router.revealWritingTabForSession()
                router.selection = .writing
            } else if let route = legacyAccountRoute(target) {
                if case .writing = route.destination {
                    router.revealWritingTabForSession()
                }
                router.openLegacyAccountRoute(route)
            } else {
                router.showAccount()
            }
        } else if value.hasPrefix("section:"),
           let kind = LibrarySectionKind(rawValue: String(value.dropFirst("section:".count))) {
            router.showLibrarySection(kind)
        } else if value.hasPrefix("query:") {
            // `query:<text>` — Search runs that text as an AO3 works search (boards 11, 18).
            router.selection = .search
        } else if value.hasPrefix("tagsearch:") {
            // `tagsearch:<fandom>` — Search's results for a fandom tag.
            router.searchAO3(.fandom, String(value.dropFirst("tagsearch:".count)))
        } else if let tab = AppTab(rawValue: value) {
            if tab == .writing {
                router.revealWritingTabForSession()
            }
            router.selection = tab
        }
    }

    /// Home's stack, once its queries have loaded.
    static func homeDestination(queues: [ReadingQueue]) -> AllReadingQueuesDestination? {
        guard let value = pageRoute else { return nil }
        if value == "queues" { return AllReadingQueuesDestination(initialQueueID: nil) }
        if let prefix = ["queue:", "queue-details:"].first(where: value.hasPrefix) {
            let name = String(value.dropFirst(prefix.count))
            return queues.first { $0.displayName == name }.map { AllReadingQueuesDestination(initialQueueID: $0.id) }
        }
        return nil
    }

    /// `queue-details:<name>` opens the queue page, then its Details.
    static var opensQueueDetails: Bool { pageRoute?.hasPrefix("queue-details:") == true }

    private static let libraryRoutes = ["collections", "collection:", "recentlyDeleted", "insights"]
    /// Resolved against Home's works, so they need Home selected; the app
    /// otherwise restores whichever tab the last launch left.
    private static let workRoutes = ["work:", "mycopy:", "read:", "comments:", "compose:", "thread:"]
    /// Queue routes resolve against Home's queues for the same reason.
    // author: opens on Home too, so a shot never lands on whichever tab the last launch left selected.
    private static let homePrefixRoutes = workRoutes + ["queue:", "queue-details:", "author:"]

    /// `acct:<screen>` on the Account tab (pair with `-KudosFixtureDir` and
    /// `-KudosDemoSignedIn YES`): dashboard, drafts, works, series, inbox,
    /// preferences, more, collections, later, bookmarks, history, subscriptions.
    /// Appends by concrete type — navigation matches destinations by type, so
    /// an `AnyHashable` would find none.
    static func applyAccount(to path: inout NavigationPath) {
        // `acct:settings:<page>` — a Settings page by its `SettingsRoute` case name (backup,
        // syncFolder, about, …), for side-by-side screenshots with Android.
        if let value = pageRoute, value.hasPrefix("acct:settings:") {
            let name = String(value.dropFirst("acct:settings:".count))
            path.append(AccountView.Route.settings)
            if let page = SettingsRoute.allCases.first(where: { "\($0)" == name }) {
                path.append(page)
            }
            return
        }
    }

    /// Old Account debug routes keep working after their content moved tabs.
    static func applyWriting(to path: inout NavigationPath) {
        guard let value = pageRoute else { return }
        if value.hasPrefix("acct:ao3collection:") {
            let slug = String(value.dropFirst("acct:ao3collection:".count))
            let title = slug == "winter_exchange" ? "Winter Exchange 2026" : slug
            path.append(AO3CollectionDestination(slug: slug, title: title))
        }
    }

    /// `acct:workedit:<id>` opens Work Edit for that AO3 work (the fixture
    /// harness serves `/works/<id>/edit`).
    static var accountEditWorkID: Int? {
        guard let value = pageRoute, value.hasPrefix("acct:workedit:") else { return nil }
        return Int(value.dropFirst("acct:workedit:".count))
    }

    private static func legacyAccountRoute(_ target: String) -> LegacyAccountRoute? {
        switch target {
        case "dashboard": .dashboard
        case "drafts": .drafts
        case "works": .works
        case "series", "seriesedit": .series
        case "inbox": .inbox
        case "preferences": .preferences
        case "more": .moreOnAO3
        case "settings": .settings
        case "collections": .collections
        case "later": .markedForLater
        case "bookmarks": .bookmarks
        case "history": .history
        case "subscriptions": .subscriptions
        default: nil
        }
    }

    /// Library's stack: `collections`, `collection:<name>`, `recentlyDeleted`, `insights`,
    /// `insights-hidden`.
    static func applyLibrary(to path: inout NavigationPath, collections: [WorkCollection]) {
        guard let value = pageRoute else { return }
        switch value {
        case "collections": path.append(AllCollectionsDestination())
        case "recentlyDeleted": path.append(RecentlyDeletedDestination())
        // `insights-hidden` opens Insights scrolled to the Hidden section.
        case "insights", "insights-hidden": path.append(ReadingInsightsDestination())
        default:
            if value.hasPrefix("collection:"),
               let collection = collections.first(where: { $0.name == String(value.dropFirst("collection:".count)) }) {
                path.append(collection)
            }
        }
    }

    /// `work:<title>` opens that work's detail page on Home's stack.
    static var opensReader: Bool { pageRoute?.hasPrefix("read:") == true }

    /// `homesection:<HomeSectionKind raw value>` pushes that Home section list.
    static func homeSection() -> HomeSectionKind? {
        guard let value = pageRoute, value.hasPrefix("homesection:") else { return nil }
        return HomeSectionKind(rawValue: String(value.dropFirst("homesection:".count)))
    }

    /// With `-KudosFixtureDir`, demo works get the fixture EPUB in place of the
    /// zero-filled placeholder, so the reader has a real book to open.
    static func installFixtureEPUBs(in works: [SavedWork]) {
        guard let directory = DemoNetworkBlock.fixtureDirectory else { return }
        // A well-formed XHTML book; `sample.epub` is bare XML and renders unstyled.
        let source = directory.appendingPathComponent("demo_work.epub")
        guard let epub = try? Data(contentsOf: source) else { return }
        for work in works {
            let url = work.fileURL
            let payload = chapterEndNoteEPUB(for: work) ?? chapteredEPUB(for: work) ?? epub
            // Demo works only ever hold a placeholder or this book.
            guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  size != payload.count else { continue }
            try? payload.write(to: url)
        }
    }

    /// Words per generated chapter, cycled. Uneven on purpose: the chapter bars draw them.
    static let demoChapterWords = [400, 1_100, 200, 700, 600, 900, 300, 1_300, 500]

    /// A demo work with more posted chapters than `demo_work.epub`'s two gets one generated
    /// chapter per posted chapter. With the shared two-chapter book the measured count never
    /// matched, so every bar fell back to one height. One- and two-chapter works keep the book.
    static func chapteredEPUB(for work: SavedWork) -> Data? {
        let posted = SavedWork.postedChapterCount(from: work.chapters)
        guard posted > 2 else { return nil }
        let words = (0 ..< posted).map { demoChapterWords[$0 % demoChapterWords.count] }
        return try? chapteredEPUB(wordCounts: words)
    }

    /// Generated text only, in the same EPUB 2 shape as `chapterEndNoteEPUB()`.
    static func chapteredEPUB(wordCounts: [Int]) throws -> Data {
        let filler = "The lanterns glowed along the path while two friends walked slowly toward the old greenhouse"
            .split(separator: " ")
        guard !wordCounts.isEmpty else { throw MiniZipError.malformedArchive }
        let numbers = Array(1 ... wordCounts.count)
        func manifestItem(_ number: Int) -> String {
            "<item id=\"c\(number)\" href=\"ch\(number).xhtml\" media-type=\"application/xhtml+xml\"/>"
        }
        func navPoint(_ number: Int) -> String {
            "<navPoint id=\"n\(number)\" playOrder=\"\(number)\"><navLabel><text>Chapter \(number)</text></navLabel>"
                + "<content src=\"ch\(number).xhtml\"/></navPoint>"
        }
        func chapter(_ number: Int, words: Int) -> Data {
            let paragraphs = stride(from: 0, to: words, by: 60).map { start in
                let text = (start ..< min(words, start + 60)).map { filler[$0 % filler.count] }
                return "<p>" + text.joined(separator: " ") + ".</p>"
            }
            return Data("""
            <?xml version="1.0" encoding="utf-8"?>
            <html xmlns="http://www.w3.org/1999/xhtml" xml:lang="en">
            <head><title>Chapter \(number)</title></head>
            <body>
              <h2>Chapter \(number)</h2>
              \(paragraphs.joined(separator: "\n  "))
            </body>
            </html>
            """.utf8)
        }
        let container = """
        <?xml version="1.0"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles>
            <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
          </rootfiles>
        </container>
        """
        let opf = """
        <?xml version="1.0" encoding="utf-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="id">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:identifier id="id">demo-chapters-\(wordCounts.count)</dc:identifier>
            <dc:title>Demo</dc:title>
            <dc:language>en</dc:language>
          </metadata>
          <manifest>
            <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
            \(numbers.map { manifestItem($0) }.joined(separator: "\n    "))
          </manifest>
          <spine toc="ncx">
            \(numbers.map { "<itemref idref=\"c\($0)\"/>" }.joined(separator: "\n    "))
          </spine>
        </package>
        """
        let ncx = """
        <?xml version="1.0" encoding="utf-8"?>
        <ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
          <navMap>
            \(numbers.map { navPoint($0) }.joined(separator: "\n    "))
          </navMap>
        </ncx>
        """
        var entries: [(name: String, data: Data)] = [
            ("mimetype", Data("application/epub+zip".utf8)),
            ("META-INF/container.xml", Data(container.utf8)),
            ("OEBPS/content.opf", Data(opf.utf8)),
            ("OEBPS/toc.ncx", Data(ncx.utf8)),
        ]
        for (number, words) in zip(numbers, wordCounts) {
            entries.append((name: "OEBPS/ch\(number).xhtml", data: chapter(number, words: words)))
        }
        return try MiniZip.archiveData(entries)
    }

    /// `shot:readerchapterendnote` opens River on a chapter whose closing note the card
    /// repeats. The shared `demo_work.epub` has no end note, so the page-end screenshot
    /// would have nothing to hide. Other shots keep `demo_work.epub`.
    private static func chapterEndNoteEPUB(for work: SavedWork) -> Data? {
        guard shotName == "readerchapterendnote", work.title == "What the River Keeps" else { return nil }
        return try? chapterEndNoteEPUB()
    }

    private static func chapterEndNoteEPUB() throws -> Data {
        let container = """
        <?xml version="1.0"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles>
            <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
          </rootfiles>
        </container>
        """
        let opf = """
        <?xml version="1.0" encoding="utf-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="id">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:identifier id="id">chapter-end-note-shot</dc:identifier>
            <dc:title>What the River Keeps</dc:title>
            <dc:language>en</dc:language>
          </metadata>
          <manifest>
            <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
            <item id="c1" href="ch1.xhtml" media-type="application/xhtml+xml"/>
            <item id="c2" href="ch2.xhtml" media-type="application/xhtml+xml"/>
          </manifest>
          <spine toc="ncx">
            <itemref idref="c1"/>
            <itemref idref="c2"/>
          </spine>
        </package>
        """
        let ncx = """
        <?xml version="1.0" encoding="utf-8"?>
        <ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
          <navMap>
            <navPoint id="n1" playOrder="1">
              <navLabel><text>Chapter 1: Low Water</text></navLabel>
              <content src="ch1.xhtml"/>
            </navPoint>
            <navPoint id="n2" playOrder="2">
              <navLabel><text>Chapter 2: The Tide Table</text></navLabel>
              <content src="ch2.xhtml"/>
            </navPoint>
          </navMap>
        </ncx>
        """
        let chapter1 = """
        <?xml version="1.0" encoding="utf-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml" xml:lang="en">
        <head><title>Chapter 1: Low Water</title></head>
        <body>
          <div class="meta group">
            <h2 class="heading">Chapter 1: Low Water</h2>
            <p>Opening note: the tide times are real.</p>
          </div>
          <p>She drew the first line of the flats as a single stroke, left to right, without lifting the pen.</p>
          <div class="meta" id="endnotes1">
            <p>Chapter End Notes</p>
            <blockquote class="userstuff"><p>The lighthouse in chapter two is invented.</p></blockquote>
          </div>
        </body>
        </html>
        """
        let chapter2 = """
        <?xml version="1.0" encoding="utf-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml" xml:lang="en">
        <head><title>Chapter 2: The Tide Table</title></head>
        <body>
          <h2>Chapter 2: The Tide Table</h2>
          <p>At dawn the bell buoy was still ringing on the ebb.</p>
        </body>
        </html>
        """
        return try MiniZip.archiveData([
            ("mimetype", Data("application/epub+zip".utf8)),
            ("META-INF/container.xml", Data(container.utf8)),
            ("OEBPS/content.opf", Data(opf.utf8)),
            ("OEBPS/toc.ncx", Data(ncx.utf8)),
            ("OEBPS/ch1.xhtml", Data(chapter1.utf8)),
            ("OEBPS/ch2.xhtml", Data(chapter2.utf8)),
        ])
    }

    /// `comments:<title>` opens that work's page, then its Comments (fixture-served),
    /// for side-by-side screenshots with Android's `comments/<ao3 id>`; `compose:<title>` opens
    /// the comment composer over them; `thread:<title>` pushes the first conversation's
    /// Thread screen. A demo import has no AO3 id; it borrows Android's demo id
    /// for the same work (the fixture page is the same).
    static func commentsRoute(for work: SavedWork) -> AO3CommentsRoute? {
        guard let value = pageRoute,
              ["comments:", "compose:", "thread:"].contains(where: value.hasPrefix) else { return nil }
        var route = AO3CommentsRoute(workID: work.ao3WorkID ?? 999_000_005, context: AO3CommentsWorkContext(
            title: work.title, authors: [work.author], fandoms: work.workFandoms,
            rating: work.rating, chapters: work.chapters
        ))
        route.composes = value.hasPrefix("compose:")
        return route
    }

    /// Opens the same subtree as the comments list's "Continue thread" action,
    /// after the fixture has loaded, with the real parent view owning its actions.
    static func threadRootID(in model: CommentsModel) -> Int? {
        guard value?.hasPrefix("thread:") == true else { return nil }
        for row in model.conversationRows {
            if case let .continueThread(rootID, _) = row.item { return rootID }
        }
        return model.displayThreads.first(where: { !$0.replies.isEmpty })?.id
            ?? model.displayThreads.first?.id
    }

    /// `author:<username>` opens another reader's AO3 profile (fixture-served) on Home's stack.
    static var authorRoute: AO3AuthorRoute? {
        guard let value = pageRoute, value.hasPrefix("author:") else { return nil }
        return AO3AuthorRoute(username: String(value.dropFirst("author:".count)))
    }

    static func homeWork(in works: [SavedWork]) -> SavedWork? {
        // `mycopy:<title>` opens the same page with its My copy sheet up;
        // `read:<title>` opens the reader instead (see `opensReader`).
        guard let value = pageRoute, let prefix = workRoutes.first(where: value.hasPrefix) else { return nil }
        let title = String(value.dropFirst(prefix.count))
        return works.first { $0.title == title }
    }
}

/// A fresh, unrestored auth service keeps the native form signed out even when
/// the surrounding demo uses `-KudosDemoSignedIn YES`. No stored session is erased.
struct DebugLoginView: View {
    @State private var auth = AO3AuthService()

    var body: some View {
        AO3LoginView().environment(auth)
    }
}

/// `-KudosDebugRoute comments`: real comment rows over sample data, for
/// checking the byline against the avatar without contacting AO3.
struct CommentsDemoView: View {
    @State private var swipeTracker = CommentSwipeTracker()
    private func comment(_ id: Int, _ author: String, chapter: String? = nil, _ body: String) -> AO3Comment {
        var comment = AO3Comment(id: id, author: author, isGuest: false)
        comment.userPath = "/users/\(author)"
        comment.postedText = "Wed 08 Jul 2026 02:38PM UTC"
        comment.chapterLabel = chapter
        comment.bodyText = body
        comment.canReply = true
        return comment
    }

    var body: some View {
        List {
            row(.post(comment: comment(1, "nine_of_wands", chapter: "Chapter 3", "Root with replies."),
                      parentAuthor: nil, depth: 0),
                depth: 0, starts: true, next: 1, collapse: CommentCollapseState(isCollapsed: false, replyCount: 2))
            row(.post(comment: comment(2, "frostbitten", "A reply."), parentAuthor: "nine_of_wands", depth: 1),
                depth: 1, starts: false, next: 2, ancestors: [1])
            row(.post(comment: comment(3, "undertow", "A reply to the reply."), parentAuthor: "frostbitten",
                      depth: 2), depth: 2, starts: false, next: 0, ancestors: [1, 2])
            row(.post(comment: comment(4, "lanternlight", chapter: "Chapter 1", "Root without replies."),
                      parentAuthor: nil, depth: 0), depth: 0, starts: true, next: nil)
        }
        .cardList()
        .coordinateSpace(.named(CommentThreadGeometry.listSpace))
        .environment(swipeTracker)
        .background(.background)
    }

    private func row(
        _ item: CommentConversationItem, depth: Int, starts: Bool, next: Int?,
        collapse: CommentCollapseState? = nil, ancestors: [Int] = []
    ) -> some View {
        CommentConversationRow(
            item: item, workAuthors: ["nine_of_wands"], showChapterBadge: true,
            startsConversation: starts, depth: depth, isLastSibling: true,
            ancestorLines: Array(repeating: false, count: depth), nextDepth: next, collapse: collapse,
            ancestorIDs: ancestors
        )
        .commentSwipeActions(comment: item.actionableComment)
    }
}
/// With the demo library on, every request to AO3 fails at once, on every
/// session — the design-review simulator must never touch the real site, even
/// when a screen it opens would normally fetch (owner rule: never contact
/// archiveofourown.org). Off, this is inert.
///
/// `nonisolated` (T-659): URLSession calls a protocol class on its own threads, never the main
/// actor, so the default main-actor isolation was wrong. It holds no mutable state; it reads
/// UserDefaults and fixture files, both safe off the main thread.
nonisolated final class DemoNetworkBlock: URLProtocol {
    static var isActive: Bool { UserDefaults.standard.bool(forKey: "KudosDemoLibrary") }

    /// For a session built from its own configuration (the AO3 client, auth).
    static func install(into configuration: URLSessionConfiguration) {
        guard isActive else { return }
        configuration.protocolClasses = [DemoNetworkBlock.self] + (configuration.protocolClasses ?? [])
    }

    /// For `URLSession.shared` (AsyncImage avatars and covers).
    static func installGlobally() {
        guard isActive else { return }
        URLProtocol.registerClass(DemoNetworkBlock.self)
    }

    override static func canInit(with request: URLRequest) -> Bool {
        guard isActive, let host = request.url?.host?.lowercased() else { return false }
        return host == "archiveofourown.org" || host.hasSuffix(".archiveofourown.org")
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    /// `-KudosFixtureDir <path>` (simulator only reads the host path): answer
    /// AO3 from the test fixtures instead of failing, so AO3 screens can be
    /// reviewed without the network. Local stub — AO3 is never contacted.
    static var fixtureDirectory: URL? {
        UserDefaults.standard.string(forKey: "KudosFixtureDir").map { URL(fileURLWithPath: $0) }
    }

    /// `-KudosDemoSignedIn YES` with the demo library: a local demo session.
    static var demoSignedIn: Bool { isActive && UserDefaults.standard.bool(forKey: "KudosDemoSignedIn") }

    /// Path pattern → fixture file, first match wins.
    private static let routes: [(pattern: String, fixture: String)] = [
        ("^/works/new", "ao3_work_new_draft"),
        // Writing's own pages (the same ones Android's demo answers with). Without them "Add
        // chapter", "Chapters" and a series's page each ended at "Couldn't load", and none of
        // the three screens could be looked at.
        ("^/works/\\d+/chapters/new", "ao3_demo_chapter_995006_new"),
        ("^/works/\\d+/chapters/\\d+/edit", "ao3_demo_chapter_995006_posted"),
        ("^/works/\\d+/navigate", "ao3_chapter_navigate"),
        // One work whose form is a draft's: every work opened the posted work's form, so the
        // draft's own sections (Post, Preview, Delete draft) could not be looked at.
        ("^/works/1002/edit", "ao3_demo_work_draft_edit"),
        ("^/works/\\d+/edit", "ao3_demo_work_edit"),
        ("comments", "ao3_comments_page"),
        ("^/works/\\d+", "ao3_work_bookmarked_subscribed"),
        ("edit_multiple", "ao3_edit_multiple"),
        // Collections and challenges (task 5). Most specific first.
        ("^/series/\\d+/edit", "ao3_series_edit"),
        // A series's works in order, for Reorder and Remove works (Android's demo serves the same page).
        ("^/series/\\d+/manage", "ao3_demo_series_manage"),
        ("^/series/\\d+/?$", "ao3_demo_dawn_series"),
        ("^/collections/[^/]+/signups/\\d+", "ao3_challenge_signup"),
        // "Your Sign-Up" with none yet asks for the blank form; it got the list, and said
        // "Couldn't load sign-up".
        ("^/collections/[^/]+/signups/new", "ao3_challenge_signup"),
        ("^/collections/[^/]+/signups", "ao3_challenge_signups"),
        ("^/collections/[^/]+/assignments", "ao3_challenge_assignments"),
        ("^/collections/[^/]+/(gift_exchange|prompt_meme)", "ao3_challenge_settings"),
        ("^/collections/[^/]+/items", "ao3_collection_items"),
        ("^/collections/[^/]+/participants", "ao3_collection_participants"),
        // The profile page carries the same Tag Set list as the show page.
        ("^/collections/[^/]+/profile", "ao3_collection_show"),
        ("^/collections/[^/]+/edit", "ao3_collection_edit"),
        ("^/collections/[^/]+/requests", "ao3_challenge_requests"),
        ("^/collections/[^/]+/works", "ao3_tag_works"),
        ("^/collections/[^/]+/?$", "ao3_collection_show"),
        ("^/users/[^/]+/collections", "ao3_collections_index"),
        // "Your items" (the reader's own works in collections) said "Couldn't load collection
        // items": the demo had no page for it. The same page Android's demo answers with.
        ("^/users/[^/]+/collection_items", "ao3_demo_user_collection_items"),
        // T-575 writing requests, gifts, related works, and orphan confirmation forms.
        ("^/users/[^/]+/creatorships", "ao3_demo_creatorships"),
        ("^/users/[^/]+/gifts", "ao3_demo_gifts_accepted"),
        ("^/users/[^/]+/related_works", "ao3_demo_related_works"),
        ("^/related_works/303/?$", "ao3_demo_related_work_remove"),
        ("^/related_works/\\d+", "ao3_demo_related_work_approve"),
        ("^/orphans/new", "ao3_demo_orphan_work"),
        ("^/tag_sets/\\d+", "ao3_tag_set"),
        ("^/media/[^/]+/fandoms", "ao3_media_fandoms"),
        ("^/media/?$", "ao3_media"),
        // A works index has the same blurb markup wherever it is listed.
        ("^/tags/[^/]+/works", "ao3_tag_works"),
        ("^/works/search", "ao3_tag_works"),
        ("^/users/[^/]+/(pseuds/[^/]+/)?works", "ao3_author_works"),
        // The demo account's own series, by the demo account: with another creator's page the
        // reader was never one of a series's creators, and "Edit series" and "Reorder" were
        // never offered.
        ("^/users/AO3_Reader/(pseuds/[^/]+/)?series", "ao3_demo_author_series"),
        ("^/users/[^/]+/(pseuds/[^/]+/)?series", "ao3_author_series"),
        ("^/users/[^/]+/(pseuds/[^/]+/)?bookmarks", "ao3_author_bookmarks"),
        ("^/users/[^/]+/readings", "ao3_readings"),
        ("^/users/[^/]+/subscriptions", "ao3_subscriptions"),
        ("^/users/[^/]+/inbox", "ao3_inbox_manage"),
        ("^/users/[^/]+/preferences", "ao3_preferences"),
        ("^/users/[^/]+/stats", "ao3_user_stats"),
        ("^/users/[^/]+/profile", "ao3_author_profile"),
        ("^/users/[^/]+/pseuds/[^/]+/?$", "ao3_author_pseud_dashboard"),
        ("^/users/[^/]+/?$", "ao3_author_dashboard_demo"),
        ("^/help/preferences_privacy", "ao3_help_preferences_privacy"),
        ("^/?$", "ao3_logged_in")
    ]

    static func fixture(for url: URL) -> String? {
        let query = url.query ?? ""
        // A work's comments are its own page with `show_comments=true`, so the path alone gave the
        // work page and the real Comments screen could never be opened in the demo: it said
        // "Couldn't Load Comments".
        if query.contains("show_comments=true") { return "ao3_comments_page" }
        let path = url.path
        if path == "/works/new", query.contains("import=true") {
            return "ao3_demo_work_import_form"
        }
        if path.range(of: "^/users/[^/]+/gifts/?$", options: .regularExpression) != nil,
           query.contains("refused=true") {
            return "ao3_demo_gifts_refused"
        }
        if path == "/orphans/new", query.contains("series_id=") {
            return "ao3_demo_orphan_series"
        }
        // Subscriptions › Following's Series and Authors pills: one path, the kind in `type`.
        if path.range(of: "^/users/[^/]+/subscriptions", options: .regularExpression) != nil {
            if query.contains("type=series") { return "ao3_subscriptions_series" }
            if query.contains("type=users") { return "ao3_subscriptions_users" }
        }
        return routes.first { path.range(of: $0.pattern, options: .regularExpression) != nil }?.fixture
    }

    /// Adapts demo fixture HTML when a parser requires hidden IDs in the page to
    /// match the requested URL (orphan forms for one work, several works, or a series).
    static func responseHTML(for url: URL, from fixtureHTML: String) -> String {
        guard url.path == "/orphans/new",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              !items.isEmpty
        else { return fixtureHTML }
        if let seriesID = items.first(where: { $0.name == "series_id" })?.value.flatMap({ Int($0) }) {
            return adaptDemoOrphanSeriesHTML(fixtureHTML, seriesID: seriesID)
        }
        let multiIDs = items
            .filter { $0.name == "work_ids[]" }
            .compactMap { $0.value.flatMap { Int($0) } }
        if !multiIDs.isEmpty {
            return adaptDemoOrphanWorksHTML(fixtureHTML, workIDs: multiIDs)
        }
        if let workID = items.first(where: { $0.name == "work_id" })?.value.flatMap({ Int($0) }) {
            return adaptDemoOrphanWorksHTML(fixtureHTML, workIDs: [workID])
        }
        return fixtureHTML
    }

    private static func adaptDemoOrphanSeriesHTML(_ html: String, seriesID: Int) -> String {
        var adapted = html.replacingOccurrences(
            of: #"name="series_id" id="series_id" value="\d+""#,
            with: "name=\"series_id\" id=\"series_id\" value=\"\(seriesID)\"",
            options: .regularExpression
        )
        adapted = adapted.replacingOccurrences(
            of: #"href="/series/\d+""#,
            with: "href=\"/series/\(seriesID)\"",
            options: .regularExpression
        )
        return adapted
    }

    private static func adaptDemoOrphanWorksHTML(_ html: String, workIDs: [Int]) -> String {
        guard let firstID = workIDs.first else { return html }
        let demoTitles: [Int: String] = [
            11: "The Weight of Water",
            22: "Salt and Static",
            33: "Long Way from Home",
            1001: "The Weight of Water",
            424242: "The Weight of Water"
        ]
        let listRows = workIDs.map { id in
            let title = demoTitles[id] ?? "Demo Work #\(id)"
            return """
                <dt>
                  <a href="/works/\(id)">\(title)</a>
                  (<a class="tag" href="/tags/Original%20Work/works">Original Work</a>)
                </dt>
                <dd><ul class="tags commas"></ul></dd>
            """
        }.joined(separator: "\n")
        let hiddenInputs = workIDs.enumerated().map { index, id in
            "<input type=\"hidden\" name=\"work_ids[]\" id=\"work_ids_\(index)\" "
                + "value=\"\(id)\" autocomplete=\"off\">"
        }.joined(separator: "\n")
        var adapted = html.replacingOccurrences(
            of: #"<dl class="work index group">[\s\S]*?</dl>"#,
            with: "<dl class=\"work index group\">\n\(listRows)\n  </dl>",
            options: .regularExpression
        )
        adapted = adapted.replacingOccurrences(
            of: #"<input type="hidden" name="work_ids\[\]"[^>]*>"#,
            with: hiddenInputs,
            options: .regularExpression
        )
        adapted = adapted.replacingOccurrences(
            of: #"href="/works/\d+/edit""#,
            with: "href=\"/works/\(firstID)/edit\"",
            options: .regularExpression
        )
        return adapted
    }

    override func startLoading() {
        guard let url = request.url, let directory = Self.fixtureDirectory else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        let name = Self.isPreview(request) ? "ao3_demo_work_preview" : Self.fixture(for: url)
        let data: Data? = name.flatMap { fixtureName in
            let fileURL = directory.appendingPathComponent("\(fixtureName).html")
            guard let html = try? String(contentsOf: fileURL, encoding: .utf8) else { return nil }
            return Data(Self.responseHTML(for: url, from: html).utf8)
        }
        let response = HTTPURLResponse(
            url: url, statusCode: data == nil ? 404 : 200, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "text/html; charset=utf-8"]
        )
        if let response { client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed) }
        client?.urlProtocol(self, didLoad: data ?? Data())
        client?.urlProtocolDidFinishLoading(self)
    }

    /// A form's Preview (`preview_button`) is a POST AO3 answers with the preview page. By its
    /// path alone it got the work's own page, and the editor said AO3 returned no preview.
    private static func isPreview(_ request: URLRequest) -> Bool {
        guard request.httpMethod == "POST" else { return false }
        let body = request.httpBody ?? request.httpBodyStream.map(readAll) ?? Data()
        return String(bytes: body, encoding: .utf8)?.contains("preview_button") == true
    }

    private static func readAll(_ stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }

    override func stopLoading() {}
}
#endif
