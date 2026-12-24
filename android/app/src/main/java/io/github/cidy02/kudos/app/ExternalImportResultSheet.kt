package io.github.cidy02.kudos.app

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.VisibilityOff
import androidx.compose.material.icons.outlined.CheckCircle
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.ui.components.GeneratedCoverView
import io.github.cidy02.kudos.ui.components.KudosButton
import io.github.cidy02.kudos.ui.components.KudosButtonVariant
import io.github.cidy02.kudos.ui.components.generatedCoverRecipe
import io.github.cidy02.kudos.ui.components.rememberCoverEpub
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.isAccessibilityFontScale

/**
 * The result sheet as the shell shows it (SHELL-13 fix round 1, review P3-4): decides from the
 * privacy settings and the reveals whether [work] is covered, and checks Read Now again at the
 * tap against [currentWork] and [currentReveal], read at that moment (iOS `readNow`). Split out of
 * `KudosApp` so a test can drive the rule the shell uses rather than a precomputed flag.
 */
@Composable
internal fun ExternalImportResultHost(
    notice: ExternalImportNotice,
    work: SavedWork?,
    privacy: io.github.cidy02.kudos.core.model.PrivacySettings,
    reveal: PrivacyRevealState,
    currentWork: () -> SavedWork?,
    currentReveal: () -> PrivacyRevealState,
    onReveal: (workId: String) -> Unit,
    onDone: () -> Unit,
    onReadNow: (workId: String) -> Unit
) {
    ExternalImportResultSheet(
        notice = notice,
        work = work,
        concealed = work != null && ExternalImportNotices.conceals(work, privacy, reveal),
        onReveal = { work?.let { onReveal(it.id) } },
        onDone = onDone,
        onRead = { workId ->
            ExternalImportNotices.readNowTarget(workId, currentWork(), privacy, currentReveal())?.let(onReadNow)
        }
    )
}

