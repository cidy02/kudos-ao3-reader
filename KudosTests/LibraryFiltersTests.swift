import Foundation
import SwiftData
import Testing
@testable import Kudos

/// Closes the coverage gap noted in docs/REGRESSION_TEST_MATRIX.md: the Library
/// facet predicate had no unit suite despite backing every Library surface.
@MainActor
struct LibraryFiltersTests {
    @Test func workFacetPruningKeepsSharedValuesAndBareFandomChips() {
        let visible = SavedWork(title: "Visible", author: "Author")
        visible.workFandoms = ["Doctor Who (2005)", "Shared Fandom"]
        visible.workCharacters = ["Shared Character"]
        visible.workRelationships = ["Shared Relationship"]
        visible.workFreeforms = ["Shared Tag"]
        visible.workTags = ["Shared Tag"]
        visible.language = "English"
        var filters = LibraryFilters()
        filters.fandoms = ["Doctor Who", "Doctor Who (1963)", "Shared Fandom", "Covered Fandom"]
        filters.characters = ["Shared Character", "Covered Character"]
        filters.relationships = ["Shared Relationship", "Covered Relationship"]
        filters.additionalTags = ["Shared Tag", "Covered Tag"]
        filters.excludeTags = ["Shared Tag", "Covered Tag"]
        filters.language = "French"
        filters.userTags = ["For later"]
        filters.sort = .title

        let retained = filters.keepingWorkFacets(from: [visible])
        #expect(retained.fandoms == ["Doctor Who", "Shared Fandom"])
        #expect(retained.characters == ["Shared Character"])
        #expect(retained.relationships == ["Shared Relationship"])
        #expect(retained.additionalTags == ["Shared Tag"])
        #expect(retained.excludeTags == ["Shared Tag"])
        #expect(retained.language.isEmpty)
        #expect(retained.userTags == filters.userTags)
        #expect(retained.sort == filters.sort)
    }

    @Test func workFacetPruningUsesTheSameFlatTagsAsFiltering() {
        let work = SavedWork(title: "Imported from EPUB", author: "Author")
        work.workTags = ["Flat Fandom (2005)", "Flat Character", "Flat Pairing", "Flat Tag"]
        var filters = LibraryFilters()
        filters.fandoms = ["Flat Fandom"]
        filters.characters = ["Flat Character"]
        filters.relationships = ["Flat Pairing"]
        filters.additionalTags = ["Flat Tag"]

        #expect(filters.matches(work))
        #expect(filters.keepingWorkFacets(from: [work]) == filters)

        work.workFreeforms = ["Categorized Tag"]
        #expect(!filters.matches(work))
        #expect(filters.keepingWorkFacets(from: [work]).additionalTags.isEmpty)
    }

    @Test func namedFiltersCannotMatchABlurPlaceholder() {
        let safe = SavedWork(title: "Safe", author: "Author")
        safe.rating = "General Audiences"
        safe.workFandoms = ["Shared Fandom"]
        let adult = SavedWork(title: "Adult", author: "Author")
        adult.rating = "Explicit"
        adult.workFandoms = safe.workFandoms
        let undetermined = SavedWork(
            title: "Sparse AO3 record", author: "Author", sourceURL: "https://archiveofourown.org/works/124"
        )
        undetermined.workFandoms = safe.workFandoms
        let works = [adult, safe, undetermined]
        let gate = PrivacyGate()

        var filters = LibraryFilters()
        #expect(filters.apply(to: works, gate: gate, hideMature: true).map(\.id) == works.map(\.id))
        filters.fandoms = ["Shared Fandom"]
        #expect(filters.apply(to: works, gate: gate, hideMature: true).map(\.id) == [safe.id])
        #expect(filters.apply(to: works, gate: gate, hideMature: false).map(\.id) == works.map(\.id))
    }

