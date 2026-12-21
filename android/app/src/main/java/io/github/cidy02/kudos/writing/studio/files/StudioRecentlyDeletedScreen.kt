package io.github.cidy02.kudos.writing.studio.files

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Delete
import androidx.compose.material.icons.outlined.Description
import androidx.compose.material.icons.outlined.Folder
import androidx.compose.material.icons.outlined.MoreHoriz
import androidx.compose.material.icons.outlined.Restore
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import io.github.cidy02.kudos.app.ProvidePushedShellChrome
import io.github.cidy02.kudos.ui.components.KudosRefreshBox
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.SubjectMetrics
import io.github.cidy02.kudos.ui.subject.SubjectRowSeparator
import io.github.cidy02.kudos.ui.subject.isAccessibilityFontScale
import io.github.cidy02.kudos.ui.subject.subjectPanel
import io.github.cidy02.kudos.writing.store.WritingDeletedItem
import io.github.cidy02.kudos.writing.store.WritingDocumentStore
import io.github.cidy02.kudos.writing.store.WritingText
import io.github.cidy02.kudos.writing.studio.documents.LoadingRow
import io.github.cidy02.kudos.writing.studio.documents.StudioDeviceName
import java.time.Instant
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

/** iOS `StudioFilesRecentlyDeletedView`'s copy. */
object StudioRecentlyDeletedCopy {
    const val TITLE = "Recently Deleted"
    val NOTE = "Deleted works and chapters stay on this ${StudioDeviceName.SENTENCE} for 30 days before they are removed permanently."
    const val EMPTY_TITLE = "Recently Deleted Is Empty"
    const val EMPTY_BODY = "Works and chapters you delete stay here for 30 days."

    fun displayTitle(item: WritingDeletedItem?): String =
        WritingText.trimWhitespaceAndNewlines(item?.title.orEmpty()).ifEmpty { "Untitled" }

    fun kindLabel(kind: WritingDeletedItem.Kind): String = when (kind) {
        WritingDeletedItem.Kind.Work -> "Work"
        is WritingDeletedItem.Kind.Chapter -> "Chapter"
    }

    fun deleteNowMessage(title: String): String =
        "\"$title\" will be removed from this ${StudioDeviceName.SENTENCE} immediately and cannot be recovered."
}

/**
 * iOS `StudioFilesRecentlyDeletedView` (`Studio-Files` → Recently Deleted): the manuscript store's 30-day bin, with
 * Restore and Delete Now on every row (its ••• menu, and TalkBack actions). Opening and pulling sweep what expired.
 */
@Composable
fun StudioRecentlyDeletedScreen(
    store: WritingDocumentStore,
    onChanged: () -> Unit,
    onBack: () -> Unit,
    clock: () -> Instant = { Instant.now() },
) {
    val tokens = LocalKudosTokens.current
    val scope = rememberCoroutineScope()
    var items by remember { mutableStateOf<List<WritingDeletedItem>>(emptyList()) }
    var isLoading by remember { mutableStateOf(true) }
    var itemToDeleteNow by remember { mutableStateOf<WritingDeletedItem?>(null) }
    var errorMessage by remember { mutableStateOf<String?>(null) }

    suspend fun reload(sweepExpired: Boolean) {
        try {
            if (sweepExpired) store.emptyRecentlyDeleted()
            items = store.listRecentlyDeleted()
        } catch (error: CancellationException) {
            throw error
        } catch (error: Exception) {
            errorMessage = error.message ?: "The bin couldn't be read."
        }
        isLoading = false
    }

    fun perform(block: suspend () -> Unit) {
        scope.launch {
            try {
                block()
                // Before the reload: leaving the screen cancels the reload, and the write has happened either way.
                onChanged()
                reload(sweepExpired = false)
            } catch (error: CancellationException) {
                throw error
            } catch (error: Exception) {
                errorMessage = error.message ?: "Recently Deleted couldn't be updated."
            }
        }
    }

    fun restore(item: WritingDeletedItem) = perform {
        when (item.kind) {
            WritingDeletedItem.Kind.Work -> store.restoreWork(item.id)
            is WritingDeletedItem.Kind.Chapter -> store.restoreChapter(item.id)
        }
    }

    LaunchedEffect(store) { reload(sweepExpired = true) }
    ProvidePushedShellChrome(hasSubjectHeader = false, hideTabBar = true, customTitle = StudioRecentlyDeletedCopy.TITLE,
        onBack = onBack)

    KudosRefreshBox(onRefresh = { reload(sweepExpired = true) }) {
        LazyColumn(
            Modifier.fillMaxSize(),
            contentPadding = PaddingValues(start = SubjectMetrics.gutter, end = SubjectMetrics.gutter, top = 8.dp, bottom = 32.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp),
        ) {
            item(key = "note") {
                Text(StudioRecentlyDeletedCopy.NOTE, color = tokens.secondaryInk, fontSize = 13.sp, lineHeight = 18.sp)
            }
            when {
                isLoading -> item(key = "loading") { LoadingRow("Loading Recently Deleted…") }
                items.isEmpty() -> item(key = "empty") {
                    Column(
                        Modifier.fillMaxWidth().padding(vertical = 32.dp),
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Icon(Icons.Outlined.Delete, contentDescription = null, tint = tokens.secondaryInk,
                            modifier = Modifier.size(40.dp))
                        Text(StudioRecentlyDeletedCopy.EMPTY_TITLE, color = tokens.primaryInk, fontSize = 20.sp,
                            lineHeight = 25.sp, fontWeight = FontWeight.Bold)
                        Text(StudioRecentlyDeletedCopy.EMPTY_BODY, color = tokens.secondaryInk, fontSize = 15.sp,
                            lineHeight = 20.sp)
                    }
                }
                else -> item(key = "list") {
                    Column(Modifier.fillMaxWidth().subjectPanel()) {
                        items.forEachIndexed { index, item ->
                            if (index > 0) SubjectRowSeparator()
                            DeletedRow(item, clock(), onRestore = { restore(item) }, onDeleteNow = { itemToDeleteNow = item })
                        }
                    }
                }
            }
        }
    }

    itemToDeleteNow?.let { item ->
        AlertDialog(
            onDismissRequest = { itemToDeleteNow = null },
            title = { Text("Delete Permanently?") },
            text = { Text(StudioRecentlyDeletedCopy.deleteNowMessage(StudioRecentlyDeletedCopy.displayTitle(item))) },
            confirmButton = {
                TextButton(onClick = {
                    itemToDeleteNow = null
                    perform { store.deleteNow(item.id) }
                }) { Text("Delete Now", color = tokens.destructive) }
            },
            dismissButton = { TextButton(onClick = { itemToDeleteNow = null }) { Text("Cancel") } },
        )
    }
    errorMessage?.let { message ->
        AlertDialog(
            onDismissRequest = { errorMessage = null },
            title = { Text("Couldn't Update Recently Deleted") },
            text = { Text(message) },
            confirmButton = { TextButton(onClick = { errorMessage = null }) { Text("OK") } },
        )
    }
}

