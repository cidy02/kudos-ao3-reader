import Foundation

/// In-memory filter + sort state for the Library, at parity with the Search
/// filters but applied to the user's saved works rather than an AO3 query. The
/// facet enums (Rating, Warning, Category, Completion, Language) are shared with
/// `AO3SearchFilters` so the two filter UIs offer identical options.
struct LibraryFilters: Equatable {
    /// The user's own organizational tags (kept from the original Library filter).
    var userTags: Set<String> = []
    // AO3 work tags, by category. Matched against the work's categorized tags,
    // falling back to its flat tag list for works not yet refreshed from AO3.
    var fandoms: Set<String> = []
    var characters: Set<String> = []
    var relationships: Set<String> = []
    var additionalTags: Set<String> = []
    var excludeTags: Set<String> = []
    /// AO3 bylines of uncovered works. Several names match a work that has every one of them.
    var authors: Set<String> = []
    // Faceted filters (shared enums with Search).
    /// Empty means any rating. A work has one rating, so several selected ratings match any of them.
    var ratings: Set<AO3SearchFilters.Rating> = []
    var warnings: Set<AO3SearchFilters.Warning> = []
    var excludedWarnings: Set<AO3SearchFilters.Warning> = []
    var categories: Set<AO3SearchFilters.Category> = []
    var excludedCategories: Set<AO3SearchFilters.Category> = []
    var completion: AO3SearchFilters.Completion = .any
    /// A language display name (e.g. "English"); empty means any.
    var language: String = ""
    var wordsFrom: String = ""
    var wordsTo: String = ""
    /// `.natural` keeps each section's own order — History and Reading Now are
    /// most-recently-read first, and their headers say so.
    var sort: LibrarySort = .natural

    /// Work-derived selections must still be supplied by an uncovered work.
    /// The dashboard can also select a bare fandom name (a family chip).
    func keepingWorkFacets(from works: [SavedWork]) -> Self {
        var result = self
        if !fandoms.isEmpty {
            let names = Set(works.flatMap { tagSet($0.workFandoms, fallback: $0.workTags) })
            result.fandoms.formIntersection(names.union(names.map(FandomDisplayName.bareTitle)))
        }
        if !characters.isEmpty {
            result.characters.formIntersection(works.flatMap { tagSet($0.workCharacters, fallback: $0.workTags) })
        }
        if !relationships.isEmpty {
            result.relationships.formIntersection(works.flatMap { tagSet($0.workRelationships, fallback: $0.workTags) })
        }
        if !additionalTags.isEmpty {
            result.additionalTags.formIntersection(works.flatMap { tagSet($0.workFreeforms, fallback: $0.workTags) })
        }
        if !excludeTags.isEmpty { result.excludeTags.formIntersection(works.flatMap(\.workTags)) }
        if !authors.isEmpty { result.authors.formIntersection(Self.authorNames(in: works)) }
        if !ratings.isEmpty { result.ratings.formIntersection(Self.offeredRatings(in: works)) }
        if !language.isEmpty, !works.contains(where: { $0.language.caseInsensitiveCompare(language) == .orderedSame }) {
            result.language = ""
        }
        return result
    }

    var hasWorkFacets: Bool {
        !fandoms.isEmpty || !characters.isEmpty || !relationships.isEmpty
            || !additionalTags.isEmpty || !excludeTags.isEmpty || !language.isEmpty
            || !authors.isEmpty || !ratings.isEmpty
    }

    /// Whether anything beyond the defaults is set — drives the filter button's
    /// "active" icon and the Reset action.
    var hasActiveFilters: Bool {
        hasMatchCriteria || sort != .natural
    }

    private var hasMatchCriteria: Bool {
        !userTags.isEmpty || hasWorkFacets || !warnings.isEmpty || !excludedWarnings.isEmpty
            || !categories.isEmpty || !excludedCategories.isEmpty
            || completion != .any || !wordsFrom.isLibraryBlank || !wordsTo.isLibraryBlank
    }

