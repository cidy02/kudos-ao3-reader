package io.github.cidy02.kudos.library

import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.Context
import android.content.Intent
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.outlined.Delete
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.core.model.WorkDownloadAction
import io.github.cidy02.kudos.core.model.WorkDownloadSemantics
import io.github.cidy02.kudos.reader.ReaderWorkActions
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.works.finishedActionLabel
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

internal enum class LibraryBulkPicker { Queue, Collection, Tag }

internal data class LibraryBulkActions(
    val onExport: (List<SavedWork>) -> Unit,
    val onAddToQueue: (List<SavedWork>) -> Unit,
    val onAddToCollection: (List<SavedWork>) -> Unit,
    val onWantToRead: (Boolean, Set<String>) -> Unit,
    val onTag: (List<SavedWork>) -> Unit,
    val onSetFinished: (Boolean, Set<String>) -> Unit,
    val onSetDownloaded: (Boolean, Set<String>) -> Unit,
    val onSetFavorite: (Boolean, Set<String>) -> Unit,
    val onDelete: (List<LibraryDisplayItem>) -> Unit
)

@Composable
internal fun LibrarySelectionActionBar(
    selection: List<LibraryDisplayItem>,
    actions: LibraryBulkActions,
    onDone: () -> Unit,
    modifier: Modifier = Modifier
) {
    val hasSelection = selection.isNotEmpty()
    val tokens = LocalKudosTokens.current
    var menuOpen by remember { mutableStateOf(false) }

    Surface(modifier.fillMaxWidth(), tonalElevation = 6.dp, shadowElevation = 8.dp) {
        Row(
            Modifier.fillMaxWidth().padding(horizontal = 8.dp, vertical = 6.dp),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically
        ) {
            TextButton(onClick = { actions.onDelete(selection) }, enabled = hasSelection) {
                val ink = if (hasSelection) tokens.destructive else tokens.tertiaryInk
                Icon(Icons.Outlined.Delete, contentDescription = null, tint = ink, modifier = Modifier.padding(end = 4.dp))
                Text("Delete", color = ink)
            }
            Box {
                TextButton(onClick = { menuOpen = true }, enabled = hasSelection) { Text("Actions") }
                DropdownMenu(expanded = menuOpen && hasSelection, onDismissRequest = { menuOpen = false }) {
                    libraryBulkMenu(selection, actions).forEach { (title, action) ->
                        DropdownMenuItem(text = { Text(title) }, onClick = {
                            menuOpen = false
                            action()
                        })
                    }
                }
            }
            IconButton(onClick = onDone) {
                Icon(Icons.Filled.Check, contentDescription = "Done", tint = tokens.accentInk)
            }
        }
    }
}

private fun libraryBulkMenu(selection: List<LibraryDisplayItem>, actions: LibraryBulkActions) = buildList {
    val works = selection.map { it.item.work }
    val ids = works.mapTo(linkedSetOf()) { it.id }
    val exportable = selection.filter { it.privacyVisibility == LibraryPrivacyVisibility.Visible && it.item.work.hasEpub }
        .map { it.item.work }
    val allLater = selection.all { it.item.inSavedForLater }
    val allFinished = works.all { it.isFinished }
    val allFavorited = works.all { it.isFavorite }
    val allDownloaded = works.all { it.isDownloaded }
    val canRemoveDownload = works.any { work ->
        WorkDownloadSemantics.action(work.hasEpub, work.isDownloaded, work.hasAo3WorkId, work.keptOfflineBy) ==
            WorkDownloadAction.RemoveDownload
    }

    if (exportable.isNotEmpty()) add("Export EPUBs…" to { actions.onExport(exportable) })
    add("Add to Queue" to { actions.onAddToQueue(works) })
    add("Add to Collection" to { actions.onAddToCollection(works) })
    add((if (allLater) "Remove from Want to Read" else "Want to Read") to { actions.onWantToRead(!allLater, ids) })
    add("Tag" to { actions.onTag(works) })
    add(finishedActionLabel(allFinished) to { actions.onSetFinished(!allFinished, ids) })
    if (!allDownloaded) {
        add("Download All" to { actions.onSetDownloaded(true, ids) })
    } else if (canRemoveDownload) {
        add("Remove Downloads" to { actions.onSetDownloaded(false, ids) })
    }
    add((if (allFavorited) "Favorited" else "Favorite") to { actions.onSetFavorite(!allFavorited, ids) })
}

internal suspend fun shareLibraryEpubs(context: Context, works: List<SavedWork>): String? {
    val uris = withContext(Dispatchers.IO) {
        val files = ReaderWorkActions(context)
        works.mapNotNull { files.fileAddress(it)?.uri }
    }
    if (uris.isEmpty()) return "These works have no readable EPUBs to export."
    val clip = ClipData.newRawUri("EPUBs", uris.first())
    uris.drop(1).forEach { clip.addItem(ClipData.Item(it)) }
    val send = Intent(if (uris.size == 1) Intent.ACTION_SEND else Intent.ACTION_SEND_MULTIPLE).apply {
        type = "application/epub+zip"
        if (uris.size == 1) putExtra(Intent.EXTRA_STREAM, uris.first())
        else putParcelableArrayListExtra(Intent.EXTRA_STREAM, ArrayList(uris))
        clipData = clip
        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    }
    return try {
        context.startActivity(Intent.createChooser(send, "Export EPUBs"))
        null
    } catch (_: ActivityNotFoundException) {
        "No app on this device can export EPUBs."
    }
}