/**
 * SHELL-13, iOS `ExternalImportResultView` (App/ExternalImportResultView.swift): what an import
 * did, the work it brought in, Done, and Read Now.
 *
 * [work] is the imported work as the Library has it now (null when the notice names none, or the
 * work has gone). [concealed] is [ExternalImportNotices.conceals]: while true the sheet names
 * nothing of the work, draws no cover and offers no Read Now; the row reveals instead, as iOS's
 * `ConcealedMatureWorkView(isRow: true)`.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun ExternalImportResultSheet(
    notice: ExternalImportNotice,
    work: SavedWork?,
    concealed: Boolean,
    onReveal: () -> Unit,
    onDone: () -> Unit,
    onRead: (String) -> Unit
) {
    val tokens = LocalKudosTokens.current
    val largeText = isAccessibilityFontScale()
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = largeText)
    // iOS `readNow`: never for a work that is gone or still covered.
    val readable = work != null && !work.isDeleted && !concealed
    ModalBottomSheet(
        onDismissRequest = onDone,
        sheetState = sheetState,
        containerColor = tokens.formSheetGround
    ) {
        Column(Modifier.fillMaxWidth().navigationBarsPadding()) {
            Column(
                modifier = Modifier
                    .weight(1f, fill = false)
                    .verticalScroll(rememberScrollState())
                    .fillMaxWidth()
                    .padding(20.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(12.dp)
            ) {
                if (notice.workId != null) {
                    Icon(
                        Icons.Outlined.CheckCircle,
                        contentDescription = null,
                        tint = tokens.semantic.success,
                        modifier = Modifier.size(40.dp)
                    )
                }
                Text(
                    notice.title,
                    color = tokens.primaryInk,
                    fontSize = 20.sp,
                    fontWeight = FontWeight.SemiBold,
                    textAlign = TextAlign.Center,
                    modifier = Modifier.semantics { heading() }
                )
                Text(
                    notice.message,
                    color = tokens.secondaryInk,
                    fontSize = 15.sp,
                    textAlign = TextAlign.Center
                )
                if (work != null && !work.isDeleted) {
                    if (concealed) {
                        ConcealedImportedRow(onReveal)
                    } else {
                        ImportedWorkRow(work, onOpen = { onRead(work.id) })
                    }
                }
            }
            val actions: @Composable (Modifier) -> Unit = { itemModifier ->
                KudosButton(
                    text = "Done",
                    onClick = onDone,
                    variant = KudosButtonVariant.Secondary,
                    modifier = itemModifier.testTag(DONE_TAG)
                )
                if (readable) {
                    KudosButton(
                        text = "Read Now",
                        onClick = { onRead(work.id) },
                        variant = KudosButtonVariant.Primary,
                        modifier = itemModifier.testTag(READ_NOW_TAG)
                    )
                }
            }
            if (largeText) {
                Column(
                    Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 12.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp)
                ) { actions(Modifier.fillMaxWidth()) }
            } else {
                Row(
                    Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 12.dp),
                    horizontalArrangement = Arrangement.spacedBy(10.dp)
                ) { actions(Modifier.weight(1f)) }
            }
        }
    }
}

/** iOS `ConcealedMatureWorkView(isRow: true)`: "Hidden mature work" and a reveal capsule, nothing else. */
@Composable
private fun ConcealedImportedRow(onReveal: () -> Unit) {
    val tokens = LocalKudosTokens.current
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(16.dp))
            .background(tokens.cardFill)
            .clickable(onClickLabel = "reveal", role = Role.Button, onClick = onReveal)
            .padding(12.dp)
            .testTag(CONCEALED_ROW_TAG),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Text(
            "Hidden mature work",
            color = tokens.primaryInk,
            fontSize = 17.sp,
            modifier = Modifier.weight(1f)
        )
        Surface(shape = RoundedCornerShape(50), color = tokens.secondaryInk, contentColor = tokens.background) {
            Row(
                Modifier.padding(horizontal = 12.dp, vertical = 6.dp),
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Icon(Icons.Filled.VisibilityOff, contentDescription = null, modifier = Modifier.size(16.dp))
                Text("Reveal", fontSize = 13.sp, fontWeight = FontWeight.SemiBold, maxLines = 1)
            }
        }
    }
}

/** The work as it came in: cover, title, author and first fandom; a tap reads it, as iOS's row `onOpen`. */
@Composable
private fun ImportedWorkRow(work: SavedWork, onOpen: () -> Unit) {
    val tokens = LocalKudosTokens.current
    val recipe = remember(work) { work.generatedCoverRecipe() }
    val epub = rememberCoverEpub(work)
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(16.dp))
            .background(tokens.cardFill)
            .clickable(onClickLabel = "read", onClick = onOpen)
            .padding(horizontal = 12.dp, vertical = 10.dp)
            .testTag(WORK_ROW_TAG),
        verticalAlignment = Alignment.CenterVertically
    ) {
        GeneratedCoverView(recipe, width = 40.dp, height = 56.dp, epub = epub, showsWords = false)
        Spacer(Modifier.width(12.dp))
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            work.workFandoms.firstOrNull { it.isNotBlank() }?.let { fandom ->
                Text(fandom, color = tokens.accentInk, fontSize = 12.sp, fontWeight = FontWeight.SemiBold,
                    maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            Text(work.title, color = tokens.primaryInk, fontSize = 17.sp, fontWeight = FontWeight.SemiBold,
                maxLines = 3, overflow = TextOverflow.Ellipsis)
            if (work.author.isNotBlank()) {
                Text(work.author, color = tokens.secondaryInk, fontSize = 13.sp, maxLines = 1,
                    overflow = TextOverflow.Ellipsis)
            }
        }
    }
}

internal const val DONE_TAG = "importResult.done"
internal const val READ_NOW_TAG = "importResult.readNow"
internal const val CONCEALED_ROW_TAG = "importResult.concealed"
internal const val WORK_ROW_TAG = "importResult.work"
