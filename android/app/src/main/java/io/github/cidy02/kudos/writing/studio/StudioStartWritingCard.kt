package io.github.cidy02.kudos.writing.studio

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.EditNote
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.SubjectMetrics
import io.github.cidy02.kudos.ui.subject.subjectControlShape
import io.github.cidy02.kudos.writing.editor.EditorThisDeviceName

/** iOS `StudioSignedOutStartWritingCard` copy, for the Account sheet and its tests. */
object StudioStartWritingCopy {
    const val CARD_TITLE = "Write without an account"
    val cardBody: String
        get() = "Start a document and keep your drafts on this $EditorThisDeviceName. " +
            "The Writing tab appears with your first document; sign in whenever you want to post."
    val accessibilityHint: String get() = "Creates a local document on this $EditorThisDeviceName and opens the editor"
    const val ACCOUNT_FOOTNOTE = "Start Writing is also in Settings › Writing. Once you have a document " +
        "the tab stays; it goes away again only if you delete every document " +
        "and are not signed in to an account that writes."
    val settingsFooter: String
        get() = "Your writing, drafts and daily word goal stay on this $EditorThisDeviceName. " +
            "Start Writing creates a document and shows the Writing tab without an AO3 account."
    const val ERROR_TITLE = "Couldn't Start Document"
}

/**
 * iOS `StudioSignedOutStartWritingCard` (`Studio-Start-Writing`): the "Write without an account" card on the signed-out
 * Account sheet while the Writing tab is hidden.
 */
@Composable
fun StudioSignedOutStartWritingCard(isCreating: Boolean, onStartWriting: () -> Unit, modifier: Modifier = Modifier) {
    val tokens = LocalKudosTokens.current
    val cardShape = RoundedCornerShape(SubjectMetrics.cornerRadius)
    val tileShape = RoundedCornerShape(14.dp)
    Column(
        modifier.fillMaxWidth().background(tokens.theme.cardSurface, cardShape).border(2.dp, tokens.accentInk, cardShape)
            .padding(18.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Row(horizontalArrangement = Arrangement.spacedBy(14.dp), verticalAlignment = Alignment.CenterVertically) {
            Box(
                Modifier.size(52.dp).background(StudioTonePalette.paperBackground(tokens.theme), tileShape)
                    .border(0.5.dp, StudioTonePalette.paperBorder(tokens.theme), tileShape),
                contentAlignment = Alignment.Center,
            ) {
                Icon(Icons.Outlined.EditNote, contentDescription = null, tint = tokens.accentInk, modifier = Modifier.size(26.dp))
            }
            Text(StudioStartWritingCopy.CARD_TITLE, color = tokens.primaryInk, fontSize = 20.sp, lineHeight = 25.sp,
                fontWeight = FontWeight.Bold, modifier = Modifier.weight(1f).semantics { heading() })
        }
        Text(StudioStartWritingCopy.cardBody, color = tokens.secondaryInk, fontSize = 15.sp, lineHeight = 20.sp)
        val buttonShape = subjectControlShape()
        Row(
            Modifier.fillMaxWidth().heightIn(min = 48.dp).alpha(if (isCreating) 0.65f else 1f).clip(buttonShape)
                .background(StudioTonePalette.softAccentFill(tokens), buttonShape)
                .clickable(enabled = !isCreating, role = Role.Button,
                    onClickLabel = StudioStartWritingCopy.accessibilityHint, onClick = onStartWriting)
                .semantics(mergeDescendants = true) { contentDescription = "Start Writing" }
                .padding(horizontal = 18.dp, vertical = 8.dp),
            horizontalArrangement = Arrangement.spacedBy(7.dp, Alignment.CenterHorizontally),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            if (isCreating) {
                CircularProgressIndicator(Modifier.size(16.dp), color = tokens.scopePalette.controlInk, strokeWidth = 2.dp)
            }
            Text(if (isCreating) "Starting…" else "Start Writing", color = tokens.accentInk, fontSize = 17.sp,
                lineHeight = 22.sp, fontWeight = FontWeight.SemiBold)
        }
    }
}
