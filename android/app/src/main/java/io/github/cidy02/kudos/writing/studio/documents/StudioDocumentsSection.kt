package io.github.cidy02.kudos.writing.studio.documents

import android.content.Context
import android.net.Uri
import android.provider.OpenableColumns
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowForwardIos
import androidx.compose.material.icons.automirrored.outlined.ListAlt
import androidx.compose.material.icons.outlined.Add
import androidx.compose.material.icons.outlined.Cancel
import androidx.compose.material.icons.outlined.Check
import androidx.compose.material.icons.outlined.Delete
import androidx.compose.material.icons.outlined.Description
import androidx.compose.material.icons.outlined.Download
import androidx.compose.material.icons.outlined.Folder
import androidx.compose.material.icons.outlined.KeyboardArrowDown
import androidx.compose.material.icons.outlined.Search
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import io.github.cidy02.kudos.network.ao3.writing.AO3DraftsPage
import io.github.cidy02.kudos.ui.components.AccessibilityChipRail
import io.github.cidy02.kudos.ui.components.GlassFieldBar
import io.github.cidy02.kudos.ui.components.KudosButton
import io.github.cidy02.kudos.ui.components.KudosButtonVariant
import io.github.cidy02.kudos.ui.components.KudosRefreshBox
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.SubjectMetrics
import io.github.cidy02.kudos.ui.subject.SubjectPalette
import io.github.cidy02.kudos.ui.subject.SubjectRowSeparator
import io.github.cidy02.kudos.ui.subject.isAccessibilityFontScale
import io.github.cidy02.kudos.ui.subject.subjectControlShape
import io.github.cidy02.kudos.ui.subject.subjectPanel
import io.github.cidy02.kudos.writing.editor.grouped
import io.github.cidy02.kudos.writing.store.WritingChapter
import io.github.cidy02.kudos.writing.store.WritingDocumentStore
import io.github.cidy02.kudos.writing.store.WritingText
import io.github.cidy02.kudos.writing.studio.StudioTonePalette
import io.github.cidy02.kudos.writing.studio.files.StudioDocumentImporter
import io.github.cidy02.kudos.writing.studio.files.StudioImportedDocument
import io.github.cidy02.kudos.writing.studio.files.StudioRecentlyDeletedHelper
import io.github.cidy02.kudos.writing.studio.files.StudioWorkFilesLogic
import java.time.Instant
import java.util.UUID
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** Where Documents sends the writer. Each is the app's route for the iOS destination. */
class StudioDocumentsActions(
    /** The whole-chapter editor; a null work makes a new document, a null chapter opens the first. */
    val onOpenLocal: (workID: UUID?, chapterID: UUID?, title: String) -> Unit = { _, _, _ -> },
    /** iOS `WritingWorkDestination`: an AO3 draft, a work's details, or a posted chapter (its edit screen). */
    val onOpenAO3Work: (workID: Long) -> Unit = {},
    val onOpenWorkFiles: (itemID: String) -> Unit = {},
    val onOpenRecentlyDeleted: () -> Unit = {},
    /** A manuscript was made here (import, Add Chapter): the Writing tab rule hears of it. */
    val onLocalDocumentCreated: () -> Unit = {},
)

/**
 * iOS `StudioDocumentsView` (Lane S2): the inline Pages | Files switch, then Pages (search, chips, Recent, Manuscripts,
 * Loose Drafts) or Files (import, folders, Recently Deleted, storage). Manuscripts on this device merge with the
 * signed-in account's AO3 works and drafts. Everything local works signed out.
 */
@Composable
fun StudioDocumentsSection(
    model: StudioDocumentsModel,
    store: WritingDocumentStore,
    drafts: AO3DraftsPage?,
    draftsError: String?,
    isLoadingDrafts: Boolean,
    isSignedIn: Boolean,
    now: Instant,
    actions: StudioDocumentsActions,
    onRetryAO3: () -> Unit,
    onRefresh: suspend () -> Unit,
) {
    val snapshot = model.snapshot(drafts, isSignedIn, StudioDeviceName.SENTENCE, StudioDeviceName.BADGE, now)
    androidx.compose.runtime.SideEffect { StudioWorkItemRegistry.publish(snapshot.allWorks) }
    // iOS `importedRoute`: an import that finished (even after Files was left) opens its manuscript once Documents shows.
    val importedToOpen = model.importedToOpen
    androidx.compose.runtime.LaunchedEffect(importedToOpen) {
        val imported = model.takeImportedToOpen() ?: return@LaunchedEffect
        actions.onOpenLocal(imported.work.id, imported.chapter.id, imported.work.title)
    }
    val isLoadingAO3 = isSignedIn && (model.isLoadingPosted || isLoadingDrafts)
    val accessibility = isAccessibilityFontScale()
    KudosRefreshBox(onRefresh = onRefresh) {
        LazyColumn(
            Modifier.fillMaxSize(),
            contentPadding = PaddingValues(start = SubjectMetrics.gutter, end = SubjectMetrics.gutter, top = 8.dp,
                bottom = 28.dp),
            verticalArrangement = Arrangement.spacedBy(18.dp),
        ) {
            item(key = "mode") { ModeControlBar(model, accessibility) }
            when (model.mode) {
                StudioDocumentsMode.Pages -> item(key = "pages") {
                    StudioDocumentsPages(model, snapshot, store, isSignedIn, isLoadingAO3,
                        if (isSignedIn) draftsError else null, now, actions, onRetryAO3)
                }
                StudioDocumentsMode.Files -> item(key = "files") {
                    StudioDocumentsFiles(model, snapshot, store, isLoadingAO3, actions)
                }
            }
        }
    }
    model.importError?.let { message ->
        AlertDialog(
            onDismissRequest = { model.importError = null },
            title = { Text("Couldn't Import Document") },
            text = { Text(message) },
            confirmButton = { TextButton(onClick = { model.importError = null }) { Text("OK") } },
        )
    }
}

