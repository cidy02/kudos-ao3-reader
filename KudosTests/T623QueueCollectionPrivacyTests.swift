import Foundation
import SwiftData
import SwiftUI
import Testing
@testable import Kudos

/// T-623 follow-ups from T-612 review round 2:
/// 1. Queue header estimate check with mixed covered/uncovered populations.
/// 2. Collection card and collection page count parity across Blur and Hide modes.
/// 3. Queue reorder failure alert wording without bogus "try a different row" advice.
/// 4. `resolveLocalWork` saving fill-in metadata before post-import privacy cancellation.
@MainActor
@Suite(.serialized)
struct T623QueueCollectionPrivacyTests {
    private func makeContainer() throws -> ModelContainer {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self, WorkCollection.self,
            ReadingQueue.self, ReadingQueueMembership.self, SavedSearch.self,
            QueueSavedSearchLink.self, SyncTombstone.self, ReadingAnnotation.self,
            ReadingSession.self, ReadingFavorite.self, FandomReadWatermark.self
        ])
        return try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]
        )
    }

    private func makeWork(_ title: String, rating: String, words: Int = 6_000, ao3ID: Int? = nil) -> SavedWork {
        let work = SavedWork(title: title, author: "Author")
        work.rating = rating
        work.wordCount = words
        work.ao3WorkID = ao3ID
        return work
    }

    private func allowRevealWithoutBiometrics() -> () -> Void {
        let defaults = UserDefaults.standard
        let key = "requireBiometricToReveal"
        let previous = defaults.object(forKey: key)
        defaults.set(false, forKey: key)
        return {
            if let previous {
                defaults.set(previous, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
        }
    }

    // MARK: 1. Queue header estimate check

    @Test func queueHeaderWithholdsEstimateForMixedCoveredPopulationAndRestoresOnReveal() {
        let restoreBiometrics = allowRevealWithoutBiometrics()
        defer { restoreBiometrics() }
        let gate = PrivacyGate()
        let explicit = makeWork("Secret", rating: "Explicit", words: 6_000)
        let general = makeWork("Safe", rating: "General Audiences", words: 6_000)
        let unknown = makeWork("Unrated AO3", rating: "", words: 6_000, ao3ID: 9901)

        // Blur mode keeps the count ("2 works") and withholds the estimate while Explicit is covered.
        let blurCovered = ReadingQueueFacts.headerPopulation(
            works: [explicit, general], preservedIDs: [explicit.id],
            gate: gate, hideMature: true, mode: .obscure
        )
        #expect(!blurCovered.population.showsReadingTime)
        #expect(blurCovered.population.headerDetail(offlineCount: blurCovered.preservedIDs.count) == "2 works")

        // Reveal restores the reading-time estimate for the full population.
        gate.reveal(explicit)
        let blurRevealed = ReadingQueueFacts.headerPopulation(
            works: [explicit, general], preservedIDs: [explicit.id],
            gate: gate, hideMature: true, mode: .obscure
        )
        #expect(blurRevealed.population.showsReadingTime)
        #expect(blurRevealed.population.headerDetail(offlineCount: blurRevealed.preservedIDs.count)
            == "2 works · about 1 h · 1 offline")

        // Relock drops the estimate again while keeping the Blur count.
        gate.clearReveals()
        let blurRelocked = ReadingQueueFacts.headerPopulation(
            works: [explicit, general], preservedIDs: [explicit.id],
            gate: gate, hideMature: true, mode: .obscure
        )
        #expect(!blurRelocked.population.showsReadingTime)
        #expect(blurRelocked.population.headerDetail(offlineCount: blurRelocked.preservedIDs.count) == "2 works")

        // Hide mode omits known-adult works and keeps the estimate for the remaining uncovered work.
        let hideKnown = ReadingQueueFacts.headerPopulation(
            works: [explicit, general], preservedIDs: [],
            gate: gate, hideMature: true, mode: .hide
        )
        #expect(hideKnown.population.showsReadingTime)
        #expect(hideKnown.population.headerDetail(offlineCount: 0) == "1 work · about 30 min")

        // Hide mode still draws undetermined-rating AO3 works blurred, so count stays and estimate goes.
        let hideUndetermined = ReadingQueueFacts.headerPopulation(
            works: [unknown, general], preservedIDs: [],
            gate: gate, hideMature: true, mode: .hide
        )
        #expect(!hideUndetermined.population.showsReadingTime)
        #expect(hideUndetermined.population.headerDetail(offlineCount: 0) == "2 works")
    }

    // MARK: 2. Collection card vs collection page counts

    @Test func collectionCardAndPageAgreeOnCountInBlurAndHide() {
        let restoreBiometrics = allowRevealWithoutBiometrics()
        defer { restoreBiometrics() }
        let gate = PrivacyGate()
        let general = makeWork("Safe", rating: "General Audiences", words: 10_000)
        let explicit = makeWork("Secret", rating: "Explicit", words: 20_000)
        let unknown = makeWork("Unrated AO3", rating: "", words: 10_000, ao3ID: 9902)
        let mixed = [general, explicit]

        // Blur mode: blurred items are drawn on the page, so card and page both count 2,
        // and the page withholds reading time.
        #expect(CollectionCard.displayedCount(for: mixed, gate: gate, hideMature: true, mode: .obscure) == 2)
        #expect(CollectionDetailView.tallyLine(
            works: mixed, hasCustomOrder: false, gate: gate, hideMature: true, mode: .obscure
        ) == "2 works")

        // Hide mode: hidden items are not drawn, so card and page both count 1,
        // and the page estimates only the visible General work.
        #expect(CollectionCard.displayedCount(for: mixed, gate: gate, hideMature: true, mode: .hide) == 1)
        #expect(CollectionDetailView.tallyLine(
            works: mixed, hasCustomOrder: false, gate: gate, hideMature: true, mode: .hide
        ) == "1 work · about 50 min")

        // Single-work explicit collection: 1 in Blur, 0 in Hide on both surfaces.
        #expect(CollectionCard.displayedCount(for: [explicit], gate: gate, hideMature: true, mode: .obscure) == 1)
        #expect(CollectionDetailView.tallyLine(
            works: [explicit], hasCustomOrder: false, gate: gate, hideMature: true, mode: .obscure
        ) == "1 work")
        #expect(CollectionCard.displayedCount(for: [explicit], gate: gate, hideMature: true, mode: .hide) == 0)
        #expect(CollectionDetailView.tallyLine(
            works: [explicit], hasCustomOrder: false, gate: gate, hideMature: true, mode: .hide
        ) == "0 works")

        // Undetermined AO3 rating is drawn blurred even in Hide mode: both count 2, no estimate.
        let withUnknown = [general, unknown]
        #expect(CollectionCard.displayedCount(for: withUnknown, gate: gate, hideMature: true, mode: .hide) == 2)
        #expect(CollectionDetailView.tallyLine(
            works: withUnknown, hasCustomOrder: false, gate: gate, hideMature: true, mode: .hide
        ) == "2 works")

        // Reveal restores the page's combined reading time while both stay at 2; relock drops it again.
        gate.reveal(explicit)
        #expect(CollectionCard.displayedCount(for: mixed, gate: gate, hideMature: true, mode: .obscure) == 2)
        #expect(CollectionDetailView.tallyLine(
            works: mixed, hasCustomOrder: false, gate: gate, hideMature: true, mode: .obscure
        ) == "2 works · about 2 h 30 min")
        gate.clearReveals()
        #expect(CollectionCard.displayedCount(for: mixed, gate: gate, hideMature: true, mode: .obscure) == 2)
        #expect(CollectionDetailView.tallyLine(
            works: mixed, hasCustomOrder: false, gate: gate, hideMature: true, mode: .obscure
        ) == "2 works")

        // Privacy off: both count 2 and the page includes the full estimate.
        #expect(CollectionCard.displayedCount(for: mixed, gate: gate, hideMature: false, mode: .hide) == 2)
        #expect(CollectionDetailView.tallyLine(
            works: mixed, hasCustomOrder: false, gate: gate, hideMature: false, mode: .hide
        ) == "2 works · about 2 h 30 min")
    }

    // MARK: 3. Queue reorder failure alert wording

    @Test func reorderFailureCopyAvoidsRowAdviceAndOnlyMentionsHiddenWorksInBlur() {
        let restoreBiometrics = allowRevealWithoutBiometrics()
        defer { restoreBiometrics() }
        let gate = PrivacyGate()
        let general = makeWork("Safe", rating: "General Audiences")
        let explicit = makeWork("Secret", rating: "Explicit")
        let unknown = makeWork("Unrated AO3", rating: "", ao3ID: 9903)

        let blurExplicit = ReadingQueueFacts.reorderFailureCopy(
            [general, explicit], gate: gate, hideMature: true, mode: .obscure
        )
        #expect(blurExplicit == "Kudos couldn’t save this order. Reveal hidden works to reorder this queue.")
        #expect(!blurExplicit.localizedCaseInsensitiveContains("different row"))

        let blurUnknown = ReadingQueueFacts.reorderFailureCopy(
            [general, unknown], gate: gate, hideMature: true, mode: .obscure
        )
        #expect(blurUnknown == "Kudos couldn’t save this order. Reveal hidden works to reorder this queue.")

        // Hide mode must never hint that hidden works exist in the queue.
        let hideExplicit = ReadingQueueFacts.reorderFailureCopy(
            [general, explicit], gate: gate, hideMature: true, mode: .hide
        )
        #expect(hideExplicit == "Kudos couldn’t save this order.")
        let hideUnknown = ReadingQueueFacts.reorderFailureCopy(
            [general, unknown], gate: gate, hideMature: true, mode: .hide
        )
        #expect(hideUnknown == "Kudos couldn’t save this order.")

        // Uncovered queue, revealed queue, or privacy off: plain save-failure copy only.
        #expect(ReadingQueueFacts.reorderFailureCopy(
            [general], gate: gate, hideMature: true, mode: .obscure
        ) == "Kudos couldn’t save this order.")
        #expect(ReadingQueueFacts.reorderFailureCopy(
            [general, explicit], gate: gate, hideMature: false, mode: .obscure
        ) == "Kudos couldn’t save this order.")
        gate.reveal(explicit)
        #expect(ReadingQueueFacts.reorderFailureCopy(
            [general, explicit], gate: gate, hideMature: true, mode: .obscure
        ) == "Kudos couldn’t save this order.")
    }

    // MARK: 4. resolveLocalWork post-import metadata + privacy guard

    @Test func resolveLocalWorkPersistsFillInMetadataBeforePostImportPrivacyCancellation() async throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let gate = PrivacyGate()
        let workID = 884_421

        // Listing claims General Audiences and supplies fill-in fields absent from the EPUB.
        let authorRoute = try #require(AO3AuthorRoute(username: "kestrel", pseud: "kestrel"))
        let authorIdentity = AO3AuthorIdentity(route: authorRoute)
        let summary = AO3WorkSummary(
            id: workID,
            title: "Harbor Lights",
            authors: ["kestrel"],
            authorIdentities: [authorIdentity],
            fandoms: ["Original Work"],
            rating: "General Audiences",
            warnings: ["No Archive Warnings Apply"],
            categories: ["Gen"],
            isComplete: true,
            dateUpdated: "2026-11-01",
            tags: ["Slow Burn"],
            summary: "Listing summary",
            language: "English",
            words: 4_500,
            chapters: "4/4",
            comments: 19,
            kudos: 420,
            bookmarks: 88,
            hits: 5_100,
            seriesTitle: "Harbor Arc",
            seriesURL: "https://archiveofourown.org/series/8844",
            seriesPosition: 3
        )

        // The downloaded EPUB declares Explicit — stricter than the listing.
        let epubData = try EPUBBuilder.archive(
            metadata: EPUBBuilder.Metadata(
                title: "Harbor Lights",
                author: "kestrel",
                sourceURL: summary.workURL.absoluteString,
                subjects: ["Explicit"]
            ),
            chapters: [EPUBBuilder.Chapter(title: "Chapter 1", bodyXHTML: "<p>Chapter text.</p>")]
        )
        let tempEPUB = FileManager.default.temporaryDirectory
            .appendingPathComponent("T623Resolve-\(UUID().uuidString).epub")
        try epubData.write(to: tempEPUB)
        defer { try? FileManager.default.removeItem(at: tempEPUB) }

        let batch = WorkIdentityBatch(in: context)
        defer { batch.stopTrackingChanges() }

        var cancelled = false
        do {
            _ = try await ReadingQueueService.resolveLocalWork(
                for: summary,
                importSource: .search,
                origin: ReadingQueueMembershipOrigin(kind: .search),
                using: batch,
                in: context,
                allowsWork: { local in
                    WorkPresentationPrivacy.allows(
                        .work(CanonicalWork(local: local, remote: summary)),
                        gate: gate,
                        enabled: true
                    )
                },
                downloadEPUB: { _ in tempEPUB }
            )
            Issue.record("resolveLocalWork must still throw CancellationError when the imported EPUB is mature.")
        } catch is CancellationError {
            cancelled = true
        }
        #expect(cancelled)

        // Read back from a fresh context to prove the metadata and save landed before the throw.
        let readback = ModelContext(container)
        let stored = try #require(
            try readback.fetch(FetchDescriptor<SavedWork>()).first { $0.ao3WorkID == workID }
        )
        defer { try? FileManager.default.removeItem(at: stored.fileURL) }

        // No privacy loosening: the EPUB's Explicit rating survives and stays concealed.
        #expect(stored.rating == "Explicit")
        #expect(gate.isConcealed(stored, enabled: true))

        // Listing fill-in metadata, cover pin, and batch index entry all survived.
        #expect(stored.seriesTitle == "Harbor Arc")
        #expect(stored.seriesURL == "https://archiveofourown.org/series/8844")
        #expect(stored.seriesPosition == 3)
        #expect(stored.ao3SeriesID == 8844)
        #expect(stored.verifiedAuthorIdentities == [authorIdentity])
        #expect(stored.kudos == 420)
        #expect(stored.comments == 19)
        #expect(stored.bookmarks == 88)
        #expect(stored.hits == 5_100)
        #expect(stored.chapters == "4/4")
        #expect(stored.isComplete)
        #expect(stored.coverRecipeJSON != nil)
        #expect(batch.existingWork(ao3WorkID: workID, sourceURL: summary.workURL.absoluteString)?.id == stored.id)
    }

    #if os(iOS)
    @Test func hostedCollectionCardMatchesPageCountInBlurAndHide() async throws {
        let defaults = UserDefaults.standard
        let hideKey = "hideMatureContent"
        let modeKey = "matureContentMode"
        let previousHide = defaults.object(forKey: hideKey)
        let previousMode = defaults.object(forKey: modeKey)
        defer {
            if let previousHide { defaults.set(previousHide, forKey: hideKey) } else { defaults.removeObject(forKey: hideKey) }
            if let previousMode { defaults.set(previousMode, forKey: modeKey) } else { defaults.removeObject(forKey: modeKey) }
        }

        let container = try makeContainer()
        let context = ModelContext(container)
        let collection = WorkCollection(name: "T623 Shelf")
        let general = makeWork("Safe", rating: "General Audiences", words: 10_000)
        let explicit = makeWork("Secret", rating: "Explicit", words: 20_000)
        context.insert(collection)
        context.insert(general)
        context.insert(explicit)
        CollectionWorkPicker.add([general, explicit], to: collection, in: context)
        try context.save()

        let gate = PrivacyGate()
        let themeManager = ThemeManager()
        defaults.set(true, forKey: hideKey)
        defaults.set(MaturePrivacyMode.obscure.rawValue, forKey: modeKey)

        let blurHost = try SweepWindow(root: AnyView(
            CollectionCard(collection: collection)
                .environment(gate)
                .environment(themeManager)
        ))
        defer { blurHost.close() }
        let blurSurface = try await blurHost.read(until: "T623 Shelf", alsoContaining: "2 works", attempts: 16)
        #expect(blurSurface.contains("2 works"))
        #expect(!blurSurface.contains("1 work"))
        blurHost.close()

        defaults.set(MaturePrivacyMode.hide.rawValue, forKey: modeKey)
        let hideHost = try SweepWindow(root: AnyView(
            CollectionCard(collection: collection)
                .environment(gate)
                .environment(themeManager)
        ))
        defer { hideHost.close() }
        let hideSurface = try await hideHost.read(until: "T623 Shelf", alsoContaining: "1 work", attempts: 16)
        #expect(hideSurface.contains("1 work"))
        #expect(!hideSurface.contains("2 works"))
    }

    @Test func hostedQueuePageHeaderWithholdsMixedEstimateInBlurAndRestoresAfterReveal() async throws {
        let restoreBiometrics = allowRevealWithoutBiometrics()
        defer { restoreBiometrics() }
        let container = try makeContainer()
        let context = ModelContext(container)
        let queue = ReadingQueue(name: "T623 Queue")
        let general = makeWork("Safe", rating: "General Audiences", words: 6_000)
        let explicit = makeWork("Secret", rating: "Explicit", words: 6_000)
        context.insert(queue)
        context.insert(general)
        context.insert(explicit)
        try context.save()

        let gate = PrivacyGate()
        let themeManager = ThemeManager()
        let palette = themeManager.appTheme.subjectPalette(hue: queue.displayHue, pickedHex: queue.colorHex)

        let coveredFacts = ReadingQueueFacts.headerPopulation(
            works: [general, explicit], preservedIDs: [],
            gate: gate, hideMature: true, mode: .obscure
        )
        let coveredHost = try SweepWindow(root: AnyView(
            QueuePageHeader(
                queue: queue,
                population: coveredFacts.population,
                preservedIDs: coveredFacts.preservedIDs,
                palette: palette,
                onAddTag: {},
                onOpenSource: { _ in },
                onManageSources: {},
                onRemoveSource: { _ in },
                filterRail: { EmptyView() }
            )
            .environment(themeManager)
        ))
        defer { coveredHost.close() }
        let coveredSurface = try await coveredHost.read(until: "T623 Queue", alsoContaining: "2 works", attempts: 16)
        #expect(coveredSurface.contains("2 works"))
        #expect(!coveredSurface.contains("about 30 min"))
        #expect(!coveredSurface.contains("about 1 h"))
        coveredHost.close()

        gate.reveal(explicit)
        let revealedFacts = ReadingQueueFacts.headerPopulation(
            works: [general, explicit], preservedIDs: [],
            gate: gate, hideMature: true, mode: .obscure
        )
        let revealedHost = try SweepWindow(root: AnyView(
            QueuePageHeader(
                queue: queue,
                population: revealedFacts.population,
                preservedIDs: revealedFacts.preservedIDs,
                palette: palette,
                onAddTag: {},
                onOpenSource: { _ in },
                onManageSources: {},
                onRemoveSource: { _ in },
                filterRail: { EmptyView() }
            )
            .environment(themeManager)
        ))
        defer { revealedHost.close() }
        let revealedSurface = try await revealedHost.read(until: "T623 Queue", alsoContaining: "about 1 h", attempts: 16)
        #expect(revealedSurface.contains("2 works"))
        #expect(revealedSurface.contains("about 1 h"))
    }
    #endif
}
