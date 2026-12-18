package io.github.cidy02.kudos.library

import io.github.cidy02.kudos.app.DebugShotEffect
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Check
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.Remove
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.TextButton
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.core.model.Tag
import io.github.cidy02.kudos.core.model.WorkCollection
import io.github.cidy02.kudos.network.ao3.search.AO3Category
import io.github.cidy02.kudos.network.ao3.search.AO3Completion
import io.github.cidy02.kudos.network.ao3.search.AO3Rating
import io.github.cidy02.kudos.network.ao3.search.AO3Warning
import io.github.cidy02.kudos.ui.components.GlassFieldBar
import io.github.cidy02.kudos.ui.components.WorkSymbolTile
import io.github.cidy02.kudos.search.FilterFacetRow
import io.github.cidy02.kudos.search.FilterSelectionState
import io.github.cidy02.kudos.search.selectionColor
import io.github.cidy02.kudos.search.filterWordBound
import io.github.cidy02.kudos.ui.subject.LocalAppPalette
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.SubjectFormRow
import io.github.cidy02.kudos.ui.subject.SubjectMetrics
import io.github.cidy02.kudos.ui.subject.SubjectRowSeparator
import io.github.cidy02.kudos.ui.subject.SubjectToggle
import io.github.cidy02.kudos.ui.subject.subjectPanel
import io.github.cidy02.kudos.ui.subject.SubjectPalette
import io.github.cidy02.kudos.ui.subject.SubjectPaletteTheme
import io.github.cidy02.kudos.ui.subject.isAccessibilityFontScale
import io.github.cidy02.kudos.works.WorkSearchIndex
import java.text.NumberFormat

