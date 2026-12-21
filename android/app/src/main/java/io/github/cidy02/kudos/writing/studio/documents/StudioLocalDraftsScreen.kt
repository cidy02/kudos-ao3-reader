package io.github.cidy02.kudos.writing.studio.documents

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Description
import androidx.compose.material.icons.outlined.EditNote
import androidx.compose.material3.AlertDialog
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
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import io.github.cidy02.kudos.app.ProvidePushedShellChrome
import io.github.cidy02.kudos.home.HomeFacts
import io.github.cidy02.kudos.ui.components.KudosRefreshBox
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.SubjectFieldLabel
import io.github.cidy02.kudos.ui.subject.SubjectMetrics
import io.github.cidy02.kudos.ui.subject.SubjectRowSeparator
import io.github.cidy02.kudos.ui.subject.subjectPanel
import io.github.cidy02.kudos.writing.store.WritingDocumentStore
import io.github.cidy02.kudos.writing.store.WritingWork
import java.time.Instant
import java.util.UUID
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

/** iOS `LocalDraftsView`'s copy and its `detail(for:)`. */
object StudioLocalDraftsCopy {
    const val TITLE = "Drafts on This Device"
    const val NEW_DRAFT = "New Draft"
    const val FOOTER = "Drafts here are saved on this device. Post them to AO3 when you're ready."
    const val SECTION = "Drafts"
    const val EMPTY_TITLE = "No drafts yet"
    const val EMPTY_BODY = "Start one with New Draft."
    const val LOAD_ERROR = "Couldn't read the drafts on this device."

    /** iOS shows the title as stored, and "Untitled" only when it is empty. */
    fun displayTitle(work: WritingWork): String = work.title.ifEmpty { "Untitled" }

    /** "2 chapters · edited 3 hours ago". */
    fun detail(work: WritingWork, now: Instant): String {
        val chapters = work.chapterOrder.size
        val count = if (chapters == 1) "1 chapter" else "$chapters chapters"
        return "$count · edited ${HomeFacts.relativeNamed(work.updatedAt, now)}"
    }

    /** Newest edit first, as iOS sorts `listWorks()`. */
    fun sorted(works: List<WritingWork>): List<WritingWork> = works.sortedByDescending { it.updatedAt }
}

/**
 * iOS `LocalDraftsView` (Account › Drafts on This Device, Rich Text beta on): New Draft, then the manuscripts on this
 * device, newest first. iOS shows its Ideas inbox above the works; Android has no Ideas inbox yet (the Sprints and New
 * Idea package), so that section is not shown.
 */