// region Pages | Files bar

@Composable
private fun ModeControlBar(model: StudioDocumentsModel, accessibility: Boolean) {
    if (accessibility) {
        Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
            StudioDocumentsModeSwitch(model.mode) { model.mode = it }
            if (model.mode == StudioDocumentsMode.Files) SortMenu(model)
        }
    } else {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            StudioDocumentsModeSwitch(model.mode) { model.mode = it }
            Spacer(Modifier.weight(1f))
            if (model.mode == StudioDocumentsMode.Files) SortMenu(model)
        }
    }
}

/** iOS `StudioDocumentsModeSwitch`: a small segmented pill, "View". */
@Composable
internal fun StudioDocumentsModeSwitch(selection: StudioDocumentsMode, onSelect: (StudioDocumentsMode) -> Unit) {
    val tokens = LocalKudosTokens.current
    val outer = RoundedCornerShape(9.dp)
    val inner = RoundedCornerShape(7.dp)
    Row(
        Modifier.background(tokens.glassFill(0.10), outer).border(0.5.dp, tokens.glassStroke(0.14), outer).padding(2.dp)
            .semantics { contentDescription = "View" },
        horizontalArrangement = Arrangement.spacedBy(2.dp),
    ) {
        StudioDocumentsMode.entries.forEach { option ->
            val isSelected = selection == option
            val fill = if (tokens.theme == io.github.cidy02.kudos.ui.subject.ReaderTheme.Light) Color.White else tokens.cardFill
            Text(
                option.title,
                color = if (isSelected) tokens.primaryInk else tokens.primaryInk.copy(alpha = 0.78f),
                fontSize = 13.sp,
                lineHeight = 18.sp,
                fontWeight = FontWeight.SemiBold,
                maxLines = 1,
                modifier = Modifier
                    .then(if (isSelected) Modifier.background(fill, inner) else Modifier)
                    .clickable(role = Role.Tab) { onSelect(option) }
                    .semantics { selected = isSelected }
                    .heightIn(min = 30.dp)
                    .padding(horizontal = 12.dp, vertical = 6.dp),
            )
        }
    }
}

/** iOS `sortMenu`: "Edited ▾" with a check by the current order. */
@Composable
private fun SortMenu(model: StudioDocumentsModel) {
    val tokens = LocalKudosTokens.current
    var open by remember { mutableStateOf(false) }
    Box {
        Row(
            Modifier.heightIn(min = 44.dp).clickable(role = Role.Button) { open = true }
                .semantics(mergeDescendants = true) { contentDescription = "Sort folders, currently ${model.sort.title}" }
                .padding(horizontal = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            Text(model.sort.title, color = tokens.accentInk, fontSize = 15.sp, lineHeight = 20.sp)
            Icon(Icons.Outlined.KeyboardArrowDown, contentDescription = null, tint = tokens.accentInk,
                modifier = Modifier.size(14.dp))
        }
        DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
            StudioFilesSort.entries.forEach { option ->
                DropdownMenuItem(
                    text = { Text(option.title) },
                    leadingIcon = if (option == model.sort) {
                        { Icon(Icons.Outlined.Check, contentDescription = null) }
                    } else {
                        null
                    },
                    onClick = {
                        open = false
                        model.sort = option
                    },
                )
            }
        }
    }
}

// endregion

// region Pages

