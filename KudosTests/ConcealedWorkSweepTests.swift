#if os(iOS)

import Accessibility
import Darwin
import SwiftData
import SwiftUI
import Testing
import UIKit
import Vision
import WebKit
@testable import Kudos

/// What a wait gets before it gives up. Every wait ends as soon as it has what it waits for, so only a screen that never
/// comes takes this long. GitHub's Macs can be many times slower than yours.
private nonisolated let slowMac = Duration.seconds(30)

@MainActor
@Suite(.serialized)
struct ConcealedWorkSweepTests {
    @Test(arguments: ConcealedWorkSweepScreen.allCases.filter {
        !ConcealedWorkSweepScreen.independentlyDrivenScreens.contains($0)
    })
    func concealedAndRelocked(_ screen: ConcealedWorkSweepScreen) async throws {
        try await exerciseConcealment(screen, mode: .obscure)
    }

    @Test(arguments: ConcealedWorkSweepScreen.queueScreens)
    func queuesInHideMode(_ screen: ConcealedWorkSweepScreen) async throws {
        try await exerciseConcealment(screen, mode: .hide)
    }

    @Test(arguments: [ConcealedWorkSweepScreen.downloadAccessory, .importResult])
    func feedbackInHideMode(_ screen: ConcealedWorkSweepScreen) async throws {
        try await exerciseConcealment(screen, mode: .hide)
    }

    @Test(arguments: [ConcealedWorkSweepScreen.downloadAccessory, .importResult])
    func unratedFeedbackStaysCovered(_ screen: ConcealedWorkSweepScreen) async throws {
        try await exerciseConcealment(screen, mode: .hide, unrated: true)
    }

    @Test func downloadingShowsItsFractionAndCurrentWorkOnlyWhileRevealed() async throws {
        let screen = ConcealedWorkSweepScreen.downloadAccessory
        let fixture = try ConcealedWorkSweepFixture(screen: screen)
        defer { fixture.cleanUp() }
        try await fixture.prepare(screen)

        let queue = fixture.downloads
        let clock = ContinuousClock()
        let deadline = clock.now + slowMac
        while clock.now < deadline {
            if let feedback = queue.feedback(gate: fixture.gate, privacyEnabled: true),
               queue.accessoryProgress(for: feedback) == .fraction(0.25) { break }
            try await clock.sleep(for: .milliseconds(20))
        }
        let covered = try #require(queue.feedback(gate: fixture.gate, privacyEnabled: true))
        #expect(covered.title == "Downloading 1 of 2")
        #expect(covered.subtitle == nil)
        #expect(covered.accessibilityLabel == covered.title)
        #expect(queue.accessoryProgress(for: covered) == .fraction(0.25))
        #expect(queue.rowStatus(for: fixture.work) == "Downloading")
        let waiting = SavedWork(title: "Next work", author: "Next author")
        waiting.ao3WorkID = fixture.remote.id + 1
        #expect(queue.rowStatus(for: waiting) == "Waiting")

        fixture.reveal()
        let revealed = try #require(queue.feedback(gate: fixture.gate, privacyEnabled: true))
        #expect(revealed.subtitle == "\(fixture.work.title) · paced for AO3")
        #expect(revealed.accessibilityLabel.contains(fixture.work.title))
        queue.cancel()
        #expect(queue.rowStatus(for: waiting) == nil)
    }

    @Test func downloadingWithoutASizeHasIndeterminateProgress() async throws {
        let screen = ConcealedWorkSweepScreen.downloadAccessory
        let fixture = try ConcealedWorkSweepFixture(screen: screen, reportedDownloadFraction: 0)
        defer { fixture.cleanUp() }
        try await fixture.prepare(screen)

        let queue = fixture.downloads
        let clock = ContinuousClock()
        let deadline = clock.now + slowMac
        while clock.now < deadline, queue.rowStatus(for: fixture.work) != "Downloading" {
            try await clock.sleep(for: .milliseconds(20))
        }
        try #require(queue.rowStatus(for: fixture.work) == "Downloading")
        let feedback = try #require(queue.feedback(gate: fixture.gate, privacyEnabled: true))
        let progress = queue.accessoryProgress(for: feedback)
        #expect(progress == .indeterminate)
        #expect(feedback.accessibilityLabel == "Downloading 1 of 2")
        #expect(progress.accessibilityValue.isEmpty)

        // The checks above read the queue model. The accessory view is what
        // draws the spinner and what VoiceOver speaks.
        let host = try SweepWindow(root: fixture.root(for: screen))
        defer { host.close() }
        _ = try await host.read(until: "Downloading 1 of 2", attempts: 16)
        let shownBy = clock.now + slowMac
        var spoken: String?
        var spinner: UIActivityIndicatorView?
        while clock.now < shownBy {
            spoken = try? host.accessibilityValue(labeled: "Downloading 1 of 2")
            spinner = try? host.visibleActivityIndicator()
            if spoken != nil, spinner != nil { break }
            try await clock.sleep(for: .milliseconds(20))
        }
        let surface = try await host.read(until: "Downloading 1 of 2", attempts: 4)
        #expect(surface.contains("Downloading"))
        #expect(surface.accessibility.allSatisfy { !$0.contains("%") })
        let value = try #require(spoken)
        #expect(value.isEmpty)
        try #require(spinner, "The downloads accessory did not show the indeterminate spinner")
    }

    @Test func readNowOpensAnUnratedLocalFileFromContentViewsImportSheet() async throws {
        let screen = ConcealedWorkSweepScreen.importResult
        let fixture = try ConcealedWorkSweepFixture(screen: screen, mode: .hide)
        defer { fixture.cleanUp() }
        fixture.work.ao3WorkID = nil
        fixture.work.sourceURL = ""
        fixture.work.rating = ""
        try fixture.container.mainContext.save()
        let changelogKey = "lastSeenChangelogVersion"
        let previousChangelog = UserDefaults.standard.object(forKey: changelogKey)
        Changelog.markSeen()
        defer { UserDefaults.standard.set(previousChangelog, forKey: changelogKey) }
        let externalImport = ExternalFileImport()
        let host = try SweepWindow(root: AnyView(fixture.appRoot(externalImport: externalImport)))
        defer { host.close() }
        try await host.waitForSheetDepth(0)
        externalImport.notice = ExternalFileImport.successNotice(for: (.imported(fixture.work), .html))

        let imported = try await host.read(until: fixture.work.title, alsoContaining: "Converted from HTML",
                                           attempts: 16, minimumSheetDepth: 1)
        #expect(imported.sheetDepth == 1)
        #expect(imported.contains("Added to Your Library"))
        #expect(imported.contains(fixture.work.title))
        #expect(imported.contains("Converted from HTML"))
        let activated = try await host.activate("Read Now")
        try #require(activated)
        let reader = try await host.readRevealedReaderChapter(ConcealedWorkSweepFixture.chapter)
        #expect(reader.sheetDepth == 1)
        #expect(reader.contains(ConcealedWorkSweepFixture.chapter), "\(host.readerReport)")
        #expect(!reader.contains("Added to Your Library"))
    }

    @Test func postRefusedWhileRelockedOffersTheFocusedFandomEditorAfterReveal() async throws {
        let screen = ConcealedWorkSweepScreen.workEdit
        let fixture = try ConcealedWorkSweepFixture(screen: screen)
        defer { fixture.cleanUp() }
        fixture.reveal()

        var form = fixture.workForm
        form.isPosted = false
        form.isDraft = true
        form.warnings = ["No Archive Warnings Apply"]
        form.languageID = "en"
        try #require(form.missingRequiredFields().isEmpty)
        let response = AsyncStream<Void>.makeStream()
        defer { response.continuation.finish() }
        var submission: AO3WorkSubmitAction?
        let reason = "Fandom tags can't be blank."
        let editor = WorkEditView(form: form, submitWork: { _, action in
            submission = action
            for await _ in response.stream {}
            throw AO3WorkWriteError.rejected(reason)
        })
        let host = try SweepWindow(root: fixture.root(for: screen, content: AnyView(NavigationStack { editor })))
        defer { host.close() }

        let openedConfirmation = try await host.activate("Post Work")
        try #require(openedConfirmation)
        try await host.waitForSheetDepth(1)
        let confirmedPost = try await host.activate("Post Work")
        try #require(confirmedPost)
        try await host.waitForSheetDepth(0, after: { submission != nil })
        #expect(submission == .post)
        fixture.gate.handleScenePhase(.background)
        let cover = try await host.read(until: "Hidden mature work", attempts: 10)
        try #require(cover.contains("Hidden mature work"))

        response.continuation.finish()
        let locked = try await host.read(until: "Hidden mature work", attempts: 10)
        #expect(locked.sheetDepth == 0)
        #expect(locked.contains("Hidden mature work"))
        #expect(!locked.contains(reason))
        let revealed = try await host.activate("Reveal")
        try #require(revealed)
        try await host.waitForSheetDepth(1)
        let refusal = try await host.read(until: reason, attempts: 10, minimumSheetDepth: 1)
        #expect(refusal.contains("AO3 requires a fandom."))
        #expect(refusal.contains(reason))
        let openedFandomEditor = try await host.activate("Add Fandom")
        try #require(openedFandomEditor)
        try await host.waitForSheetDepth(0)
        try await host.requireFocusedTextField("Add a tag")
    }

