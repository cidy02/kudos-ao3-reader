package io.github.cidy02.kudos.search

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import io.github.cidy02.kudos.network.ao3.search.AO3TagAutocompleteRepository
import io.github.cidy02.kudos.network.ao3.writing.trimWritingTag
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch

/**
 * iOS `TagPickerAutocompleteController` (Features/Search/TagSelectField.swift, T-665): the filter
 * tag picker's live AO3 autocomplete. One request per settled term: nothing below
 * [MINIMUM_TERM_LENGTH] trimmed characters, a [DEBOUNCE_MILLIS] wait before asking, and any
 * pending or in-flight request cancelled when the term, the kind or the fandoms change, or the
 * picker closes ([cancel]).
 *
 * [fetch] answers the names for (kind, term, fandoms), or null when AO3 could not answer; like
 * iOS, a failure shows as no results. Call [update] and [cancel] on the main thread: [scope]
 * is the picker's composition scope, so its answer lands on the same thread.
 */
internal class FilterTagAutocompleteController(
    private val scope: CoroutineScope,
    private val fetch: suspend (kind: String, term: String, fandoms: List<String>) -> List<String>?
) {
    companion object {
        const val MINIMUM_TERM_LENGTH = 2
        const val DEBOUNCE_MILLIS = 300L

        /** iOS `eligibleTerm(for:)`: the trimmed term once it is long enough to ask AO3. */
        fun eligibleTerm(query: String): String? {
            val trimmed = trimWritingTag(query)
            return trimmed.takeIf {
                AO3TagAutocompleteRepository.autocompleteTermLength(it) >= MINIMUM_TERM_LENGTH
            }
        }
    }

    var results by mutableStateOf<List<String>>(emptyList())
        private set
    var isSearching by mutableStateOf(false)
        private set

    /**
     * Every name AO3 has answered while this picker was open. Free text is spelled from it
     * ([filterTagPickerRows]), so an earlier tag in a comma list keeps AO3's casing too.
     */
    var seenNames by mutableStateOf<List<String>>(emptyList())
        private set

    private var active: Job? = null
    private var generation = 0L

    fun update(query: String, kind: String, fandoms: List<String>) {
        active?.cancel()
        active = null
        generation++
        val requestGeneration = generation
        val term = eligibleTerm(query)
        if (term == null) {
            results = emptyList()
            isSearching = false
            return
        }
        isSearching = true
        active = scope.launch {
            delay(DEBOUNCE_MILLIS)
            val found = try {
                fetch(kind, term, fandoms)
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                null
            }
            ensureActive()
            if (generation != requestGeneration) return@launch
            results = found.orEmpty()
            if (!found.isNullOrEmpty()) seenNames = (seenNames + found).distinct()
            isSearching = false
        }
    }

    fun cancel() {
        active?.cancel()
        active = null
        generation++
        isSearching = false
    }
}

/**
 * The picker's result rows while the reader types. Android keeps free-text entry and library
 * suggestions (an Android extra; FIND-3 decision), but every row is spelled as AO3 spells it
 * when AO3 has answered that name in any casing: otwarchive finds a name case-insensitively but
 * counts it missing case-sensitively, so a wrongly cased tag would filter twice (iOS
 * `AO3Client.autocompleteTags` notes). AO3's own answers win over library names, then a tag
 * already chosen; a typed name nothing matches stays as typed. Mirrors iOS
 * `AO3TagAutocomplete.accept` / `freeTypedTerm`: case-insensitive matching, and one row per name.
 * Chosen tags are left out (they are drawn in the Selected group).
 */
internal fun filterTagPickerRows(
    typed: List<String>,
    library: List<String>,
    remote: List<String>,
    ao3Spellings: List<String>,
    selected: List<String>
): List<String> {
    val known = remote + ao3Spellings + library + selected
    fun spelled(name: String): String = known.firstOrNull { it.equals(name, ignoreCase = true) } ?: name
    val rows = mutableListOf<String>()
    for (name in typed + library + remote) {
        val row = spelled(name)
        if (rows.none { it.equals(row, ignoreCase = true) }) rows += row
    }
    return rows.filter { it !in selected }
}

/** iOS `TagPickerCopy.resultsSectionHeader(query:)`: "Matching “term”" once a term is asked. */
internal fun filterTagResultsHeader(term: String): String {
    val trimmed = trimWritingTag(term)
    return if (trimmed.isEmpty()) "Results" else "Matching “$trimmed”"
}
