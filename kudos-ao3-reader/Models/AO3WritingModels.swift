import Foundation

// MARK: - Form parameter keys (otwarchive Work / Chapter / Series forms)

/// Named constants for the work, chapter, series, and bulk-edit POST keys
/// otwarchive actually emits. Values come from
/// `app/views/works/_standard_form.html.erb`, `_work_form_tags.html.erb`,
/// `_chapter_form.html.erb`, `series/edit.html.erb`, and
/// `works/edit_multiple.html.erb`.
/// `nonisolated`: string constants only, read from the `AO3Client` actor when it builds a POST.
nonisolated enum AO3WorkFormField {
    static let authenticityToken = "authenticity_token"
    static let methodOverride = "_method"

    static let title = "work[title]"
    static let rating = "work[rating_string]"
    static let warnings = "work[archive_warning_strings][]"
    static let categories = "work[category_strings][]"
    static let fandoms = "work[fandom_string]"
    static let relationships = "work[relationship_string]"
    static let characters = "work[character_string]"
    static let additionalTags = "work[freeform_string]"
    static let languageID = "work[language_id]"
    static let summary = "work[summary]"
    static let notes = "work[notes]"
    static let endnotes = "work[endnotes]"
    static let collectionNames = "work[collection_names]"
    static let collectionsToAdd = "work[collections_to_add]"
    static let collectionsToRemove = "work[collections_to_remove][]"
    static let recipients = "work[recipients]"
    static let wipLength = "work[wip_length]"
    static let backdate = "work[backdate]"
    static let restricted = "work[restricted]"
    static let moderatedCommenting = "work[moderated_commenting_enabled]"
    static let commentPermissions = "work[comment_permissions]"
    static let anonymous = "work[anonymous]"
    static let collectionInbox = "work[collection_inbox]"
    static let workSkinID = "work[work_skin_id]"
    static let seriesID = "work[series_attributes][id]"
    static let seriesTitle = "work[series_attributes][title]"
    static let parentURL = "work[parent_work_relationships_attributes][0][url]"
    static let parentTitle = "work[parent_work_relationships_attributes][0][title]"
    static let parentAuthor = "work[parent_work_relationships_attributes][0][author]"
    static let parentLanguageID = "work[parent_work_relationships_attributes][0][language_id]"
    static let parentTranslation = "work[parent_work_relationships_attributes][0][translation]"
    static let chapterTitle = "work[chapter_attributes][title]"
    static let chapterSummary = "work[chapter_attributes][summary]"
    static let chapterContent = "work[chapter_attributes][content]"
    static let chapterPublishedYear = "work[chapter_attributes][published_at(1i)]"
    static let chapterPublishedMonth = "work[chapter_attributes][published_at(2i)]"
    static let chapterPublishedDay = "work[chapter_attributes][published_at(3i)]"
    static let authorIDs = "work[author_attributes][ids][]"
    static let coauthors = "work[author_attributes][coauthors][]"
    static let authorByline = "work[author_attributes][byline]"
    static let pseudsToAdd = "work[pseuds_to_add]"
    static let removeSelfAsCreator = "remove_me"
    static let workIDs = "work_ids[]"

    static let chapterOnlyTitle = "chapter[title]"
    static let chapterPosition = "chapter[position]"
    static let chapterWipLength = "chapter[wip_length]"
    static let chapterOnlySummary = "chapter[summary]"
    static let chapterNotes = "chapter[notes]"
    static let chapterEndnotes = "chapter[endnotes]"
    static let chapterOnlyContent = "chapter[content]"
    static let chapterAuthorIDs = "chapter[author_attributes][ids][]"
    static let chapterOnlyPublishedYear = "chapter[published_at(1i)]"
    static let chapterOnlyPublishedMonth = "chapter[published_at(2i)]"
    static let chapterOnlyPublishedDay = "chapter[published_at(3i)]"

    static let seriesFormTitle = "series[title]"
    static let seriesSummary = "series[summary]"
    static let seriesNotes = "series[series_notes]"
    static let seriesComplete = "series[complete]"
    static let seriesAuthorIDs = "series[author_attributes][ids][]"
    static let seriesAuthorByline = "series[author_attributes][byline]"
    static let serialOrder = "serial[]"
    static let serialWorks = "serial_works[]"

    static let saveButton = "save_button"
    static let previewButton = "preview_button"
    static let postButton = "post_button"
    static let updateButton = "update_button"
    static let editButton = "edit_button"
    static let postWithoutPreviewButton = "post_without_preview_button"
}

/// Which posting-fieldset submit the form should send. Names match
/// `_posting_fieldset.html.erb` / `chapters/_posting_fieldset.html.erb`.
enum AO3WorkSubmitAction: String, Equatable, Sendable {
    case saveDraft = "save_button"
    case preview = "preview_button"
    case post = "post_button"
    case update = "update_button"
    case edit = "edit_button"
    case postWithoutPreview = "post_without_preview_button"
}

/// New work, posted edit, unposted draft, or the tags-only page.
enum AO3WorkFormKind: String, Equatable, Sendable {
    case new
    case edit
    case draft
    case editTags
}

// MARK: - Editor tags (1bu / 1bp)

/// One tag in the work editor. Autocomplete is suggestion, not a whitelist —
/// a free-typed name still POSTs. Suggestions from AO3's autocomplete JSON
/// are treated as canonical when the payload has no canonical flag.
nonisolated struct AO3EditorTag: Equatable, Hashable, Identifiable, Sendable {
    var name: String
    var isCanonical: Bool
    var workCount: Int?

    var id: String { name }
}

