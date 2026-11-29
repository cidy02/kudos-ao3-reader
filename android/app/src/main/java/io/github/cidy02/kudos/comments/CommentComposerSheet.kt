package io.github.cidy02.kudos.comments

import io.github.cidy02.kudos.app.DebugShotEffect
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.foundation.text.TextAutoSize
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import io.github.cidy02.kudos.network.ao3.comments.AO3Comment
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.subjectWash
import io.github.cidy02.kudos.ui.subject.SubjectPalette

private const val AO3_COMMENT_CHARACTER_LIMIT = 10_000

/** AO3 uses Ruby String#length: Unicode code points, not UTF-16 units or graphemes. */
internal fun remainingCommentCharacters(text: String): Int =
    AO3_COMMENT_CHARACTER_LIMIT - text.codePointCount(0, text.length)

/**
 * Reply / top-level comment sheet — matching iOS `CommentComposerSheet` (CommentsView.swift:1157).
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun CommentComposerSheet(
    replyTarget: AO3Comment?,
    editTarget: AO3Comment?,
    draft: String,
    onDraftChange: (String) -> Unit,
    submitting: Boolean,
    currentUsername: String?,
    isScopeByChapter: Boolean,
    palette: SubjectPalette,
    onDismiss: () -> Unit,
    onSubmit: () -> Unit,
    onOpenAuthor: (String) -> Unit,
    verifying: Boolean = false
) {
    val tokens = LocalKudosTokens.current
    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = tokens.background
    ) {
        CommentComposerContent(replyTarget, editTarget, draft, onDraftChange, submitting,
            currentUsername, isScopeByChapter, palette, onDismiss, onSubmit, onOpenAuthor, verifying)
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun CommentComposerContent(
    replyTarget: AO3Comment?,
    editTarget: AO3Comment?,
    draft: String,
    onDraftChange: (String) -> Unit,
    submitting: Boolean,
    currentUsername: String?,
    isScopeByChapter: Boolean,
    palette: SubjectPalette,
    onDismiss: () -> Unit,
    onSubmit: () -> Unit,
    onOpenAuthor: (String) -> Unit,
    verifying: Boolean = false
) {
    val textFocus = remember { FocusRequester() }
    val tokens = LocalKudosTokens.current

    var textFieldValue by remember {
        mutableStateOf(TextFieldValue(draft, TextRange(draft.length)))
    }
    var showFormattingTray by remember { mutableStateOf(false) }
    DebugShotEffect("comment-composer") { showFormattingTray = true }

    // The draft comes back through the model's flow a frame after the field sent it. Each late echo
    // was taken for a change from outside and put over what had been typed since: typed fast,
    // "for the chapter" became "fohe chapterr", and a comment is sent to AO3 as it stands.
    val echoes = remember { DraftEchoes() }
    val send: (TextFieldValue) -> Unit = {
        if (it.text != textFieldValue.text) echoes.sending(it.text)
        textFieldValue = it
        onDraftChange(it.text)
    }
    LaunchedEffect(draft) {
        if (!echoes.isEcho(draft) && draft != textFieldValue.text) {
            textFieldValue = TextFieldValue(draft, TextRange(draft.length))
        }
    }

    val isReply = replyTarget != null
    val isEdit = editTarget != null

    val remainingCharacters = remainingCommentCharacters(textFieldValue.text)
    val canPost = !submitting &&
        textFieldValue.text.trim().isNotEmpty() &&
        remainingCharacters >= 0 &&
        currentUsername != null

    val title = when {
        isEdit -> "Edit comment"
        isReply -> "Reply to ${replyTarget.author.name}"
        else -> "New comment"
    }

    val confirmationAction = if (isEdit) "Save" else "Post"

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .imePadding()
            .fillMaxHeight(0.85f)
            .subjectWash(palette, 320.dp)
    ) {
        // Header bar: Cancel, Title, Post/Save
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp, vertical = 4.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween
        ) {
            TextButton(
                onClick = onDismiss,
                enabled = !submitting
            ) {
                Text(
                    text = "Cancel",
                    fontSize = 16.sp,
                    maxLines = 1,
                    softWrap = false,
                    color = if (submitting) tokens.secondaryInk else palette.controlInk
                )
            }

            // The title is what gives way. Unweighted, it kept its full width at large text and
            // the action beside it was broken across two lines ("Pos" / "t").
            Text(
                text = title,
                fontSize = 16.sp,
                fontWeight = FontWeight.SemiBold,
                color = tokens.primaryInk,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                textAlign = TextAlign.Center,
                // Whole at the largest text, as iOS's fixed-size sheet title: it sets smaller first.
                autoSize = TextAutoSize.StepBased(
                    minFontSize = (10f / LocalDensity.current.fontScale.coerceAtLeast(1f)).sp, maxFontSize = 16.sp),
                modifier = Modifier.weight(1f)
            )

            TextButton(
                onClick = onSubmit,
                enabled = canPost
            ) {
                if (submitting) {
                    CircularProgressIndicator(
                        modifier = Modifier.size(18.dp),
                        strokeWidth = 2.dp,
                        color = palette.controlInk
                    )
                } else {
                    Text(
                        text = confirmationAction,
                        fontSize = 16.sp,
                        fontWeight = FontWeight.Bold,
                        maxLines = 1,
                        softWrap = false,
                        color = if (canPost) palette.controlInk else tokens.secondaryInk
                    )
                }
            }
        }

        // Keep Cancel, Post and formatting in view. Scroll the quote and editor above the IME.
        BoxWithConstraints(Modifier.weight(1f).fillMaxWidth()) {
            val editorHeight = (maxHeight - 132.dp).coerceIn(108.dp, 256.dp)
            Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState())) {
                if (replyTarget != null) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 16.dp, vertical = 6.dp)
                            .height(androidx.compose.foundation.layout.IntrinsicSize.Min)
                            .background(tokens.glassFill(0.06), RoundedCornerShape(11.dp))
                    ) {
                        Box(
                            Modifier
                                .width(2.dp)
                                .fillMaxHeight()
                                .background(palette.accent)
                        )
                        Column(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(horizontal = 12.dp, vertical = 8.dp),
                            verticalArrangement = Arrangement.spacedBy(3.dp)
                        ) {
                            FlowRow(
                                horizontalArrangement = Arrangement.spacedBy(4.dp)
                            ) {
                                Text(
                                    text = replyTarget.author.name,
                                    fontSize = 12.sp,
                                    fontWeight = FontWeight.SemiBold,
                                    color = palette.controlInk,
                                    modifier = Modifier
                                        .clickable { replyTarget.author.username?.let(onOpenAuthor) }
                                        .semantics { contentDescription = "View ${replyTarget.author.name}'s profile" }
                                )
                                if (replyTarget.chapterLabel != null && replyTarget.chapterLabel.isNotBlank()) {
                                    Text(
                                        text = "· ${replyTarget.chapterLabel}",
                                        fontSize = 12.sp,
                                        color = tokens.secondaryInk
                                    )
                                }
                            }
                            Text(
                                text = replyTarget.body,
                                fontSize = 12.5.sp,
                                lineHeight = 17.sp,
                                color = tokens.secondaryInk,
                                maxLines = 3
                            )
                        }
                    }
                }

                // Leave a writing area even when the reply preview and keyboard share a short window.
                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .heightIn(min = editorHeight)
                        .padding(horizontal = 16.dp, vertical = 8.dp)
                ) {
                    if (textFieldValue.text.isEmpty()) {
                        Text(
                            text = if (isReply) "Write your reply…" else "Share your thoughts…",
                            fontSize = 15.sp,
                            lineHeight = 22.sp,
                            color = tokens.secondaryInk
                        )
                    }

                    BasicTextField(
                        value = textFieldValue,
                        onValueChange = send,
                        maxLines = 8,
                        // Not while it sends, as iOS: words typed then were erased when the earlier
                        // text was accepted (A50 F9).
                        readOnly = submitting,
                        textStyle = TextStyle(
                            fontSize = 15.sp,
                            lineHeight = 22.sp,
                            color = tokens.primaryInk
                        ),
                        cursorBrush = SolidColor(palette.controlInk),
                        // The field had no name: a screen reader said only "edit box" (iOS names it).
                        modifier = Modifier.fillMaxWidth()
                            .focusRequester(textFocus)
                            .semantics { contentDescription = if (isEdit) "Edit comment text" else "Comment text" }
                    )
                    // iOS raises the keyboard as the composer opens.
                    LaunchedEffect(Unit) { runCatching { textFocus.requestFocus() } }
                }

                // Posting scope, verification and identity
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 16.dp, vertical = 6.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp)
                ) {
                    if (!isReply && !isEdit && isScopeByChapter) {
                        Text(
                            text = "New comments post to the whole work. AO3 shows them on its latest chapter.",
                            fontSize = 11.sp,
                            color = tokens.secondaryInk
                        )
                    }

                    if (verifying) {
                        Text("We're checking whether this posted before trying again…",
                            fontSize = 11.sp, color = tokens.secondaryInk)
                    }

                    FlowRow(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(12.dp),
                        verticalArrangement = Arrangement.spacedBy(4.dp)
                    ) {
                        Text(
                            text = currentUsername?.let { "as $it" } ?: "Not signed in",
                            fontSize = 11.5.sp,
                            color = tokens.secondaryInk
                        )
                        Text(
                            text = "%,d left".format(remainingCharacters),
                            fontSize = 11.5.sp,
                            color = if (remainingCharacters < 0) MaterialTheme.colorScheme.error else tokens.secondaryInk
                        )
                    }
                }
            }
        }
        CommentFormatBar(
            value = textFieldValue,
            onValueChange = send,
            onOpenTray = { showFormattingTray = true }
        )
    }

    if (showFormattingTray) {
        CommentFormattingTray(
            value = textFieldValue,
            onValueChange = send,
            onDismiss = { showFormattingTray = false }
        )
    }
}

/**
 * Tells a late echo of the field's own text from a draft set elsewhere (a stored draft read after the
 * sheet opened). The flow may skip values, so an echo settles everything sent before it too.
 */
internal class DraftEchoes {
    private val sent = ArrayDeque<String>()
    fun sending(text: String) { sent.addLast(text) }
    fun isEcho(draft: String): Boolean {
        val at = sent.indexOf(draft)
        if (at < 0) { sent.clear(); return false }
        repeat(at + 1) { sent.removeFirst() }
        return true
    }
}