/** iOS `StudioDocumentsPagesView` (`Studio-Documents`). */
@Composable
private fun StudioDocumentsPages(
    model: StudioDocumentsModel,
    snapshot: StudioDocumentsSnapshot,
    store: WritingDocumentStore,
    isSignedIn: Boolean,
    isLoadingAO3: Boolean,
    ao3Error: String?,
    now: Instant,
    actions: StudioDocumentsActions,
    onRetryAO3: () -> Unit,
) {
    val scope = rememberCoroutineScope()
    var addChapterError by remember { mutableStateOf<String?>(null) }
    val manuscripts = StudioDocumentsCatalog.filter(snapshot.manuscripts, model.chip, model.query)
    val looseDrafts = StudioDocumentsCatalog.filter(snapshot.looseDrafts, model.chip, model.query)
    val visibleIDs = (manuscripts + looseDrafts).map { it.id }.toSet()
    val recent = snapshot.recent.filter { it.workItemID in visibleIDs }
    val isFiltering = model.chip != StudioDocumentsFilterChip.All || WritingText.trimWhitespaceAndNewlines(model.query).isNotEmpty()

    fun addChapter(work: StudioWorkItem) {
        scope.launch {
            try {
                when (val outcome = StudioAddChapterPlanner.perform(work, isSignedIn, store, work.chapterCountForDisplay)) {
                    is StudioAddChapterOutcome.OpenedLocal -> {
                        model.noteLocalChange()
                        actions.onLocalDocumentCreated()
                        actions.onOpenLocal(outcome.workID, outcome.chapterID, outcome.workTitle)
                    }
                    is StudioAddChapterOutcome.OpenAO3 -> actions.onOpenAO3Work(outcome.workID)
                }
            } catch (error: CancellationException) {
                throw error
            } catch (error: Exception) {
                addChapterError = error.message ?: "The chapter couldn't be added."
            }
        }
    }

    Column(verticalArrangement = Arrangement.spacedBy(20.dp)) {
        Column(verticalArrangement = Arrangement.spacedBy(14.dp)) {
            SearchBar(model.query) { model.query = it }
            FilterChipsRow(model, snapshot)
        }
        if (ao3Error != null) AO3ErrorBanner(ao3Error, onRetryAO3)
        when {
            isLoadingAO3 && snapshot.allWorks.isEmpty() -> LoadingRow("Loading your writing…")
            manuscripts.isEmpty() && looseDrafts.isEmpty() -> PagesEmptyCard(isFiltering, onShowAll = {
                model.chip = StudioDocumentsFilterChip.All
                model.query = ""
            }, onNewDocument = { actions.onOpenLocal(null, null, "") })
            else -> {
                if (recent.isNotEmpty()) RecentSection(recent, snapshot, isSignedIn, actions)
                if (manuscripts.isNotEmpty()) {
                    ManuscriptsSection(manuscripts, isSignedIn, now, actions, onAddChapter = ::addChapter)
                }
                if (looseDrafts.isNotEmpty()) LooseDraftsSection(looseDrafts, actions)
            }
        }
    }
    addChapterError?.let { message ->
        AlertDialog(
            onDismissRequest = { addChapterError = null },
            title = { Text("Couldn't Add Chapter") },
            text = { Text(message) },
            confirmButton = { TextButton(onClick = { addChapterError = null }) { Text("OK") } },
        )
    }
}

@Composable
private fun SearchBar(query: String, onQueryChange: (String) -> Unit) {
    val tokens = LocalKudosTokens.current
    GlassFieldBar(
        text = query,
        onTextChange = onQueryChange,
        placeholder = "Search your writing",
        modifier = Modifier.fillMaxWidth().semantics { contentDescription = "Search your writing" },
        leading = { Icon(Icons.Outlined.Search, contentDescription = null, tint = tokens.secondaryInk) },
        trailing = {
            if (query.isNotEmpty()) {
                Box(
                    Modifier.size(32.dp).clickable(role = Role.Button) { onQueryChange("") }
                        .semantics { contentDescription = "Clear search" },
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(Icons.Outlined.Cancel, contentDescription = null, tint = tokens.secondaryInk)
                }
            }
        },
    )
}