    /// Every stored field, in a fixed order — the filter half of the Library
    /// dashboard's cache key (`LibraryView.sectionsRevision`).
    ///
    /// That key used to list a hand-picked subset: no characters,
    /// relationships, additional tags, excluded tags, warnings or categories,
    /// and only the *count* of user tags. Changing one of those while another
    /// filter was already on left the key unchanged, so every carousel kept
    /// showing the previous filter's works and counts. Sets are sorted so two
    /// equal filters give the same key whatever order they were built in; the
    /// two control-character separators cannot occur in a tag name.
    var revisionKey: String {
        func joined(_ names: Set<String>) -> String {
            names.sorted().joined(separator: "\u{1F}")
        }
        return [
            joined(userTags),
            joined(fandoms),
            joined(characters),
            joined(relationships),
            joined(additionalTags),
            joined(excludeTags),
            joined(authors),
            joined(Set(ratings.map(\.rawValue))),
            joined(Set(warnings.map(\.rawValue))),
            joined(Set(excludedWarnings.map(\.rawValue))),
            joined(Set(categories.map(\.rawValue))),
            joined(Set(excludedCategories.map(\.rawValue))),
            completion.rawValue,
            language,
            wordsFrom,
            wordsTo,
            sort.rawValue
        ].joined(separator: "\u{1E}")
    }

    // MARK: Summary

    /// The active filters as chips, for the rail the redesign puts under a page
    /// header (spec 1k, 1ad, 1c/1d, 1ah, 1aj).
    ///
    /// Deliberately mirrors `AO3SearchFilters.summaryLabels(excluding:includesSort:)`
    /// — same `SummaryLabel` type, same "only non-default settings appear" rule,
    /// same tag glyphs, sort last — so a Library rail and a Search rail read as
    /// the same control rather than as two lists that happen to look alike.
    ///
    /// Sort is last and unconditional where it applies, for the reason the AO3
    /// version gives: there is always an order in effect, so it is the one label
    /// that is never noise, and it is the setting people most often forget they
    /// set.
    /// One active filter chip on a results rail, with its symbol and the filter
    /// state produced by removing just this filter.
    struct RemovableFilterChip: Equatable, Identifiable {
        var id: String
        var text: String
        var symbol: String?
        /// Spoken VoiceOver label that names the facet so distinct filters with
        /// identical text (e.g. an "English" user tag and the English language
        /// filter) stay distinguishable.
        var accessibilityLabel: String
        var removingThisFilter: LibraryFilters
    }

    /// Active filters as chips in the same order and wording as `summaryLabels`,
    /// each paired with the `LibraryFilters` produced by removing that single chip.
    func removableFilterChips(
        includesSort: Bool = true, includesInProgress: Bool = true
    ) -> [RemovableFilterChip] {
        var chips = tagFilterChips()

        func add(
            _ id: String,
            _ text: String,
            _ symbol: String? = nil,
            accessibilityLabel: String,
            clear: (inout LibraryFilters) -> Void
        ) {
            var remaining = self
            clear(&remaining)
            chips.append(RemovableFilterChip(
                id: id,
                text: text,
                symbol: symbol,
                accessibilityLabel: accessibilityLabel,
                removingThisFilter: remaining
            ))
        }

        for rating in AO3SearchFilters.Rating.allCases.filter(ratings.contains) {
            add(
                "rating:\(rating.rawValue)",
                rating.title,
                accessibilityLabel: "Remove \(rating.title) rating filter"
            ) { $0.ratings.remove(rating) }
        }
        for warning in AO3SearchFilters.Warning.allCases.filter(warnings.contains) {
            add(
                "warning:\(warning.rawValue)",
                warning.title,
                AO3TagSearch.Field.warning.symbol,
                accessibilityLabel: "Remove \(warning.title) warning filter"
            ) {
                $0.warnings.remove(warning)
            }
        }
        for warning in AO3SearchFilters.Warning.allCases.filter(excludedWarnings.contains) {
            add(
                "excludedWarning:\(warning.rawValue)",
                "−\(warning.title)",
                AO3TagSearch.Field.warning.symbol,
                accessibilityLabel: "Remove excluded \(warning.title) warning filter"
            ) {
                $0.excludedWarnings.remove(warning)
            }
        }
        for category in AO3SearchFilters.Category.allCases.filter(categories.contains) {
            add(
                "category:\(category.rawValue)",
                category.title,
                accessibilityLabel: "Remove \(category.title) category filter"
            ) { $0.categories.remove(category) }
        }
        for category in AO3SearchFilters.Category.allCases.filter(excludedCategories.contains) {
            add(
                "excludedCategory:\(category.rawValue)",
                "−\(category.title)",
                accessibilityLabel: "Remove excluded \(category.title) category filter"
            ) {
                $0.excludedCategories.remove(category)
            }
        }
        if completion == .complete || (completion == .inProgress && includesInProgress) {
            add(
                "completion:\(completion.rawValue)",
                completion.title,
                accessibilityLabel: "Remove \(completion.title) completion filter"
            ) { $0.completion = .any }
        }
        if !language.isEmpty {
            add(
                "language:\(language)",
                language,
                accessibilityLabel: "Remove \(language) language filter"
            ) { $0.language = "" }
        }

        if let wordChip = wordRangeFilterChip() {
            chips.append(wordChip)
        }
        if includesSort, sort != .natural {
            add(
                "sort:\(sort.rawValue)",
                "Sort: \(sort.title)",
                accessibilityLabel: "Remove \(sort.title) sort"
            ) { $0.sort = .natural }
        }
        return chips
    }