@Composable
fun StudioLocalDraftsScreen(
    store: WritingDocumentStore,
    onNewDraft: suspend () -> String?,
    onOpenWork: (workID: UUID, title: String) -> Unit,
    onBack: () -> Unit,
    clock: () -> Instant = { Instant.now() },
) {
    val tokens = LocalKudosTokens.current
    val scope = rememberCoroutineScope()
    var works by remember { mutableStateOf<List<WritingWork>>(emptyList()) }
    var loadError by remember { mutableStateOf<String?>(null) }
    var hasLoaded by remember { mutableStateOf(false) }
    var isStarting by remember { mutableStateOf(false) }
    var actionError by remember { mutableStateOf<String?>(null) }

    suspend fun reload() {
        try {
            works = StudioLocalDraftsCopy.sorted(store.listWorks())
            loadError = null
        } catch (error: CancellationException) {
            throw error
        } catch (_: Exception) {
            loadError = StudioLocalDraftsCopy.LOAD_ERROR
        }
        hasLoaded = true
    }

    LaunchedEffect(store) { reload() }
    ProvidePushedShellChrome(hasSubjectHeader = false, customTitle = StudioLocalDraftsCopy.TITLE, onBack = onBack)

    KudosRefreshBox(onRefresh = { reload() }) {
        LazyColumn(
            Modifier.fillMaxSize(),
            contentPadding = PaddingValues(start = SubjectMetrics.gutter, end = SubjectMetrics.gutter, top = 8.dp, bottom = 32.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp),
        ) {
            item(key = "new") {
                Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Row(
                        Modifier.fillMaxWidth().subjectPanel().heightIn(min = 52.dp)
                            .clickable(enabled = !isStarting, role = Role.Button) {
                                isStarting = true
                                scope.launch {
                                    try {
                                        actionError = onNewDraft()
                                    } finally {
                                        isStarting = false
                                    }
                                }
                            }
                            .clearAndSetSemantics { contentDescription = StudioLocalDraftsCopy.NEW_DRAFT; role = Role.Button }
                            .testTag("localDrafts.newDraft")
                            .padding(horizontal = 14.dp, vertical = 12.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(12.dp),
                    ) {
                        Icon(Icons.Outlined.EditNote, contentDescription = null, tint = tokens.accentInk,
                            modifier = Modifier.width(24.dp))
                        Text(if (isStarting) "Starting…" else StudioLocalDraftsCopy.NEW_DRAFT, color = tokens.accentInk,
                            fontSize = 17.sp, lineHeight = 22.sp)
                    }
                    Text(StudioLocalDraftsCopy.FOOTER, color = tokens.secondaryInk, fontSize = 13.sp, lineHeight = 18.sp,
                        modifier = Modifier.padding(horizontal = 4.dp))
                }
            }
            val error = loadError
            when {
                error != null -> item(key = "error") {
                    Text(error, color = tokens.secondaryInk, fontSize = 15.sp, lineHeight = 20.sp,
                        modifier = Modifier.fillMaxWidth().subjectPanel().padding(14.dp))
                }
                hasLoaded && works.isEmpty() -> item(key = "empty") {
                    Column(
                        Modifier.fillMaxWidth().padding(vertical = 28.dp),
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Icon(Icons.Outlined.Description, contentDescription = null, tint = tokens.secondaryInk,
                            modifier = Modifier.size(40.dp))
                        Text(StudioLocalDraftsCopy.EMPTY_TITLE, color = tokens.primaryInk, fontSize = 20.sp,
                            lineHeight = 25.sp, fontWeight = FontWeight.Bold)
                        Text(StudioLocalDraftsCopy.EMPTY_BODY, color = tokens.secondaryInk, fontSize = 15.sp,
                            lineHeight = 20.sp)
                    }
                }
                works.isNotEmpty() -> item(key = "drafts") {
                    val now = clock()
                    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        SubjectFieldLabel(StudioLocalDraftsCopy.SECTION)
                        Column(Modifier.fillMaxWidth().subjectPanel()) {
                            works.forEachIndexed { index, work ->
                                if (index > 0) SubjectRowSeparator()
                                val title = StudioLocalDraftsCopy.displayTitle(work)
                                val detail = StudioLocalDraftsCopy.detail(work, now)
                                Row(
                                    Modifier.fillMaxWidth().heightIn(min = 56.dp)
                                        .clickable(role = Role.Button) { onOpenWork(work.id, work.title) }
                                        .clearAndSetSemantics { contentDescription = "$title, $detail"; role = Role.Button }
                                        .padding(horizontal = 14.dp, vertical = 10.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                ) {
                                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                                        Text(title, color = tokens.primaryInk, fontSize = 17.sp, lineHeight = 22.sp)
                                        Text(detail, color = tokens.secondaryInk, fontSize = 13.sp, lineHeight = 18.sp)
                                    }
                                    Chevron()
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    actionError?.let { message ->
        AlertDialog(
            onDismissRequest = { actionError = null },
            title = { Text(io.github.cidy02.kudos.writing.studio.StudioStartWritingCopy.ERROR_TITLE) },
            text = { Text(message) },
            confirmButton = { TextButton(onClick = { actionError = null }) { Text("OK") } },
        )
    }
}