    private func exerciseConcealment(
        _ screen: ConcealedWorkSweepScreen, mode: MaturePrivacyMode, unrated: Bool = false
    ) async throws {
        let fixture = try ConcealedWorkSweepFixture(screen: screen, mode: mode)
        defer { fixture.cleanUp() }
        if unrated { fixture.work.rating = "" }

        try await fixture.prepare(screen)
        let host = try SweepWindow(root: fixture.root(for: screen))
        defer { host.close() }

        let minimumDepth = screen.isSheet || screen == .readerContents ? 1 : 0
        let showsCover = screen.hasCoverPlaceholder && (mode == .obscure || screen != .queue)
        let emptyQueue = mode == .hide && screen == .queue ? "Nothing queued yet" : nil
        let feedbackHeadline = screen == .downloadAccessory ? "Downloading 1 of 2" : nil
        let coveredAnchor = showsCover ? "Hidden mature work" : feedbackHeadline ?? screen.queueSummaryAnchor ?? emptyQueue
        let hasQueueCount = screen.queueSummaryAnchor != nil || screen == .queue
        let queueCount: String? = if hasQueueCount, mode == .obscure {
            "1 work"
        } else if hasQueueCount, screen != .queue {
            "No works yet"
        } else {
            nil
        }
        // What VoiceOver says once the screen is done. It can lag the picture, and the Library's own header counts
        // in the pass after the one that covers the rows. The queue list is read from its picture alone.
        let countsInHeader = mode == .hide && (screen == .libraryQueueCard || screen == .libraryQueueLedger)
        let coveredForVoiceOver = countsInHeader ? "All Works, 0 works"
            : screen == .queueOrganizer ? nil : coveredAnchor
        let initiallyCovered = try await host.read(
            until: coveredAnchor, alsoContaining: queueCount, spoken: coveredForVoiceOver, attempts: 4,
            minimumSheetDepth: minimumDepth
        )
        if let coveredForVoiceOver {
            #expect(initiallyCovered.speaks(coveredForVoiceOver), "\(screen) never told VoiceOver it is covered")
        }
        if showsCover {
            #expect(initiallyCovered.contains("Hidden mature work"), "\(screen) never showed the privacy cover")
        }
        if let queueCount {
            #expect(initiallyCovered.contains(queueCount), "\(screen) never counted the covered work")
        }
        if let anchor = screen.queueSummaryAnchor {
            #expect(initiallyCovered.contains(anchor), "\(screen) did not show its queue summary while covered")
        }
        if let feedbackHeadline { #expect(initiallyCovered.contains(feedbackHeadline)) }
        let readingTime = fixture.readingTime(for: screen)
        let searchNotes = screen == .localSearch ? ["Tag: \(ConcealedWorkSweepFixture.tag)", "Downloaded"] : []
        var forbiddenText = ConcealedWorkSweepFixture.markers + fixture.forbiddenReadingTimes(for: screen) + searchNotes
        if hasQueueCount, mode == .hide { forbiddenText.append("1 work") }
        if let emptyQueue {
            #expect(initiallyCovered.contains(emptyQueue))
            forbiddenText.append("Hidden mature work")
        }
        if screen == .libraryQueueLedger {
            forbiddenText += ["next up", "1 in progress", "all 1 kept offline", "all offline"]
        }
        if screen == .queueStorage, mode == .hide { forbiddenText.append("Hidden mature work") }
        if screen == .importResult { forbiddenText.append("Read Now") }
        if screen == .downloadAccessory { forbiddenText.append("paced for AO3") }
        check(initiallyCovered, for: forbiddenText, screen: screen, phase: "initially concealed")

        fixture.reveal()
        #expect(fixture.gate.hasActiveReveals)
        if let control = screen.control {
            let activated = try await host.activate(control, matchSubstring: screen.matchesControlSubstring)
            #expect(activated, "\(screen) could not reach the \(control) control")
        }
        let opened: SweepSurface
        if screen.opensReaderChapter {
            opened = try await host.readRevealedReaderChapter(screen.revealedText)
        } else {
            opened = try await host.read(
                until: screen.revealedText, alsoContaining: screen.additionalRevealedText ?? readingTime,
                attempts: screen.openingAttempts,
                // The share sheet is another process, and the first one after a simulator starts takes its time.
                patience: screen == .exportShare ? 60 : 10,
                minimumSheetDepth: screen.opensNestedSheet ? initiallyCovered.sheetDepth + 1 : minimumDepth
            )
        }
        if screen.opensNestedSheet {
            #expect(opened.sheetDepth > initiallyCovered.sheetDepth, "\(screen) did not present its nested sheet")
        }
        #expect(
            opened.contains(screen.revealedText),
            "\(screen) never exposed its fixture after reveal. \(host.readerReport)"
        )
        if let expected = screen.additionalRevealedText {
            #expect(opened.contains(expected), "\(screen) never showed \(expected) in its revealed content")
        }
        if let readingTime {
            #expect(opened.contains(readingTime), "\(screen) never restored the reading-time subtitle")
        }
        for note in searchNotes {
            #expect(opened.accessibility.contains { SweepSurface.matches(note, in: $0) })
        }

        // MatureContentSnapshotCover invokes this on iOS when the app backgrounds.
        // Keep the same window and presentation alive while SwiftUI observes the lock.
        fixture.gate.handleScenePhase(.background)
        #expect(!fixture.gate.hasActiveReveals)
        let relocked = try await host.read(
            until: coveredAnchor, alsoContaining: queueCount, spoken: coveredForVoiceOver, attempts: 4,
            minimumSheetDepth: minimumDepth
        )
        if let coveredForVoiceOver {
            #expect(relocked.speaks(coveredForVoiceOver), "\(screen) never told VoiceOver about the lock")
        }
        if showsCover {
            #expect(relocked.contains("Hidden mature work"), "\(screen) never showed the cover after lock")
        }
        if let queueCount {
            #expect(relocked.contains(queueCount), "\(screen) lost its queue count after relock")
        }
        if let emptyQueue { #expect(relocked.contains(emptyQueue)) }
        if let feedbackHeadline { #expect(relocked.contains(feedbackHeadline)) }
        if let anchor = screen.queueSummaryAnchor {
            #expect(relocked.contains(anchor), "\(screen) lost its queue summary after relock")
            #expect([initiallyCovered, opened, relocked].allSatisfy { $0.sheetDepth >= minimumDepth })
        }
        if screen == .readerContents || screen == .myCopy {
            let depths = [initiallyCovered.sheetDepth, opened.sheetDepth, relocked.sheetDepth]
            #expect(depths.allSatisfy { $0 >= minimumDepth }, "\(screen) must stay presented through the lock cycle")
        }
        check(relocked, for: forbiddenText, screen: screen, phase: "relocked")
    }

    @Test func dockedFilterHeaderCallsThePanelsResetAndApplyActions() async throws {
        var draft = AO3SearchFilters(query: "lighthouse")
        draft.completion = .complete
        var applied: AO3SearchFilters?
        let panel = AO3FilterPanel(
            filters: Binding(get: { draft }, set: { draft = $0 }),
            canReset: true,
            onApply: { applied = draft },
            onReset: { draft = SearchDockedFilterDraft.resetDraft(query: draft.query) }
        )
        .environment(ThemeManager())
        .environment(\.filterPanelInInspector, true)
        .environment(\.filterPanelIsDocked, true)
        let host = try SweepWindow(root: AnyView(panel))
        defer { host.close() }

        let didReset = try await host.activate("Reset")
        #expect(didReset)
        #expect(!draft.hasActiveFilters)
        #expect(draft.query == "lighthouse")
        #expect(applied == nil)

        let didApply = try await host.activate("Apply Filters")
        #expect(didApply)
        #expect(applied == draft)
    }

    @Test func newChaptersHidesTheTrackedReadBeforeRevealAndAfterRelock() async throws {
        let fixture = try ConcealedWorkSweepFixture(screen: .insights)
        defer { fixture.cleanUp() }
        let defaults = UserDefaults.standard
        let key = "requireBiometricToReveal"
        let previous = defaults.object(forKey: key)
        defaults.set(false, forKey: key)
        defer { defaults.set(previous, forKey: key) }

        let host = try SweepWindow(root: fixture.root(for: .insights))
        defer { host.close() }
        let habits = try await host.activate("Habits")
        try #require(habits)
        let empty = "No first reads of tracked chapter updates in this period."
        let sample = "median of 1"
        let covered = try await host.read(until: empty, attempts: 12, scrolling: true)
        #expect(covered.contains(empty))
        #expect(!covered.contains(sample))

        fixture.gate.toggleRevealAll()
        fixture.setHideMature(false)
        let visible = try await host.read(until: sample, attempts: 12, scrolling: true)
        try #require(visible.contains(sample))

        fixture.setHideMature(true)
        fixture.gate.handleScenePhase(.background)
        #expect(!fixture.gate.revealAll)
        let relocked = try await host.read(until: empty, attempts: 12, scrolling: true)
        #expect(relocked.contains(empty))
        #expect(!relocked.contains(sample))
    }

    @Test(arguments: [
        LibraryFilterFacet.fandoms, .characters, .relationships, .additionalTags, .excludeTags, .authors
    ])
    func libraryFiltersHideCoveredOptionsAndDropSelections(_ facet: LibraryFilterFacet) async throws {
        let screen = ConcealedWorkSweepScreen.libraryFilters
        let fixture = try ConcealedWorkSweepFixture(screen: screen)
        defer { fixture.cleanUp() }

        // Drive the facet row's presentation state directly. The form's lazy
        // rows are unreliable activation targets in a hosted test window.
        @Bindable var picker = SweepLibraryFilterPicker()
        let presentation = LibraryFilterPickerPresentation(facet: $picker.facet, onDismiss: picker.didDismiss)
        let root = fixture.root(for: screen).environment(\.libraryFilterPicker, presentation)
        let host = try SweepWindow(root: AnyView(root))
        defer { host.close() }

        do {
            try await resetLibraryFilterHost(fixture: fixture, picker: picker, host: host)
            try await exerciseLibraryFilter(facet, fixture: fixture, picker: picker, host: host)
        } catch let failure {
            do {
                try await resetLibraryFilterHost(fixture: fixture, picker: picker, host: host)
            } catch {
                Issue.record("Could not dismiss the Library sheets during cleanup: \(error)")
            }
            throw failure
        }
        try await resetLibraryFilterHost(fixture: fixture, picker: picker, host: host)
    }

    @Test func authorsRowOpensOnlyUncoveredAuthorsAcrossRelockAndReveal() async throws {
        let fixture = try ConcealedWorkSweepFixture(screen: .libraryFilters)
        defer { fixture.cleanUp() }
        try addPublicLibraryWork(to: fixture)
        fixture.router.panel = .libraryFilters
        let host = try SweepWindow(root: fixture.root(for: .libraryFilters))
        defer { host.close() }

        try await host.waitForSheetDepth(1)
        let opened = try await host.activate("Authors, Add")
        try #require(opened)
        try await host.waitForSheetDepth(2)
        let author = ConcealedWorkSweepFixture.author
        let publicAuthor = fixture.publicWork.author
        let covered = try await host.read(until: publicAuthor, attempts: 8, minimumSheetDepth: 2)
        #expect(covered.contains(publicAuthor))
        #expect(!covered.contains(author))

        fixture.reveal()
        let choseAuthor = try await host.activate(author)
        try #require(choseAuthor)
        let selected = try await host.read(until: author, attempts: 8, minimumSheetDepth: 2)
        #expect(selected.traits[author]?.contains(.selected) == true)

        fixture.gate.handleScenePhase(.background)
        let relocked = try await host.read(until: publicAuthor, attempts: 8, minimumSheetDepth: 2)
        #expect(!relocked.contains(author))
        let closed = try await host.activate("Done")
        try #require(closed)
        try await host.waitForSheetDepth(1)
        let cleared = try await host.read(until: "Authors, Add", attempts: 8)
        #expect(cleared.accessibility.contains("Authors, Add"))
        #expect(!cleared.contains(author))

        fixture.reveal()
        let reopened = try await host.activate("Authors, Add")
        try #require(reopened)
        let restored = try await host.read(until: author, attempts: 12, minimumSheetDepth: 2)
        #expect(restored.contains(author))
        #expect(restored.traits[author]?.contains(.selected) == false)
    }

    @Test func ratingControlClearsCoveredOptionSummaryAndChipAcrossRelock() async throws {
        let fixture = try ConcealedWorkSweepFixture(screen: .libraryFilters)
        defer { fixture.cleanUp() }
        try addPublicLibraryWork(to: fixture)
        fixture.router.panel = .libraryFilters
        let host = try SweepWindow(root: fixture.root(for: .libraryFilters))
        defer { host.close() }

        try await host.waitForSheetDepth(1)
        let opened = try await host.activate("Rating, Any")
        try #require(opened)
        let general = AO3SearchFilters.Rating.general.title
        let explicit = AO3SearchFilters.Rating.explicit.title
        let covered = try await host.read(until: general, attempts: 8)
        try #require(covered.values[general] != nil)
        #expect(!covered.contains(explicit))

        fixture.reveal()
        let revealed = try await host.read(until: explicit, attempts: 8)
        let off = try #require(revealed.values[explicit])
        let choseGeneral = try await host.activate(general)
        let choseExplicit = try await host.activate(explicit)
        try #require(choseGeneral && choseExplicit)
        let chosen = try await host.read(until: explicit, attempts: 4)
        #expect(chosen.values[explicit] != nil && chosen.values[explicit] != off)
        let closed = try await host.activate("Done")
        try #require(closed)
        let selected = try await host.read(until: "Rating, General, Explicit", alsoContaining: "Clear All", attempts: 12)
        #expect(selected.accessibility.contains("Rating, General, Explicit"))
        #expect(selected.buttons[explicit] != nil)

        fixture.gate.handleScenePhase(.background)
        let relocked = try await host.read(until: "Rating, General", attempts: 8)
        #expect(relocked.accessibility.contains("Rating, General"))
        #expect(relocked.buttons[general] != nil)
        #expect(!relocked.contains(explicit))
        let reopened = try await host.activate("Rating, General")
        try #require(reopened)
        let lockedOptions = try await host.read(until: general, attempts: 8)
        #expect(!lockedOptions.contains(explicit))

        fixture.reveal()
        let revealedAgain = try await host.read(until: explicit, attempts: 8)
        #expect(revealedAgain.values[explicit] == off)
        let returned = try await host.activate("Done")
        try #require(returned)
        // The page with the choices is pushed, not a sheet. While it leaves, its own "Explicit" can still be read.
        let stillPruned = try await host.read(until: "Rating, General", without: "Done", attempts: 8)
        #expect(stillPruned.accessibility.contains("Rating, General"))
        #expect(stillPruned.buttons[explicit] == nil)
    }

    @Test func ratingRowUsesSafeSelectionEvenBeforeTheHostPrunes() async throws {
        let fixture = try ConcealedWorkSweepFixture(screen: .libraryFilters)
        defer { fixture.cleanUp() }
        try addPublicLibraryWork(to: fixture)
        var draft = LibraryFilters()
        draft.ratings = [.general, .explicit]
        fixture.reveal()
        let panel = LibraryFilterPanel(
            filters: .constant(draft), works: [fixture.work, fixture.publicWork], userTagNames: []
        )
        let host = try SweepWindow(root: fixture.root(hosting: panel))
        defer { host.close() }
        let open = try await host.read(until: "Rating, General, Explicit", attempts: 8)
        try #require(open.accessibility.contains("Rating, General, Explicit"))
        fixture.gate.handleScenePhase(.background)
        let locked = try await host.read(until: "Show 1 Work", alsoContaining: "Rating, General", attempts: 8)
        #expect(locked.accessibility.contains("Rating, General"))
        #expect(!locked.contains("Explicit"))
    }

    private func addPublicLibraryWork(to fixture: ConcealedWorkSweepFixture) throws {
        fixture.publicWork.rating = "General Audiences"
        fixture.publicWork.isSaved = true
        fixture.publicWork.hasEPUB = false
        fixture.container.mainContext.insert(fixture.publicWork)
        try fixture.container.mainContext.save()
    }

    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func libraryPanelLaysOutActualCategoryCards(_ size: DynamicTypeSize) async throws {
        let fixture = try ConcealedWorkSweepFixture(screen: .libraryFilters)
        defer { fixture.cleanUp() }
        let panel = LibraryFilterPanel(filters: .constant(.init()), works: [fixture.work], userTagNames: [])
            .dynamicTypeSize(size)
        // iPhone 17 Pro's form is narrower than three dense cards, so the panel correctly
        // wraps to two. A wide window is the width where categoryColumnCount asks for three.
        let host = try SweepWindow(
            root: fixture.root(hosting: panel),
            size: CGSize(width: 1100, height: 1500)
        )
        defer { host.close() }
        try #require(host.bounds.width >= 1100, "The hosted window stayed \(host.bounds.width) pt wide")

        let titles = ["F/F, not set", "F/M, not set", "Gen, not set"]
        let frames = try await host.frames(of: titles)
        let first = try #require(frames[titles[0]])
        let second = try #require(frames[titles[1]])
        let third = try #require(frames[titles[2]])
        if size.isAccessibilitySize {
            #expect(abs(first.midX - second.midX) < 2)
            #expect(abs(second.midX - third.midX) < 2)
            #expect(first.midY < second.midY && second.midY < third.midY)
        } else {
            #expect(abs(first.midY - second.midY) < 2)
            #expect(abs(second.midY - third.midY) < 2)
            #expect(first.midX < second.midX && second.midX < third.midX)
        }
    }

    @Test func fandomIndexKeepsCategoryTotalsInFiltersAndAllCountOnFamily() async throws {
        let fixture = try ConcealedWorkSweepFixture(screen: .library)
        defer { fixture.cleanUp() }
        let fandoms = [
            AO3Fandom(name: "Doctor Who (1963)", workCount: 4_000),
            AO3Fandom(name: "Doctor Who (2005)", workCount: 12_000),
            AO3Fandom(name: "Star Trek", workCount: 30_000)
        ]
        let index = NavigationStack {
            FandomListView(category: .init(name: "TV Shows", fandoms: []), preloadedFandoms: fandoms) { _, _ in }
        }
        let host = try SweepWindow(root: fixture.root(hosting: index))
        defer { host.close() }
        let loaded = try await host.read(until: "All 2", alsoContaining: "Doctor Who", attempts: 16)
        try #require(loaded.contains("All 2") && loaded.contains("Doctor Who"))
        let families = FandomFamily.grouped(fandoms: fandoms)
        let category = try #require(FandomSubtitle.text(
            fandomsCount: families.count, worksCount: families.reduce(0) { $0 + $1.displayedWorkCount }
        ))
        #expect(!loaded.contains(category))
        let opened = try await host.activate("Filter")
        try #require(opened)
        let filters = try await host.read(until: category, attempts: 10, minimumSheetDepth: 1)
        #expect(filters.sheetDepth == 1 && filters.contains(category))
    }

    #if DEBUG
    // `.favorites` is a Library shelf list (`LibrarySectionListView`), whose select mode lost its bottom bar for this menu (T-632).
    @Test(arguments: [ConcealedWorkSweepScreen.library, .home, .newChapters, .favorites])
    func localSelectToolbarPresentsEveryActionAndClosesExportOnRelock(
        _ screen: ConcealedWorkSweepScreen
    ) async throws {
        let fixture = try ConcealedWorkSweepFixture(screen: .home)
        defer { fixture.cleanUp() }
        fixture.work.chapters = "2/3"
        fixture.work.knownChapterCount = 1
        fixture.publicWork.chapters = "2/3"
        fixture.publicWork.knownChapterCount = 1
        try addPublicLibraryWork(to: fixture)
        if screen == .favorites {
            fixture.work.isFavorite = true
            fixture.publicWork.isFavorite = true
            try fixture.container.mainContext.save()
        }
        fixture.reveal()

        let page: AnyView = switch screen {
        case .library: AnyView(LibraryView())
        case .home: AnyView(HomeView())
        case .favorites: AnyView(NavigationStack { LibrarySectionListView(kind: .favorites) })
        default: AnyView(NavigationStack(path: .constant([true])) {
            Text("Home Dashboard")
                .navigationTitle("Home Dashboard")
                .navigationDestination(for: Bool.self) { _ in
                    HomeSectionListView(kind: .recentlyUpdated)
                }
        })
        }
        let menus = SweepMenuItems()
        let root = fixture.root(hosting: VStack(spacing: 0) {
            page.environment(\.observeToolbarMenu) { menus.observe($0) }
            SweepMenuShelf(menus: menus)
        })
        let host = try SweepWindow(root: root)
        defer { host.close() }

        try await host.press("Select", amongItems: { menus.items(of: "More") }, of: menus)
        let selectAll = try await host.activate("Select All")
        try #require(selectAll)
        let selected = try await host.read(until: "2 Selected", alsoContaining: "Deselect All", attempts: 12)
        try #require(selected.contains("2 Selected"))
        let frames = try await host.frames(of: ["Deselect All", "Actions", "Done"], scrolling: false)
        #expect(host.allInTopBar(frames, expectedCount: 3))
        #expect(selected.buttons["Done"]?.count == 1)
        if screen == .newChapters {
            #expect(selected.buttons["Home Dashboard"] == nil && selected.buttons["Back"] == nil)
        }
        // The items of the toolbar's native Actions Menu, as chosen with two works selected.
        let items = try #require(menus.items(of: "Actions") as? WorkBulkActionItems)
        let ids = items.presentations.map(\.id)
        #expect(Set(ids).count == ids.count)
        #expect(Set(ids) == [.delete, .queue, .collection, .tag, .export])
        let actions = { menus.items(of: "Actions") }

        try await verifyBulkSheets(in: host, actions: actions, menus: menus)

        // A command that lands while another sheet is up is dropped after a few
        // turns. It is not polled for and shown once that sheet closes.
        try await host.press("Add to Queue", amongItems: actions, of: menus)
        let queueOpen = try await host.read(until: "New Queue…", attempts: 24, minimumSheetDepth: 1)
        try #require(queueOpen.sheetDepth == 1 && queueOpen.contains("New Queue…"))
        try #require(items.presentations.first { $0.id == .tag }).perform()
        try await Task.sleep(for: .milliseconds(200))
        // Done must close Add to Queue itself, not a Tag sheet that replaced it.
        let stillQueue = try await host.read(until: "New Queue…", attempts: 4, minimumSheetDepth: 1)
        try #require(
            stillQueue.sheetDepth == 1 && stillQueue.contains("New Queue…") && !stillQueue.contains("New tag"),
            "Add to Queue is no longer the only sheet in front after the Tag request"
        )
        let queueClosed = try await host.activate("Done")
        try #require(queueClosed)
        try await host.waitForSheetDepth(0)
        let afterQueue = try await host.read(until: "New tag", attempts: 8)
        #expect(afterQueue.sheetDepth == 0 && !afterQueue.contains("New tag"))