    private func tagFilterChips() -> [RemovableFilterChip] {
        var chips: [RemovableFilterChip] = []
        func add(
            _ id: String,
            _ text: String,
            _ symbol: String,
            accessibilityLabel: String,
            clear: (inout LibraryFilters) -> Void
        ) {
            var remaining = self
            clear(&remaining)
            chips.append(RemovableFilterChip(
                id: id,
                text: text,
                symbol: symbol,
                accessibilityLabel: accessibilityLabel,
                removingThisFilter: remaining
            ))
        }

        // The user's own tags are not an AO3 tag category, so they take a
        // bookmark glyph of their own rather than borrowing `.freeform`'s —
        // spec 1q is explicit that local User Tags stay "visually distinct" from
        // AO3's.
        for name in userTags.sorted() {
            add("userTag:\(name)", name, "bookmark", accessibilityLabel: "Remove \(name) user tag") {
                $0.userTags.remove(name)
            }
        }
        for name in authors.sorted() {
            add(
                "author:\(name)",
                name,
                "person",
                accessibilityLabel: "Remove \(name) author filter"
            ) { $0.authors.remove(name) }
        }
        for name in fandoms.sorted() {
            add(
                "fandom:\(name)",
                name,
                AO3TagSearch.Field.fandom.symbol,
                accessibilityLabel: "Remove \(name) fandom filter"
            ) { $0.fandoms.remove(name) }
        }
        for name in relationships.sorted() {
            add(
                "relationship:\(name)",
                name,
                AO3TagSearch.Field.relationship.symbol,
                accessibilityLabel: "Remove \(name) relationship filter"
            ) { $0.relationships.remove(name) }
        }
        for name in characters.sorted() {
            add(
                "character:\(name)",
                name,
                AO3TagSearch.Field.character.symbol,
                accessibilityLabel: "Remove \(name) character filter"
            ) { $0.characters.remove(name) }
        }
        for name in additionalTags.sorted() {
            add(
                "additional:\(name)",
                name,
                AO3TagSearch.Field.freeform.symbol,
                accessibilityLabel: "Remove \(name) additional tag filter"
            ) { $0.additionalTags.remove(name) }
        }
        for name in excludeTags.sorted() {
            add(
                "exclude:\(name)",
                "−\(name)",
                AO3TagSearch.Field.freeform.symbol,
                accessibilityLabel: "Remove excluded \(name) tag filter"
            ) { $0.excludeTags.remove(name) }
        }
        return chips
    }

    private func wordRangeFilterChip() -> RemovableFilterChip? {
        let lowerWordBound = wordsFrom.trimmingCharacters(in: .whitespaces)
        let upperWordBound = wordsTo.trimmingCharacters(in: .whitespaces)
        let label: String? = switch (lowerWordBound.isEmpty, upperWordBound.isEmpty) {
        case (false, false): "Words \(lowerWordBound)–\(upperWordBound)"
        case (false, true): Self.minimumWordsLabel(lowerWordBound)
        case (true, false): "Words ≤ \(upperWordBound)"
        case (true, true): nil
        }
        guard let label else { return nil }
        var remaining = self
        remaining.wordsFrom = ""
        remaining.wordsTo = ""
        return RemovableFilterChip(
            id: "words",
            text: label,
            symbol: nil,
            accessibilityLabel: "Remove word count filter, \(label)",
            removingThisFilter: remaining
        )
    }

    func summaryLabels(
        includesSort: Bool = true, includesInProgress: Bool = true
    ) -> [AO3SearchFilters.SummaryLabel] {
        removableFilterChips(includesSort: includesSort, includesInProgress: includesInProgress)
            .map { AO3SearchFilters.SummaryLabel(text: $0.text, symbol: $0.symbol) }
    }