/** iOS `filterChipsRow`: All, Drafts, Posted, Gifts, with counts; selected in the accent. */
@Composable
private fun FilterChipsRow(model: StudioDocumentsModel, snapshot: StudioDocumentsSnapshot) {
    val tokens = LocalKudosTokens.current
    val shape = subjectControlShape()
    AccessibilityChipRail(Modifier.semantics { contentDescription = "Show" }, spacing = 8.dp) {
        StudioDocumentsFilterChip.entries.forEach { chip ->
            val isSelected = model.chip == chip
            val count = snapshot.chipCounts[chip] ?: 0
            val showsCount = chip != StudioDocumentsFilterChip.All && count > 0
            val ink = if (isSelected) SubjectPalette.label(tokens.accent) else tokens.primaryInk
            Row(
                Modifier
                    .then(if (isSelected) Modifier.background(tokens.accent, shape)
                    else Modifier.background(tokens.glassFill(0.09), shape).border(0.5.dp, tokens.glassStroke(0.13), shape))
                    .clickable(role = Role.Button) { model.chip = chip }
                    .clearAndSetSemantics {
                        contentDescription = if (chip == StudioDocumentsFilterChip.All) "Show all writing"
                        else "Show ${chip.title}, $count"
                        selected = isSelected
                        role = Role.Button
                    }
                    .heightIn(min = 32.dp)
                    .padding(horizontal = 12.dp, vertical = 6.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(5.dp),
            ) {
                Text(chip.title, color = ink, fontSize = 15.sp, lineHeight = 20.sp, fontWeight = FontWeight.SemiBold)
                if (showsCount) {
                    Text(count.grouped(), color = ink.copy(alpha = 0.8f), fontSize = 15.sp, lineHeight = 20.sp,
                        fontWeight = FontWeight.Medium)
                }
            }
        }
    }
}

@Composable
private fun AO3ErrorBanner(message: String, onRetry: () -> Unit) {
    val tokens = LocalKudosTokens.current
    Row(
        Modifier.fillMaxWidth().subjectPanel().padding(horizontal = 14.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Text(message, color = tokens.secondaryInk, fontSize = 13.sp, lineHeight = 18.sp, modifier = Modifier.weight(1f))
        Text("Try Again", color = tokens.accentInk, fontSize = 13.sp, lineHeight = 18.sp, fontWeight = FontWeight.SemiBold,
            modifier = Modifier.heightIn(min = 44.dp).clickable(role = Role.Button, onClick = onRetry)
                .padding(horizontal = 4.dp, vertical = 12.dp))
    }
}

@Composable
internal fun LoadingRow(text: String) {
    val tokens = LocalKudosTokens.current
    Row(
        Modifier.fillMaxWidth().padding(vertical = 16.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        CircularProgressIndicator(Modifier.size(18.dp), color = tokens.accent, strokeWidth = 2.dp)
        Text(text, color = tokens.secondaryInk, fontSize = 15.sp, lineHeight = 20.sp)
    }
}

@Composable
private fun PagesEmptyCard(isFiltering: Boolean, onShowAll: () -> Unit, onNewDocument: () -> Unit) {
    val tokens = LocalKudosTokens.current
    Column(
        Modifier.fillMaxWidth().subjectPanel().padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        if (isFiltering) {
            Text("No matching documents", color = tokens.primaryInk, fontSize = 17.sp, lineHeight = 22.sp,
                fontWeight = FontWeight.SemiBold)
            Text("Try clearing your search or switching back to All.", color = tokens.secondaryInk, fontSize = 13.sp,
                lineHeight = 18.sp)
            KudosButton("Show All", onClick = onShowAll, variant = KudosButtonVariant.Secondary)
        } else {
            Text("No documents yet", color = tokens.primaryInk, fontSize = 17.sp, lineHeight = 22.sp,
                fontWeight = FontWeight.SemiBold)
            Text("Start writing on this ${StudioDeviceName.SENTENCE}. Local drafts work without signing in to AO3.",
                color = tokens.secondaryInk, fontSize = 13.sp, lineHeight = 18.sp)
            KudosButton("New Document", onClick = onNewDocument)
        }
    }
}

@Composable
private fun SectionTitle(text: String) {
    Text(text, color = LocalKudosTokens.current.primaryInk, fontSize = 20.sp, lineHeight = 25.sp,
        fontWeight = FontWeight.Bold, modifier = Modifier.semantics { heading() })
}

/** iOS `recentSection`: two columns of paper cards (one at accessibility sizes). */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun RecentSection(
    recent: List<StudioRecentDocumentItem>,
    snapshot: StudioDocumentsSnapshot,
    isSignedIn: Boolean,
    actions: StudioDocumentsActions,
) {
    val columns = if (isAccessibilityFontScale()) 1 else 2
    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        SectionTitle("Recent")
        recent.chunked(columns).forEach { row ->
            Row(horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                row.forEach { item ->
                    val onClick: (() -> Unit)? = when (val target = item.target) {
                        is StudioRecentDocumentItem.Target.LocalChapter ->
                            { -> actions.onOpenLocal(target.workID, target.chapterID, target.workTitle) }
                        is StudioRecentDocumentItem.Target.LocalWork -> { -> actions.onOpenLocal(target.workID, null, target.workTitle) }
                        is StudioRecentDocumentItem.Target.AO3Draft ->
                            if (isSignedIn) { -> actions.onOpenAO3Work(target.workID) } else null
                        is StudioRecentDocumentItem.Target.AO3PostedWork ->
                            if (snapshot.allWorks.any { it.id == item.workItemID }) { -> actions.onOpenWorkFiles(item.workItemID) } else null
                    }
                    StudioDocumentsRecentCard(item, onClick, Modifier.weight(1f))
                }
                repeat(columns - row.size) { Spacer(Modifier.weight(1f)) }
            }
            Spacer(Modifier.size(2.dp))
        }
    }
}

/** iOS `StudioDocumentsRecentCard`: a paper preview, then the badge, title and meta under it. */
@Composable
private fun StudioDocumentsRecentCard(item: StudioRecentDocumentItem, onClick: (() -> Unit)?, modifier: Modifier) {
    val tokens = LocalKudosTokens.current
    val accessibility = isAccessibilityFontScale()
    val spoken = listOfNotNull(item.badgeText, item.title, item.metaLine).joinToString(", ")
    val shape = RoundedCornerShape(8.dp)
    Column(
        modifier
            .then(if (onClick != null) Modifier.clickable(role = Role.Button, onClick = onClick) else Modifier)
            .clearAndSetSemantics {
                contentDescription = spoken
                if (onClick != null) role = Role.Button
            },
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Column(
            Modifier.fillMaxWidth().heightIn(min = if (accessibility) 130.dp else 196.dp)
                .background(StudioTonePalette.paperBackground(tokens.theme), shape)
                .border(0.5.dp, StudioTonePalette.paperBorder(tokens.theme), shape)
                .padding(horizontal = 12.dp, vertical = 14.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Text(item.paperHeading, color = tokens.primaryInk, fontFamily = FontFamily.Serif, fontWeight = FontWeight.Bold,
                fontSize = 12.sp, lineHeight = 16.sp, maxLines = 2, overflow = TextOverflow.Ellipsis)
            Text(item.excerpt, color = tokens.secondaryInk, fontFamily = FontFamily.Serif, fontSize = 11.sp,
                lineHeight = 13.sp, maxLines = if (accessibility) 4 else 8, overflow = TextOverflow.Ellipsis)
        }
        Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                when (item.badgeTone) {
                    StudioRecentDocumentItem.BadgeTone.Draft -> StudioStatusPill(item.badgeText.orEmpty(), StudioPillTone.Draft)
                    StudioRecentDocumentItem.BadgeTone.OnDevice -> StudioStatusPill(item.badgeText.orEmpty(), StudioPillTone.OnDevice)
                    StudioRecentDocumentItem.BadgeTone.None -> Unit
                }
                Text(item.title, color = tokens.primaryInk, fontSize = 15.sp, lineHeight = 20.sp,
                    fontWeight = FontWeight.SemiBold, maxLines = if (accessibility) 2 else 1, overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f))
            }
            Text(item.metaLine, color = tokens.secondaryInk, fontSize = 12.sp, lineHeight = 16.sp,
                maxLines = if (accessibility) 2 else 1, overflow = TextOverflow.Ellipsis)
        }
    }
}

