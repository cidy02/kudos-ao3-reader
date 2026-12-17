package io.github.cidy02.kudos.library

import io.github.cidy02.kudos.browse.FandomDisplayName
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.network.ao3.author.AO3AuthorIdentities
import io.github.cidy02.kudos.network.ao3.search.AO3Rating
import io.github.cidy02.kudos.network.ao3.search.AO3Category
import io.github.cidy02.kudos.network.ao3.search.AO3Warning
import io.github.cidy02.kudos.search.FilterSelectionState
import io.github.cidy02.kudos.search.matchesRatingText

enum class LibraryFinishedFilter { Any, Finished, Unfinished }

enum class LibraryDownloadFilter { Any, Downloaded, NotDownloaded }

enum class LibraryCompletionFilter { Any, Complete, InProgress }

data class LibraryFilterState(
    val favoriteOnly: Boolean = false,
    val finished: LibraryFinishedFilter = LibraryFinishedFilter.Any,
    val download: LibraryDownloadFilter = LibraryDownloadFilter.Any,
    val completion: LibraryCompletionFilter = LibraryCompletionFilter.Any,
    val userTagIds: Set<String> = emptySet(),
    val collectionIds: Set<String> = emptySet(),
    val ratings: Set<String> = emptySet(),
    val warnings: Set<String> = emptySet(),
    val excludedWarnings: Set<String> = emptySet(),
    val categories: Set<String> = emptySet(),
    val excludedCategories: Set<String> = emptySet(),
    val fandoms: Set<String> = emptySet(),
    val relationships: Set<String> = emptySet(),
    val characters: Set<String> = emptySet(),
    val freeforms: Set<String> = emptySet(),
    val rating: AO3Rating = AO3Rating.ANY,
    val language: String = "",
    val wordsFrom: String = "",
    val wordsTo: String = "",
    val excludeTags: Set<String> = emptySet(),
    /** iOS `LibraryFilters.authors`: bylines of uncovered works. Several names match a work that has every one. */
    val authors: Set<String> = emptySet()
) {
    val activeCount: Int
        get() = listOf(
            favoriteOnly,
            finished != LibraryFinishedFilter.Any,
            download != LibraryDownloadFilter.Any,
            completion != LibraryCompletionFilter.Any,
            rating != AO3Rating.ANY,
            language.isNotEmpty(),
            wordsFrom.isNotBlank() || wordsTo.isNotBlank()
        ).count { it } + userTagIds.size + collectionIds.size + ratings.size + warnings.size +
            excludedWarnings.size + categories.size + excludedCategories.size + fandoms.size +
            relationships.size + characters.size + freeforms.size + excludeTags.size + authors.size

    val hasActiveFilters: Boolean
        get() = activeCount > 0

    /**
     * iOS `LibraryFilters.hasWorkFacets`: a selection that only a work's own AO3 metadata can
     * supply, so a covered work must not keep it alive. Android's text `ratings` set is one too.
     */
    val hasWorkFacets: Boolean
        get() = fandoms.isNotEmpty() || characters.isNotEmpty() || relationships.isNotEmpty() ||
            freeforms.isNotEmpty() || excludeTags.isNotEmpty() || language.isNotEmpty() ||
            authors.isNotEmpty() || rating != AO3Rating.ANY || ratings.isNotEmpty()

    /**
     * iOS `LibraryFilters.keepingWorkFacets(from:)`: each work-derived selection must still be
     * supplied by one of [works] (the uncovered works). A fandom may also be a bare family name,
     * as the dashboard's family chips select one.
     */
    fun keepingWorkFacets(works: List<SavedWork>): LibraryFilterState {
        if (!hasWorkFacets) return this
        fun tagSet(categorized: List<String>, fallback: List<String>) = categorized.ifEmpty { fallback }
        var result = this
        if (fandoms.isNotEmpty()) {
            val names = works.flatMapTo(mutableSetOf()) { tagSet(it.workFandoms, it.workTags) }
            val offered = names + names.map(FandomDisplayName::bareTitle)
            result = result.copy(fandoms = fandoms.intersect(offered))
        }
        if (characters.isNotEmpty()) {
            result = result.copy(characters = characters.intersect(
                works.flatMapTo(mutableSetOf()) { tagSet(it.workCharacters, it.workTags) }))
        }
        if (relationships.isNotEmpty()) {
            result = result.copy(relationships = relationships.intersect(
                works.flatMapTo(mutableSetOf()) { tagSet(it.workRelationships, it.workTags) }))
        }
        if (freeforms.isNotEmpty()) {
            result = result.copy(freeforms = freeforms.intersect(
                works.flatMapTo(mutableSetOf()) { tagSet(it.workFreeforms, it.workTags) }))
        }
        if (excludeTags.isNotEmpty()) {
            result = result.copy(excludeTags = excludeTags.intersect(works.flatMapTo(mutableSetOf()) { it.workTags }))
        }
        if (authors.isNotEmpty()) {
            result = result.copy(authors = authors.intersect(LibraryAuthorNames.distinct(works).toSet()))
        }
        // iOS keeps the ratings an uncovered work carries; a blank rating carries none.
        if (rating != AO3Rating.ANY && works.none { rating.matchesRatingText(it.rating) }) {
            result = result.copy(rating = AO3Rating.ANY)
        }
        if (ratings.isNotEmpty()) {
            val carried = works.mapTo(mutableSetOf()) { it.rating.trim().lowercase() }
            result = result.copy(ratings = ratings.filterTo(mutableSetOf()) { it.trim().lowercase() in carried })
        }
        if (language.isNotEmpty() && works.none { it.language.equals(language, ignoreCase = true) }) {
            result = result.copy(language = "")
        }
        return result
    }

    /**
     * iOS `LibraryFilters.keepingUncoveredWorkFacets(in:gate:hideMature:)`: with Hide Mature on,
     * a selection only covered works supply is dropped. [items] is the page's population;
     * covered means not [LibraryPrivacyVisibility.Visible] (Hide mode drops them before here).
     */
    fun keepingUncoveredWorkFacets(items: List<LibraryDisplayItem>, hideMature: Boolean): LibraryFilterState {
        if (!hideMature || !hasWorkFacets) return this
        return keepingWorkFacets(items.filter { it.privacyVisibility == LibraryPrivacyVisibility.Visible }.map { it.item.work })
    }
}