        try await host.press("Delete", amongItems: actions, of: menus)
        let confirmation = try await host.read(until: "Delete 2 works?", attempts: 24)
        #expect(confirmation.contains("Delete 2 works?"))
        try await host.escape()
        try await host.waitForSheetDepth(0)
        #expect(!fixture.work.isPendingDeletion && !fixture.publicWork.isPendingDeletion)

        let export = try #require(items.presentations.first { $0.id == .export })
        try await host.press("Export EPUBs…", amongItems: actions, of: menus)
        let exportForm = try await host.read(until: "Export 1 EPUB", attempts: 24, minimumSheetDepth: 1)
        try #require(exportForm.sheetDepth == 1 && exportForm.contains("Export 1 EPUB"))
        let prepared: URL?
        if screen == .library {
            let started = try await host.activate("Export")
            try #require(started)
            let share = try await host.read(until: fixture.work.title, attempts: 24, minimumSheetDepth: 2)
            try #require(share.sheetDepth >= 2)
            let file = try preparedExport(for: fixture.work)
            prepared = try #require(file)
        } else {
            prepared = nil
        }

        fixture.gate.handleScenePhase(.background)
        try await host.waitForSheetDepth(0)
        let relocked = try await host.read(until: "1 Selected", attempts: 12)
        #expect(relocked.contains("1 Selected"))
        if let prepared { #expect(!FileManager.default.fileExists(atPath: prepared.path)) }

        // Invoke the previously offered menu action after relock, as if it
        // was already queued on the main thread when the app lost focus.
        export.perform()
        let refused = try await host.read(until: "Export Works", attempts: 4)
        #expect(refused.sheetDepth == 0 && !refused.contains("Export Works"))
        #expect(!fixture.work.isPendingDeletion)

        // Want to Read from the same pre-relock items: the public work joins,
        // the relocked one stays out.
        try #require(!fixture.publicWork.isInSavedForLaterQueue && !fixture.work.isInSavedForLaterQueue)
        try await host.press("Want to Read", amongItems: { items }, of: menus)
        for _ in 0..<50 where !fixture.publicWork.isInSavedForLaterQueue {
            try await Task.sleep(for: .milliseconds(40))
        }
        #expect(fixture.publicWork.isInSavedForLaterQueue)
        #expect(!fixture.work.isInSavedForLaterQueue)
    }