@Composable
private fun ManuscriptsSection(
    manuscripts: List<StudioWorkItem>,
    isSignedIn: Boolean,
    now: Instant,
    actions: StudioDocumentsActions,
    onAddChapter: (StudioWorkItem) -> Unit,
) {
    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        SectionTitle("Manuscripts")
        val featured = manuscripts.first()
        StudioFeaturedManuscriptCard(featured, isSignedIn, now, actions) { onAddChapter(featured) }
        val remaining = manuscripts.drop(1)
        if (remaining.isNotEmpty()) {
            Column {
                remaining.forEach { work ->
                    StudioManuscriptListRow(work) { actions.onOpenWorkFiles(work.id) }
                    SubjectRowSeparator(inset = 0.dp)
                }
            }
        }
    }
}

/** iOS `StudioFeaturedManuscriptCard`: state, up to five chapters with their status dots, Work Details, Add Chapter. */
@Composable
private fun StudioFeaturedManuscriptCard(
    work: StudioWorkItem,
    isSignedIn: Boolean,
    now: Instant,
    actions: StudioDocumentsActions,
    onAddChapter: () -> Unit,
) {
    val tokens = LocalKudosTokens.current
    val stateLine = work.manuscriptStateLine(StudioDeviceName.SENTENCE)
    val localWork = work.localWork
    val preview = work.localChapters.take(5)
    Column(Modifier.fillMaxWidth().subjectPanel(cornerRadius = 18.dp)) {
        Row(
            Modifier.padding(start = 14.dp, end = 14.dp, top = 14.dp, bottom = 10.dp),
            verticalAlignment = Alignment.Top,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Column(
                Modifier.weight(1f).clickable(role = Role.Button) { actions.onOpenWorkFiles(work.id) }
                    .clearAndSetSemantics { contentDescription = "${work.title}, $stateLine"; role = Role.Button },
                verticalArrangement = Arrangement.spacedBy(2.dp),
            ) {
                Text(work.title, color = tokens.primaryInk, fontFamily = FontFamily.Serif, fontWeight = FontWeight.SemiBold,
                    fontSize = 20.sp, lineHeight = 25.sp)
                Text(stateLine, color = tokens.secondaryInk, fontSize = 13.sp, lineHeight = 18.sp)
            }
            val ao3WorkID = work.ao3WorkID
            if (ao3WorkID != null && isSignedIn) {
                Box(
                    Modifier.size(44.dp).clickable(role = Role.Button) { actions.onOpenAO3Work(ao3WorkID) }
                        .semantics { contentDescription = "Work details for ${work.title}" },
                    contentAlignment = Alignment.Center,
                ) {
                    Box(Modifier.size(32.dp).background(tokens.cardFill, CircleShape)
                        .border(0.5.dp, tokens.glassStroke(0.14), CircleShape), contentAlignment = Alignment.Center) {
                        Icon(Icons.AutoMirrored.Outlined.ListAlt, contentDescription = null, tint = tokens.accentInk,
                            modifier = Modifier.size(18.dp))
                    }
                }
            }
        }
        if (localWork != null && preview.isNotEmpty()) {
            preview.forEachIndexed { index, chapter ->
                SubjectRowSeparator(inset = 0.dp, modifier = Modifier.padding(horizontal = 14.dp))
                FeaturedChapterRow(chapter, index + 1, work, now) {
                    actions.onOpenLocal(localWork.id, chapter.id, work.title)
                }
            }
        } else {
            SubjectRowSeparator(inset = 0.dp, modifier = Modifier.padding(horizontal = 14.dp))
            Row(
                Modifier.fillMaxWidth().clickable(role = Role.Button) { actions.onOpenWorkFiles(work.id) }
                    .clearAndSetSemantics { contentDescription = "Open chapters and notes for ${work.title}"; role = Role.Button }
                    .padding(horizontal = 14.dp, vertical = 12.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                Icon(Icons.Outlined.Folder, contentDescription = null, tint = tokens.accentInk, modifier = Modifier.width(26.dp))
                Text("Open chapters and notes", color = tokens.primaryInk, fontSize = 15.sp, lineHeight = 20.sp,
                    fontWeight = FontWeight.Medium, modifier = Modifier.weight(1f))
                Chevron()
            }
        }
        SubjectRowSeparator(inset = 0.dp, modifier = Modifier.padding(horizontal = 14.dp))
        Row(
            Modifier.fillMaxWidth().heightIn(min = 46.dp).clickable(role = Role.Button, onClick = onAddChapter)
                .clearAndSetSemantics { contentDescription = "Add chapter to ${work.title}"; role = Role.Button }
                .padding(start = 14.dp, end = 14.dp, top = 8.dp, bottom = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Icon(Icons.Outlined.Add, contentDescription = null, tint = tokens.accentInk, modifier = Modifier.width(26.dp))
            Text("Add Chapter", color = tokens.accentInk, fontSize = 17.sp, lineHeight = 22.sp, fontWeight = FontWeight.SemiBold)
        }
    }
}

@Composable
private fun FeaturedChapterRow(chapter: WritingChapter, position: Int, work: StudioWorkItem, now: Instant, onClick: () -> Unit) {
    val tokens = LocalKudosTokens.current
    val badge = StudioWorkFilesLogic.badgeStatus(chapter)
    val title = WritingText.trimWhitespaceAndNewlines(chapter.title).ifEmpty { "Untitled" }
    val statusLine = StudioFeaturedManuscriptCopy.chapterStatusLine(badge, chapter.updatedAt, work.ao3DraftDaysLeft,
        StudioDeviceName.SENTENCE, now)
    val words = if (chapter.wordCount > 0) chapter.wordCount.grouped() else ""
    val spoken = "Chapter $position, $title, $statusLine" + if (words.isEmpty()) "" else ", ${chapter.wordCount} words"
    Row(
        Modifier.fillMaxWidth().heightIn(min = 50.dp).clickable(role = Role.Button, onClick = onClick)
            .clearAndSetSemantics { contentDescription = spoken; role = Role.Button }
            .padding(horizontal = 14.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        ChapterNumberDot(position, badge)
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(title, color = if (badge == StudioChapterBadgeStatus.Planned) tokens.secondaryInk else tokens.primaryInk,
                fontSize = 17.sp, lineHeight = 22.sp,
                fontWeight = if (badge == StudioChapterBadgeStatus.AO3Draft) FontWeight.Bold else FontWeight.Medium)
            Text(statusLine, fontSize = 12.sp, lineHeight = 16.sp, fontWeight = FontWeight.Medium,
                color = if (badge == StudioChapterBadgeStatus.AO3Draft) StudioDocumentTones.draftAmberInk(tokens.theme)
                else tokens.secondaryInk)
        }
        if (words.isNotEmpty()) Text(words, color = tokens.secondaryInk, fontSize = 13.sp, lineHeight = 18.sp)
    }
}

/** iOS `chapterNumberDot`: filled when posted, ringed when drafted or on this device, dashed when planned. */
@Composable
private fun ChapterNumberDot(position: Int, badge: StudioChapterBadgeStatus) {
    val tokens = LocalKudosTokens.current
    val dash = tokens.glassStroke(0.35)
    val base = Modifier.size(26.dp)
    val modifier = when (badge) {
        StudioChapterBadgeStatus.Posted -> base.background(tokens.accent, CircleShape)
        StudioChapterBadgeStatus.AO3Draft, StudioChapterBadgeStatus.OnDevice ->
            base.background(tokens.cardFill, CircleShape).border(2.dp, tokens.accentInk, CircleShape)
        StudioChapterBadgeStatus.Planned -> base.drawWithContent {
            drawContent()
            val width = 1.5.dp.toPx()
            drawRoundRect(dash, topLeft = Offset(width / 2, width / 2), size = Size(size.width - width, size.height - width),
                cornerRadius = CornerRadius(size.width / 2),
                style = Stroke(width, pathEffect = PathEffect.dashPathEffect(floatArrayOf(3.dp.toPx(), 2.dp.toPx()))))
        }
    }
    val ink = when (badge) {
        StudioChapterBadgeStatus.Posted -> SubjectPalette.label(tokens.accent)
        StudioChapterBadgeStatus.AO3Draft, StudioChapterBadgeStatus.OnDevice -> tokens.accentInk
        StudioChapterBadgeStatus.Planned -> tokens.secondaryInk
    }
    Box(modifier.clearAndSetSemantics {}, contentAlignment = Alignment.Center) {
        Text("$position", color = ink, fontSize = 12.sp, lineHeight = 16.sp, fontWeight = FontWeight.Bold)
    }
}

/** iOS `StudioManuscriptListRow`. */
@Composable
private fun StudioManuscriptListRow(work: StudioWorkItem, onClick: () -> Unit) {
    val tokens = LocalKudosTokens.current
    val stateLine = work.manuscriptStateLine(StudioDeviceName.SENTENCE)
    Row(
        Modifier.fillMaxWidth().heightIn(min = 58.dp).clickable(role = Role.Button, onClick = onClick)
            .clearAndSetSemantics { contentDescription = "${work.title}, $stateLine"; role = Role.Button }
            .padding(vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
            Text(work.title, color = tokens.primaryInk, fontFamily = FontFamily.Serif, fontWeight = FontWeight.SemiBold,
                fontSize = 17.sp, lineHeight = 22.sp, maxLines = if (isAccessibilityFontScale()) 3 else 1,
                overflow = TextOverflow.Ellipsis)
            Text(stateLine, color = tokens.secondaryInk, fontSize = 13.sp, lineHeight = 18.sp)
        }
        Chevron()
    }
}

@Composable
private fun LooseDraftsSection(items: List<StudioWorkItem>, actions: StudioDocumentsActions) {
    val tokens = LocalKudosTokens.current
    Column(Modifier.semantics { contentDescription = "Loose drafts" }, verticalArrangement = Arrangement.spacedBy(6.dp)) {
        SectionTitle("Loose Drafts")
        Column {
            items.forEachIndexed { index, item ->
                val localWork = item.localWork ?: return@forEachIndexed
                if (index > 0) SubjectRowSeparator(inset = 0.dp)
                val meta = item.looseDraftMetaLine(StudioDeviceName.SENTENCE)
                Row(
                    Modifier.fillMaxWidth().heightIn(min = 52.dp)
                        .clickable(role = Role.Button) { actions.onOpenLocal(localWork.id, item.localChapters.firstOrNull()?.id, item.title) }
                        .clearAndSetSemantics { contentDescription = "${item.title}, $meta"; role = Role.Button }
                        .padding(vertical = 10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    Icon(Icons.Outlined.Description, contentDescription = null, tint = tokens.accentInk,
                        modifier = Modifier.width(22.dp))
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                        Text(item.title, color = tokens.primaryInk, fontSize = 17.sp, lineHeight = 22.sp,
                            fontWeight = FontWeight.SemiBold)
                        Text(meta, color = tokens.secondaryInk, fontSize = 12.sp, lineHeight = 16.sp)
                    }
                }
            }
        }
    }
}

@Composable
internal fun Chevron() {
    Icon(Icons.AutoMirrored.Outlined.ArrowForwardIos, contentDescription = null, tint = LocalKudosTokens.current.tertiaryInk,
        modifier = Modifier.size(12.dp))
}

// endregion

// region Files

/**
 * iOS `StudioFilesView` (`Studio-Files`): import, work folders, Recently Deleted and the storage summary. iOS also shows
 * "Import a work to AO3 from a URL" signed in (a sign-in line signed out); Android has no URL import screen yet, so
 * neither is shown, as WRITE-7 hides the More menu's Import from a URL.
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun StudioDocumentsFiles(
    model: StudioDocumentsModel,
    snapshot: StudioDocumentsSnapshot,
    store: WritingDocumentStore,
    isLoadingAO3: Boolean,
    actions: StudioDocumentsActions,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val launcher = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri: Uri? ->
        if (uri == null) return@rememberLauncherForActivityResult
        // The model runs it in the Writing entry's scope: leaving Files mid-import must not cancel the store writes.
        val appContext = context.applicationContext
        model.startImport(scope, onCreated = actions.onLocalDocumentCreated) {
            importPickedDocument(appContext, uri, store)
        }
    }
    val folders = StudioDocumentsCatalog.sortFolders(snapshot.allWorks, model.sort)

    Column(verticalArrangement = Arrangement.spacedBy(18.dp)) {
        ImportDocumentCard(model.isImporting) { launcher.launch(StudioDocumentImporter.OPEN_MIME_TYPES) }
        Column(Modifier.semantics { contentDescription = "Folders" }, verticalArrangement = Arrangement.spacedBy(4.dp)) {
            SectionTitle("Folders")
            when {
                folders.isEmpty() && isLoadingAO3 -> LoadingRow("Loading folders…")
                folders.isEmpty() -> EmptyFoldersCard { actions.onOpenLocal(null, null, "") }
                else -> Column {
                    folders.forEach { item ->
                        FolderRow(item) { actions.onOpenWorkFiles(item.id) }
                        SubjectRowSeparator(inset = 0.dp)
                    }
                }
            }
        }
        RecentlyDeletedRow(model.local.deletedCount, actions.onOpenRecentlyDeleted)
        StorageFooterCard(model)
    }
}

/** Reads the picked file through the system picker's grant, then imports it on the store's lane. */
private suspend fun importPickedDocument(context: Context, uri: Uri, store: WritingDocumentStore): StudioImportedDocument =
    withContext(Dispatchers.IO) {
        val resolver = context.contentResolver
        var name: String? = null
        var size: Long? = null
        runCatching {
            resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val nameIndex = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    val sizeIndex = cursor.getColumnIndex(OpenableColumns.SIZE)
                    if (nameIndex >= 0 && !cursor.isNull(nameIndex)) name = cursor.getString(nameIndex)
                    if (sizeIndex >= 0 && !cursor.isNull(sizeIndex)) size = cursor.getLong(sizeIndex).takeIf { it >= 0 }
                }
            }
        }
        val mimeType = runCatching { resolver.getType(uri) }.getOrNull()
        val fileName = StudioDocumentImporter.nameForImport(name ?: uri.lastPathSegment.orEmpty(), mimeType)
        val input = resolver.openInputStream(uri) ?: throw java.io.FileNotFoundException("The file couldn't be opened.")
        input.use { StudioDocumentImporter.importFile(fileName, it, size, store) }
    }