    @Test func sortingLeavesBlurPlaceholdersInTheirExistingSlots() {
        let first = SavedWork(title: "Alpha", author: "Author")
        first.rating = "General Audiences"
        let last = SavedWork(title: "Charlie", author: "Author")
        last.rating = "Teen And Up Audiences"
        let adult = SavedWork(title: "Zulu", author: "Author")
        adult.rating = "Explicit"
        var filters = LibraryFilters()
        filters.sort = .title

        let sorted = filters.apply(to: [last, adult, first], gate: PrivacyGate(), hideMature: true)
        #expect(sorted.map(\.id) == [first.id, adult.id, last.id])
    }

    /// Default keeps the section's own order (History and Reading Now are most
    /// recently read first); Date Added, chosen, sorts newest first.
    @Test func defaultFiltersKeepTheSectionOrderAndDateAddedSorts() throws {
        let context = try makeContext()
        let older = work(in: context, title: "Older", dateAdded: Date(timeIntervalSince1970: 100))
        let newer = work(in: context, title: "Newer", dateAdded: Date(timeIntervalSince1970: 200))

        #expect(LibraryFilters().apply(to: [older, newer]).map(\.title) == ["Older", "Newer"])
        #expect(!LibraryFilters().summaryLabels().contains { $0.text.hasPrefix("Sort:") })

        var byDate = LibraryFilters()
        byDate.sort = .dateAdded
        #expect(byDate.apply(to: [older, newer]).map(\.title) == ["Newer", "Older"])
    }

    @Test func fandomFacetUsesCategorizedTagsAndFallsBackToFlatTags() throws {
        let context = try makeContext()
        let categorized = work(in: context, title: "Categorized")
        categorized.workFandoms = ["Fandom A"]
        // Not yet enriched from AO3: only the flat EPUB tag list carries the fandom.
        let flatOnly = work(in: context, title: "FlatOnly")
        flatOnly.workTags = ["Fandom A", "Fluff"]
        let neither = work(in: context, title: "Neither")
        neither.workFandoms = ["Fandom B"]

        var filters = LibraryFilters()
        filters.fandoms = ["Fandom A"]

        let result = filters.apply(to: [categorized, flatOnly, neither]).map(\.title)
        #expect(result.contains("Categorized"))
        #expect(result.contains("FlatOnly"))
        #expect(!result.contains("Neither"))
    }

    @Test func excludeTagsRejectAnyFlatTagMatch() throws {
        let context = try makeContext()
        let angsty = work(in: context, title: "Angsty")
        angsty.workTags = ["Angst"]
        let fluffy = work(in: context, title: "Fluffy")
        fluffy.workTags = ["Fluff"]

        var filters = LibraryFilters()
        filters.excludeTags = ["Angst"]

        #expect(filters.apply(to: [angsty, fluffy]).map(\.title) == ["Fluffy"])
    }

    @Test func userTagFacetMatchesTheTagRelationship() throws {
        let context = try makeContext()
        let tagged = work(in: context, title: "Tagged")
        let tag = Tag(name: "comfort reads")
        context.insert(tag)
        tagged.tags = [tag]
        let untagged = work(in: context, title: "Untagged")

        var filters = LibraryFilters()
        filters.userTags = ["comfort reads"]

        #expect(filters.apply(to: [tagged, untagged]).map(\.title) == ["Tagged"])
    }

    @Test func ratingMatchesLenientText() throws {
        let context = try makeContext()
        let teen = work(in: context, title: "Teen")
        teen.rating = "Teen And Up Audiences"
        let explicitWork = work(in: context, title: "Explicit")
        explicitWork.rating = "Explicit"

        var filters = LibraryFilters()
        filters.ratings = [.teen]

        #expect(filters.apply(to: [teen, explicitWork]).map(\.title) == ["Teen"])
    }