    private func verifyBulkSheets(
        in host: SweepWindow, actions: () -> Any?, menus: SweepMenuItems
    ) async throws {
        // These strings are on the sheets, not on the menu items.
        let titles: [(String, String)] = [
            ("Add to Queue", "New Queue…"),
            ("Add to Collection", "New Collection"),
            ("Tag", "New tag")
        ]
        for (item, label) in titles {
            try await host.press(item, amongItems: actions, of: menus)
            let presentation = try await host.read(until: label, attempts: 24, minimumSheetDepth: 1)
            try #require(
                presentation.sheetDepth == 1 && presentation.contains(label),
                "\(item) did not present \(label). depth \(presentation.sheetDepth) contains \(presentation.contains(label))"
            )
            let closed = try await host.activate("Done")
            try #require(closed)
            try await host.waitForSheetDepth(0)
        }
    }

    private func preparedExport(for work: SavedWork) throws -> URL? {
        let manager = FileManager.default
        let folders = try manager.contentsOfDirectory(at: manager.temporaryDirectory, includingPropertiesForKeys: nil)
        let filename = WorkEPUBExportSheet.safeFilename(title: work.title, id: work.id)
        return folders.filter { $0.lastPathComponent.hasPrefix("KudosWorkExport-") }
            .map { $0.appendingPathComponent(filename) }
            .first { manager.fileExists(atPath: $0.path) }
    }
    #endif

    @Test func capturedBulkTargetsRequireEveryWorkToRemainActionable() throws {
        let fixture = try ConcealedWorkSweepFixture(screen: .library)
        defer { fixture.cleanUp() }
        try addPublicLibraryWork(to: fixture)
        fixture.reveal()
        let selected = [fixture.publicWork, fixture.work]
        let delete = try #require(WorkBulkActionRequest.capture(.delete, from: selected, gate: fixture.gate, hideMature: true))
        let export = try #require(WorkBulkActionRequest.capture(.export, from: selected, gate: fixture.gate, hideMature: true))
        #expect(delete.targets(in: selected, gate: fixture.gate, hideMature: true)?.count == 2)
        #expect(export.works.map(\.id) == [fixture.work.id])
        #expect(export.targets(in: [fixture.publicWork], gate: fixture.gate, hideMature: true) == nil)
        fixture.gate.handleScenePhase(.background)
        #expect(delete.targets(in: selected, gate: fixture.gate, hideMature: true) == nil)
        #expect(export.targets(in: selected, gate: fixture.gate, hideMature: true) == nil)
    }

    /// The fallback fires while the sheet is still dismissing. Accepted: UIKit
    /// owes the completion, so the request (whose dismissal starts only on the
    /// handoff's last turn) keeps waiting and is delivered once it comes.
    /// Refused: the request is dropped once, and releasing that completion
    /// afterwards does not settle it a second time.
    /// Revert line (accepted): the fallback's `if accepted, presented?.isBeingDismissed == true`
    /// branch in `HandoffController.attempt`. Without it the fallback drops Tag.
    @Test(arguments: zip([3, 0], [true, false]))
    func bulkSheetHandoffSettlesOnceAroundALeavingSheet(leavesAfterReads: Int, accepts: Bool) async throws {
        let fixture = try ConcealedWorkSweepFixture(screen: .library)
        defer { fixture.cleanUp() }
        try addPublicLibraryWork(to: fixture)
        let sheet = try openLeavingSheet(fixture, leavesAfterReads: leavesAfterReads, accepts: accepts)
        defer { sheet.close() }

        sheet.handoff.offer(sheet.request)
        try await waitUntilDismissalArmed(sheet)
        sheet.timers.fireAll()
        await turnMainQueue(2)
        #expect(sheet.outcomes.values == (accepts ? [] : [nil]))
        sheet.host.shown = nil
        sheet.leaving.coordinator.completions.forEach { $0(sheet.leaving.coordinator) }
        await turnMainQueue(2)
        #expect(sheet.outcomes.values == [accepts ? sheet.request.id : nil])
        sheet.timers.fireAll()
        await turnMainQueue(2)
        #expect(sheet.outcomes.values == [accepts ? sheet.request.id : nil])
    }

    /// Revert line: `presented?.isBeingDismissed == true` in that same fallback
    /// condition. An accepted dismissal that already ended would miss the first look.
    @Test func bulkSheetHandoffFallbackDeliversWhenAnAcceptedDismissalEndsSilently() async throws {
        let fixture = try ConcealedWorkSweepFixture(screen: .library)
        defer { fixture.cleanUp() }
        try addPublicLibraryWork(to: fixture)
        let sheet = try openLeavingSheet(fixture, leavesAfterReads: 0, accepts: true)
        defer { sheet.close() }

        sheet.handoff.offer(sheet.request)
        try await waitUntilDismissalArmed(sheet)
        sheet.leaving.ended = true
        sheet.host.shown = nil
        sheet.timers.fireAll()
        await turnMainQueue(2)
        #expect(sheet.outcomes.values == [sheet.request.id])
        #expect(sheet.handoff.claims == 1)

        // The completion UIKit still owes finds the request settled.
        sheet.leaving.coordinator.completions.forEach { $0(sheet.leaving.coordinator) }
        await turnMainQueue(2)
        #expect(sheet.outcomes.values == [sheet.request.id])
        #expect(sheet.handoff.claims == 1)
        #expect(sheet.handoff.attempts == 2)
    }

    /// Revert line: `self.schedule(Self.recoveryDelay, proceed)`. An accepted
    /// dismissal still active at the cap needs one last look even without its completion.
    @Test(arguments: [true, false])
    func bulkSheetHandoffSettlesAfterAnAcceptedDismissalOutlastsTheCap(endsSilently: Bool) async throws {
        let fixture = try ConcealedWorkSweepFixture(screen: .library)
        defer { fixture.cleanUp() }
        try addPublicLibraryWork(to: fixture)
        let sheet = try openLeavingSheet(fixture, leavesAfterReads: 0, accepts: true)
        defer { sheet.close() }

        sheet.handoff.offer(sheet.request)
        try await waitUntilDismissalArmed(sheet)
        sheet.timers.fireAll()
        await turnMainQueue(2)
        #expect(sheet.outcomes.values.isEmpty)
        try #require(sheet.timers.delays.count == 2)
        #expect(sheet.timers.delays.reduce(0, +) <= 1.25)

        if endsSilently { sheet.host.shown = nil }
        sheet.timers.fireAll()
        await turnMainQueue(2)
        let expected = [endsSilently ? sheet.request.id : nil]
        #expect(sheet.outcomes.values == expected)
        #expect(sheet.timers.delays.count == 2)

        sheet.leaving.coordinator.completions.forEach { $0(sheet.leaving.coordinator) }
        await turnMainQueue(2)
        #expect(sheet.outcomes.values == expected)
        #expect(sheet.handoff.claims == 1)
        #expect(sheet.handoff.attempts == 2)
    }

    /// Revert line: `if window == nil { onDetach?() }` in `HostView.didMoveToWindow`.
    /// A brief detachment would then let the old completion open after reattachment.
    @Test func bulkSheetHandoffDropsAnAcceptedCommandWhenTheHostDetaches() async throws {
        let fixture = try ConcealedWorkSweepFixture(screen: .library)
        defer { fixture.cleanUp() }
        try addPublicLibraryWork(to: fixture)
        let sheet = try openLeavingSheet(fixture, leavesAfterReads: 0, accepts: true)
        defer { sheet.close() }

        sheet.handoff.offer(sheet.request)
        try await waitUntilDismissalArmed(sheet)
        let completion = try #require(sheet.leaving.coordinator.completions.first)
        let handoffView = try #require(sheet.handoff.viewIfLoaded)
        try #require(handoffView.window === sheet.window)
        handoffView.removeFromSuperview()
        try #require(handoffView.window == nil)
        sheet.host.view.addSubview(handoffView)
        try #require(handoffView.window === sheet.window)
        sheet.handoff.offer(sheet.request)

        sheet.host.shown = nil
        completion(sheet.leaving.coordinator)
        sheet.timers.fireAll()
        await turnMainQueue(2)
        #expect(sheet.outcomes.values == [nil])
        #expect(sheet.handoff.claims == 0)
    }

    /// Revert line: `schedule(...)` in `HandoffController.attempt`. An immediate
    /// main-queue retry in its place drops the request before this dismissal finishes.
    @Test func bulkSheetHandoffDeliversAfterImmediateRetriesWouldHaveDropped() async throws {
        let fixture = try ConcealedWorkSweepFixture(screen: .library)
        defer { fixture.cleanUp() }
        try addPublicLibraryWork(to: fixture)
        let sheet = try openLeavingSheet(fixture, leavesAfterReads: 0, accepts: false)
        defer { sheet.close() }

        sheet.handoff.offer(sheet.request)
        try await waitUntilDismissalArmed(sheet)
        // More main-queue turns than the old budget of four. The fallback is
        // held by the test, so the request is still waiting.
        await turnMainQueue(8)
        #expect(sheet.outcomes.values.isEmpty)
        #expect(sheet.handoff.attempts == 1)

        sheet.host.shown = nil
        sheet.leaving.coordinator.completions.forEach { $0(sheet.leaving.coordinator) }
        await turnMainQueue(2)
        sheet.timers.fireAll()
        await turnMainQueue(2)
        #expect(sheet.outcomes.values == [sheet.request.id])
        #expect(sheet.handoff.claims == 1)
        #expect(sheet.handoff.attempts == 2)
    }

    /// Revert line: `guard continuation == token` in `HandoffController.claim`.
    /// Without it the completion and the fallback each enqueue a look.
    @Test func bulkSheetHandoffTakesOneContinuationWhenCompletionAndFallbackBothFire() async throws {
        let fixture = try ConcealedWorkSweepFixture(screen: .library)
        defer { fixture.cleanUp() }
        try addPublicLibraryWork(to: fixture)
        let sheet = try openLeavingSheet(fixture, leavesAfterReads: 0, accepts: false)
        defer { sheet.close() }

        sheet.handoff.offer(sheet.request)
        try await waitUntilDismissalArmed(sheet)
        sheet.host.shown = nil
        // Both run before either follow-up look, while the request is still current.
        sheet.leaving.coordinator.completions.forEach { $0(sheet.leaving.coordinator) }
        sheet.timers.fireAll()
        #expect(sheet.handoff.claims == 1)

        await turnMainQueue(2)
        #expect(sheet.outcomes.values == [sheet.request.id])
        #expect(sheet.handoff.claims == 1)
        #expect(sheet.handoff.attempts == 2)
    }

    /// Revert line: the completion passed to `animate(alongsideTransition:completion:)`.
    /// UIKit may return false and still call it. Passing nil delivers nothing here.
    @Test func bulkSheetHandoffDeliversWhenRefusedRegistrationCompletesLater() async throws {
        let fixture = try ConcealedWorkSweepFixture(screen: .library)
        defer { fixture.cleanUp() }
        try addPublicLibraryWork(to: fixture)
        let sheet = try openLeavingSheet(fixture, leavesAfterReads: 0, accepts: false)
        defer { sheet.close() }
        try #require(!sheet.leaving.coordinator.accepts)

        sheet.handoff.offer(sheet.request)
        try await waitUntilDismissalArmed(sheet)
        try #require(sheet.leaving.coordinator.completions.count == 1)
        await turnMainQueue(8)
        #expect(sheet.outcomes.values.isEmpty)

        sheet.host.shown = nil
        sheet.leaving.coordinator.completions[0](sheet.leaving.coordinator)
        await turnMainQueue(2)
        #expect(sheet.outcomes.values == [sheet.request.id])
        #expect(sheet.handoff.claims == 1)

        sheet.timers.fireAll()
        await turnMainQueue(2)
        #expect(sheet.outcomes.values == [sheet.request.id])
        #expect(sheet.handoff.claims == 1)
        #expect(sheet.handoff.attempts == 2)
    }

    /// Revert line: `static let fallbackDelay: TimeInterval = 1`. A longer delay,
    /// or one taken from the transition's duration again, fails here: a refused
    /// dismissal that reports 5 s still gets its fallback at one second, and it drops.
    @Test(arguments: [0.3, 5.0])
    func bulkSheetHandoffFallbackFiresAtTheCap(transitionDuration: TimeInterval) async throws {
        let fixture = try ConcealedWorkSweepFixture(screen: .library)
        defer { fixture.cleanUp() }
        try addPublicLibraryWork(to: fixture)
        let sheet = try openLeavingSheet(
            fixture, leavesAfterReads: 0, accepts: false, transitionDuration: transitionDuration
        )
        defer { sheet.close() }

        sheet.handoff.offer(sheet.request)
        try await waitUntilDismissalArmed(sheet)
        #expect(sheet.timers.delays == [1])
        sheet.timers.fireAll()
        await turnMainQueue(2)
        #expect(sheet.outcomes.values == [nil])
    }

    private func openLeavingSheet(
        _ fixture: ConcealedWorkSweepFixture, leavesAfterReads: Int, accepts: Bool,
        transitionDuration: TimeInterval = 0.3
    ) throws -> LeavingSheet {
        let request = try #require(
            WorkBulkActionRequest.capture(.tag, from: [fixture.publicWork], gate: fixture.gate, hideMature: true)
        )
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let root = UIViewController()
        let host = SheetHost()
        window.rootViewController = root
        window.isHidden = false
        root.addChild(host)
        root.view.addSubview(host.view)
        host.didMove(toParent: root)
        let handoff = BulkSheetHandoff.HandoffController()
        root.view.addSubview(handoff.view)
        let outcomes = HandoffIDs()
        handoff.finish = { outcomes.values.append($0?.id) }
        let timers = HandoffTimers()
        handoff.schedule = { delay, work in timers.hold(delay, work) }
        let leaving = LeavingController(
            leavesAfterReads: leavesAfterReads, accepts: accepts, transitionDuration: transitionDuration
        )
        host.shown = leaving
        return LeavingSheet(
            window: window, host: host, handoff: handoff, leaving: leaving, request: request,
            outcomes: outcomes, timers: timers
        )
    }

    /// Counted in main-queue turns, not time: each look is one turn, so the
    /// fallback is scheduled within the handoff's budget or never.
    private func waitUntilDismissalArmed(_ sheet: LeavingSheet) async throws {
        for _ in 0...BulkSheetHandoff.HandoffController.turns where sheet.timers.delays.isEmpty {
            await turnMainQueue(1)
        }
        try #require(sheet.timers.delays.count == 1)
    }

    /// One main-queue turn each, so a handoff that retries immediately has run
    /// and one waiting on its held fallback has not.
    private func turnMainQueue(_ times: Int) async {
        for _ in 0..<times {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                DispatchQueue.main.async { continuation.resume() }
            }
        }
    }

    private func exerciseLibraryFilter(
        _ facet: LibraryFilterFacet, fixture: ConcealedWorkSweepFixture,
        picker: SweepLibraryFilterPicker, host: SweepWindow
    ) async throws {
        let screen = ConcealedWorkSweepScreen.libraryFilters
        let value = switch facet {
        case .fandoms: ConcealedWorkSweepFixture.fandom
        case .characters: ConcealedWorkSweepFixture.character
        case .relationships: ConcealedWorkSweepFixture.relationship
        case .additionalTags, .excludeTags: ConcealedWorkSweepFixture.tag
        case .authors: ConcealedWorkSweepFixture.author
        case .userTags: "Unused user tag"
        }

        fixture.router.panel = .libraryFilters
        try await host.waitForSheetDepth(1)
        let panel = try await host.read(until: "Show 1 Work", attempts: 8, minimumSheetDepth: 1)
        try #require(panel.sheetDepth == 1 && panel.contains("Show 1 Work"))
        #expect(!panel.contains("Clear All"), "The case must start with fresh Library filters")
        check(panel, for: ConcealedWorkSweepFixture.markers, screen: screen, phase: "initial panel")

        picker.facet = facet
        try await host.waitForSheetDepth(2)
        let emptyCopy = "Your Library has no \(facet.rawValue.lowercased()) yet."
        let covered = try await host.read(until: emptyCopy, attempts: 8, minimumSheetDepth: 2)
        #expect(covered.sheetDepth == 2 && covered.contains(emptyCopy))
        check(covered, for: ConcealedWorkSweepFixture.markers, screen: screen, phase: "\(facet.rawValue) concealed")

        fixture.reveal()
        let revealed = try await host.read(until: value, attempts: 8, minimumSheetDepth: 2)
        try #require(revealed.sheetDepth == 2 && revealed.contains(value))
        let choseOption = try await host.activate(value)
        try #require(choseOption, "Could not select \(facet.rawValue) from the revealed picker")
        try await dismissLibraryPicker(picker, in: host)
        let resultCount = facet == .excludeTags ? "Show 0 Works" : "Show 1 Work"
        let selected = try await host.read(until: value, alsoContaining: resultCount, attempts: 8, minimumSheetDepth: 1)
        try #require(selected.sheetDepth == 1 && selected.contains(value) && selected.contains(resultCount))

        picker.facet = facet
        try await host.waitForSheetDepth(2)
        let reopened = try await host.read(until: value, attempts: 8, minimumSheetDepth: 2)
        try #require(reopened.sheetDepth == 2 && reopened.contains(value))

        fixture.gate.handleScenePhase(.background)
        let lockedPicker = try await host.read(until: emptyCopy, attempts: 8, minimumSheetDepth: 2)
        #expect(lockedPicker.sheetDepth == 2 && lockedPicker.contains(emptyCopy))
        check(lockedPicker, for: ConcealedWorkSweepFixture.markers, screen: screen, phase: "\(facet.rawValue) relocked")
        try await dismissLibraryPicker(picker, in: host)
        let lockedPanel = try await host.read(until: "Show 1 Work", attempts: 8, minimumSheetDepth: 1)
        #expect(lockedPanel.sheetDepth == 1 && lockedPanel.contains("Show 1 Work"))
        check(lockedPanel, for: ConcealedWorkSweepFixture.markers, screen: screen, phase: "panel relocked")

        fixture.reveal()
        picker.facet = facet
        try await host.waitForSheetDepth(2)
        let restored = try await host.read(until: value, attempts: 8, minimumSheetDepth: 2)
        try #require(restored.sheetDepth == 2 && restored.contains(value))
        try await dismissLibraryPicker(picker, in: host)
        let restoredPanel = try await host.read(until: "Show 1 Work", attempts: 8, minimumSheetDepth: 1)
        #expect(restoredPanel.sheetDepth == 1 && restoredPanel.contains("Show 1 Work"))
        // The picker just showed the restored option. Its name in the panel
        // would mean relock hid the selection without clearing it.
        check(restoredPanel, for: ConcealedWorkSweepFixture.markers, screen: screen, phase: "after a second reveal")
    }

    private func dismissLibraryPicker(_ picker: SweepLibraryFilterPicker, in host: SweepWindow) async throws {
        let dismissals = picker.dismissals
        picker.facet = nil
        // Seeing the Filters panel is insufficient. SwiftUI can still be
        // completing the old sheet and reset the binding after a reopen.
        try await host.waitForSheetDepth(1, after: { picker.dismissals > dismissals })
        try #require(picker.facet == nil)
    }

    private func resetLibraryFilterHost(
        fixture: ConcealedWorkSweepFixture, picker: SweepLibraryFilterPicker, host: SweepWindow
    ) async throws {
        picker.facet = nil
        fixture.router.panel = .none
        fixture.gate.clearReveals()
        try await host.waitForSheetDepth(0)
    }

    @Test(arguments: [
        ConcealedWorkSweepScreen.readingNow, .homeReadingNow, .collection, .queue
    ])
    func sectionFiltersDropTheSelectionAfterRelock(_ screen: ConcealedWorkSweepScreen) async throws {
        try await exerciseSectionFilter(screen, mode: .obscure)
    }

    @Test
    func queueFiltersDropTheSelectionInHideMode() async throws {
        try await exerciseSectionFilter(.queue, mode: .hide)
    }

    private func exerciseSectionFilter(_ screen: ConcealedWorkSweepScreen, mode: MaturePrivacyMode) async throws {
        let fixture = try ConcealedWorkSweepFixture(screen: screen, mode: mode)
        defer { fixture.cleanUp() }
        @Bindable var picker = SweepLibraryFilterPicker()
        let presentation = LibraryFilterPickerPresentation(facet: $picker.facet, onDismiss: picker.didDismiss)
        let host = try SweepWindow(root: AnyView(fixture.root(for: screen).environment(\.libraryFilterPicker, presentation)))
        defer { host.close() }

        let value = ConcealedWorkSweepFixture.fandom
        fixture.reveal()
        try await activateFilterControl("Filter", in: host, reaching: 1)
        try await selectFandom(value, picker: picker, in: host)
        let selected = try await host.read(until: value, alsoContaining: "Show 1 Work", attempts: 12, minimumSheetDepth: 1)
        try #require(selected.sheetDepth == 1 && selected.contains(value) && selected.contains("Show 1 Work"))
        try await activateFilterControl("Show 1 Work", in: host, reaching: 0)
        if screen != .collection {
            let rail = try await host.read(until: value, attempts: 10)
            try #require(rail.contains(value), "\(screen) did not draw the selected facet chip")
        }

        fixture.gate.handleScenePhase(.background)
        let anchor = mode == .obscure ? "Hidden mature work" : nil
        let locked = try await host.read(until: anchor, attempts: 10)
        if let anchor { #expect(locked.contains(anchor)) }
        check(locked, for: ConcealedWorkSweepFixture.markers, screen: screen, phase: "page relocked")

        // A second reveal makes the option available again. It must not make
        // the previous selection reappear on the opened panel.
        fixture.reveal()
        try await activateFilterControl("Filter", in: host, reaching: 1)
        let restored = try await host.read(until: "Show 1 Work", attempts: 10, minimumSheetDepth: 1)
        try #require(restored.sheetDepth == 1 && restored.contains("Show 1 Work"))
        check(restored, for: ConcealedWorkSweepFixture.markers, screen: screen, phase: "panel after second reveal")
        try await activateFilterControl("Show 1 Work", in: host, reaching: 0)
    }

    @Test
    func blurCountsOnlyUncoveredMatchesForASharedFacet() async throws {
        let screen = ConcealedWorkSweepScreen.sharedFacetCount
        let fixture = try ConcealedWorkSweepFixture(screen: screen)
        defer { fixture.cleanUp() }
        @Bindable var picker = SweepLibraryFilterPicker()
        let presentation = LibraryFilterPickerPresentation(facet: $picker.facet, onDismiss: picker.didDismiss)
        let host = try SweepWindow(root: AnyView(fixture.root(for: screen).environment(\.libraryFilterPicker, presentation)))
        defer { host.close() }

        fixture.router.panel = .libraryFilters
        try await host.waitForSheetDepth(1)
        let unfiltered = try await host.read(until: "Show 2 Works", attempts: 10, minimumSheetDepth: 1)
        try #require(unfiltered.contains("Show 2 Works"))

        let value = ConcealedWorkSweepFixture.sharedFandom
        try await selectFandom(value, picker: picker, in: host)
        let covered = try await host.read(until: value, alsoContaining: "Show 1 Work", attempts: 10, minimumSheetDepth: 1)
        #expect(covered.contains("Show 1 Work") && covered.contains(value))

        fixture.reveal()
        let revealed = try await host.read(until: "Show 2 Works", attempts: 10, minimumSheetDepth: 1)
        try #require(revealed.contains("Show 2 Works"))

        fixture.gate.handleScenePhase(.background)
        let relocked = try await host.read(until: value, alsoContaining: "Show 1 Work", attempts: 10, minimumSheetDepth: 1)
        #expect(relocked.contains("Show 1 Work") && relocked.contains(value))
        check(relocked, for: ConcealedWorkSweepFixture.markers, screen: screen, phase: "shared facet relocked")
        fixture.router.panel = .none
        try await host.waitForSheetDepth(0)
        let results = try await host.read(until: fixture.publicWork.title, attempts: 10)
        try #require(results.contains(fixture.publicWork.title))
        #expect(!results.contains("Hidden mature work"), "A covered work answered the named filter")
    }

    private func selectFandom(
        _ value: String, picker: SweepLibraryFilterPicker, in host: SweepWindow
    ) async throws {
        picker.facet = .fandoms
        try await host.waitForSheetDepth(2)
        let options = try await host.read(until: value, attempts: 10, minimumSheetDepth: 2)
        try #require(options.contains(value))
        let selected = try await host.activate(value)
        try #require(selected, "Could not select the visible fandom")
        try await dismissLibraryPicker(picker, in: host)
    }

    private func activateFilterControl(_ label: String, in host: SweepWindow, reaching depth: Int) async throws {
        let activated = try await host.activate(label)
        try #require(activated, "Could not activate \(label)")
        try await host.waitForSheetDepth(depth)
    }

    @Test
    func localFandomChipsUseOnlyUncoveredWorks() async throws {
        let screen = ConcealedWorkSweepScreen.localFandomChips
        let fixture = try ConcealedWorkSweepFixture(screen: screen)
        defer { fixture.cleanUp() }
        let host = try SweepWindow(root: fixture.root(for: screen))
        defer { host.close() }

        try await host.enterText("Fandom 77", in: "Library and AO3")
        let shared = ConcealedWorkSweepFixture.sharedFandom
        let oneWork = "Fandom: \(shared), 1 work"
        let twoWorks = "Fandom: \(shared), 2 works"
        let covered = try await host.read(until: oneWork, attempts: 20)
        #expect(covered.contains(oneWork))
        check(covered, for: ConcealedWorkSweepFixture.markers, screen: screen, phase: "chips while covered")

        fixture.reveal()
        let fandomChip = "Fandom: \(ConcealedWorkSweepFixture.fandom), 1 work"
        let revealed = try await host.read(until: fandomChip, alsoContaining: twoWorks, attempts: 20)
        try #require(revealed.contains(fandomChip) && revealed.contains(twoWorks))

        fixture.gate.handleScenePhase(.background)
        let locked = try await host.read(until: oneWork, attempts: 20)
        #expect(locked.contains(oneWork))
        check(locked, for: ConcealedWorkSweepFixture.markers, screen: screen, phase: "chips after relock")
    }

    /// T-630: Browse root (Jump Back In + category cards) must exclude covered
    /// Explicit and undetermined-rating works in Blur as well as Hide, restore
    /// them on reveal, and drop them again on relock without disturbing General works.
    /// Revert line: `gate.worksExposingMetadata(in: works, enabled: hideMature)`
    /// in `MediaBrowserView.librarySnapshots` (`MediaBrowserView.swift`).
    @Test(arguments: [
        (MaturePrivacyMode.obscure, false),
        (.obscure, true),
        (.hide, false)
    ])
    func browseRootExcludesCoveredWorksFromJumpBackInAndCounts(
        _ mode: MaturePrivacyMode, unrated: Bool
    ) async throws {
        let screen = ConcealedWorkSweepScreen.browseRoot
        let fixture = try ConcealedWorkSweepFixture(screen: screen, mode: mode)
        defer { fixture.cleanUp() }
        if unrated {
            fixture.work.ao3WorkID = fixture.remote.id
            fixture.work.rating = ""
            try fixture.container.mainContext.save()
        }

        let host = try SweepWindow(root: fixture.root(for: screen))
        defer { host.close() }

        let publicChip = "\(ConcealedWorkSweepFixture.sharedFandom), TV Shows, favourite"
        let coveredChip = "\(ConcealedWorkSweepFixture.fandom), TV Shows, favourite"
        let covered = try await host.read(until: publicChip, alsoContaining: "1 downloaded", attempts: 24)
        try #require(covered.contains(publicChip) && covered.contains("1 downloaded"))
        check(
            covered,
            for: ConcealedWorkSweepFixture.markers + ["2 downloaded"],
            screen: screen,
            phase: "browse root covered"
        )

        fixture.reveal()
        let revealed = try await host.read(until: coveredChip, alsoContaining: "2 downloaded", attempts: 24)
        #expect(revealed.contains(coveredChip))
        #expect(revealed.contains("2 downloaded"))
        #expect(revealed.contains("\(ConcealedWorkSweepFixture.fandom), 100 works, you have read from this fandom"))

        fixture.gate.handleScenePhase(.background)
        let relocked = try await host.read(until: publicChip, alsoContaining: "1 downloaded", attempts: 24)
        #expect(relocked.contains(publicChip))
        #expect(relocked.contains("1 downloaded"))
        check(
            relocked,
            for: ConcealedWorkSweepFixture.markers + ["2 downloaded"],
            screen: screen,
            phase: "browse root relocked"
        )
    }

    /// T-630: Browse fandom list must not mark a covered work's fandom favourite,
    /// count its download, or retain it under Favourited Only across relock in
    /// Blur or Hide.
    /// Revert line: `gate.worksExposingMetadata(in: works, enabled: hideMature)`
    /// in `FandomListView.libraryIndex` (`FandomListView.swift`).
    @Test(arguments: [MaturePrivacyMode.obscure, .hide])
    func browseFandomListExcludesCoveredWorksFromFavouritesAndCounts(_ mode: MaturePrivacyMode) async throws {
        let screen = ConcealedWorkSweepScreen.browseFandomList
        let fixture = try ConcealedWorkSweepFixture(screen: screen, mode: mode)
        defer { fixture.cleanUp() }

        let host = try SweepWindow(root: fixture.root(for: screen))
        defer { host.close() }

        let publicOneDownload = "1,000 works · 1 downloaded"
        let publicTwoDownloads = "1,000 works · 2 downloaded"
        let coveredDownload = "500 works · 1 downloaded"
        let forbiddenCovered = ["Favourites", "Favourite", coveredDownload, publicTwoDownloads]

        let covered = try await host.read(until: publicOneDownload, alsoContaining: "500 works", attempts: 20)
        try #require(covered.contains(publicOneDownload) && covered.contains("500 works"))
        check(covered, for: forbiddenCovered, screen: screen, phase: "fandom list covered")

        fixture.reveal()
        let revealed = try await host.read(until: coveredDownload, alsoContaining: publicTwoDownloads, attempts: 20)
        #expect(revealed.contains("Favourites"))
        #expect(revealed.contains("Favourite"))
        #expect(revealed.contains(coveredDownload))
        #expect(revealed.contains(publicTwoDownloads))

        // Enable Favourited Only while revealed so relock must also drop the
        // filtered fandom rows immediately.
        let openedFilter = try await host.activate("Filter")
        try #require(openedFilter)
        let sheet = try await host.read(until: "Show 2 tags", attempts: 12, minimumSheetDepth: 1)
        try #require(sheet.contains("Show 2 tags"))
        var toggled = try await host.activate("Favourited Only, 2 tags")
        if !toggled {
            toggled = try await host.activate("Favourited Only")
        }
        try #require(toggled, "Could not toggle Favourited Only in FandomListFilterSheet")
        let applied = try await host.activate("Show 2 tags")
        try #require(applied)
        try await host.waitForSheetDepth(0)
        let filteredRevealed = try await host.read(until: coveredDownload, attempts: 12)
        try #require(filteredRevealed.contains(coveredDownload))

        fixture.gate.handleScenePhase(.background)
        let relockedFiltered = try await host.read(until: "No matching fandoms", attempts: 16)
        #expect(relockedFiltered.contains("No matching fandoms"))
        #expect(!relockedFiltered.accessibility.contains("Favourite"))
        check(
            relockedFiltered,
            for: ConcealedWorkSweepFixture.markers + ["Favourites", coveredDownload, publicTwoDownloads],
            screen: screen,
            phase: "fandom list filtered relocked"
        )

        let cleared = try await host.activate("Clear Search and Filters")
        try #require(cleared)
        let relocked = try await host.read(until: publicOneDownload, alsoContaining: "500 works", attempts: 16)
        #expect(relocked.contains(publicOneDownload))
        check(relocked, for: forbiddenCovered, screen: screen, phase: "fandom list relocked")
    }

    @Test(arguments: [MaturePrivacyMode.obscure, .hide], ["Concealed Title", "Concealed Author"])
    func queueSearchIgnoresCoveredMembers(_ mode: MaturePrivacyMode, query: String) async throws {
        let screen = ConcealedWorkSweepScreen.queueOrganizerSearch
        let fixture = try ConcealedWorkSweepFixture(screen: screen, mode: mode)
        defer { fixture.cleanUp() }
        let host = try SweepWindow(root: fixture.root(for: screen))
        defer { host.close() }

        let queue = ConcealedWorkSweepFixture.queueName
        let initial = try await host.read(until: queue, attempts: 10)
        try #require(initial.contains(queue))
        try await host.enterText(query, in: "Search queues")
        let noMatch = "No matching queues"
        let covered = try await host.read(until: noMatch, attempts: 12)
        #expect(covered.contains(noMatch) && !covered.contains(queue))

        fixture.reveal()
        let revealed = try await host.read(until: queue, attempts: 12)
        try #require(revealed.contains(queue) && !revealed.contains(noMatch))

        fixture.gate.handleScenePhase(.background)
        let relocked = try await host.read(until: noMatch, attempts: 12)
        #expect(relocked.contains(noMatch) && !relocked.contains(queue))
    }

    @Test(arguments: [MaturePrivacyMode.obscure, .hide], ["Concealed Title", "Concealed Tag"])
    func localSearchIgnoresCoveredWork(_ mode: MaturePrivacyMode, query: String) async throws {
        let screen = ConcealedWorkSweepScreen.localSearchQueries
        let fixture = try ConcealedWorkSweepFixture(screen: screen, mode: mode)
        defer { fixture.cleanUp() }

        // A collection's own name can match independently of its member. The
        // chip confirms that the debounced results have reached the screen.
        fixture.collection.name = "Search probe \(query)"
        try fixture.container.mainContext.save()
        let chip = "Collection: \(fixture.collection.name)"
        let host = try SweepWindow(root: fixture.root(for: screen))
        defer { host.close() }

        try await host.enterText(query, in: "Library and AO3")
        let forbidden = ConcealedWorkSweepFixture.markers + ["In your library", "Hidden mature work", "Tap to Reveal"]
        let covered = try await host.read(until: chip, attempts: 20)
        try #require(covered.contains(chip))
        check(covered, for: forbidden, screen: screen, phase: "query while covered")

        fixture.reveal()
        let title = ConcealedWorkSweepFixture.title
        let revealed = try await host.read(until: title, attempts: 20)
        try #require(revealed.contains(title))

        fixture.gate.handleScenePhase(.background)
        let relocked = try await host.read(until: chip, attempts: 20)
        try #require(relocked.contains(chip))
        check(relocked, for: forbidden, screen: screen, phase: "query after relock")
    }

    @Test(arguments: [MaturePrivacyMode.obscure, .hide])
    func sparseCoveredWorksDoNotTakeLocalSearchSlots(_ mode: MaturePrivacyMode) async throws {
        let screen = ConcealedWorkSweepScreen.localSearchQueries
        let fixture = try ConcealedWorkSweepFixture(screen: screen, mode: mode)
        defer { fixture.cleanUp() }

        let query = "Search Lantern"
        let context = fixture.container.mainContext
        let visible = SavedWork(title: "Open \(query) Shelf", author: "Public author")
        visible.dateAdded = .distantPast
        visible.rating = "General Audiences"
        context.insert(visible)
        WorkSearchIndex.reindex(visible)
        // Newer matching copies with undetermined ratings would fill the 20
        // result slots if Search dropped covered rows only after matching.
        for offset in 0..<20 {
            let covered = SavedWork(title: "\(query) \(offset)", author: "Covered author")
            covered.ao3WorkID = fixture.remote.id + 1 + offset
            context.insert(covered)
            WorkSearchIndex.reindex(covered)
        }
        try context.save()

        let host = try SweepWindow(root: fixture.root(for: screen))
        defer { host.close() }
        try await host.enterText(query, in: "Library and AO3")
        let results = try await host.read(until: visible.title, attempts: 20)
        #expect(results.contains(visible.title))
        #expect(!results.contains("Hidden mature work"))
    }

    // Positive controls for the scanner. The drawn Text is absent from accessibility,
    // and the VoiceOver data is absent from the painted text.
    @Test
    func observesPaintedTextAndVoiceOverMetadata() async throws {
        let host = try SweepWindow(root: AnyView(VStack {
            VStack(alignment: .leading, spacing: 0) {
                Text("ZZQ Painted")
                Text("Text 7741")
            }
            .font(.title2)
            .accessibilityHidden(true)
            UILabelProbe()
                .frame(height: 35)
                .accessibilityHidden(true)
            Button("VoiceOver control") {}
                .accessibilityLabel("ZZQ Spoken Label 7742")
                .accessibilityValue("ZZQ Spoken Value 7743")
                .accessibilityHint("ZZQ Spoken Hint 7744")
        }))
        defer { host.close() }

        let surface = try await host.read(until: "ZZQ Spoken Hint 7744", attempts: 3)
        #expect(surface.paint.contains("ZZQ Painted Text 7741"))
        #expect(surface.labels.contains("ZZQ UIKit Label 7745"))
        #expect(surface.accessibility.contains("ZZQ Spoken Label 7742"))
        #expect(surface.accessibility.contains("ZZQ Spoken Value 7743"))
        #expect(surface.accessibility.contains("ZZQ Spoken Hint 7744"))
    }

    /// T-633 (1): the List-style queue row must agree with the queue card and
    /// queue page in Blur and Hide — never reporting "next up 2" or "all 1 kept
    /// offline" for a queue that also holds a covered work.
    /// Revert line: `Text(population.planFacts())` / `population.progressLegend`
    /// in `LibraryQueueLedgerRow.body` (`LibraryShelfChrome.swift`).
    @Test func queueLedgerRowMatchesCardAndQueuePageInBlurAndHide() async throws {
        let fixture = try ConcealedWorkSweepFixture(screen: .libraryQueueLedger, mode: .obscure)
        defer { fixture.cleanUp() }

        let context = fixture.container.mainContext
        fixture.work.lastReadDate = nil
        fixture.work.readiumLocator = ""
        fixture.work.isFinished = false
        fixture.work.hasEPUB = true

        let finished = SavedWork(title: "Finished Public Work", author: "Public Author")
        finished.rating = "General Audiences"
        finished.wordCount = 10_000
        finished.isFinished = true
        finished.hasEPUB = true
        finished.lastTagRefreshAttemptAt = .now
        context.insert(finished)
        let finishedURL = finished.fileURL
        try FileManager.default.createDirectory(
            at: finishedURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data("stub".utf8).write(to: finishedURL, options: .atomic)
        defer { try? FileManager.default.removeItem(at: finishedURL) }

        let unread = SavedWork(title: "Unread Public Work", author: "Public Author")
        unread.rating = "General Audiences"
        unread.wordCount = 10_000
        unread.hasEPUB = false
        unread.lastTagRefreshAttemptAt = .now
        context.insert(unread)

        let finishedMembership = ReadingQueueMembership(queue: fixture.queue, work: finished, sortOrderInQueue: 1)
        let unreadMembership = ReadingQueueMembership(queue: fixture.queue, work: unread, sortOrderInQueue: 2)
        context.insert(finishedMembership)
        context.insert(unreadMembership)
        try context.save()

        let cardHost = try SweepWindow(root: fixture.root(hosting: ReadingQueueCard(queue: fixture.queue)))
        let cardSurface = try await cardHost.read(until: "3 works · 1 offline", attempts: 8)
        cardHost.close()
        #expect(cardSurface.contains("3 works · 1 offline"))

        let ledgerHost = try SweepWindow(root: fixture.root(hosting: LibraryQueueLedgerRow(queue: fixture.queue)))
        let ledgerSurface = try await ledgerHost.read(until: "3 works · 1 offline", attempts: 8)
        ledgerHost.close()
        #expect(ledgerSurface.contains("3 works · 1 offline"))
        #expect(ledgerSurface.contains("1 finished · 1 to go"))
        check(
            ledgerSurface,
            for: ["next up", "1 of 2 kept offline", "all 1 kept offline", "all offline"]
                + fixture.forbiddenReadingTimes(for: .libraryQueueLedger),
            screen: .libraryQueueLedger,
            phase: "mixed blur 3 works"
        )

        // Drop the unread work so only [covered explicit, offline finished general] remain.
        context.delete(unreadMembership)
        try context.save()

        let twoCardHost = try SweepWindow(root: fixture.root(hosting: ReadingQueueCard(queue: fixture.queue)))
        let twoCard = try await twoCardHost.read(until: "2 works · 1 offline", attempts: 8)
        twoCardHost.close()
        #expect(twoCard.contains("2 works · 1 offline"))

        let twoLedgerHost = try SweepWindow(root: fixture.root(hosting: LibraryQueueLedgerRow(queue: fixture.queue)))
        let twoLedger = try await twoLedgerHost.read(until: "2 works · 1 offline", attempts: 8)
        twoLedgerHost.close()
        #expect(twoLedger.contains("2 works · 1 offline"))
        #expect(twoLedger.contains("1 finished"))
        check(
            twoLedger,
            for: ["next up", "all 1 kept offline", "all offline"],
            screen: .libraryQueueLedger,
            phase: "mixed blur 2 works"
        )

        // Hide mode with only the covered work: both card and ledger row say "No works yet".
        let hideFixture = try ConcealedWorkSweepFixture(screen: .libraryQueueLedger, mode: .hide)
        defer { hideFixture.cleanUp() }

        let hideCardHost = try SweepWindow(root: hideFixture.root(hosting: ReadingQueueCard(queue: hideFixture.queue)))
        let hideCard = try await hideCardHost.read(until: "No works yet", attempts: 8)
        hideCardHost.close()
        #expect(hideCard.contains("No works yet"))

        let hideLedgerHost = try SweepWindow(
            root: hideFixture.root(hosting: LibraryQueueLedgerRow(queue: hideFixture.queue))
        )
        let hideLedger = try await hideLedgerHost.read(until: "No works yet", attempts: 8)
        hideLedgerHost.close()
        #expect(hideLedger.contains("No works yet"))
        check(hideLedger, for: ["0 works", "1 work"], screen: .libraryQueueLedger, phase: "hide empty")
    }

    #if DEBUG
    /// T-633 (2): section pages must run `keepingUncoveredWorkFacets` at most once
    /// per body evaluation when a work facet is set — including on Reading Now
    /// (`LibraryCompletionPills`) and when `LibraryFilterCollisionCard` reads
    /// `filterPanelSelection`.
    /// Revert line: `let snapshot = makeBodySnapshot()` in `LibrarySectionListView.body`
    /// and `HomeSectionListView.body`.
    @Test(arguments: [
        "library-reading-now", "library-collision", "home-reading-now", "home-collision"
    ])
    func sectionPagesScanUncoveredWorkFacetsAtMostOncePerBody(_ scenario: String) async throws {
        let fixture = try ConcealedWorkSweepFixture(screen: .readingNow, mode: .obscure)
        defer { fixture.cleanUp() }

        let publicFandom = "Public Probe Fandom"
        let publicWork = fixture.publicWork
        publicWork.rating = "General Audiences"
        publicWork.workFandoms = [publicFandom]
        publicWork.workTags = [publicFandom]
        publicWork.workTagsFetched = true
        publicWork.lastTagRefreshAttemptAt = .now
        publicWork.hasEPUB = true
        publicWork.isSaved = true
        publicWork.isComplete = true
        publicWork.isFinished = false
        publicWork.lastReadDate = .now
        publicWork.chapters = "2/2"
        publicWork.knownChapterCount = 1
        fixture.container.mainContext.insert(publicWork)
        try fixture.container.mainContext.save()

        var filters = LibraryFilters()
        filters.fandoms = [publicFandom]
        let isCollision = scenario.hasSuffix("collision")
        if isCollision {
            filters.completion = .inProgress
        }

        var facetScans = 0
        var bodyEvaluations = 0
        LibraryFilters.onUncoveredWorkFacetScanForTests = { facetScans += 1 }
        LibrarySectionListView.onBodyEvaluationForTests = { bodyEvaluations += 1 }
        HomeSectionListView.onBodyEvaluationForTests = { bodyEvaluations += 1 }
        defer {
            LibraryFilters.onUncoveredWorkFacetScanForTests = nil
            LibrarySectionListView.onBodyEvaluationForTests = nil
            HomeSectionListView.onBodyEvaluationForTests = nil
        }

        let page: AnyView = switch scenario {
        case "library-reading-now":
            AnyView(NavigationStack { LibrarySectionListView(kind: .readingNow, initialFilters: filters) })
        case "library-collision":
            AnyView(NavigationStack { LibrarySectionListView(kind: .downloaded, initialFilters: filters) })
        case "home-reading-now":
            AnyView(NavigationStack { HomeSectionListView(kind: .readingNow, initialFilters: filters) })
        default:
            AnyView(NavigationStack { HomeSectionListView(kind: .recentlyUpdated, initialFilters: filters) })
        }

        let host = try SweepWindow(root: fixture.root(hosting: page))
        defer { host.close() }

        let expected = isCollision ? "Clear All Filters" : publicWork.title
        let rendered = try await host.read(until: expected, attempts: 12)
        try #require(rendered.contains(expected), "\(scenario) never rendered \(expected)")
        #expect(bodyEvaluations > 0, "\(scenario) recorded no body evaluations")
        #expect(facetScans > 0, "\(scenario) never ran the uncovered facet scan")
        #expect(
            facetScans <= bodyEvaluations,
            "\(scenario) ran \(facetScans) facet scans across \(bodyEvaluations) body evaluations"
        )

        if isCollision {
            let cleared = try await host.activate("Clear All Filters")
            try #require(cleared, "\(scenario) could not tap Clear All Filters")
            let restored = try await host.read(until: publicWork.title, attempts: 12)
            #expect(restored.contains(publicWork.title))
        }
    }
    #endif

    private func check(
        _ surface: SweepSurface, for forbiddenText: [String], screen: ConcealedWorkSweepScreen, phase: String
    ) {
        for (channel, strings) in surface.channels {
            let leaked = strings.filter { text in
                forbiddenText.contains { marker in
                    SweepSurface.matches(marker, in: text)
                }
            }
            #expect(leaked.isEmpty, "\(screen) [\(phase)] \(channel) exposed \(leaked)")
        }
    }
}

