#if os(iOS)

import CoreGraphics
import Foundation
import SwiftData
import SwiftUI
import Testing
@testable import Kudos

@MainActor
@Suite(.serialized)
struct T620DuoFollowUpTests {
    private static var openDuoLandscape: DuoLayoutSignal {
        var regions = ReaderHostRegions(verticalBar: .right)
        regions.fold = CGRect(x: 455, y: 0, width: 40, height: 669)
        return DuoLayoutSignal(regions: regions, width: 951, isVerticalFoldActive: false)
    }

    private static var uprightDuo: DuoLayoutSignal {
        var regions = ReaderHostRegions(verticalBar: .none)
        regions.fold = CGRect(x: 0, y: 470, width: 669, height: 10)
        return DuoLayoutSignal(regions: regions, width: 669)
    }

    private func makeInProgressWork(
        title: String,
        rating: String,
        ao3WorkID: Int? = nil,
        lastReadOffset: TimeInterval = 0
    ) throws -> (work: SavedWork, epubURL: URL) {
        let work = SavedWork(title: title, author: "Test Author")
        work.rating = rating
        work.ao3WorkID = ao3WorkID
        work.hasEPUB = true
        work.isSaved = true
        work.isFinished = false
        work.lastTagRefreshAttemptAt = .now
        work.lastReadDate = Date().addingTimeInterval(lastReadOffset)
        work.readiumLocator = """
        {"href":"OEBPS/chapter-1.xhtml","type":"application/xhtml+xml",
        "title":"Chapter 1","locations":{"totalProgression":0.25}}
        """
        let epubURL = work.fileURL
        let data = try EPUBBuilder.archive(
            metadata: .init(title: title, author: "Test Author", summary: "", sourceURL: "", subjects: []),
            chapters: [.init(title: "Chapter 1", bodyXHTML: "<h1>Chapter 1</h1><p>Body</p>")]
        )
        try FileManager.default.createDirectory(
            at: epubURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try data.write(to: epubURL, options: .atomic)
        return (work, epubURL)
    }

    /// Item 1 wiring test: Open Duo Home's "Reading Now" header counts blurred works
    /// (so all-Explicit Reading Now reads "3", never "0" above blurred cards).
    @Test func duoHomeReadingNowHeaderCountsBlurredCards() async throws {
        let fixture = try ConcealedWorkSweepFixture(screen: .home, mode: .obscure)
        var extraEPUBs: [URL] = []
        defer {
            for url in extraEPUBs { try? FileManager.default.removeItem(at: url) }
            fixture.cleanUp()
        }

        let second = try makeInProgressWork(title: "Second Blurred Work", rating: "Explicit", lastReadOffset: -60)
        let third = try makeInProgressWork(title: "Third Blurred Work", rating: "Explicit", lastReadOffset: -120)
        extraEPUBs = [second.epubURL, third.epubURL]
        fixture.container.mainContext.insert(second.work)
        fixture.container.mainContext.insert(third.work)
        try fixture.container.mainContext.save()

        let root = fixture.root(
            hosting: HomeView()
                .environment(\.duoLayout, Self.openDuoLandscape)
        )
        let host = try SweepWindow(root: root, size: CGSize(width: 951, height: 669))
        defer { host.close() }

        let surface = try await host.read(until: "Reading Now", alsoContaining: "3", attempts: 12)
        #expect(surface.contains("Reading Now"))
        #expect(surface.contains("Reading Now 3") || surface.accessibility.contains("3"))
        #expect(!surface.contains("Reading Now 0"))
    }

    /// Item 2 hardening test: WorkDetailView embedded as a Library pane omits the
    /// privacy boundary's Close button so it can never dismiss the host list, and
    /// preserves the list's navigation title.
    @Test func libraryPaneWorkDetailBoundaryOmitsCloseAndKeepsListTitle() async throws {
        let fixture = try ConcealedWorkSweepFixture(screen: .localDetails, mode: .obscure)
        defer { fixture.cleanUp() }

        let paneHost = NavigationStack {
            WorkDetailView(work: fixture.work, isLibraryPane: true, showsToolbarActions: false)
                .navigationTitle("Reading Now")
        }
        let host = try SweepWindow(root: fixture.root(hosting: paneHost))
        defer { host.close() }

        let surface = try await host.read(until: "Hidden mature work", alsoContaining: "Reveal", attempts: 10)
        #expect(surface.contains("Hidden mature work"))
        #expect(surface.buttons["Reveal"] != nil)
        #expect(surface.buttons["Close"] == nil)
        #expect(!surface.contains("Close"))
        #expect(surface.contains("Reading Now"))
    }

    /// Item 2 control: standalone pushed WorkDetailView keeps Close and pops only itself.
    @Test func pushedWorkDetailBoundaryKeepsCloseAndDismissesOnlyDetail() async throws {
        let fixture = try ConcealedWorkSweepFixture(screen: .localDetails, mode: .obscure)
        defer { fixture.cleanUp() }

        struct PushedHost: View {
            let work: SavedWork
            @State private var path = [UUID()]

            var body: some View {
                NavigationStack(path: $path) {
                    Text("Root Shelf")
                        .navigationDestination(for: UUID.self) { _ in
                            WorkDetailView(work: work, isLibraryPane: false)
                        }
                }
            }
        }

        let host = try SweepWindow(root: fixture.root(hosting: PushedHost(work: fixture.work)))
        defer { host.close() }

        let covered = try await host.read(until: "Hidden mature work", alsoContaining: "Close", attempts: 10)
        #expect(covered.buttons["Close"] != nil)

        let closed = try await host.activate("Close")
        #expect(closed)
        let popped = try await host.read(until: "Root Shelf", attempts: 10)
        #expect(popped.contains("Root Shelf"))
        #expect(!popped.contains("Hidden mature work"))
    }

    /// Item 3 regression test: upright two-column Library drops a relocked work from
    /// selection so its check, title count, and re-revealed state stay consistent.
    @Test func uprightTwoColumnLibraryDropsRelockedWorkFromSelection() async throws {
        let fixture = try ConcealedWorkSweepFixture(screen: .readingNow, mode: .obscure)
        var extraEPUBs: [URL] = []
        defer {
            for url in extraEPUBs { try? FileManager.default.removeItem(at: url) }
            fixture.cleanUp()
        }

        let safe = try makeInProgressWork(
            title: "Safe Upright Work", rating: "General Audiences", lastReadOffset: -60
        )
        extraEPUBs = [safe.epubURL]
        fixture.container.mainContext.insert(safe.work)
        try fixture.container.mainContext.save()

        let arrangementKey = WorkListKeys.libraryShelfArrangement(LibrarySectionKind.readingNow.rawValue)
        let previousArrangement = UserDefaults.standard.object(forKey: arrangementKey)
        UserDefaults.standard.set(WorkListArrangement.list.rawValue, forKey: arrangementKey)
        defer {
            if let previousArrangement {
                UserDefaults.standard.set(previousArrangement, forKey: arrangementKey)
            } else {
                UserDefaults.standard.removeObject(forKey: arrangementKey)
            }
        }

        // Verify the hosted configuration takes the upright two-column path.
        try #require(LibraryUprightDuoLayout.usesTwoColumnWorkList(
            duoLayout: Self.uprightDuo,
            accessibilitySize: false,
            kind: .readingNow,
            arrangement: .list
        ))