/** iOS `LibraryFilters.authorNames(on:)` and `authorNames(in:)`. */
object LibraryAuthorNames {
    /**
     * Verified AO3 identities win. A legacy AO3 byline is comma-separated, while an imported
     * creator can have a comma in their name, so a work with no AO3 id is one name.
     */
    fun on(work: SavedWork): List<String> {
        val verified = AO3AuthorIdentities.displayNames(work.authorIdentitiesJSON).mapNotNull(::trimmedName)
        if (verified.isNotEmpty()) return verified
        if (work.ao3WorkID == null && ao3WorkIdFromPath(work.sourceUrl) == null) {
            return listOfNotNull(trimmedName(work.author))
        }
        return work.author.split(',').mapNotNull(::trimmedName)
    }

    /** Distinct names, sorted. Callers pass uncovered works only. */
    fun distinct(works: List<SavedWork>): List<String> =
        works.flatMapTo(LinkedHashSet()) { on(it) }.sorted()

    private fun trimmedName(raw: String): String? = raw.trim().takeIf { it.isNotEmpty() }

    /**
     * iOS `WorkTags.ao3WorkID(from:)`: the path component after the first `works`, as a whole
     * number, on any host. Not [io.github.cidy02.kudos.works.WorkTags.ao3WorkIdFromUrl], which
     * also reads a number's leading digits ("12abc").
     */
    internal fun ao3WorkIdFromPath(url: String): Long? {
        if (url.isEmpty()) return null
        val path = runCatching { java.net.URI(url).path }.getOrNull() ?: return null
        val parts = path.split('/').filter { it.isNotEmpty() }
        val index = parts.indexOf("works")
        if (index < 0 || index + 1 >= parts.size) return null
        return parts[index + 1].toLongOrNull()
    }
}

fun LibraryFilterState.warningSelection(warning: AO3Warning): FilterSelectionState = when (warning.title) {
    in warnings -> FilterSelectionState.INCLUDED
    in excludedWarnings -> FilterSelectionState.EXCLUDED
    else -> FilterSelectionState.CLEAR
}

fun LibraryFilterState.cycleWarning(warning: AO3Warning): LibraryFilterState = when (warningSelection(warning).next) {
    FilterSelectionState.INCLUDED -> copy(
        warnings = warnings + warning.title,
        excludedWarnings = excludedWarnings - warning.title
    )
    FilterSelectionState.EXCLUDED -> copy(
        warnings = warnings - warning.title,
        excludedWarnings = excludedWarnings + warning.title
    )
    FilterSelectionState.CLEAR -> copy(
        warnings = warnings - warning.title,
        excludedWarnings = excludedWarnings - warning.title
    )
}