    // MARK: Quick pills

    /// 1ad's "All N" and "WIP N": what each pill would show with every other
    /// filter held. The pills *are* the completion filter (All = any, WIP = in
    /// progress — AO3's posted status, as `FavoriteQuickFilter.wip`), so they
    /// narrow alongside the panel and the collision card can drop them like any
    /// other filter. 1ad's "Offline" pill is not built: Reading Now already
    /// requires the EPUB, so it would always equal All.
    func completionPillCounts(in works: [SavedWork], gate: PrivacyGate, hideMature: Bool) -> (all: Int, wip: Int) {
        var all = self
        all.completion = .any
        var wip = self
        wip.completion = .inProgress
        return (
            all.matchingPopulation(in: works, gate: gate, hideMature: hideMature).count(where: all.matches),
            wip.matchingPopulation(in: works, gate: gate, hideMature: hideMature).count(where: wip.matches)
        )
    }

    // MARK: Collision drops

    /// One active filter removed, with how many works would remain. Sort is not
    /// a narrowing predicate, so it is never a candidate. `id` names the facet
    /// too, so a user tag and a language both called "English" stay two rows.
    struct FilterDrop: Equatable, Identifiable {
        var id: String
        var filterLabel: String
        var remainingCount: Int
        var remainingFilters: LibraryFilters
    }

    /// Evaluates the predicate set minus one member over `works`. Cheap over an
    /// in-memory list; the empty state uses the counts so a colliding set of
    /// filters is actionable rather than apologetic.
    func droppingEachActiveFilter(from works: [SavedWork]) -> [FilterDrop] {
        activeMembers.map { member in
            var remaining = self
            member.clear(&remaining)
            return FilterDrop(
                id: member.id,
                filterLabel: member.label,
                remainingCount: works.filter(remaining.matches).count,
                remainingFilters: remaining
            )
        }
    }

    /// The smallest set of active filters that already matches nothing over
    /// `works` (1ay.3): one filter no work passes on its own, else the first
    /// pair with no work in common, else every active filter. Each member is
    /// judged alone — `self` with every *other* member cleared — so the pair
    /// named really is the collision, not a bystander. O(k² · n) for k filters;
    /// k is a handful of chips.
    func collidingFilterLabels(in works: [SavedWork]) -> [String] {
        let members = activeMembers
        let alone: [LibraryFilters] = members.indices.map { index in
            var only = self
            for other in members.indices where other != index { members[other].clear(&only) }
            return only
        }
        for index in members.indices where !works.contains(where: alone[index].matches) {
            return [members[index].label]
        }
        for first in members.indices {
            for second in members.indices where second > first {
                let overlap = works.contains { alone[first].matches($0) && alone[second].matches($0) }
                if !overlap { return [members[first].label, members[second].label] }
            }
        }
        return members.map(\.label)
    }

    private struct Member {
        /// "<facet>:<value>", unique among the active filters.
        var id: String
        var label: String
        /// Added to `label` only when another active filter reads the same.
        var facet: String
        var clear: (inout LibraryFilters) -> Void
    }

