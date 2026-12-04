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
        let deadline = clock.now + .seconds(2)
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
        let deadline = clock.now + .seconds(2)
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
        let shownBy = clock.now + .seconds(2)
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
        #expect(reader.contains(ConcealedWorkSweepFixture.chapter))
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
        } else if screen == .libraryQueueLedger {
            "0 works"
        } else if hasQueueCount, screen != .queue {
            "No works yet"
        } else {
            nil
        }
        let initiallyCovered = try await host.read(
            until: coveredAnchor, alsoContaining: queueCount, attempts: 4,
            minimumSheetDepth: minimumDepth
        )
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
            forbiddenText += ["next up", "1 in progress", "all 1 kept offline"]
        }
        if screen == .importResult { forbiddenText.append("Read Now") }
        if screen == .downloadAccessory { forbiddenText.append("paced for AO3") }
        check(initiallyCovered, for: forbiddenText, screen: screen, phase: "initially concealed")

        fixture.reveal()
        #expect(fixture.gate.hasActiveReveals)
        if let control = screen.control {
            let activated = try await host.activate(control)
            #expect(activated, "\(screen) could not reach the \(control) control")
        }
        let opened: SweepSurface
        if screen.opensReaderChapter {
            opened = try await host.readRevealedReaderChapter(screen.revealedText)
        } else {
            opened = try await host.read(
                until: screen.revealedText, alsoContaining: screen.additionalRevealedText ?? readingTime,
                attempts: screen.openingAttempts,
                minimumSheetDepth: screen.opensNestedSheet ? initiallyCovered.sheetDepth + 1 : minimumDepth
            )
        }
        if screen.opensNestedSheet {
            #expect(opened.sheetDepth > initiallyCovered.sheetDepth, "\(screen) did not present its nested sheet")
        }
        #expect(opened.contains(screen.revealedText), "\(screen) never exposed its fixture after reveal")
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
            until: coveredAnchor, alsoContaining: queueCount, attempts: 4,
            minimumSheetDepth: minimumDepth
        )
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

    @Test(arguments: [LibraryFilterFacet.fandoms, .characters, .relationships, .additionalTags, .excludeTags])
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
    var sheetDepth = 0

    var channels: [(String, Set<String>)] {
        [("VoiceOver", accessibility), ("UIKit text", labels), ("drawn text", paint)]
    }

    func contains(_ text: String) -> Bool {
        channels.contains { _, strings in strings.contains { Self.matches(text, in: $0) } }
    }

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
        if traits.contains(.button), let title = label ?? attributedLabel?.string, !traits.contains(.notEnabled) {
            buttons[title, default: []].append(object)
        }
        for action in object.accessibilityCustomActions ?? [] {
            accessibility.insert(action.name)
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

@MainActor
final class SweepWindow {
    let window: UIWindow
    private weak var previousKeyWindow: UIWindow?
    private let animationsWereEnabled: Bool
    private let accessibilityAutomation: SweepAccessibilityAutomation

    init(root: AnyView) throws {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let foreground = scenes.first { $0.windows.contains(where: \.isKeyWindow) }
        let scene = try #require(foreground ?? scenes.first)
        previousKeyWindow = scene.windows.first(where: \.isKeyWindow)
        accessibilityAutomation = try SweepAccessibilityAutomation()
        animationsWereEnabled = UIView.areAnimationsEnabled
        UIView.setAnimationsEnabled(false)
        window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: root)
        window.makeKeyAndVisible()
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

    func activate(_ title: String) async throws -> Bool {
        for attempt in 0..<9 {
            try await Task.sleep(for: .milliseconds(40))
            guard let presentation = try frontPresentation() else { continue }
            let view = presentation.view
            var surface = SweepSurface()
            collectAccessibility(in: presentation, into: &surface)
            let matching = surface.buttons.filter { label, _ in
                label.caseInsensitiveCompare(title) == .orderedSame
            }
            for button in matching.values.joined() {
                let activate = button.axBlock(Selector(("accessibilityActivateBlock"))) {
                    $0.accessibilityActivateBlock
                }
                if activate?() ?? button.accessibilityActivate() { return true }
                if let control = button as? UIControl, control.isEnabled,
                   control.allControlEvents.contains(.primaryActionTriggered) {
                    control.sendActions(for: .primaryActionTriggered)
                    return true
                }
            }
            // UIAlertController action views ignore both of those presses in-process
            // (the same limit as a native menu). Run the action the alert holds.
            if invokeAlertAction(titled: title) { return true }
            if attempt > 0 { scrollDown(in: view) }
        }
        return false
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

    func enterText(_ text: String, in label: String) async throws {
        var field: UITextField?
        for _ in 0..<12 {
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
        for _ in 0..<24 {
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
        let deadline = clock.now + .seconds(3)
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
        let deadline = clock.now + .seconds(10)
        // Readium opens the EPUB before WebKit renders its first page. Probe the
        // attached page while it loads and leave OCR for the full snapshot.
        while clock.now < deadline {
            try await clock.sleep(for: .milliseconds(100))
            guard let presentation = try frontPresentation(requireSettled: true) else { continue }
            var surface = SweepSurface(sheetDepth: presentation.depth)
            collectAccessibility(in: presentation, into: &surface)
            surface.labels.formUnion(await renderedWebText(in: presentation))
            if surface.contains(chapter) { break }
        }
        return try await read(until: chapter, attempts: 2)
    }

    func read(
        until expected: String? = nil, alsoContaining receipt: String? = nil,
        attempts: Int = 1, minimumSheetDepth: Int = 0, scrolling: Bool = false
    ) async throws -> SweepSurface {
        let expectedText = [expected, receipt].compactMap { $0 }
        var captured: SweepSurface?
        for attempt in 0..<attempts {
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
            if attempt == attempts - 1, !expectedText.allSatisfy(surface.contains), depth >= minimumSheetDepth {
                // Accurate recognition recovers dim and multiline labels that
                // the fast pass occasionally omits on compact presentations.
                surface.paint.formUnion(try recognizeText(in: rendered, level: .accurate))
            }

            captured = surface
            if depth >= minimumSheetDepth, expectedText.allSatisfy(surface.contains) { break }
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