/** iOS `importDocumentCard`: a dashed card. */
@Composable
private fun ImportDocumentCard(isImporting: Boolean, onClick: () -> Unit) {
    val tokens = LocalKudosTokens.current
    val corner = SubjectMetrics.cornerRadius
    val dash = tokens.glassStroke(0.32)
    Row(
        Modifier.fillMaxWidth()
            .drawWithContent {
                drawContent()
                val width = 1.5.dp.toPx()
                drawRoundRect(dash, topLeft = Offset(width / 2, width / 2), size = Size(size.width - width, size.height - width),
                    cornerRadius = CornerRadius(corner.toPx()),
                    style = Stroke(width, pathEffect = PathEffect.dashPathEffect(floatArrayOf(6.dp.toPx(), 4.dp.toPx()))))
            }
            .clickable(enabled = !isImporting, role = Role.Button, onClick = onClick)
            .clearAndSetSemantics {
                contentDescription = "Import a Document. Word, plain text, Markdown or HTML, from Files"
                role = Role.Button
            }
            .padding(horizontal = 14.dp, vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Box(Modifier.size(26.dp), contentAlignment = Alignment.Center) {
            if (isImporting) {
                CircularProgressIndicator(Modifier.size(20.dp), color = tokens.accent, strokeWidth = 2.dp)
            } else {
                Icon(Icons.Outlined.Download, contentDescription = null, tint = tokens.accentInk)
            }
        }
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text("Import a Document", color = tokens.primaryInk, fontSize = 17.sp, lineHeight = 22.sp,
                fontWeight = FontWeight.SemiBold)
            Text("Word, plain text, Markdown or HTML, from Files", color = tokens.secondaryInk, fontSize = 13.sp,
                lineHeight = 18.sp)
        }
    }
}