    /// Every active narrowing filter, labelled as `summaryLabels` labels it,
    /// with how to clear just that one. Sort is not a narrowing predicate, so
    /// it is never a member. Two members that would read the same (a user tag
    /// and a language both "English") are told apart by their facet.
    private var activeMembers: [Member] {
        var members: [Member] = []
        func add(
            _ facet: String, _ key: String, _ label: String,
            _ clear: @escaping (inout LibraryFilters) -> Void
        ) {
            members.append(Member(id: "\(facet):\(key)", label: label, facet: facet, clear: clear))
        }
        for name in userTags.sorted() { add("your tag", name, name) { $0.userTags.remove(name) } }
        for name in fandoms.sorted() { add("fandom", name, name) { $0.fandoms.remove(name) } }
        for name in characters.sorted() { add("character", name, name) { $0.characters.remove(name) } }
        for name in relationships.sorted() { add("relationship", name, name) { $0.relationships.remove(name) } }
        for name in additionalTags.sorted() { add("tag", name, name) { $0.additionalTags.remove(name) } }
        for name in excludeTags.sorted() { add("excluded tag", name, "−\(name)") { $0.excludeTags.remove(name) } }
        for name in authors.sorted() { add("author", name, name) { $0.authors.remove(name) } }
        // Selected ratings form one OR predicate. Removing a single option
        // would narrow that predicate, so it cannot resolve a collision.
        let selectedRatings = AO3SearchFilters.Rating.allCases.filter { $0 != .any && ratings.contains($0) }
        if let first = selectedRatings.first {
            let label = selectedRatings.count == 1 ? first.title : Self.ratingSummary(ratings)
            let key = selectedRatings.map(\.rawValue).joined(separator: ",")
            add("rating", key, label) { $0.ratings = [] }
        }
        for warning in AO3SearchFilters.Warning.allCases where warnings.contains(warning) {
            add("warning", warning.rawValue, warning.title) { $0.warnings.remove(warning) }
        }
        for warning in AO3SearchFilters.Warning.allCases where excludedWarnings.contains(warning) {
            add("excluded warning", warning.rawValue, "−\(warning.title)") { $0.excludedWarnings.remove(warning) }
        }
        for category in AO3SearchFilters.Category.allCases where categories.contains(category) {
            add("category", category.rawValue, category.title) { $0.categories.remove(category) }
        }
        for category in AO3SearchFilters.Category.allCases where excludedCategories.contains(category) {
            add("excluded category", category.rawValue, "−\(category.title)") { $0.excludedCategories.remove(category) }
        }
        if completion != .any { add("status", completion.rawValue, completion.title) { $0.completion = .any } }
        if !language.isEmpty { add("language", language, language) { $0.language = "" } }
        let lowerWordBound = wordsFrom.trimmingCharacters(in: .whitespaces)
        let upperWordBound = wordsTo.trimmingCharacters(in: .whitespaces)
        let wordLabel: String? = switch (lowerWordBound.isEmpty, upperWordBound.isEmpty) {
        case (false, false): "Words \(lowerWordBound)–\(upperWordBound)"
        case (false, true): Self.minimumWordsLabel(lowerWordBound)
        case (true, false): "Words ≤ \(upperWordBound)"
        case (true, true): nil
        }
        if let wordLabel {
            add("words", wordLabel, wordLabel) {
                $0.wordsFrom = ""
                $0.wordsTo = ""
            }
        }
        let repeated = Dictionary(grouping: members, by: \.label).filter { $0.value.count > 1 }.keys
        return members.map { member in
            var member = member
            if repeated.contains(member.label) { member.label += " (\(member.facet))" }
            return member
        }
    }

    // MARK: Applying

    /// Filters and sorts a list of works by the current settings.
    func apply(to works: [SavedWork]) -> [SavedWork] {
        let kept = works.filter(matches)
        return sort == .natural ? kept : kept.sorted(by: isOrderedBefore)
    }