/// Ordered tag lists AO3 stores as comma-separated strings (`fandom_string`,
/// `relationship_string`, `character_string`, `freeform_string`). Order is
/// preserved because AO3 keeps entry order.
nonisolated struct AO3WorkTagSet: Equatable, Sendable {
    var rating: String = ""
    var warnings: [String] = []
    var categories: [String] = []
    var fandoms: [String] = []
    var relationships: [String] = []
    var characters: [String] = []
    var additionalTags: [String] = []

    /// Whether any tag **list** carries anything. Excludes `rating`, which is a
    /// single value rather than a list: `AO3BulkEditChanges` tracks the bulk rating
    /// separately and can set it in one POST safely, because there is nothing to
    /// merge against.
    var hasTagLists: Bool {
        !(warnings.isEmpty && categories.isEmpty && fandoms.isEmpty
            && relationships.isEmpty && characters.isEmpty && additionalTags.isEmpty)
    }

    func diff(toward desired: AO3WorkTagSet) -> AO3WorkTagDiff {
        AO3WorkTagDiff(
            rating: rating == desired.rating ? nil : desired.rating,
            warningsAdded: AO3TagListDiff.added(from: warnings, to: desired.warnings),
            warningsRemoved: AO3TagListDiff.removed(from: warnings, to: desired.warnings),
            categoriesAdded: AO3TagListDiff.added(from: categories, to: desired.categories),
            categoriesRemoved: AO3TagListDiff.removed(from: categories, to: desired.categories),
            fandomsAdded: AO3TagListDiff.added(from: fandoms, to: desired.fandoms),
            fandomsRemoved: AO3TagListDiff.removed(from: fandoms, to: desired.fandoms),
            relationshipsAdded: AO3TagListDiff.added(from: relationships, to: desired.relationships),
            relationshipsRemoved: AO3TagListDiff.removed(from: relationships, to: desired.relationships),
            charactersAdded: AO3TagListDiff.added(from: characters, to: desired.characters),
            charactersRemoved: AO3TagListDiff.removed(from: characters, to: desired.characters),
            additionalAdded: AO3TagListDiff.added(from: additionalTags, to: desired.additionalTags),
            additionalRemoved: AO3TagListDiff.removed(from: additionalTags, to: desired.additionalTags)
        )
    }

    func parameters() -> [(String, String)] {
        var pairs: [(String, String)] = []
        if !rating.isEmpty {
            pairs.append((AO3WorkFormField.rating, rating))
        }
        if warnings.isEmpty {
            pairs.append((AO3WorkFormField.warnings, ""))
        } else {
            for warning in warnings {
                pairs.append((AO3WorkFormField.warnings, warning))
            }
        }
        // Same shape as the warnings branch above, and for the same reason: an
        // empty array that emits nothing leaves AO3's existing categories in
        // place, so clearing every category silently did nothing. AO3's own form
        // posts an empty value for exactly this.
        if categories.isEmpty {
            pairs.append((AO3WorkFormField.categories, ""))
        } else {
            for category in categories {
                pairs.append((AO3WorkFormField.categories, category))
            }
        }
        pairs.append((AO3WorkFormField.fandoms, AO3TagListDiff.joined(fandoms)))
        pairs.append((AO3WorkFormField.relationships, AO3TagListDiff.joined(relationships)))
        pairs.append((AO3WorkFormField.characters, AO3TagListDiff.joined(characters)))
        pairs.append((AO3WorkFormField.additionalTags, AO3TagListDiff.joined(additionalTags)))
        return pairs
    }
}

/// Add/remove lists produced by comparing two ordered tag sets. Used by
/// `editTags` so a chip removal is a diff, then the full replacement AO3
/// expects is submitted.
nonisolated struct AO3WorkTagDiff: Equatable, Sendable {
    var rating: String?
    var warningsAdded: [String]
    var warningsRemoved: [String]
    var categoriesAdded: [String]
    var categoriesRemoved: [String]
    var fandomsAdded: [String]
    var fandomsRemoved: [String]
    var relationshipsAdded: [String]
    var relationshipsRemoved: [String]
    var charactersAdded: [String]
    var charactersRemoved: [String]
    var additionalAdded: [String]
    var additionalRemoved: [String]

    var isEmpty: Bool {
        rating == nil
            && warningsAdded.isEmpty && warningsRemoved.isEmpty
            && categoriesAdded.isEmpty && categoriesRemoved.isEmpty
            && fandomsAdded.isEmpty && fandomsRemoved.isEmpty
            && relationshipsAdded.isEmpty && relationshipsRemoved.isEmpty
            && charactersAdded.isEmpty && charactersRemoved.isEmpty
            && additionalAdded.isEmpty && additionalRemoved.isEmpty
    }
}