/** Local filters with a match preview for the current Library scope. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun LibraryFilterPanel(
    filters: LibraryFilterState,
    sort: LibrarySort,
    userTags: List<Tag>,
    collections: List<WorkCollection>,
    onFiltersChange: (LibraryFilterState) -> Unit,
    onSortChange: (LibrarySort) -> Unit,
    onApply: () -> Unit,
    onClear: () -> Unit,
    onDismiss: () -> Unit,
    searchQuery: String? = null,
    onSearchQueryChange: (String) -> Unit = {},
    works: List<SavedWork> = emptyList(),
    palette: SubjectPalette = LocalAppPalette.current,
    matchingItems: List<LibraryDisplayItem>? = null
) = SubjectPaletteTheme(palette) {
    val tokens = LocalKudosTokens.current
    val facetWorks = remember(matchingItems, works) {
        matchingItems?.filter { it.privacyVisibility == LibraryPrivacyVisibility.Visible }
            ?.map { it.item.work } ?: works
    }
    val authorOptions = remember(facetWorks) { LibraryAuthorNames.distinct(facetWorks) }
    val languages = remember(facetWorks) {
        facetWorks.map { it.language }.filter { it.isNotEmpty() }.distinct().sorted()
    }
    var draft by remember { mutableStateOf(filters) }
    var draftSort by remember { mutableStateOf(sort) }
    var draftSearch by remember { mutableStateOf(searchQuery.orEmpty()) }
    var resetRequested by remember { mutableStateOf(false) }
    val canReset = draft.hasActiveFilters || draftSort != LibrarySort.Natural || draftSearch.isNotBlank()
    val previewItems = remember(matchingItems, works) {
        matchingItems ?: works.map { LibraryDisplayItem(LibraryWorkListItem(it), LibraryPrivacyVisibility.Visible) }
    }
    val matchCount = remember(previewItems, draftSearch, draft) {
        LibraryQuery.filterOnly(previewItems, draftSearch, draft).size
    }
    val activeMembers = remember(draft, userTags, collections) {
        draft.activeMembers(userTags.associate { it.id to it.normalizedName }, collections.associate { it.id to it.name })
    }
    val activeCount = activeMembers.size + (if (draftSort != LibrarySort.Natural) 1 else 0) +
        (if (draftSearch.isNotBlank()) 1 else 0)
    fun setDraft(next: LibraryFilterState) { draft = next }
    fun reset() {
        draft = LibraryFilterState()
        draftSort = LibrarySort.Natural
        draftSearch = ""
        resetRequested = true
    }
    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = tokens.background
    ) {
        Column(
            Modifier.fillMaxWidth().padding(horizontal = SubjectMetrics.headerGutter).padding(bottom = 28.dp),
            verticalArrangement = Arrangement.spacedBy(18.dp)
        ) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(
                    "Filters", Modifier.weight(1f), color = tokens.primaryInk,
                    fontSize = 18.sp, fontWeight = FontWeight.SemiBold
                )
                IconButton(onClick = onDismiss) {
                    Icon(Icons.Outlined.Close, "Cancel", tint = tokens.secondaryInk)
                }
            }
            // As tall as the screen allows, as iOS's full-height sheet (A80; it stopped at 520dp).
            Column(
                Modifier.fillMaxWidth().weight(1f, fill = false).verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(18.dp)
            ) {
                if (activeCount > 0) {
                    LibraryActiveFilters(activeCount, ::reset) {
                        if (draftSort != LibrarySort.Natural) {
                            LibraryFilterChip("Sort: ${draftSort.label}", onClick = { draftSort = LibrarySort.Natural })
                        }
                        activeMembers.forEach { member ->
                            val state = when (member.facet) {
                                "excluded tag", "excluded category", "excluded warning" -> FilterSelectionState.EXCLUDED
                                "your tag", "author", "fandom", "character", "relationship", "tag", "category", "warning" ->
                                    FilterSelectionState.INCLUDED
                                else -> FilterSelectionState.CLEAR
                            }
                            LibraryFilterChip(member.label.removePrefix("−"), state) { draft = member.clear(draft) }
                        }
                        if (draftSearch.isNotBlank()) LibraryFilterChip(draftSearch, onClick = { draftSearch = "" })
                    }
                }
                Column(Modifier.subjectPanel()) {
                    LibraryChoiceRow("Sort by", LibrarySort.entries, draftSort, { it.label }) { draftSort = it }
                    SubjectRowSeparator()
                    LibraryChoiceRow("Rating", AO3Rating.entries, draft.rating, { it.title }) {
                        setDraft(draft.copy(rating = it))
                    }
                }
                // iOS LibraryFilterPanel: Authors is its own group, right under Sort and Rating.
                LibraryFilterGroup("Authors") {
                    LibraryMultiSelectRow(
                        "Authors", authorOptions.map { it to it }, draft.authors
                    ) { setDraft(draft.copy(authors = it)) }
                }
                val darkSymbols = tokens.theme.isDarkFamily
                LibraryFilterGrid("Categories", if (isAccessibilityFontScale()) 1 else 2, AO3Category.entries) { category ->
                    FilterFacetRow(
                        title = category.title,
                        state = draft.categorySelection(category),
                        symbol = WorkSymbolTile.category(listOf(category.title), darkSymbols),
                        onBackdrop = true
                    ) { setDraft(draft.cycleCategory(category)) }
                }
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    LibraryFilterHeading("Warnings")
                    BoxWithConstraints(Modifier.fillMaxWidth()) {
                        // A full warning needs room for its name, symbol and indicator.
                        val columns = if (isAccessibilityFontScale() || maxWidth < 312.dp) 1 else 2
                        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                            for ((group, warnings) in LibraryWarningGroups) {
                                LibraryFilterHeading(group)
                                LibraryFilterGrid(null, columns, warnings) { warning ->
                                    FilterFacetRow(
                                        title = warning.shortTitle,
                                        state = draft.warningSelection(warning),
                                        symbol = WorkSymbolTile.warnings(listOf(warning.title), darkSymbols),
                                        accessibilityTitle = warning.title,
                                        onBackdrop = true
                                    ) { setDraft(draft.cycleWarning(warning)) }
                                }
                            }
                        }
                    }
                }
                LibraryFilterGroup("Tags and creators") {
                    if (userTags.isNotEmpty()) {
                        LibraryMultiSelectRow(
                            "Your Tags", userTags.map { it.id to it.normalizedName }, draft.userTagIds
                        ) { setDraft(draft.copy(userTagIds = it)) }
                        SubjectRowSeparator()
                    }
                    LibraryTagRow("Fandoms", facetWorks, { it.workFandoms }, draft.fandoms) {
                        setDraft(draft.copy(fandoms = it))
                    }
                    SubjectRowSeparator()
                    LibraryTagRow("Characters", facetWorks, { it.workCharacters }, draft.characters) {
                        setDraft(draft.copy(characters = it))
                    }
                    SubjectRowSeparator()
                    LibraryTagRow("Relationships", facetWorks, { it.workRelationships }, draft.relationships) {
                        setDraft(draft.copy(relationships = it))
                    }
                    SubjectRowSeparator()
                    LibraryTagRow("Additional Tags", facetWorks, { it.workFreeforms }, draft.freeforms) {
                        setDraft(draft.copy(freeforms = it))
                    }
                    SubjectRowSeparator()
                    LibraryTagRow("Exclude Tags", facetWorks, { it.workTags }, draft.excludeTags, excluded = true) {
                        setDraft(draft.copy(excludeTags = it))
                    }
                }
                LibraryFilterGroup("Length and status") {
                    LibraryChoiceRow(
                        "Completion", LibraryCompletionFilter.entries, draft.completion,
                        { when (it) {
                            LibraryCompletionFilter.Any -> AO3Completion.ANY.title
                            LibraryCompletionFilter.Complete -> AO3Completion.COMPLETE.title
                            LibraryCompletionFilter.InProgress -> AO3Completion.IN_PROGRESS.title
                        } }
                    ) { setDraft(draft.copy(completion = it)) }
                    if (languages.isNotEmpty()) {
                        SubjectRowSeparator()
                        LibraryChoiceRow("Language", listOf("") + languages, draft.language, {
                            it.ifEmpty { "Any" }
                        }) { setDraft(draft.copy(language = it)) }
                    }
                    SubjectRowSeparator()
                    LibraryLengthPresets(draft.wordsFrom, draft.wordsTo) { from, to ->
                        setDraft(draft.copy(wordsFrom = from, wordsTo = to))
                    }
                    LibraryWordRow("Words from", draft.wordsFrom) { setDraft(draft.copy(wordsFrom = it)) }
                    SubjectRowSeparator()
                    LibraryWordRow("To", draft.wordsTo) { setDraft(draft.copy(wordsTo = it)) }
                }
                // These Android controls remain available after the shared iOS sections.
                LibraryFilterGroup("Status") {
                    SubjectFormRow("Favorites", onClick = {
                        setDraft(draft.copy(favoriteOnly = !draft.favoriteOnly))
                    }, trailing = {
                        SubjectToggle(draft.favoriteOnly, {
                            setDraft(draft.copy(favoriteOnly = it))
                        }, contentDescription = "Favorites")
                    })
                    SubjectRowSeparator()
                    LibraryChoiceRow("Status", LibraryFinishedFilter.entries, draft.finished, { it.name }) {
                        setDraft(draft.copy(finished = it))
                    }
                }
                Column(Modifier.subjectPanel()) {
                    LibraryChoiceRow("Download", LibraryDownloadFilter.entries, draft.download, {
                        if (it == LibraryDownloadFilter.NotDownloaded) "Not Downloaded" else it.name
                    }) { setDraft(draft.copy(download = it)) }
                }
                if (collections.isNotEmpty()) {
                    Column(Modifier.subjectPanel()) {
                        LibraryMultiSelectRow(
                            "Collections", collections.map { it.id to it.name }, draft.collectionIds
                        ) { setDraft(draft.copy(collectionIds = it)) }
                    }
                }
                if (searchQuery != null) {
                    GlassFieldBar(draftSearch, { draftSearch = it }, "Search library", Modifier.fillMaxWidth())
                }
                TextButton(onClick = ::reset, enabled = canReset, modifier = Modifier.fillMaxWidth()) {
                    Text("Reset All Filters", color = if (canReset) tokens.destructive else tokens.secondaryInk)
                }
            }
            Button(
                onClick = {
                    if (resetRequested) onClear()
                    if (draft != filters || resetRequested) onFiltersChange(draft)
                    if (draftSort != sort || resetRequested) onSortChange(draftSort)
                    if (searchQuery != null && (draftSearch != searchQuery || resetRequested)) {
                        onSearchQueryChange(draftSearch)
                    }
                    onApply()
                },
                modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp),
                colors = ButtonDefaults.buttonColors(
                    containerColor = tokens.accent, contentColor = SubjectPalette.label(tokens.accent)
                )
            ) {
                val count = NumberFormat.getIntegerInstance().format(matchCount)
                Text("Show $count ${if (matchCount == 1) "Work" else "Works"}")
            }
        }
    }
}

@Composable
internal fun <T> LibraryFilterGrid(
    title: String?,
    columns: Int,
    items: List<T>,
    content: @Composable (T) -> Unit
) {
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        if (title != null) LibraryFilterHeading(title)
        items.chunked(columns).forEach { rowItems ->
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                rowItems.forEach { item -> Box(Modifier.weight(1f)) { content(item) } }
                repeat(columns - rowItems.size) { Box(Modifier.weight(1f)) }
            }
        }
    }
}

/** The short names AO3's filter sheet prints on its warning cards (the full name is spoken). */
internal val AO3Warning.shortTitle: String
    get() = when (this) {
        AO3Warning.NO_WARNINGS -> "No Warnings Apply"
        AO3Warning.CHOOSE_NOT_TO -> "Creator Chose Not To Use"
        AO3Warning.VIOLENCE -> "Graphic Violence"
        AO3Warning.DEATH -> "Major Character Death"
        AO3Warning.NON_CON -> "Rape/Non-Con"
        AO3Warning.UNDERAGE -> "Underage Sex"
    }

