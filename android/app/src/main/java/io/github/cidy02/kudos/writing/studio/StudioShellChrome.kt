package io.github.cidy02.kudos.writing.studio

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.Chat
import androidx.compose.material.icons.outlined.BarChart
import androidx.compose.material.icons.outlined.Check
import androidx.compose.material.icons.outlined.Description
import androidx.compose.material.icons.outlined.GridView
import androidx.compose.material.icons.outlined.Lock
import androidx.compose.material.icons.outlined.Person
import androidx.compose.material.icons.outlined.UnfoldMore
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import io.github.cidy02.kudos.ui.components.KudosButton
import io.github.cidy02.kudos.ui.components.KudosButtonSize
import io.github.cidy02.kudos.ui.components.KudosButtonVariant
import io.github.cidy02.kudos.ui.subject.KudosTokens
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.ReaderTheme
import io.github.cidy02.kudos.ui.subject.SubjectMetrics
import io.github.cidy02.kudos.ui.subject.SubjectSegmentedControl
import io.github.cidy02.kudos.ui.subject.isAccessibilityFontScale
import io.github.cidy02.kudos.ui.subject.subjectPanel
import io.github.cidy02.kudos.writing.editor.EditorThisDeviceName
import io.github.cidy02.kudos.writing.editor.grouped

/** iOS `StudioTonePalette`: the Writing Studio cards' paper and soft accent tones, per theme. */
object StudioTonePalette {
    fun paperBackground(theme: ReaderTheme): Color = when (theme) {
        ReaderTheme.Light -> Color(0.984f, 0.980f, 0.965f)
        else -> theme.cardSurface
    }

    fun paperBorder(theme: ReaderTheme): Color = when (theme) {
        ReaderTheme.Light -> Color(0.898f, 0.875f, 0.824f)
        // iOS Sepia's `cardBorder`; Android's nearest is the theme's hairline.
        ReaderTheme.Sepia -> theme.glassStroke(0.18)
        else -> theme.glassStroke(0.18)
    }

    /** Secondary Studio pills (`Reply`, `Sign In to AO3`, `Start Writing`). */
    fun softAccentFill(tokens: KudosTokens): Color =
        tokens.accent.copy(alpha = if (tokens.theme.isDarkFamily) 0.22f else 0.12f)
}

/** iOS `StudioSectionBar` spoken label. */
internal fun studioSectionSpokenLabel(section: StudioSection, isSignedIn: Boolean, unreadCommentCount: Int): String = when {
    !isSignedIn && section.requiresAccount -> "${section.title}, needs an AO3 account"
    isSignedIn && section == StudioSection.Comments && unreadCommentCount > 0 ->
        "${section.title}, ${unreadCommentCount.grouped()} unread"
    else -> section.title
}

/**
 * iOS `StudioSectionBar`: Overview · Documents · Comments · Stats. The native segmented control at ordinary sizes (its
 * titles stay plain), and a 2×2 grid at accessibility sizes that can show the unread dot and the lock.
 */
@Composable
fun StudioSectionBar(
    selection: StudioSection,
    onSelect: (StudioSection) -> Unit,
    isSignedIn: Boolean,
    unreadCommentCount: Int,
    modifier: Modifier = Modifier,
) {
    val tokens = LocalKudosTokens.current
    if (!isAccessibilityFontScale()) {
        SubjectSegmentedControl(
            options = StudioSection.entries.toList(),
            selected = selection,
            onSelect = onSelect,
            title = { it.title },
            modifier = modifier,
            contentDescription = "Writing sections",
        )
        return
    }
    val shape = RoundedCornerShape(12.dp)
    Column(
        modifier
            .fillMaxWidth()
            .semantics { contentDescription = "Writing sections" }
            .background(tokens.theme.cardSurface, shape)
            .border(0.5.dp, tokens.glassStroke(0.14), shape)
            .padding(3.dp),
        verticalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        StudioSection.entries.chunked(2).forEach { row ->
            Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                row.forEach { section ->
                    SectionGridButton(section, section == selection, isSignedIn, unreadCommentCount,
                        Modifier.weight(1f)) { onSelect(section) }
                }
            }
        }
    }
}

@Composable
private fun SectionGridButton(
    section: StudioSection,
    isSelected: Boolean,
    isSignedIn: Boolean,
    unreadCommentCount: Int,
    modifier: Modifier,
    onClick: () -> Unit,
) {
    val tokens = LocalKudosTokens.current
    val isLocked = !isSignedIn && section.requiresAccount
    val showsUnreadDot = isSignedIn && section == StudioSection.Comments && unreadCommentCount > 0
    val selectedFill = tokens.accessibleSegmentFill
    val selectedInk = selectedFill?.let { if (it.luminance() > 0.5f) Color.Black else Color.White }
    val ink = when {
        isSelected -> selectedInk ?: tokens.primaryInk
        isLocked -> tokens.secondaryInk
        else -> tokens.primaryInk.copy(alpha = 0.78f)
    }
    val shape = RoundedCornerShape(9.dp)
    Row(
        modifier
            .heightIn(min = 36.dp)
            .then(if (isSelected) Modifier.background(selectedFill ?: Color.White, shape) else Modifier)
            .clickable(role = Role.Tab, onClick = onClick)
            .semantics(mergeDescendants = true) {
                contentDescription = studioSectionSpokenLabel(section, isSignedIn, unreadCommentCount)
                selected = isSelected
            }
            .padding(horizontal = 6.dp, vertical = 6.dp),
        horizontalArrangement = Arrangement.spacedBy(4.dp, Alignment.CenterHorizontally),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(section.title, color = ink, fontSize = 13.sp, lineHeight = 18.sp, fontWeight = FontWeight.SemiBold,
            maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.clearAndSetSemantics {})
        if (showsUnreadDot) {
            Box(Modifier.size(7.dp).background(if (isSelected) selectedInk ?: tokens.accent else tokens.accent, CircleShape))
        } else if (isLocked) {
            Icon(Icons.Outlined.Lock, contentDescription = null, tint = ink, modifier = Modifier.size(12.dp))
        }
    }
}