@MainActor @Observable
private final class SweepLibraryFilterPicker {
    var facet: LibraryFilterFacet?
    private(set) var dismissals = 0

    func didDismiss() { dismissals += 1 }
}

private struct UILabelProbe: UIViewRepresentable {
    func makeUIView(context: Context) -> UILabel {
        let label = UILabel()
        label.text = "ZZQ UIKit Label 7745"
        return label
    }

    func updateUIView(_ label: UILabel, context: Context) {}
}

struct SweepSurface {
    var accessibility: Set<String> = []
    var labels: Set<String> = []
    var paint: Set<String> = []
    var buttons: [String: [NSObject]] = [:]
    var named: [String: [NSObject]] = [:]
    var customActions: [UIAccessibilityCustomAction] = []
    var traits: [String: UIAccessibilityTraits] = [:]
    var values: [String: String] = [:]
    var sheetDepth = 0

    var channels: [(String, Set<String>)] {
        [("VoiceOver", accessibility), ("UIKit text", labels), ("drawn text", paint)]
    }

    func contains(_ text: String) -> Bool {
        channels.contains { _, strings in strings.contains { Self.matches(text, in: $0) } }
    }

    func speaks(_ text: String) -> Bool { accessibility.contains { Self.matches(text, in: $0) } }

    func accessibilityValue(labeled text: String, in root: NSObject) -> String? {
        var visited: Set<ObjectIdentifier> = []
        return accessibilityValue(labeled: text, of: root, visited: &visited)
    }

