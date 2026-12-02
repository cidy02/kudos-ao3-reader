import Foundation
import Testing
@testable import Kudos

struct T604StatesAndReaderSettingsTests {
    // MARK: - States-Empty: Library first-launch empty state

    @Test func emptyLibraryStateShowsOnlyWhenEverythingIsEmpty() {
        #expect(LibraryView.showsEmptyLibraryState(
            workCount: 0,
            collectionCount: 0,
            userQueueCount: 0,
            recentlyDeletedCount: 0
        ))
        #expect(!LibraryView.showsEmptyLibraryState(
            workCount: 1,
            collectionCount: 0,
            userQueueCount: 0,
            recentlyDeletedCount: 0
        ))
        #expect(!LibraryView.showsEmptyLibraryState(
            workCount: 0,
            collectionCount: 1,
            userQueueCount: 0,
            recentlyDeletedCount: 0
        ))
        #expect(!LibraryView.showsEmptyLibraryState(
            workCount: 0,
            collectionCount: 0,
            userQueueCount: 1,
            recentlyDeletedCount: 0
        ))
        #expect(!LibraryView.showsEmptyLibraryState(
            workCount: 0,
            collectionCount: 0,
            userQueueCount: 0,
            recentlyDeletedCount: 1
        ))
    }

    // MARK: - States-Empty: Inline filter chip removal

    @Test func removableFilterChipsClearOneFilterAtATimeAndMatchSummaryLabels() {
        var filters = LibraryFilters()
        filters.fandoms = ["Sherlock Holmes"]
        filters.rating = .explicit
        filters.completion = .complete
        filters.wordsFrom = "10000"
        filters.sort = .kudos

        let chips = filters.removableFilterChips()
        let labels = filters.summaryLabels()
        #expect(chips.map(\.text) == labels.map(\.text))
        #expect(chips.map(\.symbol) == labels.map(\.symbol))
        #expect(chips.count == 5)

        let withoutExplicit = chips.first { $0.text == AO3SearchFilters.Rating.explicit.title }?.removingThisFilter
        #expect(withoutExplicit?.rating == .any)
        #expect(withoutExplicit?.completion == .complete)
        #expect(withoutExplicit?.fandoms == ["Sherlock Holmes"])
        #expect(withoutExplicit?.sort == .kudos)

        let withoutSort = chips.first { $0.text.hasPrefix("Sort:") }?.removingThisFilter
        #expect(withoutSort?.sort == .natural)
        #expect(withoutSort?.rating == .explicit)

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

    // MARK: - Reader-Settings: Justify independent of Customize & Spacing · Margins summary

    @Test func readerTextStylePreservesJustifyWhenCustomizeIsOff() {
        let style = ReaderTextStyle(
            customize: false,
            bold: true,
            fontSizePt: 20,
            lineHeight: 2.2,
            letterSpacing: 0.08,
            wordSpacing: 0.3,
            margin: 56,
            justify: true
        )
        let resolved = style.resolved
        #expect(resolved.justify == true)
        #expect(resolved.bold == true)
        #expect(resolved.fontSizePt == 20)
        #expect(resolved.lineHeight == ReaderTextStyle.defaultLineHeight)
        #expect(resolved.margin == ReaderTextStyle.defaultMargin)
        #expect(resolved.letterSpacing == 0)
        #expect(resolved.wordSpacing == 0)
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