        fixture.reveal()
        let section = NavigationStack {
            LibrarySectionListView(
                kind: .readingNow,
                initialSelecting: true,
                initialSelection: [safe.work.id, fixture.work.id]
            )
            .environment(\.duoLayout, Self.uprightDuo)
        }
        let host = try SweepWindow(root: fixture.root(hosting: section), size: CGSize(width: 669, height: 850))
        defer { host.close() }

        let beforeRelock = try await host.read(until: "2 Selected", alsoContaining: "Safe Upright Work", attempts: 12)
        #expect(beforeRelock.contains("2 Selected"))
        #expect(try host.accessibilityValue(labeled: "Safe Upright Work") == "Selected")
        #expect(try host.accessibilityValue(labeled: ConcealedWorkSweepFixture.title) == "Selected")
        let rowFrames = try await host.frames(
            of: ["Safe Upright Work", ConcealedWorkSweepFixture.title], scrolling: false
        )
        let safeFrame = try #require(rowFrames["Safe Upright Work"])
        let matureFrame = try #require(rowFrames[ConcealedWorkSweepFixture.title])
        #expect(abs(safeFrame.midX - matureFrame.midX) > 200)

        // Relocking drops the covered work from the count and clears its check.
        fixture.gate.clearReveals()
        let afterRelock = try await host.read(until: "1 Selected", alsoContaining: "Hidden mature work", attempts: 12)
        #expect(afterRelock.accessibility.contains("1 Selected"))
        #expect(!afterRelock.accessibility.contains("2 Selected"))
        #expect(afterRelock.contains("1 of 1 selected"))
        #expect(!afterRelock.contains(ConcealedWorkSweepFixture.title))
        #expect(try host.accessibilityValue(labeled: "Hidden mature work") == "")
        #expect(try host.accessibilityValue(labeled: "Safe Upright Work") == "Selected")

        // Re-revealing proves the relocked work was dropped from selection, not merely hidden while blurred.
        fixture.reveal()
        let afterReveal = try await host.read(
            until: ConcealedWorkSweepFixture.title, alsoContaining: "1 of 2 selected", attempts: 12
        )
        #expect(afterReveal.accessibility.contains("1 Selected"))
        #expect(!afterReveal.accessibility.contains("2 Selected"))
        // The page's search field is UIKit text too: its empty value and its prompt.
        #expect(afterReveal.labels == ["1 Selected", "", "Search"])
        #expect(try host.accessibilityValue(labeled: ConcealedWorkSweepFixture.title) == "Not selected")
        #expect(try host.accessibilityValue(labeled: "Safe Upright Work") == "Selected")
    }
}

#endif