@Composable
private fun LibraryFilterGroup(title: String, content: @Composable () -> Unit) {
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        LibraryFilterHeading(title)
        Column(Modifier.subjectPanel()) { content() }
    }
}

@Composable
private fun LibraryFilterNote(text: String) {
    Text(text, color = LocalKudosTokens.current.secondaryInk, fontSize = 12.sp, lineHeight = 17.sp)
}

@Composable
private fun <T> LibraryChoiceRow(
    title: String, options: List<T>, selected: T, label: (T) -> String, onSelect: (T) -> Unit
) {
    var expanded by remember { mutableStateOf(false) }
    Box {
        SubjectFormRow(title, value = label(selected), showsChoice = true, onClick = { expanded = true })
        DropdownMenu(expanded, onDismissRequest = { expanded = false }) {
            options.forEach { option ->
                DropdownMenuItem(
                    text = { Text(label(option)) },
                    modifier = Modifier.semantics { this.selected = option == selected },
                    trailingIcon = {
                        if (option == selected) Icon(Icons.Outlined.Check, null, tint = LocalKudosTokens.current.accent)
                    },
                    onClick = { onSelect(option); expanded = false }
                )
            }
        }
    }
}

@Composable
private fun LibrarySelectableRow(title: String, selected: Boolean, onClick: () -> Unit) {
    SubjectFormRow(
        title, modifier = Modifier.semantics { this.selected = selected }, onClick = onClick,
        trailing = { if (selected) Icon(Icons.Outlined.Check, null, tint = LocalKudosTokens.current.accent) }
    )
}