    // Lint: multi-facet predicate reads safest as one guard sequence.
    /// Whether a single work passes every active filter (AND across fields; AND
    /// within a multi-select field, matching AO3's "include all" tag behavior).
    /// Each tag facet builds its per-work `Set` only when that facet is actually
    /// set — with no active filters this is pure guard fall-through, so applying
    /// default filters over a large library costs no per-work set construction
    /// (and no faulting of the `tags` relationship).
    func matches(_ work: SavedWork) -> Bool { // swiftlint:disable:this cyclomatic_complexity
        if !userTags.isEmpty, !userTags.isSubset(of: Set(work.tags.map(\.name))) { return false }
        // By family: "Doctor Who" and "Doctor Who (2005)" are one fandom here,
        // as Browse (1g) and every kicker already treat them.
        if !fandoms.isEmpty,
           !Set(fandoms.map(FandomDisplayName.bareTitle))
            .isSubset(of: Set(tagSet(work.workFandoms, fallback: work.workTags).map(FandomDisplayName.bareTitle))) {
            return false
        }
        if !characters.isEmpty,
           !characters.isSubset(of: tagSet(work.workCharacters, fallback: work.workTags)) { return false }
        if !relationships.isEmpty,
           !relationships.isSubset(of: tagSet(work.workRelationships, fallback: work.workTags)) { return false }
        if !additionalTags.isEmpty,
           !additionalTags.isSubset(of: tagSet(work.workFreeforms, fallback: work.workTags)) { return false }
        if !excludeTags.isEmpty, !excludeTags.isDisjoint(with: Set(work.workTags)) { return false }
        if !authors.isEmpty, !authors.isSubset(of: Set(Self.authorNames(on: work))) { return false }

        if !ratings.isEmpty, !ratings.contains(where: { $0.matchesRatingText(work.rating) }) { return false }

        if !warnings.isEmpty {
            let tags = work.workWarnings.isEmpty ? work.workTags : work.workWarnings
            let present = FilterTextMatching.lowercased(tags)
            for warning in warnings where !warning.matchNames.contains(where: { present.contains($0.lowercased()) }) {
                return false
            }
        }
        if !excludedWarnings.isEmpty {
            let tags = work.workWarnings.isEmpty ? work.workTags : work.workWarnings
            let present = FilterTextMatching.lowercased(tags)
            for warning in excludedWarnings
                where warning.matchNames.contains(where: { present.contains($0.lowercased()) }) {
                return false
            }
        }

        if !categories.isEmpty {
            let tags = work.workCategories.isEmpty ? work.workTags : work.workCategories
            let present = FilterTextMatching.lowercased(tags)
            for category in categories where !present.contains(category.title.lowercased()) {
                return false
            }
        }
        if !excludedCategories.isEmpty {
            let tags = work.workCategories.isEmpty ? work.workTags : work.workCategories
            let present = FilterTextMatching.lowercased(tags)
            for category in excludedCategories where present.contains(category.title.lowercased()) {
                return false
            }
        }

        switch completion {
        case .any: break
        case .complete: if !work.isComplete { return false }
        case .inProgress: if work.isComplete { return false }
        }

        if !language.isEmpty,
           work.language.caseInsensitiveCompare(language) != .orderedSame { return false }

        // Word-count bounds only apply to works whose count is known (> 0); works
        // not yet refreshed from AO3 keep an unknown count and aren't hidden.
        if work.wordCount > 0 {
            if let from = FilterTextMatching.bound(wordsFrom), work.wordCount < from { return false }
            if let to = FilterTextMatching.bound(wordsTo), work.wordCount > to { return false }
        }

        return true
    }

    private func isOrderedBefore(_ first: SavedWork, _ second: SavedWork) -> Bool {
        switch sort {
        case .natural: false
        case .dateAdded: first.dateAdded > second.dateAdded
        case .dateDownloaded:
            (first.downloadedAt ?? first.dateAdded) > (second.downloadedAt ?? second.dateAdded)
        case .lastRead:
            // Most recently read first; never-read works last. An HTML read counts.
            switch (first.shelfLastReadDate, second.shelfLastReadDate) {
            case let (lhs?, rhs?): lhs > rhs
            case (_?, nil): true
            default: false
            }
        case .title: first.title.localizedCaseInsensitiveCompare(second.title) == .orderedAscending
        case .author: first.author.localizedCaseInsensitiveCompare(second.author) == .orderedAscending
        case .wordCount: first.wordCount > second.wordCount
        case .kudos: first.kudos > second.kudos
        }
    }

    // MARK: Helpers

    /// The set to match a categorized tag field against: the work's own categorized
    /// list, or its flat tag list when the work hasn't been refreshed from AO3 yet.
    private func tagSet(_ categorized: [String], fallback: [String]) -> Set<String> {
        Set(categorized.isEmpty ? fallback : categorized)
    }

    /// Verified AO3 identities win. Legacy AO3 bylines are comma-separated,
    /// while an imported creator can have a comma in their name.
    static func authorNames(on work: SavedWork) -> [String] {
        let verified = work.verifiedAuthorIdentities.map(\.displayName).compactMap(trimmedName)
        if !verified.isEmpty { return verified }
        if work.ao3WorkID == nil, WorkTags.ao3WorkID(from: work.sourceURL) == nil {
            return trimmedName(work.author).map { [$0] } ?? []
        }
        return work.author.split(separator: ",").compactMap { trimmedName(String($0)) }
    }

    /// Distinct author names, sorted. Callers pass uncovered works only.
    static func authorNames(in works: [SavedWork]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for name in works.flatMap({ authorNames(on: $0) }) where seen.insert(name).inserted {
            result.append(name)
        }
        return result.sorted()
    }

    /// Ratings an uncovered work actually carries, in AO3's ladder order. A blank
    /// rating matches none of them: missing is undetermined, not Not Rated.
    static func offeredRatings(in works: [SavedWork]) -> [AO3SearchFilters.Rating] {
        AO3SearchFilters.Rating.allCases.filter { rating in
            rating != .any && works.contains { rating.matchesRatingText($0.rating) }
        }
    }