    @Test func underageWarningMatchesBothAO3Spellings() throws {
        let context = try makeContext()
        let epubSpelling = work(in: context, title: "EPUB")
        epubSpelling.workWarnings = ["Underage Sex"]
        let pageSpelling = work(in: context, title: "Page")
        pageSpelling.workWarnings = ["Underage"]
        let clean = work(in: context, title: "Clean")
        clean.workWarnings = ["No Archive Warnings Apply"]

        var filters = LibraryFilters()
        filters.warnings = [.underage]

        let result = filters.apply(to: [epubSpelling, pageSpelling, clean]).map(\.title)
        #expect(result.contains("EPUB"))
        #expect(result.contains("Page"))
        #expect(!result.contains("Clean"))
    }

    @Test func completionFacetSplitsCompleteAndWIP() throws {
        let context = try makeContext()
        let complete = work(in: context, title: "Complete")
        complete.isComplete = true
        let wip = work(in: context, title: "WIP")
        wip.isComplete = false

        var filters = LibraryFilters()
        filters.completion = .complete
        #expect(filters.apply(to: [complete, wip]).map(\.title) == ["Complete"])
        filters.completion = .inProgress
        #expect(filters.apply(to: [complete, wip]).map(\.title) == ["WIP"])
    }

    @Test func languageMatchesCaseInsensitively() throws {
        let context = try makeContext()
        let english = work(in: context, title: "English")
        english.language = "English"
        let french = work(in: context, title: "French")
        french.language = "Français"

        var filters = LibraryFilters()
        filters.language = "english"

        #expect(filters.apply(to: [english, french]).map(\.title) == ["English"])
    }

    @Test func wordBoundsSkipWorksWithUnknownCounts() throws {
        let context = try makeContext()
        let known = work(in: context, title: "Known")
        known.wordCount = 5_000
        let unknown = work(in: context, title: "Unknown") // 0 = never refreshed
        let big = work(in: context, title: "Big")
        big.wordCount = 100_000

        var filters = LibraryFilters()
        filters.wordsFrom = "1,000"
        filters.wordsTo = "10,000"

        let result = filters.apply(to: [known, unknown, big]).map(\.title)
        #expect(result.contains("Known"))
        // Unknown counts are deliberately not hidden by word bounds.
        #expect(result.contains("Unknown"))
        #expect(!result.contains("Big"))
    }

    @Test func droppingEachActiveFilterCountsWorksRevealedByDroppingOne() throws {
        let context = try makeContext()
        let completeExplicit = work(in: context, title: "CompleteExplicit")
        completeExplicit.isComplete = true
        completeExplicit.rating = "Explicit"
        let wipTeen = work(in: context, title: "WIPTeen")
        wipTeen.isComplete = false
        wipTeen.rating = "Teen And Up Audiences"

        var filters = LibraryFilters()
        filters.completion = .complete
        filters.ratings = [.teen]

        let works = [completeExplicit, wipTeen]
        #expect(filters.apply(to: works).isEmpty)

        let drops = filters.droppingEachActiveFilter(from: works)
        let byLabel = Dictionary(uniqueKeysWithValues: drops.map { ($0.filterLabel, $0.remainingCount) })
        #expect(Set(byLabel.keys) == ["Complete", "Teen And Up"])
        #expect(byLabel["Complete"] == 1)
        #expect(byLabel["Teen And Up"] == 1)
        #expect(drops.first { $0.filterLabel == "Complete" }?.remainingFilters.completion == .any)
        #expect(drops.first { $0.filterLabel == "Complete" }?.remainingFilters.ratings == [.teen])
    }

    /// 1ad.3: each pill counts what it would show with the other filters held,
    /// whichever pill is selected.
    @Test func completionPillCountsHoldTheOtherFilters() throws {
        let context = try makeContext()
        let wipEnglish = work(in: context, title: "WIPEnglish")
        wipEnglish.isComplete = false
        wipEnglish.language = "English"
        let doneEnglish = work(in: context, title: "DoneEnglish")
        doneEnglish.isComplete = true
        doneEnglish.language = "English"
        let wipFrench = work(in: context, title: "WIPFrench")
        wipFrench.isComplete = false
        wipFrench.language = "Français"

        var filters = LibraryFilters()
        let works = [wipEnglish, doneEnglish, wipFrench]
        #expect(filters.completionPillCounts(in: works, gate: PrivacyGate(), hideMature: false) == (all: 3, wip: 2))
        filters.language = "English"
        filters.completion = .inProgress
        #expect(filters.completionPillCounts(in: works, gate: PrivacyGate(), hideMature: false) == (all: 2, wip: 1))
        #expect(!filters.summaryLabels(includesInProgress: false).map(\.text).contains("In Progress"))
        #expect(filters.summaryLabels().map(\.text).contains("In Progress"))
    }