private fun Color.luminance(): Float = 0.2126f * red + 0.7152f * green + 0.0722f * blue

/** iOS `StudioSection.signedOutSymbol`. */
internal fun StudioSection.signedOutIcon(): ImageVector = when (this) {
    StudioSection.Overview -> Icons.Outlined.GridView
    StudioSection.Documents -> Icons.Outlined.Description
    StudioSection.Comments -> Icons.AutoMirrored.Outlined.Chat
    StudioSection.Stats -> Icons.Outlined.BarChart
}

/** iOS `StudioSignedOutSectionPanel`: the account-required panel for Comments and Stats when signed out. */
@Composable
fun StudioSignedOutSectionPanel(
    section: StudioSection,
    onSignIn: () -> Unit,
    onBackToOverview: () -> Unit,
) {
    val tokens = LocalKudosTokens.current
    Column(
        Modifier.fillMaxWidth().verticalScroll(rememberScrollState())
            .padding(start = SubjectMetrics.accountGutter, end = SubjectMetrics.accountGutter, top = 24.dp, bottom = 32.dp)
    ) {
        Column(
            Modifier.fillMaxWidth().subjectPanel().padding(20.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Box(Modifier.size(60.dp).background(tokens.glassFill(0.12), CircleShape), contentAlignment = Alignment.Center) {
                Icon(section.signedOutIcon(), contentDescription = null, tint = tokens.accentInk, modifier = Modifier.size(28.dp))
            }
            Text(section.signedOutHeadline, color = tokens.primaryInk, fontSize = 20.sp, lineHeight = 25.sp,
                fontWeight = FontWeight.Bold, textAlign = TextAlign.Center, modifier = Modifier.semantics { heading() })
            Text(section.signedOutDescription, color = tokens.secondaryInk, fontSize = 15.sp, lineHeight = 20.sp,
                textAlign = TextAlign.Center)
            Text("Your documents, editor, word counts and daily goal keep working on this $EditorThisDeviceName.",
                color = tokens.secondaryInk, fontSize = 13.sp, lineHeight = 18.sp, textAlign = TextAlign.Center)
            Spacer(Modifier.size(4.dp))
            KudosButton(onClick = onSignIn, modifier = Modifier.fillMaxWidth(), size = KudosButtonSize.Confirm) {
                Text("Log In to AO3")
            }
            KudosButton(onClick = onBackToOverview, modifier = Modifier.fillMaxWidth(),
                variant = KudosButtonVariant.Secondary) {
                Text("Back to Overview")
            }
        }
    }
}

/** iOS `StudioPseudMenu`: "Posting as <pseud>" with a menu of the account's pseuds. */
@Composable
fun StudioPseudMenu(
    username: String,
    postingPseudName: String?,
    pseuds: List<String>,
    onSelect: (String?) -> Unit,
) {
    val tokens = LocalKudosTokens.current
    var open by remember { mutableStateOf(false) }
    val active = postingPseudName ?: username
    // iOS appends the chosen pseud when the profile has not listed it yet.
    val available = pseuds.toMutableList().apply {
        if (postingPseudName != null && none { it.equals(postingPseudName, ignoreCase = true) }) add(postingPseudName)
    }
    Box {
        Row(
            Modifier
                .clickable(role = Role.Button) { open = true }
                .semantics(mergeDescendants = true) { contentDescription = "Posting as $active. Change pseud" }
                .padding(vertical = 4.dp),
            horizontalArrangement = Arrangement.spacedBy(4.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text("Posting as", color = tokens.secondaryInk, fontSize = 15.sp, lineHeight = 20.sp)
            Text(active, color = tokens.primaryInk.copy(alpha = 0.85f), fontSize = 15.sp, lineHeight = 20.sp,
                fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Icon(Icons.Outlined.UnfoldMore, contentDescription = null, tint = tokens.secondaryInk,
                modifier = Modifier.size(14.dp))
        }
        DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
            DropdownMenuItem(
                text = { Text(username) },
                leadingIcon = { Icon(if (postingPseudName == null) Icons.Outlined.Check else Icons.Outlined.Person, null) },
                onClick = { open = false; onSelect(null) },
            )
            available.forEach { name ->
                DropdownMenuItem(
                    text = { Text(name) },
                    leadingIcon = { Icon(if (postingPseudName == name) Icons.Outlined.Check else Icons.Outlined.Person, null) },
                    onClick = { open = false; onSelect(name) },
                )
            }
        }
    }
}

/** iOS's signed-out line under the Writing title. */
@Composable
fun StudioOfflineLine() {
    val tokens = LocalKudosTokens.current
    Text(
        "Not signed in · your writing stays on this $EditorThisDeviceName",
        color = tokens.secondaryInk, fontSize = 15.sp, lineHeight = 20.sp,
        modifier = Modifier.semantics { contentDescription = "Not signed in. Your writing stays on this $EditorThisDeviceName" },
    )
}