    /// Menu value for the rating row. Empty reads as Any; several keep ladder order.
    static func ratingSummary(_ ratings: Set<AO3SearchFilters.Rating>) -> String {
        let chosen = AO3SearchFilters.Rating.allCases.filter { $0 != .any && ratings.contains($0) }
        if chosen.isEmpty { return "Any" }
        return chosen.map { rating in
            switch rating {
            case .general: "General"
            case .teen: "Teen"
            default: rating.title
            }
        }.joined(separator: ", ")
    }

    private static func trimmedName(_ raw: String) -> String? {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }
}

extension LibraryFilters {
    #if DEBUG
    /// Counts actual uncovered work-facet scans so section-page tests can fail
    /// if a body pass recomputes `keepingUncoveredWorkFacets` more than once.
    @MainActor static var onUncoveredWorkFacetScanForTests: (() -> Void)?
    #endif

    func keepingUncoveredWorkFacets(
        in works: @autoclosure () -> [SavedWork], gate: PrivacyGate, hideMature: Bool
    ) -> Self {
        guard hideMature, hasWorkFacets else { return self }
        #if DEBUG
        Self.onUncoveredWorkFacetScanForTests?()
        #endif
        return keepingWorkFacets(from: gate.worksExposingMetadata(in: works(), enabled: hideMature))
    }

    /// Unfiltered lists may count and draw Blur placeholders. Once a predicate
    /// is set, membership in the result would answer a question about the work.
    func matchingPopulation(in works: [SavedWork], gate: PrivacyGate, hideMature: Bool) -> [SavedWork] {
        hasMatchCriteria ? gate.worksExposingMetadata(in: works, enabled: hideMature) : works
    }

    func apply(to works: [SavedWork], gate: PrivacyGate, hideMature: Bool) -> [SavedWork] {
        if hasMatchCriteria {
            return apply(to: matchingPopulation(in: works, gate: gate, hideMature: hideMature))
        }
        guard sort != .natural else { return works }
        // Keep a placeholder in its original slot when only the sort changes.
        var sorted = gate.worksExposingMetadata(in: works, enabled: hideMature)
            .sorted(by: isOrderedBefore).makeIterator()
        return works.map { work in
            gate.isConcealed(work, enabled: hideMature) ? work : (sorted.next() ?? work)
        }
    }
}

/// The Library's sort options, the same on Android (`LibrarySort.kt`). Last Read
/// and Kudos are the owner's additions (2026-10-03): the kudos count is kept on
/// each saved work, refreshed with its metadata.
enum LibrarySort: String, CaseIterable, Identifiable, Equatable {
    case natural, dateAdded, dateDownloaded, lastRead, title, author, wordCount, kudos
    var id: String {
        rawValue
    }

    var title: String {
        switch self {
        case .natural: "Default"
        case .dateAdded: "Date Added"
        case .dateDownloaded: "Date Downloaded"
        case .lastRead: "Last Read"
        case .title: "Title"
        case .author: "Author"
        case .wordCount: "Word Count"
        case .kudos: "Kudos"
        }
    }
}

// MARK: - Shared-enum matching against locally stored strings

extension AO3SearchFilters.Rating {
    /// Whether a stored rating string (e.g. "Teen And Up Audiences") matches this
    /// rating. Lenient because EPUB and AO3 spellings differ slightly.
    func matchesRatingText(_ text: String) -> Bool {
        let ratingText = text.lowercased()
        switch self {
        case .any: return true
        case .general: return ratingText.contains("general")
        case .teen: return ratingText.contains("teen")
        case .mature: return ratingText.contains("mature")
        case .explicit: return ratingText.contains("explicit")
        case .notRated: return ratingText.contains("not rated")
        }
    }
}

extension AO3SearchFilters.Warning {
    /// The names AO3 uses for this warning across EPUB subjects and work pages
    /// (only "Underage" differs from the canonical title).
    var matchNames: [String] {
        switch self {
        case .underage: ["Underage Sex", "Underage"]
        default: [title]
        }
    }
}

private extension String {
    var isLibraryBlank: Bool {
        trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

extension LibraryFilters {
    /// 1ay's "50k+ words": a lower bound reads as a size, compact like every
    /// other count on a chip. A bound that is not a number stays as typed.
    static func minimumWordsLabel(_ bound: String) -> String {
        guard let value = Int(bound) else { return "Words ≥ \(bound)" }
        return "\(value.compactCount)+ words"
    }
}