    /// 1ay.3: three filters where only two are disjoint names those two, not
    /// the bystander that every work passes.
    @Test func collidingFilterLabelsNamesTheDisjointPair() throws {
        let context = try makeContext()
        let completeExplicit = work(in: context, title: "CompleteExplicit")
        completeExplicit.isComplete = true
        completeExplicit.rating = "Explicit"
        completeExplicit.language = "English"
        let wipTeen = work(in: context, title: "WIPTeen")
        wipTeen.isComplete = false
        wipTeen.rating = "Teen And Up Audiences"
        wipTeen.language = "English"

        var filters = LibraryFilters()
        filters.language = "English"
        filters.completion = .complete
        filters.ratings = [.teen]

        let works = [completeExplicit, wipTeen]
        #expect(filters.apply(to: works).isEmpty)
        #expect(filters.collidingFilterLabels(in: works) == ["Teen And Up", "Complete"])

        // A filter no work passes on its own is named alone.
        filters.language = "Français"
        #expect(filters.collidingFilterLabels(in: works) == ["Français"])
    }

    /// A user tag and a language both called "English" are two filters: two
    /// drop rows with distinct ids, and labels that say which is which.
    @Test func sameNamedFiltersOnDifferentFacetsStayDistinct() throws {
        let context = try makeContext()
        let french = work(in: context, title: "French")
        french.language = "Français"

        var filters = LibraryFilters()
        filters.userTags = ["English"]
        filters.language = "English"

        let drops = filters.droppingEachActiveFilter(from: [french])
        #expect(Set(drops.map(\.id)).count == 2)
        #expect(drops.map(\.filterLabel) == ["English (your tag)", "English (language)"])
        #expect(!filters.collidingFilterLabels(in: [french]).contains("English"))
    }

    @Test func droppingEachActiveFilterTreatsWordBoundsAsOneMember() throws {
        let context = try makeContext()
        let shortComplete = work(in: context, title: "Short")
        shortComplete.isComplete = true
        shortComplete.wordCount = 1_000
        let longWIP = work(in: context, title: "Long")
        longWIP.isComplete = false
        longWIP.wordCount = 80_000

        var filters = LibraryFilters()
        filters.completion = .complete
        filters.wordsFrom = "50000"

        let works = [shortComplete, longWIP]
        #expect(filters.apply(to: works).isEmpty)

        let drops = filters.droppingEachActiveFilter(from: works)
        let byLabel = Dictionary(uniqueKeysWithValues: drops.map { ($0.filterLabel, $0.remainingCount) })
        #expect(byLabel["Complete"] == 1)
        #expect(byLabel["50K+ words"] == 1)
        #expect(drops.count == 2)
    }

    @Test func sortOrdersBehave() throws {
        let context = try makeContext()
        let alpha = work(in: context, title: "alpha", dateAdded: Date(timeIntervalSince1970: 100))
        alpha.author = "Zed"
        alpha.wordCount = 10
        let bravo = work(in: context, title: "Bravo", dateAdded: Date(timeIntervalSince1970: 200))
        bravo.author = "anna"
        bravo.wordCount = 99

        var filters = LibraryFilters()
        filters.sort = .title
        #expect(filters.apply(to: [bravo, alpha]).map(\.title) == ["alpha", "Bravo"])
        filters.sort = .author
        #expect(filters.apply(to: [alpha, bravo]).map(\.author) == ["anna", "Zed"])
        filters.sort = .wordCount
        #expect(filters.apply(to: [alpha, bravo]).map(\.wordCount) == [99, 10])

        alpha.downloadedAt = Date(timeIntervalSince1970: 300)
        filters.sort = .dateDownloaded
        // Bravo has no captured date, so it falls back to dateAdded (200).
        #expect(filters.apply(to: [bravo, alpha]).map(\.title) == ["alpha", "Bravo"])
    }