@Composable
private fun DeletedRow(item: WritingDeletedItem, now: Instant, onRestore: () -> Unit, onDeleteNow: () -> Unit) {
    val tokens = LocalKudosTokens.current
    val title = StudioRecentlyDeletedCopy.displayTitle(item)
    val kind = StudioRecentlyDeletedCopy.kindLabel(item.kind)
    val countdown = StudioRecentlyDeletedHelper.countdownText(item.deletedAt, now)
    val isUrgent = StudioRecentlyDeletedHelper.isUrgent(item.deletedAt, now)
    var menuOpen by remember { mutableStateOf(false) }
    Row(
        Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 8.dp)
            .semantics(mergeDescendants = true) {
                customActions = listOf(
                    CustomAccessibilityAction("Restore") { onRestore(); true },
                    CustomAccessibilityAction("Delete Now") { onDeleteNow(); true },
                )
            },
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Icon(if (item.kind == WritingDeletedItem.Kind.Work) Icons.Outlined.Folder else Icons.Outlined.Description,
            contentDescription = null, tint = tokens.secondaryInk, modifier = Modifier.width(24.dp))
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
            Text(title, color = tokens.primaryInk, fontSize = 17.sp, lineHeight = 22.sp, fontWeight = FontWeight.SemiBold)
            val countdownColor = if (isUrgent) tokens.semantic.error else tokens.secondaryInk
            val countdownWeight = if (isUrgent) FontWeight.SemiBold else FontWeight.Normal
            if (isAccessibilityFontScale()) {
                Text(kind, color = tokens.secondaryInk, fontSize = 12.sp, lineHeight = 16.sp)
                Text(countdown, color = countdownColor, fontSize = 12.sp, lineHeight = 16.sp, fontWeight = countdownWeight)
            } else {
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text(kind, color = tokens.secondaryInk, fontSize = 12.sp, lineHeight = 16.sp)
                    Text("·", color = tokens.secondaryInk, fontSize = 12.sp, lineHeight = 16.sp)
                    Text(countdown, color = countdownColor, fontSize = 12.sp, lineHeight = 16.sp, fontWeight = countdownWeight)
                }
            }
        }
        Box {
            Box(
                Modifier.size(44.dp).clickable(role = Role.Button) { menuOpen = true }
                    .semantics { contentDescription = "Actions for $title" },
                contentAlignment = Alignment.Center,
            ) {
                Icon(Icons.Outlined.MoreHoriz, contentDescription = null, tint = tokens.accentInk)
            }
            DropdownMenu(expanded = menuOpen, onDismissRequest = { menuOpen = false }) {
                DropdownMenuItem(
                    text = { Text("Restore") },
                    leadingIcon = { Icon(Icons.Outlined.Restore, contentDescription = null) },
                    onClick = { menuOpen = false; onRestore() },
                )
                DropdownMenuItem(
                    text = { Text("Delete Now", color = tokens.destructive) },
                    leadingIcon = { Icon(Icons.Outlined.Delete, contentDescription = null, tint = tokens.destructive) },
                    onClick = { menuOpen = false; onDeleteNow() },
                )
            }
        }
    }
}