@Composable
private fun LibraryWordRow(title: String, value: String, onChange: (String) -> Unit) {
    val tokens = LocalKudosTokens.current
    val prompt = if (title == "To") "to" else "from"
    SubjectFormRow(title, trailing = {
        BasicTextField(
            value, { onChange(it.filter(Char::isDigit)) }, singleLine = true,
            textStyle = TextStyle(color = tokens.primaryInk, fontSize = 14.5.sp),
            decorationBox = { field ->
                Box {
                    if (value.isEmpty()) Text(prompt, color = tokens.secondaryInk, fontSize = 14.5.sp)
                    field()
                }
            },
            cursorBrush = SolidColor(tokens.accent),
            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number),
            modifier = Modifier.fillMaxWidth(0.42f).semantics {
                contentDescription = if (title == "To") "Word count to" else "Word count from"
            }
        )
    })
}

@Composable
private fun LibraryTagRow(
    title: String, works: List<SavedWork>, field: (SavedWork) -> List<String>,
    selection: Set<String>, excluded: Boolean = false, onChange: (Set<String>) -> Unit
) {
    val options = remember(works, title) { works.flatMap(field).distinct().sorted().map { it to it } }
    LibraryMultiSelectRow(title, options, selection, excluded, onChange)
}

@OptIn(ExperimentalMaterial3Api::class, ExperimentalLayoutApi::class)
@Composable
private fun LibraryMultiSelectRow(
    title: String, options: List<Pair<String, String>>, selection: Set<String>,
    excluded: Boolean = false, onChange: (Set<String>) -> Unit
) {
    var picking by remember { mutableStateOf(false) }
    DebugShotEffect("library-picker", ready = title == "Fandoms" && options.isNotEmpty()) { picking = true }

    Column(Modifier.fillMaxWidth().clickable(role = Role.Button) { picking = true }) {
        SubjectFormRow(title, value = "Add".takeIf { selection.isEmpty() }, showsDisclosure = true)
        if (selection.isNotEmpty()) {
            val names = remember(options) { options.toMap() }
            val state = if (excluded) FilterSelectionState.EXCLUDED else FilterSelectionState.INCLUDED
            FlowRow(
                Modifier.padding(start = 13.dp, end = 13.dp, bottom = 10.dp),
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp)
            ) {
                selection.map { names[it] ?: it }.sorted().forEach { LibraryFilterChip(it, state) }
            }
        }
    }
    if (picking) {
        val tokens = LocalKudosTokens.current
        var query by remember { mutableStateOf("") }
        val normalized = remember(options) { options.map { it to WorkSearchIndex.normalize(it.second) } }
        val matches = remember(normalized, query) {
            val term = WorkSearchIndex.normalize(query)
            normalized.filter { term.isEmpty() || it.second.contains(term) }.map { it.first }
        }
        ModalBottomSheet(
            onDismissRequest = { picking = false },
            sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
            containerColor = tokens.background
        ) {
            Column(
                Modifier.fillMaxWidth().padding(horizontal = SubjectMetrics.headerGutter).padding(bottom = 28.dp),
                verticalArrangement = Arrangement.spacedBy(18.dp)
            ) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(title, Modifier.weight(1f), color = tokens.primaryInk, fontSize = 18.sp,
                        fontWeight = FontWeight.SemiBold)
                    IconButton(onClick = { picking = false }) { Icon(Icons.Outlined.Check, "Done", tint = tokens.accentInk) }
                }
                GlassFieldBar(query, { query = it }, "Filter $title", Modifier.fillMaxWidth())
                if (options.isEmpty()) {
                    LibraryFilterNote("Your Library has no ${title.lowercase()} yet.")
                } else if (matches.isEmpty()) {
                    LibraryFilterNote("None of your options match “$query”.")
                } else {
                    LazyColumn(Modifier.fillMaxWidth().heightIn(max = 520.dp).subjectPanel()) {
                        itemsIndexed(matches, key = { _, option -> option.first }) { index, option ->
                            if (index > 0) SubjectRowSeparator()
                            LibrarySelectableRow(option.second, option.first in selection) {
                                onChange(selection.toggled(option.first))
                            }
                        }
                    }
                }
            }
        }
    }
}