    /// The dashboard rebuilds its sections only when this key changes. Each
    /// field below was once missing from it, so switching it while another
    /// filter stayed on left every carousel showing the old results.
    @Test func revisionKeyChangesWhenAnyFieldChanges() {
        var base = LibraryFilters()
        base.fandoms = ["Fandom A"]

        var character = base
        character.characters = ["Character A"]
        var otherCharacter = base
        otherCharacter.characters = ["Character B"]
        #expect(character.revisionKey != otherCharacter.revisionKey)

        var warning = base
        warning.warnings = [.nonCon]
        #expect(warning.revisionKey != base.revisionKey)

        var category = base
        category.categories = [.ff]
        #expect(category.revisionKey != base.revisionKey)

        // Same number of user tags, different names: the count alone used to
        // be all the key saw.
        var tagged = base
        tagged.userTags = ["reread"]
        var otherTagged = base
        otherTagged.userTags = ["comfort"]
        #expect(tagged.revisionKey != otherTagged.revisionKey)

        var excluded = base
        excluded.excludeTags = ["Angst"]
        #expect(excluded.revisionKey != base.revisionKey)
    }

    @Test func revisionKeyIgnoresInsertionOrder() {
        var first = LibraryFilters()
        first.relationships = ["A/B", "C/D"]
        var second = LibraryFilters()
        second.relationships = ["C/D", "A/B"]
        #expect(first.revisionKey == second.revisionKey)
        #expect(LibraryFilters().revisionKey == LibraryFilters().revisionKey)
    }

    @Test func authorsAndRatingsMatchAndDropWhenTheWorkIsCovered() {
        let covered = SavedWork(title: "Covered", author: "ZZQ Concealed Author 7735")
        covered.rating = "Explicit"
        let visible = SavedWork(title: "Visible", author: "Public author")
        visible.rating = "General Audiences"
        let blank = SavedWork(title: "Undetermined", author: "Missing Rating")
        blank.rating = "  "
        blank.ao3WorkID = 42
        let gate = PrivacyGate()
        let uncovered = gate.worksExposingMetadata(in: [covered, visible, blank], enabled: true)

        #expect(LibraryFilters.authorNames(in: uncovered) == ["Public author"])
        #expect(LibraryFilters.offeredRatings(in: uncovered) == [.general])
        #expect(LibraryFilters.offeredRatings(in: [blank]).isEmpty)

        var filters = LibraryFilters()
        filters.authors = [covered.author, visible.author]
        filters.ratings = [.explicit, .general]
        let kept = filters.keepingUncoveredWorkFacets(
            in: [covered, visible, blank], gate: gate, hideMature: true
        )
        #expect(kept.authors == [visible.author])
        #expect(kept.ratings == [.general])

        var onlyCovered = LibraryFilters()
        onlyCovered.authors = [covered.author]
        onlyCovered.ratings = [.explicit]
        let dropped = onlyCovered.keepingUncoveredWorkFacets(
            in: [covered, visible], gate: gate, hideMature: true
        )
        #expect(dropped.authors.isEmpty)
        #expect(dropped.ratings.isEmpty)
        #expect(!dropped.hasWorkFacets)

        let shown = kept.apply(to: [covered, visible], gate: gate, hideMature: true)
        #expect(shown.map(\.id) == [visible.id])

        var ratingsOnly = LibraryFilters()
        ratingsOnly.ratings = [.general]
        #expect(ratingsOnly.apply(to: [covered, visible], gate: gate, hideMature: true).map(\.id) == [visible.id])

        let revealed = gate.worksExposingMetadata(in: [covered, visible], enabled: false)
        #expect(Set(LibraryFilters.authorNames(in: revealed)) == [covered.author, visible.author])
    }