fun LibraryFilterState.categorySelection(category: AO3Category): FilterSelectionState = when (category.title) {
    in categories -> FilterSelectionState.INCLUDED
    in excludedCategories -> FilterSelectionState.EXCLUDED
    else -> FilterSelectionState.CLEAR
}

fun LibraryFilterState.cycleCategory(category: AO3Category): LibraryFilterState = when (categorySelection(category).next) {
    FilterSelectionState.INCLUDED -> copy(
        categories = categories + category.title,
        excludedCategories = excludedCategories - category.title
    )
    FilterSelectionState.EXCLUDED -> copy(
        categories = categories - category.title,
        excludedCategories = excludedCategories + category.title
    )
    FilterSelectionState.CLEAR -> copy(
        categories = categories - category.title,
        excludedCategories = excludedCategories - category.title
    )
}

/** iOS LibraryFilters.FilterDrop; sort deliberately lives outside the predicates. */
data class LibraryFilterDrop(
    val id: String,
    val filterLabel: String,
    val remainingCount: Int,
    val remainingFilters: LibraryFilterState
)

internal data class LibraryFilterMember(
    val id: String,
    val label: String,
    val facet: String,
    val clear: (LibraryFilterState) -> LibraryFilterState
)

/** Same member order and same one-predicate removal as LibraryFilters.swift:217–259. */
internal fun LibraryFilterState.activeMembers(
    userTagNames: Map<String, String>,
    collectionNames: Map<String, String>
): List<LibraryFilterMember> {
    val members = mutableListOf<LibraryFilterMember>()
    fun add(facet: String, key: String, label: String, clear: (LibraryFilterState) -> LibraryFilterState) {
        members += LibraryFilterMember("$facet:$key", label, facet, clear)
    }
    for (id in userTagIds.sortedBy { userTagNames[it] ?: it }) {
        add("your tag", id, userTagNames[id] ?: id) { it.copy(userTagIds = it.userTagIds - id) }
    }
    for (name in fandoms.sorted()) add("fandom", name, name) { it.copy(fandoms = it.fandoms - name) }
    for (name in characters.sorted()) add("character", name, name) { it.copy(characters = it.characters - name) }
    for (name in relationships.sorted()) add("relationship", name, name) { it.copy(relationships = it.relationships - name) }
    for (name in freeforms.sorted()) add("tag", name, name) { it.copy(freeforms = it.freeforms - name) }
    for (name in excludeTags.sorted()) add("excluded tag", name, "−$name") { it.copy(excludeTags = it.excludeTags - name) }
    for (name in authors.sorted()) add("author", name, name) { it.copy(authors = it.authors - name) }
    if (rating != AO3Rating.ANY) add("rating", rating.appleCaseName, rating.title) { it.copy(rating = AO3Rating.ANY) }
    val warningOrder = AO3Warning.entries.map { it.title }
    for (name in warnings.sortedWith(compareBy<String> { warningOrder.indexOf(it) }.thenBy { it })) {
        add("warning", name, name) { it.copy(warnings = it.warnings - name) }
    }
    for (name in excludedWarnings.sortedWith(compareBy<String> { warningOrder.indexOf(it) }.thenBy { it })) {
        add("excluded warning", name, "−$name") { it.copy(excludedWarnings = it.excludedWarnings - name) }
    }
    val categoryOrder = AO3Category.entries.map { it.title }
    for (name in categories.sortedWith(compareBy<String> { categoryOrder.indexOf(it) }.thenBy { it })) {
        add("category", name, name) { it.copy(categories = it.categories - name) }
    }
    for (name in excludedCategories.sortedWith(compareBy<String> { categoryOrder.indexOf(it) }.thenBy { it })) {
        add("excluded category", name, "−$name") { it.copy(excludedCategories = it.excludedCategories - name) }
    }
    if (completion != LibraryCompletionFilter.Any) {
        val label = if (completion == LibraryCompletionFilter.Complete) "Complete" else "In Progress"
        add("status", completion.name, label) { it.copy(completion = LibraryCompletionFilter.Any) }
    }
    if (language.isNotEmpty()) add("language", language, language) { it.copy(language = "") }
    val lower = wordsFrom.trim()
    val upper = wordsTo.trim()
    val wordLabel = when {
        lower.isNotEmpty() && upper.isNotEmpty() -> "Words $lower–$upper"
        lower.isNotEmpty() -> minimumLibraryWordsLabel(lower)
        upper.isNotEmpty() -> "Words ≤ $upper"
        else -> null
    }
    if (wordLabel != null) add("words", wordLabel, wordLabel) { it.copy(wordsFrom = "", wordsTo = "") }
    // Android's retained pre-3af predicates still need truthful drops if present.
    if (favoriteOnly) add("favorite", "only", "Favorites") { it.copy(favoriteOnly = false) }
    if (finished != LibraryFinishedFilter.Any) add("reading state", finished.name, finished.name) {
        it.copy(finished = LibraryFinishedFilter.Any)
    }
    if (download != LibraryDownloadFilter.Any) {
        val label = if (download == LibraryDownloadFilter.Downloaded) "Downloaded" else "Not Downloaded"
        add("download", download.name, label) { it.copy(download = LibraryDownloadFilter.Any) }
    }
    for (id in collectionIds.sortedBy { collectionNames[it] ?: it }) {
        add("collection", id, collectionNames[id] ?: id) { it.copy(collectionIds = it.collectionIds - id) }
    }
    for (name in ratings.sorted()) add("rating", name, name) { it.copy(ratings = it.ratings - name) }
    val repeated = members.groupingBy { it.label }.eachCount().filterValues { it > 1 }.keys
    return members.map { if (it.label in repeated) it.copy(label = "${it.label} (${it.facet})") else it }
}

