package io.github.cidy02.kudos.home

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.outlined.AutoAwesome
import androidx.compose.material.icons.outlined.Book
import androidx.compose.material.icons.outlined.CollectionsBookmark
import androidx.compose.material.icons.outlined.Notifications
import androidx.compose.material.icons.outlined.Queue
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Checkbox
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import io.github.cidy02.kudos.library.LibraryDisplayItem
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.hsb

internal object HomeBoardCopy {
    const val subscriptionRowLimit = 4
    const val newChapterRowLimit = 3
    const val queueRowLimit = 3
    const val pinnedCollectionCardLimit = 4
    const val queuesTitle = "Queues"
    const val queuesActionTitle = "Organise"

    fun moreUpdatesLabel(count: Int) = if (count == 1) "1 more update" else "$count more updates"
    fun moreQueuesLabel(count: Int) = if (count == 1) "1 more queue" else "$count more queues"
}

internal fun LazyListScope.homeBelowReading(
    collections: List<HomeCollectionShelf>,
    subscriptions: @Composable () -> Unit,
    newChapters: @Composable () -> Unit,
    queues: @Composable () -> Unit,
    pinnedShelf: @Composable (HomeCollectionShelf) -> Unit
) {
    item(key = "home.subscriptions") { subscriptions() }
    item(key = "home.newChapters") { newChapters() }
    item(key = "home.queues") { queues() }
    items(collections, key = { "home.collection.${it.id}" }) { pinnedShelf(it) }
}

@Composable
internal fun HomePinnedShelf(
    shelf: HomeCollectionShelf,
    onSeeAll: () -> Unit,
    card: @Composable (LibraryDisplayItem, Dp) -> Unit
) {
    HomeCoverShelf(
        title = shelf.name,
        cards = shelf.works.take(HomeBoardCopy.pinnedCollectionCardLimit),
        total = shelf.works.size,
        pinned = true,
        onSeeAll = onSeeAll,
        card = card
    )
}

@Composable
internal fun HomeLedgerDivider(start: Dp = 16.dp, end: Dp = 0.dp) {
    HorizontalDivider(
        modifier = Modifier.padding(start = start, end = end),
        color = LocalKudosTokens.current.separator
    )
}

@Composable
internal fun HomeListMoreRow(label: String, inset: Dp, onClick: () -> Unit) {
    val tokens = LocalKudosTokens.current
    Row(
        Modifier
            .fillMaxWidth()
            .heightIn(min = 48.dp)
            .clickable(role = Role.Button, onClick = onClick)
            .padding(start = inset, end = 16.dp, top = 8.dp, bottom = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp)
    ) {
        Text(
            label,
            modifier = Modifier.weight(1f, fill = false),
            color = tokens.accentInk,
            fontSize = 15.sp,
            fontWeight = FontWeight.SemiBold
        )
        Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, null, Modifier.size(14.dp), tint = tokens.accentInk)
    }
}

@Composable
fun HomeSectionEmpty(message: String, icon: ImageVector, modifier: Modifier = Modifier) {
    val tokens = LocalKudosTokens.current
    Row(
        modifier
            .fillMaxWidth()
            .padding(horizontal = 16.dp, vertical = 8.dp),
        horizontalArrangement = Arrangement.spacedBy(10.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        androidx.compose.material3.Icon(
            imageVector = icon,
            contentDescription = null,
            tint = tokens.tertiaryInk,
            modifier = Modifier.size(18.dp)
        )
        Text(text = message, color = tokens.secondaryInk, fontSize = 15.sp)
    }
}

/** Preset hues from `SubjectHueSwatches.all`. Tap again clears the pick. No system colour picker. */
object HomeQueueSwatches {
    val all = listOf(
        "Violet" to 0.7194,
        "Mint" to 0.4424,
        "Rose" to 0.0,
        "Amber" to 0.0663,
        "Blue" to 0.5395
    )
}

@Composable
fun NewQueueDialog(
    onDismiss: () -> Unit,
    onCreate: (name: String, hue: Double?, keepOffline: Boolean) -> Unit
) {
    var name by remember { mutableStateOf("") }
    var hue by remember { mutableStateOf<Double?>(null) }
    var keepOffline by remember { mutableStateOf(false) }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("New Queue") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                OutlinedTextField(
                    value = name,
                    onValueChange = { name = it },
                    label = { Text("Name") },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth()
                )
                Text("Colour", color = LocalKudosTokens.current.secondaryInk, fontSize = 13.sp)
                Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    HomeQueueSwatches.all.forEach { (label, value) ->
                        val selected = hue == value
                        Box(
                            Modifier
                                .size(28.dp)
                                .clip(CircleShape)
                                .background(hsb(value, 0.55, 0.78))
                                .border(
                                    width = if (selected) 2.dp else 0.dp,
                                    color = LocalKudosTokens.current.primaryInk,
                                    shape = CircleShape
                                )
                                .clickable { hue = if (selected) null else value }
                                .semantics { contentDescription = label }
                        )
                    }
                }
                Row(verticalAlignment = Alignment.CenterVertically) {
                    val accent = io.github.cidy02.kudos.ui.subject.LocalKudosTokens.current.accent
                    Checkbox(
                        checked = keepOffline,
                        onCheckedChange = { keepOffline = it },
                        colors = androidx.compose.material3.CheckboxDefaults.colors(
                            checkedColor = accent,
                            checkmarkColor = io.github.cidy02.kudos.ui.subject.SubjectPalette.label(accent)
                        )
                    )
                    Text("Keep works offline", fontSize = 14.sp)
                }
            }
        },
        confirmButton = {
            TextButton(
                enabled = name.isNotBlank(),
                onClick = { onCreate(name.trim(), hue, keepOffline) }
            ) { Text("Create") }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Cancel") } }
    )
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun ContinueReadingActions(onOpenBrowse: () -> Unit, onOpenLibrary: () -> Unit) {
    val tokens = LocalKudosTokens.current
    FlowRow(
        Modifier.padding(horizontal = 16.dp),
        horizontalArrangement = Arrangement.spacedBy(12.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        Button(
            onClick = onOpenBrowse,
            modifier = Modifier.heightIn(min = 48.dp),
            colors = ButtonDefaults.buttonColors(
                containerColor = tokens.accent,
                contentColor = io.github.cidy02.kudos.ui.subject.SubjectPalette.label(tokens.accent)
            )
        ) { Text("Browse AO3") }
        OutlinedButton(onClick = onOpenLibrary, modifier = Modifier.heightIn(min = 48.dp)) { Text("Open Library") }
    }
}

/** Icons the empty rows use, kept here so call sites don't each pick a different one. */
object HomeEmptyIcons {
    val reading: ImageVector = Icons.Outlined.Book
    val queues: ImageVector = Icons.Outlined.Queue
    val collections: ImageVector = Icons.Outlined.CollectionsBookmark
    val updated: ImageVector = Icons.Outlined.AutoAwesome
    val subscriptions: ImageVector = Icons.Outlined.Notifications
}