/// `nonisolated`: pure functions over string arrays, used by the `AO3Client` actor and value types.
nonisolated enum AO3TagListDiff {
    static func added(from current: [String], to desired: [String]) -> [String] {
        let have = Set(current.map(normalize))
        return desired.filter { !have.contains(normalize($0)) }
    }

    static func removed(from current: [String], to desired: [String]) -> [String] {
        let keep = Set(desired.map(normalize))
        return current.filter { !keep.contains(normalize($0)) }
    }

    /// Apply add-then-remove to one work's current list, preserving remaining
    /// order and appending adds at the end.
    static func applying(
        current: [String], adding: [String], removing: [String]
    ) -> [String] {
        let drop = Set(removing.map(normalize))
        var seen = Set<String>()
        var result: [String] = []
        for name in current + adding {
            let key = normalize(name)
            guard !key.isEmpty, !drop.contains(key), seen.insert(key).inserted else {
                continue
            }
            result.append(name.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return result
    }

    static func split(_ raw: String) -> [String] {
        raw.split(separator: ",", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    static func joined(_ names: [String]) -> String {
        names
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
    }

    private static func normalize(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

// MARK: - Collections / gifts / series (1bw)

/// How 1bw labels a collection row. Closed wins over moderated so a closed
/// moderated collection is shown as closed to new works.
enum AO3CollectionRowState: String, Equatable, Sendable {
    case open
    case closed
    case moderated
    case unknown
}

nonisolated struct AO3CollectionAccess: Equatable, Sendable {
    var isOpen: Bool = true
    var isModerated: Bool = false
    var isUnrevealed: Bool = false
    var isAnonymous: Bool = false
    /// False for a search hit: AO3's autocomplete says only "not closed".
    var isDescribed: Bool = true

    var rowState: AO3CollectionRowState {
        if !isOpen { return .closed }
        if !isDescribed { return .unknown }
        if isModerated { return .moderated }
        return .open
    }
}

/// A collection the work can join, with state on the row so submitting to a
/// moderated collection can be shown as pending before the tap.
nonisolated struct AO3CollectionOffer: Equatable, Identifiable, Sendable {
    var name: String
    var title: String
    var access: AO3CollectionAccess
    var isSelected: Bool = false

    var id: String { name }
}

nonisolated struct AO3GiftRecipient: Equatable, Identifiable, Sendable {
    var name: String
    var id: String { name }
}

/// One entry of the work form's "Current Series": the series, and the
/// `SerialWork` its "Remove Work From Series" link deletes.
nonisolated struct AO3CurrentSeries: Equatable, Identifiable, Sendable {
    var seriesID: Int
    var title: String
    var serialWorkID: Int?

    var id: Int { seriesID }
}

nonisolated struct AO3SeriesMembership: Equatable, Identifiable, Sendable {
    var seriesID: Int
    var title: String
    var position: Int?
    var workCount: Int?
    var isSelected: Bool = false

    var id: Int { seriesID }
}

nonisolated struct AO3ParentWorkDraft: Equatable, Sendable {
    var url: String = ""
    var title: String = ""
    var author: String = ""
    var languageID: String = ""
    var isTranslation: Bool = false
}

nonisolated struct AO3FormOption: Equatable, Identifiable, Sendable {
    var value: String
    var title: String
    var isSelected: Bool = false
    var id: String { value }
}

nonisolated struct AO3WorkChapterDraft: Equatable, Sendable {
    var title: String = ""
    var summary: String = ""
    var content: String = ""
    var publishedYear: String = ""
    var publishedMonth: String = ""
    var publishedDay: String = ""
    /// False when AO3's edit page left the text box out. It does for a work
    /// with more than one chapter (`_standard_form.html.erb`: `unless
    /// @chapters`), while still serving chapter 1's title and date. The text
    /// is then neither shown nor sent: `works#update` assigns whatever
    /// `chapter_attributes` it is given to chapter 1, so an empty text was
    /// refused ("at least 10 characters") and took the whole save with it,
    /// and a typed one would have replaced chapter 1 (audit A4-1).
    var contentServed: Bool = true
}

/// `published_at(1i/2i/3i)` ↔ `Date`, for the work and chapter forms' backdate.
/// otwarchive draws the field with Rails' `date_select` (`start_year:
/// Date.current.year, end_year: 1950`), whose option values are unpadded
/// numbers — "2024", "3", "7" — so that is what is read and written back.
nonisolated enum AO3PublicationDate {
    /// The oldest year AO3's own year select offers.
    static let earliestYear = 1950

    /// AO3's select runs 1950 to this year; a backdate is never in the future.
    static var allowedRange: ClosedRange<Date> {
        (date(year: String(earliestYear), month: "1", day: "1") ?? .distantPast) ... Date()
    }

    static func date(
        year: String, month: String, day: String,
        calendar: Calendar = Calendar(identifier: .gregorian)
    ) -> Date? {
        guard let year = Int(year), let month = Int(month), let day = Int(day) else { return nil }
        return calendar.date(from: DateComponents(year: year, month: month, day: day))
    }

    struct Fields: Equatable {
        var year: String
        var month: String
        var day: String
    }

    static func fields(for date: Date, calendar: Calendar = Calendar(identifier: .gregorian)) -> Fields {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return Fields(
            year: String(parts.year ?? earliestYear),
            month: String(parts.month ?? 1),
            day: String(parts.day ?? 1)
        )
    }
}

nonisolated struct AO3CreatorDraft: Equatable, Sendable {
    var selectedPseudIDs: [String] = []
    var availablePseuds: [AO3FormOption] = []
    var coauthorByline: String = ""
}

nonisolated struct AO3WorkHiddenField: Equatable, Hashable, Sendable {
    var name: String
    var value: String
}

// MARK: - Work form (1bo / 1bs)

/// Parsed `/works/new`, `/works/:id/edit`, or a draft of the same form.
/// Grouped the way 1bo draws it: Required, Tags, Association, Text, Publication.
nonisolated struct AO3WorkForm: Equatable, Sendable {
    var kind: AO3WorkFormKind
    var workID: Int?
    var actionURL: URL
    var httpMethodOverride: String?
    var csrfToken: String
    var isDraft: Bool
    var isPosted: Bool

    // Required
    var title: String = ""
    var rating: String = ""
    var ratingOptions: [AO3FormOption] = []
    var warnings: [String] = []
    var warningOptions: [AO3FormOption] = []
    var fandoms: [String] = []
    var languageID: String = ""
    var languageOptions: [AO3FormOption] = []

    // Tags
    var categories: [String] = []
    var categoryOptions: [AO3FormOption] = []
    var relationships: [String] = []
    var characters: [String] = []
    var additionalTags: [String] = []

    // Association
    var collections: [AO3CollectionOffer] = []
    var collectionNames: [String] = []
    var gifts: [AO3GiftRecipient] = []
    var series: [AO3SeriesMembership] = []
    var newSeriesTitle: String = ""
    /// The series the work is already in — `_standard_form`'s "Current
    /// Series". Read-only: the form posts none of it, and `series` above only
    /// ever adds (`Work#series_attributes=` skips a series the work is in).
    var currentSeries: [AO3CurrentSeries] = []

    /// The typed new-series title as it will be posted, or nil when it is only
    /// whitespace — which must neither create a series nor un-pick one.
    static func newSeriesTitle(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    var parentWork: AO3ParentWorkDraft = AO3ParentWorkDraft()
    var existingParentTitles: [String] = []

    // Text
    var summary: String = ""
    var notes: String = ""
    var endnotes: String = ""
    var chapter: AO3WorkChapterDraft?
    var creators: AO3CreatorDraft = AO3CreatorDraft()

    // Publication
    var chaptersPosted: Int?
    var chapterTotal: String = ""
    var isChaptered: Bool = false
    var backdate: Bool = false
    var restricted: Bool = false
    var moderatedCommenting: Bool = false
    var commentPermissions: String = ""
    var commentPermissionOptions: [AO3FormOption] = []
    var anonymous: Bool?
    var collectionInbox: Bool?
    var workSkinID: String = ""
    var workSkinOptions: [AO3FormOption] = []
    var hiddenFields: [AO3WorkHiddenField] = []
    /// Present when another creator besides the signed-in user is listed on the
    /// work (`works/edit.html.erb`, otwarchive 452391b6).
    var canRemoveMe: Bool = false
    /// Present only for posted works (`works/edit.html.erb`, otwarchive 452391b6).
    var canOrphan: Bool = false

    var tagSet: AO3WorkTagSet {
        AO3WorkTagSet(
            rating: rating,
            warnings: warnings,
            categories: categories,
            fandoms: fandoms,
            relationships: relationships,
            characters: characters,
            additionalTags: additionalTags
        )
    }

    /// Names the UI can show when Post is blocked locally. Draft save is not
    /// gated here — AO3 still validates on the server.
    func missingRequiredFields() -> [String] {
        var missing: [String] = []
        if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            missing.append("Title")
        }
        if rating.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            missing.append("Rating")
        }
        if warnings.isEmpty {
            missing.append("Archive Warning")
        }
        if fandoms.isEmpty {
            missing.append("Fandoms")
        }
        if languageID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            missing.append("Language")
        }
        if kind == .new || isDraft, let chapter, chapter.contentServed, chapter.content
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            missing.append("Work Text")
        }
        return missing
    }

    func applyingCollectionStates(_ offers: [AO3CollectionOffer]) -> AO3WorkForm {
        var copy = self
        let selected = Set(collectionNames.map { $0.lowercased() })
        var merged: [AO3CollectionOffer] = []
        var seen = Set<String>()
        for offer in offers {
            var row = offer
            // By name only: `work[collection_names]` holds names, and a title
            // is not one — the writer's "Salt" (`salt_exchange`) is not `salt`.
            row.isSelected = selected.contains(offer.name.lowercased())
            merged.append(row)
            seen.insert(offer.name.lowercased())
        }
        for name in collectionNames where !seen.contains(name.lowercased()) {
            merged.append(
                AO3CollectionOffer(
                    name: name,
                    title: name,
                    access: AO3CollectionAccess(),
                    isSelected: true
                )
            )
        }
        copy.collections = merged
        return copy
    }

    /// What `work[collection_names]` posts. The collections picker edits
    /// `collections` (every parsed name is in it, selected), so that is the
    /// truth once it exists; this used to post `collectionNames` as parsed, and
    /// ticking or unticking a collection changed nothing on save.
    var postedCollectionNames: [String] {
        collections.isEmpty ? collectionNames : collections.filter(\.isSelected).map(\.name)
    }

    /// Full replacement body AO3's work form expects, plus the chosen submit.
    func parameters(submit: AO3WorkSubmitAction) -> [(String, String)] {
        var pairs: [(String, String)] = [
            (AO3WorkFormField.authenticityToken, csrfToken)
        ]
        if let method = httpMethodOverride, !method.isEmpty {
            pairs.append((AO3WorkFormField.methodOverride, method))
        }
        pairs.append((AO3WorkFormField.title, title))
        pairs.append(contentsOf: tagSet.parameters())
        pairs.append((AO3WorkFormField.languageID, languageID))
        pairs.append((AO3WorkFormField.summary, summary))
        pairs.append((AO3WorkFormField.notes, notes))
        pairs.append((AO3WorkFormField.endnotes, endnotes))
        pairs.append(
            (AO3WorkFormField.collectionNames, AO3TagListDiff.joined(postedCollectionNames))
        )
        pairs.append(
            (AO3WorkFormField.recipients, AO3TagListDiff.joined(gifts.map(\.name)))
        )
        if let selected = series.first(where: \.isSelected) {
            pairs.append((AO3WorkFormField.seriesID, String(selected.seriesID)))
        } else if let title = Self.newSeriesTitle(newSeriesTitle) {
            pairs.append((AO3WorkFormField.seriesTitle, title))
        } else {
            pairs.append((AO3WorkFormField.seriesID, ""))
            pairs.append((AO3WorkFormField.seriesTitle, ""))
        }
        if !parentWork.url.isEmpty || !parentWork.title.isEmpty {
            pairs.append((AO3WorkFormField.parentURL, parentWork.url))
            pairs.append((AO3WorkFormField.parentTitle, parentWork.title))
            pairs.append((AO3WorkFormField.parentAuthor, parentWork.author))
            pairs.append((AO3WorkFormField.parentLanguageID, parentWork.languageID))
            if parentWork.isTranslation {
                pairs.append((AO3WorkFormField.parentTranslation, "1"))
            }
        }
        pairs.append((AO3WorkFormField.wipLength, chapterTotal))
        pairs.append((AO3WorkFormField.backdate, backdate ? "1" : "0"))
        pairs.append((AO3WorkFormField.restricted, restricted ? "1" : "0"))
        pairs.append(
            (AO3WorkFormField.moderatedCommenting, moderatedCommenting ? "1" : "0")
        )
        if !commentPermissions.isEmpty {
            pairs.append((AO3WorkFormField.commentPermissions, commentPermissions))
        }
        if let anonymous {
            pairs.append((AO3WorkFormField.anonymous, anonymous ? "1" : "0"))
        }
        if let collectionInbox {
            pairs.append((AO3WorkFormField.collectionInbox, collectionInbox ? "1" : "0"))
        }
        // Sent even when empty: AO3's select always submits (`include_blank:
        // true` in `_standard_form`), and an update only touches the fields it
        // is given — omitting it left a chosen "Default" on the old skin.
        pairs.append((AO3WorkFormField.workSkinID, workSkinID))
        if let chapter {
            pairs.append((AO3WorkFormField.chapterTitle, chapter.title))
            pairs.append((AO3WorkFormField.chapterSummary, chapter.summary))
            if chapter.contentServed {
                pairs.append((AO3WorkFormField.chapterContent, chapter.content))
            }
            if !chapter.publishedYear.isEmpty {
                pairs.append((AO3WorkFormField.chapterPublishedYear, chapter.publishedYear))
                pairs.append((AO3WorkFormField.chapterPublishedMonth, chapter.publishedMonth))
                pairs.append((AO3WorkFormField.chapterPublishedDay, chapter.publishedDay))
            }
        }
        for id in creators.selectedPseudIDs {
            pairs.append((AO3WorkFormField.authorIDs, id))
        }
        if !creators.coauthorByline.isEmpty {
            pairs.append((AO3WorkFormField.authorByline, creators.coauthorByline))
        }
        var overridden = Set(pairs.map(\.0))
        for hidden in hiddenFields where !overridden.contains(hidden.name) {
            pairs.append((hidden.name, hidden.value))
            overridden.insert(hidden.name)
        }
        pairs.append((submit.rawValue, "1"))
        return pairs
    }
}

// MARK: - Tags-only page (1bp)

nonisolated struct AO3EditTagsForm: Equatable, Sendable {
    var workID: Int
    var actionURL: URL
    var httpMethodOverride: String?
    var csrfToken: String
    var tags: AO3WorkTagSet
    var warningOptions: [AO3FormOption] = []
    var categoryOptions: [AO3FormOption] = []
    var ratingOptions: [AO3FormOption] = []
    var languageID: String = ""
    var languageOptions: [AO3FormOption] = []

    func parameters(submit: AO3WorkSubmitAction) -> [(String, String)] {
        var pairs: [(String, String)] = [
            (AO3WorkFormField.authenticityToken, csrfToken)
        ]
        if let method = httpMethodOverride, !method.isEmpty {
            pairs.append((AO3WorkFormField.methodOverride, method))
        }
        pairs.append(contentsOf: tags.parameters())
        if !languageID.isEmpty {
            pairs.append((AO3WorkFormField.languageID, languageID))
        }
        pairs.append((submit.rawValue, "1"))
        return pairs
    }
}

// MARK: - Chapter form (1bq)

nonisolated struct AO3ChapterForm: Equatable, Sendable {
    var workID: Int
    var chapterID: Int?
    var actionURL: URL
    var httpMethodOverride: String?
    var csrfToken: String
    var title: String = ""
    var position: String = ""
    /// When false (one-shot), position is omitted rather than sending a dummy.
    var includePosition: Bool = true
    var wipLength: String = ""
    var summary: String = ""
    var notes: String = ""
    var endnotes: String = ""
    var content: String = ""
    var publishedYear: String = ""
    var publishedMonth: String = ""
    var publishedDay: String = ""
    var isDraft: Bool = false
    var creators: AO3CreatorDraft = AO3CreatorDraft()

    func parameters(submit: AO3WorkSubmitAction) -> [(String, String)] {
        var pairs: [(String, String)] = [
            (AO3WorkFormField.authenticityToken, csrfToken)
        ]
        if let method = httpMethodOverride, !method.isEmpty {
            pairs.append((AO3WorkFormField.methodOverride, method))
        }
        pairs.append((AO3WorkFormField.chapterOnlyTitle, title))
        if includePosition, !position.isEmpty {
            pairs.append((AO3WorkFormField.chapterPosition, position))
        }
        if !wipLength.isEmpty {
            pairs.append((AO3WorkFormField.chapterWipLength, wipLength))
        }
        pairs.append((AO3WorkFormField.chapterOnlySummary, summary))
        pairs.append((AO3WorkFormField.chapterNotes, notes))
        pairs.append((AO3WorkFormField.chapterEndnotes, endnotes))
        pairs.append((AO3WorkFormField.chapterOnlyContent, content))
        if !publishedYear.isEmpty {
            pairs.append((AO3WorkFormField.chapterOnlyPublishedYear, publishedYear))
            pairs.append((AO3WorkFormField.chapterOnlyPublishedMonth, publishedMonth))
            pairs.append((AO3WorkFormField.chapterOnlyPublishedDay, publishedDay))
        }
        for id in creators.selectedPseudIDs {
            pairs.append((AO3WorkFormField.chapterAuthorIDs, id))
        }
        pairs.append((submit.rawValue, "1"))
        return pairs
    }
}

// MARK: - Series (1br)

nonisolated struct AO3SeriesForm: Equatable, Sendable {
    var seriesID: Int?
    var actionURL: URL
    var httpMethodOverride: String?
    var csrfToken: String
    var title: String = ""
    var summary: String = ""
    var notes: String = ""
    var isComplete: Bool = false
    var creators: AO3CreatorDraft = AO3CreatorDraft()
    var works: [AO3SeriesWorkRow] = []
    /// When true, the new-series form is too sparse to POST from the app.
    var openOnAO3ForCreate: Bool = false
    /// Present when another creator besides the signed-in user is listed on the
    /// series (`series/edit.html.erb` renders `series/_series_navigation.html.erb:7-12`,
    /// otwarchive `452391b6`).
    var canRemoveMe: Bool = false

    func parameters() -> [(String, String)] {
        var pairs: [(String, String)] = [
            (AO3WorkFormField.authenticityToken, csrfToken),
            (AO3WorkFormField.seriesFormTitle, title),
            (AO3WorkFormField.seriesSummary, summary),
            (AO3WorkFormField.seriesNotes, notes),
            (AO3WorkFormField.seriesComplete, isComplete ? "1" : "0")
        ]
        if let method = httpMethodOverride, !method.isEmpty {
            pairs.insert((AO3WorkFormField.methodOverride, method), at: 1)
        }
        for id in creators.selectedPseudIDs {
            pairs.append((AO3WorkFormField.seriesAuthorIDs, id))
        }
        // The screen has the field and AO3 permits it (`series_params`); it was
        // never sent, and AO3 said "successfully updated" (audit A4-2).
        if !creators.coauthorByline.isEmpty {
            pairs.append((AO3WorkFormField.seriesAuthorByline, creators.coauthorByline))
        }
        return pairs
    }
}

nonisolated struct AO3SeriesWorkRow: Equatable, Identifiable, Sendable {
    var workID: Int?
    var serialWorkID: Int
    var title: String
    var position: Int
    var isDraft: Bool = false
    /// From the series page's blurb, when the screen that opened this had it.
    var words: Int?
    var dateText: String = ""
    /// Display-only, from the same blurb: lets the privacy gate conceal a mature row's title.
    var rating: String = ""
    var sourceWorkID: Int?

    var id: Int { serialWorkID }

    var isAdult: Bool { MatureContentRating.isAdult(rating) }

    /// 1br's "4,200 words · 12 Jan 2023"; nil when no blurb matched. The date
    /// is the blurb's own, unlabelled as AO3 prints it: it is the last update,
    /// so calling it "posted" would be wrong for a work updated since.
    var metadataText: String? {
        var parts: [String] = []
        if let words { parts.append("\(words.formatted()) \(words == 1 ? "word" : "words")") }
        if !dateText.isEmpty { parts.append(dateText) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Joins the series page's blurbs (already parsed by the series screen)
    /// onto the manage page's rows. The manage page links no works
    /// (`series/_series_order.html.erb` prints a bare title), so rows match by
    /// unique title only — duplicate titles on either side stay unmatched so an
    /// ambiguous blurb cannot mark a concealed work safe. `series#show` lists
    /// posted works only, so a draft stays bare. Only display fields are set —
    /// never `workID`, which the reorder write would then trust.
    static func attachingBlurbs(_ works: [AO3WorkSummary], to rows: [AO3SeriesWorkRow]) -> [AO3SeriesWorkRow] {
        let nonDraftRowCounts = Dictionary(
            rows.lazy.filter { !$0.isDraft }.map { ($0.title, 1) },
            uniquingKeysWith: +
        )
        let workTitleCounts = Dictionary(
            works.lazy.map { ($0.title, 1) },
            uniquingKeysWith: +
        )
        var worksByUniqueTitle: [String: AO3WorkSummary] = [:]
        for work in works where workTitleCounts[work.title] == 1 {
            worksByUniqueTitle[work.title] = work
        }
        return rows.sorted { $0.position < $1.position }.map { row in
            var row = row
            guard !row.isDraft,
                  nonDraftRowCounts[row.title] == 1,
                  let work = worksByUniqueTitle[row.title]
            else { return row }
            row.words = work.words
            row.dateText = work.dateUpdated
            row.rating = work.rating
            row.sourceWorkID = work.id
            return row
        }
    }
}

// MARK: - Bulk edit (1bn)

/// Native bulk-edit intent. Tag additions/removals are merged against each
/// work's current lists; AO3's bulk endpoint replaces entire tag lists.
/// Uniform fields such as rating and language use one bulk request.
nonisolated struct AO3BulkEditChanges: Equatable, Sendable {
    var workIDs: [Int] = []
    var tagsToAdd: AO3WorkTagSet = AO3WorkTagSet()
    var tagsToRemove: AO3WorkTagSet = AO3WorkTagSet()
    /// Overwrites whatever each work had when non-nil. Empty / nil leaves
    /// every work untouched.
    var rating: String?
    var languageID: String?
    var collectionsToAdd: [String] = []
    var collectionsToRemove: [String] = []
    var restricted: String?
    var moderatedCommenting: String?
    var commentPermissions: String?
    var workSkinID: String?
    var pseudsToAdd: String = ""
    /// otwarchive's `_work_form_pseuds` partial offers `remove_me` — a single
    /// checkbox removing *the signed-in user* from the selected works. It is not
    /// a list of co-creators to choose from, which is why the row that pointed
    /// here could only ever read "None".
    var removesSelfAsCreator: Bool = false

    /// Whether anything here can only be applied per work.
    ///
    /// Every tag field AO3 exposes on `update_multiple` **replaces** rather than
    /// appends — the `*_string` setters in `taggable.rb` assign the whole list. A
    /// bulk POST therefore cannot express "add Fluff to each of these twelve
    /// works", because the merged result differs per work. `bulkEditWorks` fans
    /// those out through `editTags`; this is how it knows to.
    var hasTagChanges: Bool {
        tagsToAdd.hasTagLists || tagsToRemove.hasTagLists
    }

    /// Whether anything here can be applied to the whole selection in one POST.
    /// A tags-only edit has none, and must not fire a request that would carry
    /// nothing but a CSRF token.
    var hasUniformChanges: Bool {
        let scalars = [rating, languageID, restricted, moderatedCommenting,
                       commentPermissions, workSkinID]
        if scalars.contains(where: { ($0?.isEmpty == false) }) { return true }
        if !collectionsToAdd.isEmpty || !collectionsToRemove.isEmpty { return true }
        if removesSelfAsCreator { return true }
        return !pseudsToAdd.isEmpty
    }

    /// Encode for `update_multiple`. Blank groups are omitted so AO3 leaves those
    /// fields untouched.
    ///
    /// **No tag field is ever sent from here.** An earlier version sent
    /// `tagsToAdd` straight into AO3's tag fields, and since those fields replace,
    /// adding one tag wiped every other same-type tag off every selected work —
    /// an unrecoverable write against somebody's own published works. `tagsToRemove`
    /// never reached the request at all. The merge belongs per work, against that
    /// work's current list, which is what `applying(to:)` has always been for and
    /// what `bulkEditWorks` now actually calls.
    ///
    /// What stays here is what genuinely *is* uniform across a selection: the
    /// rating, the language, collection membership and the three permission
    /// scalars. Setting those to one value for twelve works is the whole point of
    /// the screen, and none of them is a list that could be appended to.
    func parameters(csrfToken: String, methodOverride: String = "patch") -> [(String, String)] {
        var pairs: [(String, String)] = [
            (AO3WorkFormField.authenticityToken, csrfToken),
            (AO3WorkFormField.methodOverride, methodOverride)
        ]
        for id in workIDs {
            pairs.append((AO3WorkFormField.workIDs, String(id)))
        }
        func sendJoined(field: String, names: [String]) {
            let joined = AO3TagListDiff.joined(names)
            guard !joined.isEmpty else { return }
            pairs.append((field, joined))
        }
        // Tag fields deliberately absent — see the note above.
        if let rating, !rating.isEmpty {
            pairs.append((AO3WorkFormField.rating, rating))
        }
        if let languageID, !languageID.isEmpty {
            pairs.append((AO3WorkFormField.languageID, languageID))
        }
        sendJoined(field: AO3WorkFormField.collectionsToAdd, names: collectionsToAdd)
        for name in collectionsToRemove {
            pairs.append((AO3WorkFormField.collectionsToRemove, name))
        }
        if let restricted, !restricted.isEmpty {
            pairs.append((AO3WorkFormField.restricted, restricted))
        }
        if let moderatedCommenting, !moderatedCommenting.isEmpty {
            pairs.append((AO3WorkFormField.moderatedCommenting, moderatedCommenting))
        }
        if let commentPermissions, !commentPermissions.isEmpty {
            pairs.append((AO3WorkFormField.commentPermissions, commentPermissions))
        }
        if let workSkinID, !workSkinID.isEmpty {
            pairs.append((AO3WorkFormField.workSkinID, workSkinID))
        }
        if !pseudsToAdd.isEmpty {
            pairs.append((AO3WorkFormField.pseudsToAdd, pseudsToAdd))
        }
        if removesSelfAsCreator {
            pairs.append((AO3WorkFormField.removeSelfAsCreator, "1"))
        }
        return pairs
    }

    /// Per-work replacement lists for both additions and removals. A bulk POST
    /// cannot send a different merged list for each work.
    func applying(to current: AO3WorkTagSet) -> AO3WorkTagSet {
        AO3WorkTagSet(
            rating: rating ?? current.rating,
            warnings: AO3TagListDiff.applying(
                current: current.warnings,
                adding: tagsToAdd.warnings,
                removing: tagsToRemove.warnings
            ),
            categories: AO3TagListDiff.applying(
                current: current.categories,
                adding: tagsToAdd.categories,
                removing: tagsToRemove.categories
            ),
            fandoms: AO3TagListDiff.applying(
                current: current.fandoms,
                adding: tagsToAdd.fandoms,
                removing: tagsToRemove.fandoms
            ),
            relationships: AO3TagListDiff.applying(
                current: current.relationships,
                adding: tagsToAdd.relationships,
                removing: tagsToRemove.relationships
            ),
            characters: AO3TagListDiff.applying(
                current: current.characters,
                adding: tagsToAdd.characters,
                removing: tagsToRemove.characters
            ),
            additionalTags: AO3TagListDiff.applying(
                current: current.additionalTags,
                adding: tagsToAdd.additionalTags,
                removing: tagsToRemove.additionalTags
            )
        )
    }
}

nonisolated struct AO3BulkEditForm: Equatable, Sendable {
    var actionURL: URL
    var httpMethodOverride: String?
    var csrfToken: String
    var workIDs: [Int]
    var workTitles: [String]
    var ratingOptions: [AO3FormOption] = []
    var warningOptions: [AO3FormOption] = []
    var categoryOptions: [AO3FormOption] = []
    var languageOptions: [AO3FormOption] = []
    var currentCollections: [AO3FormOption] = []
    /// otwarchive's `edit_multiple` renders `work[comment_permissions]` as a
    /// radio group, the same field the single-work form uses. Parsed rather
    /// than hardcoded: the row that reads these had no option list at all, so
    /// any value it offered would have been invented.
    var commentPermissionOptions: [AO3FormOption] = []
}

// MARK: - Delete confirm (1bo / 1bs)

nonisolated struct AO3DeleteImplications: Equatable, Sendable {
    var title: String
    var isDraft: Bool
    var actionURL: URL
    var csrfToken: String
    var httpMethodOverride: String?
    var chapters: Int?
    var kudos: Int?
    var comments: Int?
    var bookmarks: Int?
    var words: Int?
    var cautionText: String
}

/// AO3's preview page (otwarchive `works/preview` / `chapters/preview`).
nonisolated struct AO3PreviewHTML: Equatable, Sendable {
    /// `#previewpane`, without the page's own form.
    var html: String
    /// The work and chapter the page's Post / Edit form submits to. Previewing
    /// something new makes AO3 save it as a draft first (`works#create` and
    /// `chapters#create` redirect to its preview), so this is how the app
    /// learns the draft exists.
    var workID: Int?
    var chapterID: Int?
    var csrfToken: String?
    /// AO3's flash on the page — the draft notice after a first preview.
    var notice: String?
    /// What the page shows, in order. Images are dropped (no remote loads).
    var blocks: [Block] = []

    enum Block: Equatable, Sendable {
        /// A work or chapter title.
        case heading(String)
        /// "Summary:", "Notes:".
        case label(String)
        /// One paragraph of AO3-sanitized text.
        case text(AO3RichText)
    }
}

extension AO3ChapterForm {
    /// The form after a preview. A new chapter now exists on AO3 as a draft,
    /// so everything after this — Post, Save as draft, another preview —
    /// must update that draft: posting to `/works/:id/chapters` again would
    /// create a second chapter. Throws `.unconfirmed` when the page doesn't
    /// say which draft AO3 made.
    func adopting(_ preview: AO3PreviewHTML) throws -> AO3ChapterForm {
        var form = self
        if let token = preview.csrfToken { form.csrfToken = token }
        guard chapterID == nil else { return form }
        guard let chapterID = preview.chapterID, preview.workID == workID else {
            throw AO3WorkWriteError.unconfirmed
        }
        form.chapterID = chapterID
        form.actionURL = AO3Client.chapterURL(workID: workID, chapterID: chapterID)
        form.httpMethodOverride = "patch"
        form.isDraft = true
        return form
    }
}

extension AO3WorkForm {
    /// `AO3ChapterForm.adopting`, for a new work: after its first preview it
    /// is a draft on AO3, and posting to `/works` again would make a second one.
    func adopting(_ preview: AO3PreviewHTML) throws -> AO3WorkForm {
        var form = self
        if let token = preview.csrfToken { form.csrfToken = token }
        guard workID == nil else { return form }
        guard let workID = preview.workID else { throw AO3WorkWriteError.unconfirmed }
        form.workID = workID
        form.actionURL = AO3Client.workURL(workID: workID)
        form.httpMethodOverride = "patch"
        form.kind = .draft
        form.isDraft = true
        form.isPosted = false
        return form
    }
}

// MARK: - Errors

/// Work/chapter/series write failures. Separate from `AO3WriteError` so kudos
/// / comments keep their existing surface.
enum AO3WorkWriteError: LocalizedError, Equatable {
    case notSignedIn
    case noCSRFToken
    case missingRequiredFields([String])
    case rejected(String)
    case unconfirmed
    case previewUnavailable
    case seriesCreateUnavailable
    /// A toggle's live state on AO3 no longer matches what the user saw, so no
    /// write was sent.
    case stateChanged
    /// The signed-in user is the only listed creator, so AO3 cannot remove them
    /// as a co-creator.
    case onlyCreator
    /// AO3 refused to orphan the requested work(s) or series because the user
    /// does not own them.
    case notOwned

    var errorDescription: String? {
        switch self {
        case .notSignedIn: "Log in to AO3 first."
        case .noCSRFToken:
            "Couldn't prepare the request. Try again, or open the form on AO3."
        case let .missingRequiredFields(names):
            "AO3 still needs \(names.joined(separator: " and "))."
        case let .rejected(reason): reason
        case .unconfirmed:
            "AO3 replied but didn't confirm the change went through. "
                + "Check on AO3 before trying again."
        case .previewUnavailable:
            "AO3 didn't return a preview. Try opening the work on AO3."
        case .seriesCreateUnavailable:
            "Creating a series from scratch still happens on AO3."
        case .stateChanged:
            "This changed on AO3 before your request went through. Reload and try again."
        case .onlyCreator:
            "You're the only listed creator, so you can't remove yourself. Orphan or delete it instead."
        case .notOwned:
            "You don't have permission to orphan that."
        }
    }
}

/// One page of the signed-in user's drafts, plus the deletion date AO3 prints on
/// each one (1x). `deletionDates` is keyed by work id and holds only the drafts
/// whose notice parsed; a missing entry means "unknown", never "not expiring".
nonisolated struct AO3DraftsPage: Sendable {
    var page: AO3SearchPage
    var deletionDates: [Int: DateComponents]
}

/// Time left on a draft, from the deletion date AO3 prints on it.
///
/// otwarchive's work module adds, for every unposted work, "This draft will be
/// scheduled for deletion on <date>", where the date is `created_at + 29.days`
/// in AO3's own time zone, as a day, month and year (otwarchive-facts-wave3
/// Q17). Counted in whole calendar days, so near midnight it can be a day
/// generous; never negative.
nonisolated enum DraftExpiry {
    /// AO3's notice date is its creation date plus this many days.
    static let noticeOffsetDays = 29

    static func daysLeft(until deletion: DateComponents, now: Date, calendar: Calendar) -> Int? {
        guard let deletionDay = day(deletion, calendar: calendar) else { return nil }
        let today = calendar.startOfDay(for: now)
        guard let days = calendar.dateComponents([.day], from: today, to: deletionDay).day else { return nil }
        return max(0, days)
    }

    /// The draft's creation date, which the listing does not print on its own:
    /// the deletion date less `noticeOffsetDays`.
    static func createdDate(fromDeletion deletion: DateComponents, calendar: Calendar) -> Date? {
        guard let deletionDay = day(deletion, calendar: calendar) else { return nil }
        return calendar.date(byAdding: .day, value: -noticeOffsetDays, to: deletionDay)
    }

    /// 1x's chip: "3 days left". The last day says so rather than "0 days left".
    static func chipText(daysLeft: Int) -> String {
        switch daysLeft {
        case ...0: "Last day"
        case 1: "1 day left"
        default: "\(daysLeft) days left"
        }
    }

    /// 1x's header clause: how many drafts on the page have a week or less.
    static func expiringThisWeek(_ deletions: [DateComponents], now: Date, calendar: Calendar) -> Int {
        deletions.count(where: { deletion in
            guard let days = daysLeft(until: deletion, now: now, calendar: calendar) else { return false }
            return days <= 7
        })
    }

    private static func day(_ components: DateComponents, calendar: Calendar) -> Date? {
        guard let year = components.year, let month = components.month, let day = components.day,
              let date = calendar.date(from: DateComponents(year: year, month: month, day: day))
        else { return nil }
        return calendar.startOfDay(for: date)
    }
}