    private func accessibilityValue(
        labeled text: String, of object: NSObject, visited: inout Set<ObjectIdentifier>
    ) -> String? {
        guard visited.insert(ObjectIdentifier(object)).inserted else { return nil }
        let hidesElements = object.axBlock(Selector(("accessibilityElementsHiddenBlock"))) {
            $0.accessibilityElementsHiddenBlock
        }?() ?? object.accessibilityElementsHidden
        guard !hidesElements else { return nil }
        if let view = object as? UIView, view.isHidden || view.alpha == 0 { return nil }

        let label = object.axBlock(Selector(("accessibilityLabelBlock"))) {
            $0.accessibilityLabelBlock
        }?() ?? object.accessibilityLabel
        let attributedLabel = object.axBlock(Selector(("accessibilityAttributedLabelBlock"))) {
            $0.accessibilityAttributedLabelBlock
        }?() ?? object.accessibilityAttributedLabel
        let names = [label, attributedLabel?.string].compactMap { $0 }
        if names.contains(where: { $0.caseInsensitiveCompare(text) == .orderedSame }) {
            let value = object.axBlock(Selector(("accessibilityValueBlock"))) {
                $0.accessibilityValueBlock
            }?() ?? object.accessibilityValue
            let attributedValue = object.axBlock(Selector(("accessibilityAttributedValueBlock"))) {
                $0.accessibilityAttributedValueBlock
            }?() ?? object.accessibilityAttributedValue
            if let value, !value.isEmpty { return value }
            return attributedValue?.string ?? ""
        }
        guard !object.isAccessibilityElement else { return nil }
        for child in accessibilityChildren(of: object) {
            if let value = accessibilityValue(labeled: text, of: child, visited: &visited) {
                return value
            }
        }
        return nil
    }

    static func matches(_ text: String, in candidate: String) -> Bool {
        candidate.localizedCaseInsensitiveContains(text)
    }

    mutating func visitViews(_ view: UIView, in window: UIWindow) {
        guard !view.isHidden, view.alpha > 0 else { return }
        if view.convert(view.bounds, to: window).intersects(window.bounds) {
            switch view {
            case let label as UILabel:
                if let text = label.text { labels.insert(text) }
            case let field as UITextField:
                if let text = field.text { labels.insert(text) }
                if let placeholder = field.placeholder { labels.insert(placeholder) }
            case let editor as UITextView:
                if let text = editor.text { labels.insert(text) }
            default: break
            }
        }
        for child in view.subviews { visitViews(child, in: window) }
    }

    mutating func visitAccessibility(_ object: NSObject, visited: inout Set<ObjectIdentifier>) {
        guard visited.insert(ObjectIdentifier(object)).inserted else { return }
        let hidesElements = object.axBlock(Selector(("accessibilityElementsHiddenBlock"))) {
            $0.accessibilityElementsHiddenBlock
        }?() ?? object.accessibilityElementsHidden
        guard !hidesElements else { return }
        if let view = object as? UIView, view.isHidden || view.alpha == 0 { return }

        collectAccessibilityStrings(from: object)
        // A combined element owns its spoken strings. Its UIKit implementation may
        // also retain decorative child views that VoiceOver never visits.
        guard !object.isAccessibilityElement else { return }
        for child in accessibilityChildren(of: object) {
            visitAccessibility(child, visited: &visited)
        }
    }

    private func accessibilityChildren(of object: NSObject) -> [NSObject] {
        // UIKit accepts both dynamic containers and providers backed by blocks.
        let elements = object.axBlock(Selector(("accessibilityElementsBlock"))) {
            $0.accessibilityElementsBlock
        }?() ?? object.accessibilityElements ?? []
        if !elements.isEmpty { return elements.compactMap { $0 as? NSObject } }

        let count = object.accessibilityElementCount()
        if count > 0, count != NSNotFound {
            return (0..<count).compactMap { object.accessibilityElement(at: $0) as? NSObject }
        }

        guard let view = object as? UIView else { return [] }
        if let modal = view.subviews.last(where: \.accessibilityViewIsModal) { return [modal] }
        // Some SwiftUI hosting wrappers return [] while their children vend
        // elements. Only an explicit hidden flag suppresses that subtree.
        return view.subviews
    }

    private mutating func collectAccessibilityStrings(from object: NSObject) {
        let label = object.axBlock(Selector(("accessibilityLabelBlock"))) {
            $0.accessibilityLabelBlock
        }?() ?? object.accessibilityLabel
        let value = object.axBlock(Selector(("accessibilityValueBlock"))) {
            $0.accessibilityValueBlock
        }?() ?? object.accessibilityValue
        let hint = object.axBlock(Selector(("accessibilityHintBlock"))) {
            $0.accessibilityHintBlock
        }?() ?? object.accessibilityHint
        let attributedLabel = object.axBlock(Selector(("accessibilityAttributedLabelBlock"))) {
            $0.accessibilityAttributedLabelBlock
        }?() ?? object.accessibilityAttributedLabel
        let attributedValue = object.axBlock(Selector(("accessibilityAttributedValueBlock"))) {
            $0.accessibilityAttributedValueBlock
        }?() ?? object.accessibilityAttributedValue
        let attributedHint = object.axBlock(Selector(("accessibilityAttributedHintBlock"))) {
            $0.accessibilityAttributedHintBlock
        }?() ?? object.accessibilityAttributedHint
        for text in [label, value, hint, attributedLabel?.string, attributedValue?.string,
                     attributedHint?.string].compactMap({ $0 }) {
            accessibility.insert(text)
        }
        let traits = object.axBlock(Selector(("accessibilityTraitsBlock"))) {
            $0.accessibilityTraitsBlock
        }?() ?? object.accessibilityTraits
        if let title = label ?? attributedLabel?.string {
            named[title, default: []].append(object)
            self.traits[title, default: []].formUnion(traits)
            if let spokenValue = value ?? attributedValue?.string { values[title] = spokenValue }
            if !traits.intersection([.button, .toggleButton]).isEmpty, !traits.contains(.notEnabled) {
                buttons[title, default: []].append(object)
            }
        }
        let blockActions = object.axBlock(Selector(("accessibilityCustomActionsBlock"))) {
            $0.accessibilityCustomActionsBlock
        }?() ?? []
        for action in blockActions.isEmpty ? (object.accessibilityCustomActions ?? []) : blockActions {
            accessibility.insert(action.name)
            customActions.append(action)
        }
        if let provider = object as? AXCustomContentProvider {
            let content = (provider.accessibilityCustomContentBlock ?? nil)?()
                ?? provider.accessibilityCustomContent ?? []
            for item in content {
                accessibility.insert(item.label)
                accessibility.insert(item.value)
            }
        }
    }

}

/// Native toolbar menus cannot be opened in a hosted window. `ToolbarMenu`
/// hands the test the items value it builds each Menu from; the test hosts
/// those items on the page to press.
@Observable
final class SweepMenuItems {
    @ObservationIgnored private var built: [String: Any] = [:]
    @ObservationIgnored var frame: CGRect?
    var hosted: AnyView?

    func observe(_ items: Any) {
        built[items is WorkBulkActionItems ? "Actions" : "More"] = items
    }

    /// The items of the Menu the screen last built under `title`, or nil before
    /// the screen has built it.
    func items(of title: String) -> Any? { built[title] }
}

/// Lays out the hosted menu items under the screen, in the same environment.
struct SweepMenuShelf: View {
    let menus: SweepMenuItems

    var body: some View {
        if let hosted = menus.hosted {
            VStack(alignment: .leading, spacing: 0) { hosted }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { menus.frame = $0 }
        }
    }
}

/// Ids a handoff settled, in order. A class so the finish closure can record them.
private final class HandoffIDs {
    var values: [UUID?] = []
}

/// Fallbacks a handoff scheduled, held until the test fires them.
private final class HandoffTimers {
    private(set) var delays: [TimeInterval] = []
    private var held: [() -> Void] = []
    func hold(_ delay: TimeInterval, _ work: @escaping () -> Void) {
        delays.append(delay)
        held.append(work)
    }
    func fireAll() {
        let work = held
        held = []
        work.forEach { $0() }
    }
}

/// A handoff wired to a sheet that can report itself dismissing.
private struct LeavingSheet {
    let window: UIWindow
    let host: SheetHost
    let handoff: BulkSheetHandoff.HandoffController
    let leaving: LeavingController
    let request: WorkBulkActionRequest
    let outcomes: HandoffIDs
    let timers: HandoffTimers
    func close() { window.isHidden = true }
}

/// Stands in for a sheet's container: reports `shown` as its presented sheet.
private final class SheetHost: UIViewController {
    var shown: UIViewController?
    override var presentedViewController: UIViewController? { shown }
}

/// A sheet that reports it is being dismissed once `isBeingDismissed` has been
/// read `leavesAfterReads` times (one read per handoff turn).
private final class LeavingController: UIViewController {
    let coordinator: StubTransitionCoordinator
    /// The dismissal is over (UIKit reports false again), with or without its completion.
    var ended = false
    private let leavesAfterReads: Int
    private var reads = 0

    init(leavesAfterReads: Int, accepts: Bool, transitionDuration: TimeInterval) {
        self.leavesAfterReads = leavesAfterReads
        coordinator = StubTransitionCoordinator(accepts: accepts, transitionDuration: transitionDuration)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { return nil }

    override var isBeingDismissed: Bool {
        reads += 1
        return !ended && reads > leavesAfterReads
    }

    override var transitionCoordinator: (any UIViewControllerTransitionCoordinator)? { coordinator }
}

/// Keeps every completion it is given and accepts or refuses registration as told.
private final class StubTransitionCoordinator: NSObject, UIViewControllerTransitionCoordinator {
    let accepts: Bool
    let transitionDuration: TimeInterval
    var completions: [(any UIViewControllerTransitionCoordinatorContext) -> Void] = []

    init(accepts: Bool, transitionDuration: TimeInterval) {
        self.accepts = accepts
        self.transitionDuration = transitionDuration
    }

    func animate(
        alongsideTransition animation: ((any UIViewControllerTransitionCoordinatorContext) -> Void)?,
        completion: ((any UIViewControllerTransitionCoordinatorContext) -> Void)?
    ) -> Bool {
        if let completion { completions.append(completion) }
        return accepts
    }

    func animateAlongsideTransition(
        in view: UIView?,
        animation: ((any UIViewControllerTransitionCoordinatorContext) -> Void)?,
        completion: ((any UIViewControllerTransitionCoordinatorContext) -> Void)?
    ) -> Bool { false }

    func notifyWhenInteractionEnds(_ handler: @escaping (any UIViewControllerTransitionCoordinatorContext) -> Void) {}
    func notifyWhenInteractionChanges(_ handler: @escaping (any UIViewControllerTransitionCoordinatorContext) -> Void) {}
    var isAnimated: Bool { true }
    var presentationStyle: UIModalPresentationStyle { .pageSheet }
    var initiallyInteractive: Bool { false }
    var isInterruptible: Bool { false }
    var isInteractive: Bool { false }
    var isCancelled: Bool { false }
    var percentComplete: CGFloat { 0 }
    var completionVelocity: CGFloat { 1 }
    var completionCurve: UIView.AnimationCurve { .easeInOut }
    var containerView: UIView { UIView() }
    var targetTransform: CGAffineTransform { .identity }
    func viewController(forKey key: UITransitionContextViewControllerKey) -> UIViewController? { nil }
    func view(forKey key: UITransitionContextViewKey) -> UIView? { nil }
}

/// Keeps a hosted window at the size a test asked for. A scene window otherwise
/// snaps back to the simulator's screen, which hides a wide layout.
final class SweepHostWindow: UIWindow {
    var lockedSize: CGSize?