private fun Set<String>.toggled(value: String): Set<String> = if (value in this) this - value else this + value

private val LibraryWarningGroups = listOf(
    "Overall" to listOf(AO3Warning.NO_WARNINGS, AO3Warning.CHOOSE_NOT_TO),
    "Content" to listOf(AO3Warning.VIOLENCE, AO3Warning.DEATH, AO3Warning.NON_CON, AO3Warning.UNDERAGE)
)

@Composable
private fun LibraryFilterHeading(text: String) {
    Text(
        text, Modifier.semantics { heading() }, color = LocalKudosTokens.current.secondaryInk,
        fontSize = 14.sp, fontWeight = FontWeight.SemiBold
    )
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun LibraryActiveFilters(
    count: Int,
    onClear: () -> Unit,
    content: @Composable () -> Unit
) {
    Column(
        Modifier.subjectPanel().padding(12.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp)
    ) {
        FlowRow(
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalArrangement = Arrangement.Center
        ) {
            LibraryFilterHeading("Active")
            LibraryFilterNote("$count ${if (count == 1) "filter" else "filters"}")
            TextButton(onClick = onClear) { Text("Clear All", color = LocalKudosTokens.current.destructive) }
        }
        FlowRow(
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp)
        ) { content() }
    }
}

@Composable
private fun LibraryFilterChip(
    label: String,
    state: FilterSelectionState = FilterSelectionState.CLEAR,
    onClick: (() -> Unit)? = null
) {
    val tokens = LocalKudosTokens.current
    val excluded = state == FilterSelectionState.EXCLUDED
    val neutral = state == FilterSelectionState.CLEAR
    val ink = if (neutral) tokens.primaryInk else selectionColor(state)
    val fill = if (neutral) tokens.background else ink.copy(alpha = if (excluded) 0.08f else 0.12f)
    Row(
        Modifier.clip(CircleShape).background(fill)
            .then(if (onClick == null) Modifier else Modifier
                .clickable(role = Role.Button, onClickLabel = "Remove filter", onClick = onClick)
                .heightIn(min = 48.dp))
            .semantics(mergeDescendants = true) {
                if (!neutral) stateDescription = if (excluded) "Excluded" else "Included"
            }
            .padding(horizontal = 10.dp, vertical = 4.dp),
        horizontalArrangement = Arrangement.spacedBy(4.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        if (!neutral) {
            Icon(
                if (excluded) Icons.Outlined.Remove else Icons.Outlined.Check,
                contentDescription = null, tint = ink, modifier = Modifier.size(14.dp)
            )
        }
        Text(
            label, color = ink, fontSize = 14.sp, fontWeight = FontWeight.SemiBold,
            textDecoration = if (excluded) TextDecoration.LineThrough else null
        )
    }
}

private enum class LibraryLengthPreset(val label: String, val from: String, val to: String) {
    Any("Any", "", ""),
    Under1k("Under 1k", "", "1000"),
    OneTo10k("1k–10k", "1000", "10000"),
    TenPlus("10k+", "10000", ""),
    FiftyPlus("50k+", "50000", ""),
    Custom("Custom", "", "")
}

@Composable
private fun LibraryLengthPresets(from: String, to: String, onChange: (String, String) -> Unit) {
    val tokens = LocalKudosTokens.current
    val current = LibraryLengthPreset.entries.firstOrNull {
        it != LibraryLengthPreset.Custom &&
            it.from.toLongOrNull() == filterWordBound(from) && it.to.toLongOrNull() == filterWordBound(to)
    } ?: LibraryLengthPreset.Custom
    LibraryFilterGrid(null, if (isAccessibilityFontScale()) 2 else 3, LibraryLengthPreset.entries) { preset ->
        val chosen = current == preset
        Box(
            Modifier.fillMaxWidth().heightIn(min = 48.dp)
                .clip(CircleShape)
                .background(if (chosen) tokens.accent else tokens.background)
                .clickable(role = Role.Button) { if (preset != LibraryLengthPreset.Custom) onChange(preset.from, preset.to) }
                .semantics {
                    contentDescription = "${preset.label} word length preset"
                    selected = chosen
                }
                .padding(4.dp),
            contentAlignment = Alignment.Center
        ) {
            Text(preset.label, color = if (chosen) SubjectPalette.label(tokens.accent) else tokens.primaryInk)
        }
    }
}