private fun minimumLibraryWordsLabel(bound: String): String {
    val value = bound.toLongOrNull() ?: return "Words ≥ $bound"
    val formatter = android.icu.text.CompactDecimalFormat.getInstance(
        java.util.Locale.getDefault(), android.icu.text.CompactDecimalFormat.CompactStyle.SHORT
    )
    return "${formatter.format(value)}+ words"
}

fun LibraryFilterState.droppingEachActiveFilter(
    works: List<LibraryDisplayItem>,
    userTagNames: Map<String, String> = emptyMap(),
    collectionNames: Map<String, String> = emptyMap()
): List<LibraryFilterDrop> = activeMembers(userTagNames, collectionNames).map { member ->
    val remaining = member.clear(this)
    LibraryFilterDrop(member.id, member.label, LibraryQuery.filterOnly(works, filters = remaining).size, remaining)
}

/** iOS LibraryFilters.collidingFilterLabels: singleton, first disjoint pair, then all. */
fun LibraryFilterState.collidingFilterLabels(
    works: List<LibraryDisplayItem>,
    userTagNames: Map<String, String> = emptyMap(),
    collectionNames: Map<String, String> = emptyMap()
): List<String> {
    val members = activeMembers(userTagNames, collectionNames)
    val alone = members.indices.map { index ->
        members.indices.filter { it != index }.fold(this) { only, other -> members[other].clear(only) }
    }
    val matchingIds = alone.map { only ->
        LibraryQuery.filterOnly(works, filters = only).mapTo(mutableSetOf()) { it.item.work.id }
    }
    for (index in members.indices) if (matchingIds[index].isEmpty()) return listOf(members[index].label)
    for (first in members.indices) {
        for (second in first + 1 until members.size) {
            if (matchingIds[first].none { it in matchingIds[second] }) {
                return listOf(members[first].label, members[second].label)
            }
        }
    }
    return members.map { it.label }
}

fun libraryCollisionTitle(activeCount: Int): String = when (activeCount) {
    0 -> "Nothing matches."
    1 -> "Nothing matches this filter."
    2 -> "Nothing matches both filters."
    3 -> "Nothing matches all three filters."
    4 -> "Nothing matches all four filters."
    5 -> "Nothing matches all five filters."
    else -> "Nothing matches all $activeCount filters."
}

fun libraryCollisionDetail(sectionTitle: String, hiddenCount: Int, activeCount: Int, colliding: List<String>): String {
    val hidden = if (hiddenCount == 1) "Your 1 work in $sectionTitle is hidden by this filter."
        else "All $hiddenCount of your works in $sectionTitle are hidden by these filters."
    if (activeCount < 2) return hidden
    if (colliding.size == 1) return "$hidden ${colliding[0]} matches no works here."
    val joined = when (colliding.size) {
        0 -> ""
        1 -> colliding[0]
        2 -> "${colliding[0]} and ${colliding[1]}"
        else -> colliding.dropLast(1).joinToString(", ") + ", and " + colliding.last()
    }
    return "$hidden $joined have no works in common here."
}