    override var frame: CGRect {
        get { super.frame }
        set {
            guard let lockedSize else {
                super.frame = newValue
                return
            }
            super.frame = CGRect(origin: newValue.origin, size: lockedSize)
        }
    }
}

@MainActor
final class SweepWindow {
    let window: SweepHostWindow
    private weak var previousKeyWindow: UIWindow?
    private let animationsWereEnabled: Bool
    private let accessibilityAutomation: SweepAccessibilityAutomation

    var bounds: CGRect { window.bounds }

    init(root: AnyView, size: CGSize? = nil) throws {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let foreground = scenes.first { $0.windows.contains(where: \.isKeyWindow) }
        let scene = try #require(foreground ?? scenes.first)
        previousKeyWindow = scene.windows.first(where: \.isKeyWindow)
        accessibilityAutomation = try SweepAccessibilityAutomation()
        animationsWereEnabled = UIView.areAnimationsEnabled
        UIView.setAnimationsEnabled(false)
        window = SweepHostWindow(windowScene: scene)
        window.lockedSize = size
        if let size { window.frame = CGRect(origin: .zero, size: size) }
        let controller = UIHostingController(rootView: root)
        window.rootViewController = controller
        if let size { controller.view.frame = CGRect(origin: .zero, size: size) }
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
    }

    func close() {
        window.isHidden = true
        window.rootViewController = nil
        previousKeyWindow?.makeKey()
        UIView.setAnimationsEnabled(animationsWereEnabled)
        accessibilityAutomation.restore()
    }

    func accessibilityValue(labeled text: String) throws -> String? {
        guard let presentation = try frontPresentation() else { return nil }
        var surface = SweepSurface()
        let root: NSObject = presentation.depth == 0 ? presentation.window : presentation.view
        if let value = surface.accessibilityValue(labeled: text, in: root) { return value }
        guard presentation.depth == 0 else { return nil }
        return surface.accessibilityValue(labeled: text, in: presentation.view)
    }

    /// The indeterminate `ProgressView()` the downloads accessory shows when AO3
    /// sends no file size. A circle ring does not install this control.
    func visibleActivityIndicator() throws -> UIActivityIndicatorView? {
        guard let view = try frontPresentation()?.view else { return nil }
        return Self.activityIndicator(in: view, window: window)
    }

    private static func activityIndicator(in view: UIView, window: UIWindow) -> UIActivityIndicatorView? {
        if let indicator = view as? UIActivityIndicatorView, indicator.isAnimating,
           indicator.window === window, !indicator.bounds.isEmpty {
            var shown = true
            var current: UIView? = indicator
            while let candidate = current {
                if candidate.isHidden || candidate.alpha == 0 {
                    shown = false
                    break
                }
                current = candidate.superview
            }
            if shown { return indicator }
        }
        for child in view.subviews {
            if let found = activityIndicator(in: child, window: window) { return found }
        }
        return nil
    }

    func activate(_ title: String, matchSubstring: Bool = false) async throws -> Bool {
        for attempt in 0..<9 {
            try await Task.sleep(for: .milliseconds(40))
            if try press(title, includeOtherWindows: attempt > 2, matchSubstring: matchSubstring) { return true }
            if attempt > 0, let presentation = try frontPresentation() { scrollDown(in: presentation.view) }
        }
        return false
    }

    /// Presses a toolbar menu's item, hosted on the page by `SweepMenuShelf`. Only
    /// that list counts: the page must be in front (no sheet or dialog up), and a
    /// control of the same name elsewhere, such as a card's action, is ignored.
    func press(_ title: String, amongItems items: () -> Any?, of menus: SweepMenuItems) async throws {
        defer {
            menus.hosted = nil
            menus.frame = nil
        }
        for _ in 0..<250 {
            // Re-read each turn: a screen rebuilds its menu as its works load.
            if let value = items() { menus.hosted = try #require(AnyView(_fromValue: value)) }
            try await Task.sleep(for: .milliseconds(40))
            guard menus.hosted != nil, let list = menus.frame, let page = try frontPresentation(requireSettled: true),
                  page.depth == 0 else { continue }
            var surface = SweepSurface()
            collectAccessibility(in: page, into: &surface)
            let listed = (surface.buttons[title] ?? []).filter {
                list.contains(CGPoint(x: $0.accessibilityFrame.midX, y: $0.accessibilityFrame.midY))
            }
            if listed.contains(where: invokeAccessibility) { return }
        }
        try #require(Bool(false), "The hosted menu items had no enabled \(title) button (hosted: \(menus.hosted != nil))")
    }

    /// Pops the topmost `UINavigationController` with more than one view controller.
    /// `UIAccessibilityBackButtonElement` does not respond to `accessibilityActivate` in-process.
    func popNavigation() -> Bool {
        guard let root = window.rootViewController,
              let nav = deepestNavigationController(in: root),
              nav.viewControllers.count > 1
        else { return false }
        nav.popViewController(animated: false)
        return true
    }

    private func deepestNavigationController(in controller: UIViewController) -> UINavigationController? {
        if let presented = controller.presentedViewController, !presented.isBeingDismissed,
           let found = deepestNavigationController(in: presented) {
            return found
        }
        for child in controller.children.reversed() {
            if let found = deepestNavigationController(in: child) { return found }
        }
        return controller as? UINavigationController
    }

    /// Declines the front dialog with VoiceOver's escape gesture. UIKit answers it
    /// by running the dialog's `.cancel` action.
    func escape() async throws {
        for _ in 0..<250 {
            try await Task.sleep(for: .milliseconds(40))
            guard let front = try frontPresentation(requireSettled: true), front.depth > 0 else { continue }
            if (front.view.next as? UIViewController)?.accessibilityPerformEscape() == true
                || Self.performEscape(in: front.view) { return }
        }
        try #require(Bool(false), "No dialog in front accepted the escape gesture")
    }

    private static func performEscape(in view: UIView) -> Bool {
        view.accessibilityPerformEscape() || view.subviews.contains(where: performEscape)
    }

    /// A touch on the alert action view. accessibilityActivate does not run it.
    private func synthesizeTap(on view: UIView) -> String {
        guard let window = view.window else { return "no window" }
        let touch = UITouch()
        func setInt(_ name: String, _ value: Int) -> String? {
            let selector = Selector((name))
            guard let method = class_getInstanceMethod(object_getClass(touch), selector),
                  method_getNumberOfArguments(method) == 3 else { return "missing \(name)" }
            typealias SetInt = @convention(c) (AnyObject, Selector, Int) -> Void
            unsafeBitCast(method_getImplementation(method), to: SetInt.self)(touch, selector, value)
            return nil
        }
        if let problem = setInt("setPhase:", UITouch.Phase.began.rawValue) { return problem }
        if let problem = setInt("setTapCount:", 1) { return problem }
        let timestamp = Selector(("setTimestamp:"))
        if let method = class_getInstanceMethod(object_getClass(touch), timestamp),
           method_getNumberOfArguments(method) == 3 {
            typealias SetTime = @convention(c) (AnyObject, Selector, Double) -> Void
            unsafeBitCast(method_getImplementation(method), to: SetTime.self)(
                touch, timestamp, ProcessInfo.processInfo.systemUptime
            )
        }
        for (name, object) in [("setWindow:", window), ("setView:", view)] {
            let selector = Selector((name))
            guard touch.responds(to: selector) else { return "missing \(name)" }
            _ = touch.perform(selector, with: object)
        }
        let point = view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        let location = Selector(("_setLocationInWindow:resetPrevious:"))
        guard let locationMethod = class_getInstanceMethod(object_getClass(touch), location),
              method_getNumberOfArguments(locationMethod) == 4,
              let locationEncoding = method_getTypeEncoding(locationMethod).map({ String(cString: $0) }),
              locationEncoding.contains("CGPoint") else { return "missing location setter" }
        typealias SetLocation = @convention(c) (AnyObject, Selector, CGPoint, Bool) -> Void
        unsafeBitCast(method_getImplementation(locationMethod), to: SetLocation.self)(touch, location, point, true)

        let eventSelector = Selector(("_touchesEvent"))
        guard UIApplication.shared.responds(to: eventSelector),
              let event = UIApplication.shared.perform(eventSelector)?.takeUnretainedValue() as? UIEvent else {
            return "no touches event"
        }
        let add = Selector(("_addTouch:forDelayedDelivery:"))
        guard let addMethod = class_getInstanceMethod(object_getClass(event), add),
              method_getNumberOfArguments(addMethod) == 4 else { return "missing addTouch" }
        typealias AddTouch = @convention(c) (AnyObject, Selector, AnyObject, Bool) -> Void
        let addTouch = unsafeBitCast(method_getImplementation(addMethod), to: AddTouch.self)
        addTouch(event, add, touch, false)
        UIApplication.shared.sendEvent(event)
        // Gesture recognizers see the touch on the run loop, not inside sendEvent.
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        if let problem = setInt("setPhase:", UITouch.Phase.ended.rawValue) { return problem }
        addTouch(event, add, touch, false)
        UIApplication.shared.sendEvent(event)
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        let clear = Selector(("_clearTouches"))
        if event.responds(to: clear) { _ = event.perform(clear) }
        return "sent \(point)"
    }

    private func press(_ title: String, includeOtherWindows: Bool, matchSubstring: Bool = false) throws -> Bool {
        if try press(title, in: frontPresentation(), matchSubstring: matchSubstring) { return true }
        guard includeOtherWindows, let scene = window.windowScene else { return false }
        for host in scene.windows where !host.isHidden {
            host.layoutIfNeeded()
            if pressControls(titled: title, in: host) { return true }
            var surface = SweepSurface()
            var visited: Set<ObjectIdentifier> = []
            surface.visitAccessibility(host, visited: &visited)
            if pressAccessibility(title, in: surface, matchSubstring: matchSubstring) { return true }
        }
        return false
    }

    private func press(_ title: String, in presentation: Presentation?, matchSubstring: Bool = false) -> Bool {
        guard let presentation else { return false }
        if pressControls(titled: title, in: presentation.view) { return true }
        var surface = SweepSurface()
        collectAccessibility(in: presentation, into: &surface)
        if pressAccessibility(title, in: surface, matchSubstring: matchSubstring) { return true }
        // UIAlertController action views ignore both of those presses in-process
        // (the same limit as a native menu). Run the action the alert holds.
        if invokeAlertAction(titled: title) { return true }
        return pressLabelAncestor(titled: title, in: presentation.view)
    }

    /// The alert presented in this window, and only that one. A handler stored on
    /// `UIAlertAction` is the closure SwiftUI installed for the button.
    private func invokeAlertAction(titled title: String) -> Bool {
        guard let alert = frontAlertController(),
              let action = alert.actions.first(where: {
                  $0.isEnabled && $0.title?.caseInsensitiveCompare(title) == .orderedSame
              }),
              let handler = alertActionHandler(action),
              alertIsVisible(alert) else { return false }
        handler(action)
        alert.dismiss(animated: false)
        return true
    }

    /// The confirmation is on screen only when its view and every ancestor are
    /// showing. A presented-but-hidden alert still has a handler; running it
    /// would record a post the writer could not press.
    private func alertIsVisible(_ alert: UIAlertController) -> Bool {
        var view = alert.viewIfLoaded
        guard view != nil else { return false }
        while let current = view {
            if current.isHidden || current.alpha == 0 { return false }
            view = current.superview
        }
        return true
    }

    private func frontAlertController() -> UIAlertController? {
        guard var controller = window.rootViewController else { return nil }
        while let presented = controller.presentedViewController, !presented.isBeingDismissed {
            controller = presented
        }
        return alertController(from: controller)
    }

    private func alertController(from controller: UIViewController) -> UIAlertController? {
        if let alert = controller as? UIAlertController,
           alert.viewIfLoaded?.window === window {
            return alert
        }
        for child in controller.children {
            if let found = alertController(from: child) { return found }
        }
        return nil
    }

    private func alertActionHandler(_ action: UIAlertAction) -> ((UIAlertAction) -> Void)? {
        typealias Handler = @convention(block) (UIAlertAction) -> Void
        var current: AnyClass? = type(of: action)
        while let type = current {
            var count: UInt32 = 0
            if let ivars = class_copyIvarList(type, &count) {
                defer { free(UnsafeMutableRawPointer(ivars)) }
                for ivar in UnsafeBufferPointer(start: ivars, count: Int(count)) {
                    guard let rawName = ivar_getName(ivar) else { continue }
                    let name = String(cString: rawName)
                    guard name == "handler" || name == "_handler" else { continue }
                    guard let encoding = ivar_getTypeEncoding(ivar) else { return nil }
                    // `@?` is an Objective-C block. A C function pointer (`^?`)
                    // contains `?` too; reading it as an object can crash the host.
                    guard String(cString: encoding).hasPrefix("@?") else { return nil }
                    guard let stored = object_getIvar(action, ivar) else { return nil }
                    let block = unsafeBitCast(stored as AnyObject, to: Handler.self)
                    return { block($0) }
                }
            }
            current = class_getSuperclass(type)
        }
        return nil
    }

    private func pressAccessibility(
        _ title: String, in surface: SweepSurface, matchSubstring: Bool = false
    ) -> Bool {
        let matches: (String) -> Bool = { label in
            label.caseInsensitiveCompare(title) == .orderedSame
                || (matchSubstring && label.localizedCaseInsensitiveContains(title))
        }
        let matching = surface.buttons.filter { label, _ in matches(label) }
        for button in matching.values.joined() where invokeAccessibility(button) { return true }
        for action in surface.customActions where matches(action.name) {
            if let handler = action.actionHandler, handler(action) { return true }
        }
        let named = surface.named.filter { label, _ in matches(label) }
        for object in named.values.joined() where invokeAccessibility(object) { return true }
        return false
    }

    private func invokeAccessibility(_ object: NSObject) -> Bool {
        let activate = object.axBlock(Selector(("accessibilityActivateBlock"))) {
            $0.accessibilityActivateBlock
        }
        if activate?() ?? object.accessibilityActivate() { return true }
        guard let control = object as? UIControl, control.isEnabled else { return false }
        if let toggle = control as? UISwitch {
            toggle.setOn(!toggle.isOn, animated: false)
            toggle.sendActions(for: .valueChanged)
            return true
        }
        guard !control.allTargets.isEmpty else { return false }
        if control.allControlEvents.contains(.primaryActionTriggered) {
            control.sendActions(for: .primaryActionTriggered)
        }
        control.sendActions(for: .touchUpInside)
        return true
    }

    private func pressControls(titled title: String, in view: UIView) -> Bool {
        guard !view.isHidden, view.alpha > 0 else { return false }
        if let button = view as? UIButton, button.isEnabled, buttonTitle(button, equals: title) {
            if invokeAccessibility(button) { return true }
            if button.showsMenuAsPrimaryAction || button.menu != nil { return false }
            button.performPrimaryAction()
            return button.allControlEvents.contains(.primaryActionTriggered)
        }
        return view.subviews.contains { pressControls(titled: title, in: $0) }
    }

    private func buttonTitle(_ button: UIButton, equals title: String) -> Bool {
        let spoken = button.axBlock(Selector(("accessibilityLabelBlock"))) {
            $0.accessibilityLabelBlock
        }?()
        return [button.currentTitle, button.title(for: .normal), button.accessibilityLabel, spoken].contains {
            $0?.caseInsensitiveCompare(title) == .orderedSame
        }
    }

    /// A confirmation-dialog button is a label. Its parent owns the action, and
    /// that parent is not the accessibility element the walk activates.
    private func pressLabelAncestor(titled title: String, in view: UIView) -> Bool {
        guard !view.isHidden, view.alpha > 0 else { return false }
        if let label = view as? UILabel, label.text?.caseInsensitiveCompare(title) == .orderedSame {
            var node = label.superview
            var hops = 0
            while let current = node, hops < 6 {
                // The alert action view ignores accessibilityActivate. A touch on
                // that view is what runs Cancel. Other labels keep the normal path.
                if String(describing: type(of: current)).contains("AlertControllerActionView"),
                   synthesizeTap(on: current).hasPrefix("sent") {
                    return true
                }
                node = current.superview
                hops += 1
            }
        }
        return view.subviews.contains { pressLabelAncestor(titled: title, in: $0) }
    }

    func enterText(_ text: String, in label: String) async throws {
        var field: UITextField?
        for _ in 0..<250 {
            try await Task.sleep(for: .milliseconds(40))
            guard let presentation = try frontPresentation() else { continue }
            field = textField(in: presentation.view, labeled: label)
            if field != nil { break }
        }
        let input = try #require(field, "Could not find the \(label) text field")
        try #require(input.becomeFirstResponder(), "Could not focus \(label)")
        input.insertText(text)
        input.resignFirstResponder()
        try #require(input.text == text, "The \(label) field did not accept the query")
    }

    func requireFocusedTextField(_ label: String) async throws {
        for _ in 0..<250 {
            try await Task.sleep(for: .milliseconds(40))
            guard let presentation = try frontPresentation(requireSettled: true) else { continue }
            if textField(in: presentation.view, labeled: label)?.isFirstResponder == true { return }
        }
        Issue.record("The \(label) text field was not focused")
    }

    private func textField(in view: UIView, labeled label: String) -> UITextField? {
        guard !view.isHidden, view.alpha > 0 else { return nil }
        if let field = view as? UITextField,
           [field.placeholder, field.accessibilityLabel].contains(label) {
            return field
        }
        return view.subviews.lazy.compactMap { self.textField(in: $0, labeled: label) }.first
    }

    private func verticalScrollView(in view: UIView) -> UIScrollView? {
        guard !view.isHidden, view.alpha > 0 else { return nil }
        if let scroll = view as? UIScrollView, scroll.contentSize.height > scroll.bounds.height + 1 {
            return scroll
        }
        return view.subviews.lazy.compactMap { self.verticalScrollView(in: $0) }.first
    }

    private func scrollDown(in view: UIView) {
        guard let scroll = verticalScrollView(in: view) else { return }
        let bottom = scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom
        let next = min(bottom, scroll.contentOffset.y + scroll.bounds.height * 0.85)
        scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: next), animated: false)
    }

