import Foundation
import Testing
@testable import Kudos

struct T604StatesAndReaderSettingsTests {
    // MARK: - States-Empty: Library first-launch empty state

    @Test func emptyLibraryStateShowsOnlyWhenEverythingIsEmpty() {
        #expect(LibraryView.showsEmptyLibraryState(
            hasVisibleWorks: false,
            collectionCount: 0,
            userQueueCount: 0,
            recentlyDeletedCount: 0
        ))
        #expect(!LibraryView.showsEmptyLibraryState(
            hasVisibleWorks: true,
            collectionCount: 0,
            userQueueCount: 0,
            recentlyDeletedCount: 0
        ))
        #expect(!LibraryView.showsEmptyLibraryState(
            hasVisibleWorks: false,
            collectionCount: 1,
            userQueueCount: 0,
            recentlyDeletedCount: 0
        ))
        #expect(!LibraryView.showsEmptyLibraryState(
            hasVisibleWorks: false,
            collectionCount: 0,
            userQueueCount: 1,
            recentlyDeletedCount: 0
        ))
        #expect(!LibraryView.showsEmptyLibraryState(
            hasVisibleWorks: false,
            collectionCount: 0,
            userQueueCount: 0,
            recentlyDeletedCount: 1
        ))
    }

    @MainActor
    @Test func hiddenWorksLeaveTheSameEmptyLibraryAndMoreDestinations() {
        let gate = PrivacyGate()
        let explicit = SavedWork(title: "Hidden work", author: "Author")
        explicit.rating = "Explicit"
        let deleted = SavedWork(title: "Hidden deleted work", author: "Author")
        deleted.rating = "Mature"
        deleted.isPendingDeletion = true

        func showsEmpty(live: [SavedWork], deleted: [SavedWork], mode: MaturePrivacyMode) -> Bool {
            let visible = { (work: SavedWork) in !gate.isHidden(work, enabled: true, mode: mode) }
            return LibraryView.showsEmptyLibraryState(
                hasVisibleWorks: !LibraryView.visibleLibraryWorks(in: live, visible: visible).isEmpty,
                collectionCount: 0,
                userQueueCount: 0,
                recentlyDeletedCount: LibraryView.visibleRecentlyDeletedCount(
                    works: deleted, collectionCount: 0, queueCount: 0, visible: visible
                )
            )
        }

        let empty = showsEmpty(live: [], deleted: [], mode: .hide)
        let hidden = showsEmpty(live: [explicit], deleted: [deleted], mode: .hide)
        #expect(empty)
        #expect(hidden == empty)
        #expect(LibraryView.emptyLibraryMoreMenuDestinations(showsEmptyState: hidden)
            == LibraryView.emptyLibraryMoreMenuDestinations(showsEmptyState: empty))
        #expect(!showsEmpty(live: [explicit], deleted: [], mode: .obscure))
        #expect(!showsEmpty(live: [], deleted: [deleted], mode: .obscure))

        explicit.rating = "General Audiences"
        deleted.rating = "General Audiences"
        #expect(!showsEmpty(live: [explicit], deleted: [], mode: .hide))
        #expect(!showsEmpty(live: [], deleted: [deleted], mode: .hide))
    }

    @MainActor
    @Test func emptyLibraryMoreMenuKeepsQueuesAndAO3DestinationsOnlyWhileEmpty() {
        let whenEmpty = LibraryView.emptyLibraryMoreMenuDestinations(showsEmptyState: true)
        #expect(whenEmpty.contains(.queues))
        for route in LibraryAO3Route.allCases {
            #expect(whenEmpty.contains(.ao3(route)))
        }
        #expect(LibraryView.emptyLibraryMoreMenuDestinations(showsEmptyState: false).isEmpty)
    }

    // MARK: - States-Empty: Inline filter chip removal

    @Test func removableFilterChipsClearOneFilterAtATimeAndMatchSummaryLabels() {
        var filters = LibraryFilters()
        filters.fandoms = ["Sherlock Holmes"]
        filters.ratings = [.explicit]
        filters.completion = .complete
        filters.wordsFrom = "10000"
        filters.sort = .kudos

        let chips = filters.removableFilterChips()
        let labels = filters.summaryLabels()
        #expect(chips.map(\.text) == labels.map(\.text))
        #expect(chips.map(\.symbol) == labels.map(\.symbol))
        #expect(chips.count == 5)

        let withoutExplicit = chips.first { $0.text == AO3SearchFilters.Rating.explicit.title }?.removingThisFilter
        #expect(withoutExplicit?.ratings.isEmpty == true)
        #expect(withoutExplicit?.completion == .complete)
        #expect(withoutExplicit?.fandoms == ["Sherlock Holmes"])
        #expect(withoutExplicit?.sort == .kudos)

        let withoutSort = chips.first { $0.text.hasPrefix("Sort:") }?.removingThisFilter
        #expect(withoutSort?.sort == .natural)
        #expect(withoutSort?.ratings == [.explicit])

        let withoutWords = chips.first { $0.id == "words" }?.removingThisFilter
        #expect(withoutWords?.wordsFrom.isEmpty == true)
        #expect(withoutWords?.wordsTo.isEmpty == true)
        #expect(withoutWords?.completion == .complete)
    }

    @Test func removableFilterChipsRespectIncludesInProgressAndIncludesSort() {
        var filters = LibraryFilters()
        filters.completion = .inProgress
        filters.sort = .wordCount

        let hiddenInProgress = filters.removableFilterChips(includesSort: false, includesInProgress: false)
        #expect(hiddenInProgress.isEmpty)

        let shownAll = filters.removableFilterChips(includesSort: true, includesInProgress: true)
        #expect(shownAll.count == 2)
    }

    @Test func removableFilterChipsNameDistinctFacetsForVoiceOver() {
        var filters = LibraryFilters()
        filters.userTags = ["English"]
        filters.fandoms = ["English"]
        filters.relationships = ["English"]
        filters.characters = ["English"]
        filters.additionalTags = ["English"]
        filters.excludeTags = ["English"]
        filters.ratings = [.explicit]
        filters.warnings = [.violence]
        filters.excludedWarnings = [.death]
        filters.categories = [.gen]
        filters.excludedCategories = [.fm]
        filters.completion = .complete
        filters.language = "English"
        filters.wordsFrom = "10000"
        filters.sort = .kudos

        let chips = filters.removableFilterChips()
        let labelsByID = Dictionary(uniqueKeysWithValues: chips.map { ($0.id, $0.accessibilityLabel) })

        #expect(labelsByID["userTag:English"] == "Remove English user tag")
        #expect(labelsByID["language:English"] == "Remove English language filter")
        #expect(labelsByID["fandom:English"] == "Remove English fandom filter")
        #expect(labelsByID["relationship:English"] == "Remove English relationship filter")
        #expect(labelsByID["character:English"] == "Remove English character filter")
        #expect(labelsByID["additional:English"] == "Remove English additional tag filter")
        #expect(labelsByID["exclude:English"] == "Remove excluded English tag filter")
        #expect(labelsByID["rating:\(AO3SearchFilters.Rating.explicit.rawValue)"] == "Remove Explicit rating filter")
        #expect(labelsByID["completion:\(AO3SearchFilters.Completion.complete.rawValue)"]
            == "Remove Complete completion filter")
        #expect(labelsByID["words"] == "Remove word count filter, \(LibraryFilters.minimumWordsLabel("10000"))")
        #expect(labelsByID["sort:\(LibrarySort.kudos.rawValue)"] == "Remove Kudos sort")
        #expect(Set(chips.map(\.accessibilityLabel)).count == chips.count)
    }

    // MARK: - States-Confirm: Post confirmation wording

    @Test func postConfirmationNamesTitlePseudAndVisibilityForRegisteredUsers() {
        var form = makeCompleteWorkForm()
        form.title = "What the Tide Keeps"
        form.restricted = true
        form.creators = AO3CreatorDraft(
            selectedPseudIDs: ["42"],
            availablePseuds: [
                AO3FormOption(value: "42", title: "saltwindow", isSelected: true),
                AO3FormOption(value: "99", title: "otherpseud", isSelected: false)
            ]
        )

        let message = WorkEditView.postConfirmationMessage(for: form, fallbackPseud: "accountname")
        let expectedLead = "“What the Tide Keeps” will appear on AO3 as saltwindow, visible to registered users."
        #expect(message.hasPrefix(expectedLead))
        #expect(message.contains("notifies your subscribers"))
    }

    @Test func postConfirmationNamesEveryoneAndFallsBackToAccountUsername() {
        var form = makeCompleteWorkForm()
        form.title = "Harbour Lights"
        form.restricted = false
        form.creators = AO3CreatorDraft()

        let message = WorkEditView.postConfirmationMessage(for: form, fallbackPseud: "saltwindow")
        #expect(message.hasPrefix("“Harbour Lights” will appear on AO3 as saltwindow, visible to everyone."))
    }

    @Test func postConfirmationStillListsMissingRequiredFieldsFirst() {
        var form = makeCompleteWorkForm()
        form.fandoms = []

        let message = WorkEditView.postConfirmationMessage(for: form, fallbackPseud: "saltwindow")
        #expect(message.hasPrefix("One thing is missing. Add a fandom. AO3 requires it."))
    }

    @Test func postConfirmationQualifiesKnownUnrevealedCollection() {
        var form = makeCompleteWorkForm()
        form.title = "What the Tide Keeps"
        form.restricted = false
        form.collections = [
            AO3CollectionOffer(
                name: "winter_exchange",
                title: "Winter Exchange",
                access: AO3CollectionAccess(isUnrevealed: true),
                isSelected: true
            )
        ]

        let message = WorkEditView.postConfirmationMessage(for: form, fallbackPseud: "saltwindow")
        #expect(!message.contains("visible to everyone"))
        #expect(message.contains("unrevealed until its collection reveals it"))
        #expect(message.contains("access set to everyone"))
        #expect(message.contains("as saltwindow"))
    }

    @Test func postConfirmationQualifiesKnownAnonymousWorkAndCollection() {
        var anonForm = makeCompleteWorkForm()
        anonForm.title = "What the Tide Keeps"
        anonForm.restricted = false
        anonForm.anonymous = true

        let anonMessage = WorkEditView.postConfirmationMessage(for: anonForm, fallbackPseud: "saltwindow")
        #expect(!anonMessage.contains("as saltwindow"))
        #expect(anonMessage.contains("anonymously"))
        #expect(anonMessage.contains("visible to everyone"))

        var anonCollectionForm = makeCompleteWorkForm()
        anonCollectionForm.title = "What the Tide Keeps"
        anonCollectionForm.restricted = true
        anonCollectionForm.collections = [
            AO3CollectionOffer(
                name: "secret_kink",
                title: "Secret Kink",
                access: AO3CollectionAccess(isUnrevealed: true, isAnonymous: true),
                isSelected: true
            )
        ]

        let collectionMessage = WorkEditView.postConfirmationMessage(
            for: anonCollectionForm,
            fallbackPseud: "saltwindow"
        )
        #expect(!collectionMessage.contains("saltwindow"))
        #expect(collectionMessage.contains("anonymously"))
        #expect(collectionMessage.contains("unrevealed until its collection reveals it"))
        #expect(collectionMessage.contains("access set to registered users"))
    }

    @Test func postConfirmationDescribesRestrictionAsSettingWhenCollectionVisibilityIsUnknown() {
        var form = makeCompleteWorkForm()
        form.title = "What the Tide Keeps"
        form.restricted = false
        form.collections = [
            AO3CollectionOffer(
                name: "unknown_exchange",
                title: "Unknown Exchange",
                access: AO3CollectionAccess(isDescribed: false),
                isSelected: true
            )
        ]

        let message = WorkEditView.postConfirmationMessage(for: form, fallbackPseud: "saltwindow")
        #expect(!message.contains("visible to everyone"))
        #expect(message.contains("with access set to everyone"))
        #expect(message.contains("may keep it unrevealed"))
        #expect(message.contains("unless a selected collection is anonymous"))

        var rawNamesForm = makeCompleteWorkForm()
        rawNamesForm.title = "What the Tide Keeps"
        rawNamesForm.restricted = true
        rawNamesForm.collectionNames = ["unloaded_collection"]

        let rawMessage = WorkEditView.postConfirmationMessage(for: rawNamesForm, fallbackPseud: "saltwindow")
        #expect(!rawMessage.contains("visible to registered users"))
        #expect(rawMessage.contains("with access set to registered users"))
        #expect(rawMessage.contains("may keep it unrevealed"))

        var unselectedForm = makeCompleteWorkForm()
        unselectedForm.title = "What the Tide Keeps"
        unselectedForm.restricted = false
        unselectedForm.collections = [
            AO3CollectionOffer(
                name: "unselected_exchange",
                title: "Unselected Exchange",
                access: AO3CollectionAccess(isUnrevealed: true, isAnonymous: true, isDescribed: false),
                isSelected: false
            )
        ]

        let unselectedMessage = WorkEditView.postConfirmationMessage(
            for: unselectedForm,
            fallbackPseud: "saltwindow"
        )
        #expect(unselectedMessage.hasPrefix(
            "“What the Tide Keeps” will appear on AO3 as saltwindow, visible to everyone."
        ))
    }

    // MARK: - States-Error: Writing post-refusal reassurance

    @Test func postRefusalMessageAddsLocalSaveReassuranceOnlyWhenConfirmed() {
        let refused = "AO3 says a fandom is required."

        let saved = WorkEditView.postRefusalMessage(
            refused,
            isTextSavedOnDevice: true,
            deviceName: "iPhone"
        )
        #expect(saved == "AO3 says a fandom is required. Your text is saved on this iPhone.")

        let notSaved = WorkEditView.postRefusalMessage(
            refused,
            isTextSavedOnDevice: false,
            deviceName: "iPhone"
        )
        #expect(notSaved == refused)

        let deduplicated = WorkEditView.postRefusalMessage(
            saved,
            isTextSavedOnDevice: true,
            deviceName: "iPhone"
        )
        #expect(deduplicated == saved)
    }

    @Test func hasExactRecoveryCopyChecksPrePreviewTargetAfterDraftAdoption() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("t604-recovery-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let store = WritingTextRecovery(directory: tempDir)

        let body = "The tide turned before sunrise."
        let chapterURL = try #require(URL(string: "https://archiveofourown.org/works/42/chapters"))
        let chapterForm = AO3ChapterForm(
            workID: 42,
            chapterID: nil,
            actionURL: chapterURL,
            httpMethodOverride: nil,
            csrfToken: "token",
            content: body
        )
        let prePreviewChapterTarget = "work:\(chapterForm.workID):chapter:new"
        let prePreviewKey = store.fileURL(
            account: "saltwindow",
            target: prePreviewChapterTarget,
            field: "content"
        )
        try store.save(text: body, original: "", to: prePreviewKey)

        let adoptedChapter = try chapterForm.adopting(
            AO3PreviewHTML(html: "<p>\(body)</p>", workID: 42, chapterID: 9001, csrfToken: "token2")
        )
        let postPreviewChapterTarget = "work:\(adoptedChapter.workID):chapter:\(adoptedChapter.chapterID ?? 0)"
        #expect(postPreviewChapterTarget == "work:42:chapter:9001")

        #expect(!WorkEditView.hasExactRecoveryCopy(
            text: body,
            account: "saltwindow",
            targets: [postPreviewChapterTarget],
            store: store
        ))
        #expect(WorkEditView.hasExactRecoveryCopy(
            text: body,
            account: "saltwindow",
            targets: [postPreviewChapterTarget, prePreviewChapterTarget],
            store: store
        ))
        #expect(!WorkEditView.hasExactRecoveryCopy(
            text: body + " Unsaved edit.",
            account: "saltwindow",
            targets: [postPreviewChapterTarget, prePreviewChapterTarget],
            store: store
        ))

        let workKey = store.fileURL(account: "saltwindow", target: "work:new", field: "content")
        try store.save(text: body, original: "", to: workKey)
        let adoptedWork = try makeCompleteWorkForm().adopting(
            AO3PreviewHTML(html: "<p>\(body)</p>", workID: 777, chapterID: nil, csrfToken: "token3")
        )
        let postPreviewWorkTarget = "work:\(adoptedWork.workID ?? 0)"
        #expect(postPreviewWorkTarget == "work:777")
        #expect(WorkEditView.hasExactRecoveryCopy(
            text: body,
            account: "saltwindow",
            targets: [postPreviewWorkTarget, "work:new"],
            store: store
        ))
    }

    // MARK: - Privacy: Concealed works suppress swipe actions and confirmations

    @MainActor
    @Test func concealedWorksSuppressRowSwipeActionsAndConfirmations() {
        let gate = PrivacyGate()

        let explicit = SavedWork(title: "Secret Title", author: "Author")
        explicit.rating = "Explicit"
        let mature = SavedWork(title: "Mature Title", author: "Author")
        mature.rating = "Mature"
        let notRated = SavedWork(title: "Unrated Title", author: "Author")
        notRated.rating = "Not Rated"
        let general = SavedWork(title: "Safe Title", author: "Author")
        general.rating = "General Audiences"

        for work in [explicit, mature, notRated] {
            #expect(!LibraryWorkSwipePrivacy.allowsRowActions(for: work, gate: gate, hideMature: true))
            #expect(LibraryWorkSwipePrivacy.confirmableWork(work, gate: gate, hideMature: true) == nil)
            let historyRemoval = PendingLibraryRemoval(work: work, fromHistory: true)
            let queueRemoval = PendingLibraryRemoval(work: work, fromHistory: false)
            #expect(LibraryWorkSwipePrivacy.confirmableRemoval(historyRemoval, gate: gate, hideMature: true) == nil)
            #expect(LibraryWorkSwipePrivacy.confirmableRemoval(queueRemoval, gate: gate, hideMature: true) == nil)
        }

        #expect(LibraryWorkSwipePrivacy.allowsRowActions(for: general, gate: gate, hideMature: true))
        #expect(LibraryWorkSwipePrivacy.confirmableWork(general, gate: gate, hideMature: true)?.id == general.id)
        let generalRemoval = PendingLibraryRemoval(work: general, fromHistory: true)
        #expect(
            LibraryWorkSwipePrivacy.confirmableRemoval(generalRemoval, gate: gate, hideMature: true)?.id == general.id
        )

        // When mature hiding is off, adult works allow actions and confirmations again.
        #expect(LibraryWorkSwipePrivacy.allowsRowActions(for: explicit, gate: gate, hideMature: false))
        #expect(LibraryWorkSwipePrivacy.confirmableWork(explicit, gate: gate, hideMature: false)?.id == explicit.id)
    }

    @MainActor
    @Test func explicitBookmarkTwinBlocksSwipesAndPendingConfirmationsForGeneralLocalCopy() {
        let gate = PrivacyGate()
        let local = SavedWork(title: "Saved work", author: "Author", sourceURL: "https://archiveofourown.org/works/42")
        local.rating = "General Audiences"
        var remote = AO3WorkSummary.subscription(id: 42, title: local.title, authors: [local.author])
        remote.rating = "Explicit"

        #expect(!gate.isBlurred(local, enabled: true, mode: .obscure))
        #expect(gate.isBlurred(remote, enabled: true, mode: .obscure))

        let deletion = PendingLibraryDelete(work: local, twin: remote)
        let removal = PendingLibraryRemoval(work: local, fromHistory: false, twin: remote)
        #expect(!LibraryWorkSwipePrivacy.allowsRowActions(for: local, twin: remote, gate: gate, hideMature: true))
        #expect(LibraryWorkSwipePrivacy.confirmableDelete(deletion, gate: gate, hideMature: true) == nil)
        #expect(LibraryWorkSwipePrivacy.confirmableRemoval(removal, gate: gate, hideMature: true) == nil)
        #expect(LibraryWorkSwipePrivacy.confirmableDelete(deletion, gate: gate, hideMature: false)?.work.id == local.id)

        // A blank twin rating is resolved by the copy's known one (T-600's canonical rule, which the row's display already
        // follows): a General copy with a blank listing isn't covered, so its actions aren't either (T-612: one rule for
        // display and actions; T-600 round 5 found the old separate check over-blocking here).
        remote.rating = ""
        #expect(LibraryWorkSwipePrivacy.allowsRowActions(for: local, twin: remote, gate: gate, hideMature: true))
        remote.rating = "General Audiences"
        #expect(LibraryWorkSwipePrivacy.allowsRowActions(for: local, twin: remote, gate: gate, hideMature: true))
    }

    // MARK: - Reader-Settings: Legacy Customize gate for Justify & Spacing · Margins summary

    @Test func readerTextStyleKeepsLegacyCustomizeGateForJustify() {
        let uncustomized = ReaderTextStyle(
            customize: false,
            bold: true,
            fontSizePt: 20,
            lineHeight: 2.2,
            letterSpacing: 0.08,
            wordSpacing: 0.3,
            margin: 56,
            justify: true
        )
        let resolved = uncustomized.resolved
        #expect(resolved.justify == false)
        #expect(resolved.bold == true)
        #expect(resolved.fontSizePt == 20)
        #expect(resolved.lineHeight == ReaderTextStyle.defaultLineHeight)
        #expect(resolved.margin == ReaderTextStyle.defaultMargin)
        #expect(resolved.letterSpacing == 0)
        #expect(resolved.wordSpacing == 0)

        let customized = ReaderTextStyle(customize: true, justify: true).resolved
        #expect(customized.justify == true)
    }

    @Test func togglingJustifyFromReaderSheetEnablesCustomizeWithoutDisablingIt() {
        let enabledFresh = ReaderTextStyle.togglingJustify(to: true, customize: false, justify: false)
        #expect(enabledFresh.customize == true)
        #expect(enabledFresh.justify == true)

        let enabledFromLegacy = ReaderTextStyle.togglingJustify(to: true, customize: false, justify: true)
        #expect(enabledFromLegacy.customize == true)
        #expect(enabledFromLegacy.justify == true)

        let disabled = ReaderTextStyle.togglingJustify(to: false, customize: true, justify: true)
        #expect(disabled.customize == true)
        #expect(disabled.justify == false)
    }

    @Test func readerTextStyleSpacingMarginsSummaryReflectsEffectiveValues() {
        let uncustomized = ReaderTextStyle(customize: false, lineHeight: 2.2, margin: 56)
        #expect(uncustomized.spacingMarginsSummary == "Normal · Medium")

        let normalWide = ReaderTextStyle(customize: true, lineHeight: 1.65, margin: 48)
        #expect(normalWide.spacingMarginsSummary == "Normal · Wide")

        let tightNarrow = ReaderTextStyle(customize: true, lineHeight: 1.3, margin: 12)
        #expect(tightNarrow.spacingMarginsSummary == "Tight · Narrow")

        let looseMedium = ReaderTextStyle(customize: true, lineHeight: 2.1, margin: 28)
        #expect(looseMedium.spacingMarginsSummary == "Loose · Medium")
    }

    // MARK: - Helpers

    private func makeCompleteWorkForm() -> AO3WorkForm {
        AO3WorkForm(
            kind: .new,
            workID: nil,
            actionURL: URL(string: "https://archiveofourown.org/works")!,
            httpMethodOverride: nil,
            csrfToken: "token",
            isDraft: false,
            isPosted: false,
            title: "Sample Work",
            rating: "Teen And Up Audiences",
            warnings: ["No Archive Warnings Apply"],
            fandoms: ["Original Work"],
            languageID: "en",
            chapter: AO3WorkChapterDraft(content: "Enough text to post on AO3.", contentServed: true)
        )
    }
}