    @Test func authorNamesPreferVerifiedIdentitiesAndRatingsMatchAnySelected() {
        let verified = SavedWork(title: "Verified", author: "Stored, Name")
        verified.verifiedAuthorIdentities = [
            AO3AuthorIdentity.nonNavigable("Verified Name", kind: .registered)
        ]
        #expect(LibraryFilters.authorNames(on: verified) == ["Verified Name"])

        let pair = SavedWork(title: "Pair", author: "Ada Lovelace, Bob")
        pair.ao3WorkID = 1234
        pair.rating = "Teen And Up Audiences"
        let general = SavedWork(title: "General", author: "Ada Lovelace")
        general.rating = "General Audiences"
        #expect(LibraryFilters.authorNames(on: pair) == ["Ada Lovelace", "Bob"])

        var filters = LibraryFilters()
        filters.authors = ["Ada Lovelace", "Bob"]
        #expect(filters.matches(pair))
        #expect(!filters.matches(general))
        filters.authors = ["Ada Lovelace", "Cara"]
        #expect(!filters.matches(pair))

        filters.authors = []
        filters.ratings = [.teen, .explicit]
        #expect(filters.matches(pair))
        #expect(!filters.matches(general))
        #expect(LibraryFilters.ratingSummary([]) == "Any")
        #expect(LibraryFilters.ratingSummary([.teen, .general]) == "General, Teen")

        let base = LibraryFilters().revisionKey
        filters.authors = ["Ada Lovelace"]
        #expect(filters.revisionKey != base)
        let withoutTeen = filters.removableFilterChips().first {
            $0.id == "rating:\(AO3SearchFilters.Rating.teen.rawValue)"
        }?.removingThisFilter
        #expect(withoutTeen?.ratings == [.explicit])
        #expect(withoutTeen?.authors == ["Ada Lovelace"])
    }

    @Test func importedCreatorWithACommaMatchesOneAuthor() {
        let work = SavedWork(title: "Imported", author: " Le Guin, Ursula K. ")
        #expect(LibraryFilters.authorNames(on: work) == ["Le Guin, Ursula K."])
        var filters = LibraryFilters()
        filters.authors = ["Le Guin, Ursula K."]
        #expect(filters.matches(work))
    }

    @Test func ratingsActAsOneAlternativeGroupInCollisionAndDropSuggestions() {
        let general = SavedWork(title: "General WIP", author: "Author")
        general.rating = "General Audiences"
        general.isComplete = false
        let teen = SavedWork(title: "Teen WIP", author: "Author")
        teen.rating = "Teen And Up Audiences"
        teen.isComplete = false
        let explicit = SavedWork(title: "Complete", author: "Author")
        explicit.rating = "Explicit"
        explicit.isComplete = true
        let works = [general, teen, explicit]
        var filters = LibraryFilters()
        filters.ratings = [.general, .teen]
        filters.completion = .complete
        #expect(filters.apply(to: works).isEmpty)
        #expect(Set(filters.collidingFilterLabels(in: works)) == ["General, Teen", "Complete"])
        let drops = filters.droppingEachActiveFilter(from: works)
        let ratingsDrop = drops.first { $0.remainingFilters.ratings.isEmpty }
        #expect(ratingsDrop?.remainingCount == 1)
        #expect(ratingsDrop?.remainingFilters.completion == .complete)
    }

    // MARK: - Helpers

    private func makeContext() throws -> ModelContext {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self,
            SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        return ModelContext(container)
    }

    @discardableResult
    private func work(in context: ModelContext, title: String, dateAdded: Date = Date()) -> SavedWork {
        let work = SavedWork(title: title, author: "Writer")
        work.dateAdded = dateAdded
        context.insert(work)
        return work
    }
}