@Composable
private fun EmptyFoldersCard(onNewDocument: () -> Unit) {
    val tokens = LocalKudosTokens.current
    Column(Modifier.fillMaxWidth().subjectPanel().padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Text("No folders yet", color = tokens.primaryInk, fontSize = 17.sp, lineHeight = 22.sp, fontWeight = FontWeight.SemiBold)
        Text("Each work gets its own folder on this ${StudioDeviceName.SENTENCE} for chapters and story notes.",
            color = tokens.secondaryInk, fontSize = 13.sp, lineHeight = 18.sp)
        KudosButton("New Document", onClick = onNewDocument)
    }
}

/** iOS `folderRow`: icon tile, title, meta and the badges. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun FolderRow(item: StudioWorkItem, onClick: () -> Unit) {
    val tokens = LocalKudosTokens.current
    val badges = item.folderBadges
    val meta = item.folderMetaLine()
    val badgeSummary = badges.joinToString(", ") { it.title(StudioDeviceName.BADGE) }
    val spoken = if (badgeSummary.isEmpty()) "${item.title}, $meta" else "${item.title}, $meta, $badgeSummary"
    val accessibility = isAccessibilityFontScale()
    Row(
        Modifier.fillMaxWidth().heightIn(min = 62.dp).clickable(role = Role.Button, onClick = onClick)
            .clearAndSetSemantics { contentDescription = spoken; role = Role.Button }
            .padding(vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        val tileFill = if (item.isLooseDraft) StudioDocumentTones.draftAmberFill(tokens.theme)
        else StudioDocumentTones.workFolderFill(tokens.theme)
        val tileInk = if (item.isLooseDraft) StudioDocumentTones.draftAmberInk(tokens.theme)
        else StudioDocumentTones.workFolderInk(tokens.theme)
        Box(Modifier.size(width = 40.dp, height = 32.dp).background(tileFill, RoundedCornerShape(7.dp)),
            contentAlignment = Alignment.Center) {
            Icon(if (item.isLooseDraft) Icons.Outlined.Description else Icons.Outlined.Folder, contentDescription = null,
                tint = tileInk, modifier = Modifier.size(18.dp))
        }
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(item.title, color = tokens.primaryInk, fontSize = 17.sp, lineHeight = 22.sp, fontWeight = FontWeight.SemiBold,
                maxLines = if (accessibility) 3 else 1, overflow = TextOverflow.Ellipsis)
            FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(meta, color = tokens.secondaryInk, fontSize = 12.sp, lineHeight = 16.sp)
                badges.forEach { StudioFolderBadgePill(it) }
            }
        }
        Chevron()
    }
}

@Composable
private fun RecentlyDeletedRow(count: Int, onClick: () -> Unit) {
    val tokens = LocalKudosTokens.current
    val subtitle = StudioRecentlyDeletedHelper.rowSubtitle(count)
    Row(
        Modifier.fillMaxWidth().heightIn(min = 52.dp).clickable(role = Role.Button, onClick = onClick)
            .clearAndSetSemantics { contentDescription = "Recently Deleted, $subtitle"; role = Role.Button }
            .padding(vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Icon(Icons.Outlined.Delete, contentDescription = null, tint = tokens.secondaryInk, modifier = Modifier.width(24.dp))
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text("Recently Deleted", color = tokens.primaryInk, fontSize = 17.sp, lineHeight = 22.sp)
            Text(subtitle, color = tokens.secondaryInk, fontSize = 12.sp, lineHeight = 16.sp)
        }
        Chevron()
    }
}

/** iOS `storageFooterCard`: the count and size on this device, then what each badge means. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun StorageFooterCard(model: StudioDocumentsModel) {
    val tokens = LocalKudosTokens.current
    val device = StudioDeviceName.SENTENCE
    val text = buildAnnotatedString {
        withStyle(SpanStyle(color = tokens.primaryInk, fontWeight = FontWeight.SemiBold)) {
            append(model.local.storage.summaryText(device))
        }
        withStyle(SpanStyle(color = tokens.secondaryInk)) {
            append(" Local manuscripts and story notes stay on this $device.")
        }
    }
    Column(
        Modifier.fillMaxWidth().subjectPanel(cornerRadius = 14.dp).padding(horizontal = 14.dp, vertical = 12.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Text(text, fontSize = 13.sp, lineHeight = 18.sp)
        FlowRow(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            listOf(StudioFolderBadge.OnDevice, StudioFolderBadge.AO3Draft, StudioFolderBadge.Posted).forEach { badge ->
                val description = badge.legendDescription(device)
                Row(
                    Modifier.clearAndSetSemantics { contentDescription = "${badge.title(StudioDeviceName.BADGE)}: $description" },
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    StudioFolderBadgePill(badge)
                    Text(description, color = tokens.secondaryInk, fontSize = 12.sp, lineHeight = 16.sp)
                }
            }
        }
    }
}

// endregion
