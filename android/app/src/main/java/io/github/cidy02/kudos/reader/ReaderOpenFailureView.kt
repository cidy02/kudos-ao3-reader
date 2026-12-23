package io.github.cidy02.kudos.reader

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.outlined.Book
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.minimumInteractiveComponentSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import io.github.cidy02.kudos.account.BugReportScreen
import io.github.cidy02.kudos.ui.subject.KudosTokens
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.SubjectPalette
import io.github.cidy02.kudos.ui.subject.subjectControlShape

/** Test tags for the failed-to-open view. */
internal object ReaderOpenFailureTags {
    const val VIEW = "Reader-OpenFailure"
    const val RECOVERY_ERROR = "Reader-OpenFailure-RecoveryError"
    const val REBUILD = "Reader-OpenFailure-Rebuild"
}

/**
 * The reader's failed-to-open state (`States-Error`), iOS `ReadiumReaderView.failedToOpenView`: a
 * visible Close button, plain copy, and only the recovery actions backed by an existing code path.
 * Rebuild from Original shows while an archived original exists; "Details · Report a Bug" opens
 * the bug report over the reader, as iOS's sheet does.
 *
 * Android also lands here for a work whose EPUB has gone from storage. iOS repairs that at launch
 * (`PersistenceSync` clears `hasEPUB`); Android has no such pass, so that case keeps its "Remove
 * offline copy" action below the bug report link.
 *
 * [pageTokens] colour the view as the page it stands on (iOS `readerPageColors.colorScheme`); the
 * bug report keeps the app's own tokens, as iOS's sheet takes the app theme.
 */
@Composable
internal fun ReaderOpenFailureView(
    error: ReaderError,
    recovery: ReaderOpenFailureRecovery,
    onClose: () -> Unit,
    onRebuild: () -> Unit,
    onRemoveOfflineCopy: (() -> Unit)?,
    pageTokens: KudosTokens? = null
) {
    val appTokens = LocalKudosTokens.current
    var showingBugReport by rememberSaveable { mutableStateOf(false) }
    CompositionLocalProvider(LocalKudosTokens provides (pageTokens ?: appTokens)) {
        val tokens = LocalKudosTokens.current
        BoxWithConstraints(Modifier.fillMaxSize().testTag(ReaderOpenFailureTags.VIEW)) {
            val minHeight = maxHeight
            Box(Modifier.fillMaxSize().verticalScroll(rememberScrollState())) {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .heightIn(min = minHeight)
                        .padding(horizontal = 32.dp)
                        .padding(top = 60.dp, bottom = 24.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.Center
                ) {
                    Column(
                        modifier = Modifier.widthIn(max = 420.dp),
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        Icon(
                            Icons.Outlined.Book,
                            contentDescription = null,
                            tint = tokens.secondaryInk,
                            modifier = Modifier.size(48.dp)
                        )
                        Text(
                            text = ReaderOpenFailureCopy.HEADING,
                            modifier = Modifier.padding(top = 4.dp).semantics { heading() },
                            color = tokens.primaryInk,
                            fontSize = 22.sp,
                            lineHeight = 28.sp,
                            fontWeight = FontWeight.Bold,
                            textAlign = TextAlign.Center
                        )
                        Text(
                            text = ReaderOpenFailureCopy.message(error),
                            color = tokens.secondaryInk,
                            fontSize = 15.sp,
                            lineHeight = 20.sp,
                            textAlign = TextAlign.Center
                        )
                        recovery.error?.let { message ->
                            Text(
                                text = message,
                                modifier = Modifier.padding(top = 2.dp).testTag(ReaderOpenFailureTags.RECOVERY_ERROR),
                                color = tokens.theme.semanticColors.error,
                                fontSize = 13.sp,
                                lineHeight = 18.sp,
                                textAlign = TextAlign.Center
                            )
                        }
                        if (recovery.canRebuild) {
                            RebuildButton(
                                isRebuilding = recovery.isRebuilding,
                                onClick = onRebuild,
                                modifier = Modifier.padding(top = 10.dp)
                            )
                        }
                        FootnoteButton(
                            label = ReaderOpenFailureCopy.DETAILS_AND_REPORT_TITLE,
                            onClick = { showingBugReport = true },
                            modifier = Modifier.padding(top = 10.dp)
                        )
                        if (onRemoveOfflineCopy != null) {
                            FootnoteButton(label = "Remove offline copy", onClick = onRemoveOfflineCopy)
                        }
                    }
                }
            }
            Row(
                modifier = Modifier
                    .align(Alignment.TopStart)
                    .statusBarsPadding()
                    .padding(horizontal = 4.dp)
                    .padding(top = 6.dp)
            ) {
                ReaderChromeButton(onClick = onClose, name = "Close reader") {
                    Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = null, tint = tokens.primaryInk)
                }
            }
        }
    }
    if (showingBugReport) {
        Dialog(
            onDismissRequest = { showingBugReport = false },
            properties = DialogProperties(usePlatformDefaultWidth = false)
        ) {
            Surface(modifier = Modifier.fillMaxSize(), color = appTokens.background) {
                BugReportScreen(onCancel = { showingBugReport = false })
            }
        }
    }
}

/** iOS `failedPrimaryActionButton`: an accent capsule, a spinner beside the title while it runs. */
@Composable
private fun RebuildButton(isRebuilding: Boolean, onClick: () -> Unit, modifier: Modifier = Modifier) {
    val tokens = LocalKudosTokens.current
    val ink = SubjectPalette.label(tokens.accent)
    val shape = subjectControlShape()
    Row(
        modifier = modifier
            .minimumInteractiveComponentSize()
            .heightIn(min = 46.dp)
            .clip(shape)
            .background(tokens.accent, shape)
            .clickable(enabled = !isRebuilding, role = Role.Button, onClick = onClick)
            .testTag(ReaderOpenFailureTags.REBUILD)
            .padding(horizontal = 24.dp, vertical = 12.dp),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        if (isRebuilding) {
            CircularProgressIndicator(modifier = Modifier.size(16.dp), color = ink, strokeWidth = 2.dp)
        }
        Text(
            text = ReaderOpenFailureCopy.rebuildButtonTitle(isRebuilding),
            color = ink,
            fontSize = 16.sp,
            fontWeight = FontWeight.SemiBold
        )
    }
}

@Composable
private fun FootnoteButton(label: String, onClick: () -> Unit, modifier: Modifier = Modifier) {
    val tokens = LocalKudosTokens.current
    Box(
        modifier = modifier
            .minimumInteractiveComponentSize()
            .clickable(role = Role.Button, onClick = onClick)
            .padding(horizontal = 8.dp, vertical = 4.dp),
        contentAlignment = Alignment.Center
    ) {
        Text(text = label, color = tokens.secondaryInk, fontSize = 13.sp, textAlign = TextAlign.Center)
    }
}