    func frames(of labels: [String], scrolling: Bool = true) async throws -> [String: CGRect] {
        var frames: [String: CGRect] = [:]
        for attempt in 0..<12 {
            try await Task.sleep(for: .milliseconds(40))
            guard let presentation = try frontPresentation(requireSettled: true) else { continue }
            var surface = SweepSurface()
            collectAccessibility(in: presentation, into: &surface)
            let scroll = scrolling ? verticalScrollView(in: presentation.view) : nil
            for label in labels where frames[label] == nil {
                guard let element = surface.buttons[label]?.first else { continue }
                // SwiftUI.AccessibilityNode does not implement accessibilityFrameBlock. Asking
                // anyway raises an uncaught NSException and kills the test process (T-632 r2).
                let frame = element.axBlock(Selector(("accessibilityFrameBlock"))) {
                    $0.accessibilityFrameBlock
                }.flatMap { $0() } ?? element.accessibilityFrame
                guard !frame.isEmpty, frame.intersects(presentation.window.frame) else { continue }
                frames[label] = frame.offsetBy(dx: 0, dy: scroll?.contentOffset.y ?? 0)
            }
            if frames.count == labels.count { break }
            if attempt >= 2, let scroll {
                let bottom = scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom
                let next = min(bottom, scroll.contentOffset.y + scroll.bounds.height * 0.4)
                scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: next), animated: false)
            }
        }
        return frames
    }

    func allInTopBar(_ frames: [String: CGRect], expectedCount: Int) -> Bool {
        frames.count == expectedCount && frames.values.allSatisfy {
            $0.midY < window.frame.minY + window.safeAreaInsets.top + 76
        }
    }

    private struct Presentation {
        let view: UIView
        let window: UIWindow
        let depth: Int
    }

    private func frontPresentation(requireSettled: Bool = false) throws -> Presentation? {
        window.layoutIfNeeded()
        var depth = 0
        var controller = try #require(window.rootViewController)
        while let presented = controller.presentedViewController {
            if requireSettled, presented.isBeingPresented || presented.isBeingDismissed { return nil }
            if presented.isBeingDismissed { break }
            controller = presented
            depth += 1
        }
        // UIKit can link a presented controller before attaching its view. Let
        // the caller wait for the real sheet, without sampling the page behind it.
        guard let view = controller.viewIfLoaded, let attachedWindow = view.window else { return nil }
        try #require(attachedWindow.windowScene === window.windowScene, "The presentation left the test scene")
        attachedWindow.layoutIfNeeded()
        view.layoutIfNeeded()
        guard view.window === attachedWindow, !attachedWindow.isHidden else { return nil }
        return Presentation(view: view, window: attachedWindow, depth: depth)
    }

    func waitForSheetDepth(_ expected: Int, after isReady: () -> Bool = { true }) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + slowMac
        while clock.now < deadline {
            if try frontPresentation(requireSettled: true)?.depth == expected, isReady() { return }
            try await clock.sleep(for: .milliseconds(20))
        }
        let actual = try frontPresentation(requireSettled: true)?.depth
        try #require(actual == expected,
                     "Timed out waiting for settled sheet depth \(expected). Last depth: \(String(describing: actual))")
        try #require(isReady(), "SwiftUI did not report dismissal at sheet depth \(expected)")
    }

    private func collectAccessibility(in presentation: Presentation, into surface: inout SweepSurface) {
        var visited: Set<ObjectIdentifier> = []
        // UIKit publishes root hosting elements at the window. For a presented
        // sheet, stay inside its presentation so covered pages behind it cannot
        // contribute to the foreground accessibility tree.
        let view = presentation.view
        surface.visitAccessibility(presentation.depth == 0 ? presentation.window : view, visited: &visited)
        if presentation.depth == 0 {
            // A window may suppress the root controller during its transition.
            surface.visitAccessibility(view, visited: &visited)
        }
    }

    func readRevealedReaderChapter(_ chapter: String) async throws -> SweepSurface {
        let clock = ContinuousClock()
        // Up to a minute on a slow Mac such as GitHub's, which has just started its first web page.
        let deadline = clock.now + .seconds(60)
        // Readium opens the EPUB before WebKit renders its first page. Probe the
        // attached page while it loads and leave OCR for the full snapshot.
        while clock.now < deadline {
            try await clock.sleep(for: .milliseconds(100))
            guard let presentation = try frontPresentation(requireSettled: true) else { continue }
            var surface = SweepSurface(sheetDepth: presentation.depth)
            collectAccessibility(in: presentation, into: &surface)
            surface.labels.formUnion(await renderedWebText(in: presentation))
            if surface.contains(chapter) { return try await read(until: chapter, attempts: 2) }
        }
        readerReport = await reportOnPages()
        return try await read(until: chapter, attempts: 2)
    }

    /// What a reader that never showed its chapter was still waiting for, for the failure to say.
    private(set) var readerReport = ""

    private final class Answer { var text: String? }

    /// Each web page in the scene: how far its load came, whether it has a process, and whether it still answers.
    private func reportOnPages() async -> String {
        let pages = (window.windowScene?.windows ?? [window]).flatMap { ReadiumBook.allWKWebViews(in: $0) }
        guard !pages.isEmpty else { return "No web page was made." }
        var report: [String] = []
        for page in pages {
            let answer = Answer()
            page.evaluateJavaScript("document.readyState + ', ' + document.visibilityState") { value, error in
                answer.text = value as? String ?? "error \(String(describing: error))"
            }
            let end = ContinuousClock.now + .seconds(5)
            while answer.text == nil, ContinuousClock.now < end { try? await Task.sleep(for: .milliseconds(50)) }
            let process = page.responds(to: Selector(("_webProcessIdentifier")))
                ? page.value(forKey: "_webProcessIdentifier") as? Int : nil
            report.append("\(page.url?.lastPathComponent ?? "no address"): \(page.isLoading ? "loading" : "loaded"), "
                + "progress \(page.estimatedProgress), process \(process.map(String.init) ?? "unknown"), "
                + "page \(answer.text ?? "gives no answer"), \(page.window === window ? "here" : "elsewhere"), \(page.bounds.size)")
        }
        return "Web pages: " + report.joined(separator: "; ")
    }

    /// Looks until the expected text is there. `attempts` is the least number of looks: a slower Mac, such as
    /// GitHub's, gets `patience` more seconds for a screen that is still opening or closing. After closing one, say how
    /// to tell that it is gone (the control only it has), never what has to be hidden then: waiting for that would let
    /// it show for a while.
    /// `spoken` is what VoiceOver has to say as well, for a screen whose picture is done before its accessibility is.
    func read(
        until expected: String? = nil, alsoContaining receipt: String? = nil, spoken: String? = nil,
        without gone: String? = nil, attempts: Int = 1, patience: Int = 10, minimumSheetDepth: Int = 0, scrolling: Bool = false
    ) async throws -> SweepSurface {
        let expectedText = [expected, receipt].compactMap { $0 }
        let deadline = ContinuousClock.now.advanced(by: .seconds(scrolling || expectedText.isEmpty ? 0 : patience))
        var captured: SweepSurface?
        var attempt = -1
        while attempt < attempts - 1 || ContinuousClock.now < deadline {
            attempt += 1
            // SwiftUI presentation, AX and Core Animation commit on the run loop.
            try await Task.sleep(for: .milliseconds(40))
            guard let presentation = try frontPresentation() else {
                captured = nil
                continue
            }
            let view = presentation.view
            let depth = presentation.depth

            var surface = SweepSurface(sheetDepth: depth)
            surface.visitViews(view, in: presentation.window)
            let rendered = try render(presentation)
            collectAccessibility(in: presentation, into: &surface)
            surface.paint = try recognizeText(in: rendered, level: .fast)
            surface.labels.formUnion(await renderedWebText(in: presentation))
            if attempt >= attempts - 1, !expectedText.allSatisfy(surface.contains), depth >= minimumSheetDepth {
                // Accurate recognition recovers dim and multiline labels that
                // the fast pass occasionally omits on compact presentations.
                surface.paint.formUnion(try recognizeText(in: rendered, level: .accurate))
            }

            captured = surface
            let isGone = gone.map { !surface.contains($0) } ?? true
            let isSpoken = spoken.map(surface.speaks) ?? true
            if depth >= minimumSheetDepth, isGone, isSpoken, expectedText.allSatisfy(surface.contains) { break }
            if scrolling { scrollDown(in: view) }
        }
        return try #require(captured, "The presentation did not attach to a window in the test scene")
    }

    private func renderedWebText(in presentation: Presentation) async -> Set<String> {
        // WebKit may composite separately from drawHierarchy. Inspect the text
        // of the attached reader page, never the fixture file or an unloaded DOM.
        var strings: Set<String> = []
        for webView in ReadiumBook.allWKWebViews(in: presentation.view)
            where webView.window === presentation.window && !webView.isLoading && !webView.isHidden {
            let script = """
            (() => {
                const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
                const visible = [];
                while (walker.nextNode()) {
                    const node = walker.currentNode;
                    const style = getComputedStyle(node.parentElement);
                    if (!node.textContent.trim() || style.visibility !== 'visible') continue;
                    const range = document.createRange();
                    range.selectNodeContents(node);
                    const onPage = [...range.getClientRects()].some(r =>
                        r.width > 0 && r.height > 0 && r.bottom > 0 && r.right > 0 &&
                        r.top < innerHeight && r.left < innerWidth);
                    if (onPage) visible.push(node.textContent.trim());
                }
                return visible;
            })();
            """
            if let snippets = (try? await webView.evaluateJavaScript(script)) as? [String] {
                strings.formUnion(snippets)
            }
        }
        return strings
    }

    private func render(_ presentation: Presentation) throws -> CGImage {
        let view = presentation.view
        let window = presentation.window
        let frame = view.convert(view.bounds, to: window).intersection(window.bounds)
        try #require(!frame.isEmpty, "The presentation has no visible pixels")
        let format = UIGraphicsImageRendererFormat()
        format.scale = min(window.screen.scale, 2)
        var didDraw = false
        let image = UIGraphicsImageRenderer(size: frame.size, format: format).image { context in
            // Draw the actual composited window. Drawing only the presented
            // controller omits some of UIKit's sheet chrome and SwiftUI overlays.
            context.cgContext.translateBy(x: -frame.minX, y: -frame.minY)
            didDraw = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        try #require(didDraw, "UIKit did not draw the hosting window")
        return try #require(image.cgImage)
    }

    private func recognizeText(in image: CGImage, level: VNRequestTextRecognitionLevel) throws -> Set<String> {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = level
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: image).perform([request])
        let lines = (request.results ?? []).compactMap { observation -> (String, CGRect)? in
            guard let text = observation.topCandidates(1).first?.string else { return nil }
            return (text, observation.boundingBox)
        }
        var text = Set(lines.map(\.0))
        for (first, firstFrame) in lines {
            for (next, nextFrame) in lines where Self.isContinuation(firstFrame, nextFrame) {
                text.insert(first + " " + next)
            }
        }
        return text
    }

    private static func isContinuation(_ first: CGRect, _ next: CGRect) -> Bool {
        let height = max(first.height, next.height)
        let horizontalGap = next.minX - first.maxX
        let verticalGap = first.minY - next.maxY
        let sameLine = abs(first.midY - next.midY) < height * 0.35
            && horizontalGap >= 0 && horizontalGap < height * 1.8
        let wrapped = abs(first.minX - next.minX) < height
            && first.midY > next.midY && verticalGap > -height * 0.25 && verticalGap < height * 0.9
        return sameLine || wrapped
    }
}


/// A hosted unit test has no UI-test automation client. Enable the simulator's
/// accessibility bridge before mounting SwiftUI, then restore its old setting
/// when the window goes away. These SPI calls are confined to the test bundle.
@MainActor
private struct SweepAccessibilityAutomation {
    #if targetEnvironment(simulator)
    private typealias ReadSetting = @convention(c) () -> Int32
    private typealias WriteSetting = @convention(c) (Int32) -> Void

    private let library: UnsafeMutableRawPointer
    private let write: WriteSetting
    private let previous: Int32

    init() throws {
        let library = try #require(
            dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW | RTLD_LOCAL),
            "Simulator accessibility library unavailable"
        )
        do {
            let readSymbol = try #require(dlsym(library, "_AXSAutomationEnabled"))
            let writeSymbol = try #require(dlsym(library, "_AXSSetAutomationEnabled"))
            self.library = library
            let read = unsafeBitCast(readSymbol, to: ReadSetting.self)
            write = unsafeBitCast(writeSymbol, to: WriteSetting.self)
            previous = read()
            if previous == 0 { write(1) }
        } catch {
            dlclose(library)
            throw error
        }
    }

    func restore() {
        if previous == 0 { write(previous) }
        dlclose(library)
    }
    #else
    init() throws {}
    func restore() {}
    #endif
}

private extension NSObject {
    /// Reads a block-backed accessibility property only from an object that answers its getter: iOS 27's UIWindow
    /// doesn't implement `accessibilityElementsHiddenBlock`, and asking it threw an uncaught exception that killed the
    /// test process (gate out/t616/g2).
    func axBlock<B>(_ getter: Selector, _ read: (NSObject) -> B?) -> B? {
        responds(to: getter) ? read(self) : nil
    }
}

#endif
