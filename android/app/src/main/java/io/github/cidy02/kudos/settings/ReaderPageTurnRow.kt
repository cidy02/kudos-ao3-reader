package io.github.cidy02.kudos.settings

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Check
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.disabled
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.unit.sp
import io.github.cidy02.kudos.core.model.ReaderPageTurnStyle
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.SubjectFormRow

/** iOS `ReaderLayoutSection`'s footnote line for the Page Turn picker. */
internal const val PAGE_TURN_FOOTNOTE = "Page Turn applies in Paged mode."

/**
 * iOS `ReaderLayoutSection`'s Page Turn picker (Settings › Reader and the reader's Themes &
 * Settings): a menu of None, Slide and Fast Fade, disabled outside Paged layout with the stored
 * choice left as it is. Curl is not offered (no renderer here); a Curl chosen on iOS is shown.
 */
@Composable
internal fun ReaderPageTurnRow(
    selected: ReaderPageTurnStyle,
    paged: Boolean,
    onSelect: (ReaderPageTurnStyle) -> Unit,
    leadingIcon: ImageVector? = null
) {
    var expanded by remember { mutableStateOf(false) }
    val tokens = LocalKudosTokens.current
    Box(Modifier.fillMaxWidth()) {
        SubjectFormRow(
            "Page Turn",
            value = selected.title,
            showsChoice = true,
            leadingIcon = leadingIcon,
            onClick = if (paged) ({ expanded = true }) else null,
            // iOS `.disabled(readingMode != .paged)` with the hint "Applies in Paged layout".
            modifier = if (paged) Modifier else Modifier.semantics {
                disabled()
                stateDescription = "Applies in Paged layout"
            }
        )
        DropdownMenu(
            expanded = expanded && paged,
            onDismissRequest = { expanded = false },
            containerColor = tokens.theme.cardSurface
        ) {
            ReaderPageTurnStyle.pickerCases.forEach { style ->
                DropdownMenuItem(
                    text = { Text(style.title, color = tokens.primaryInk, fontSize = 16.sp, lineHeight = 22.sp) },
                    trailingIcon = if (style == selected) {
                        { Icon(Icons.Filled.Check, contentDescription = "Selected", tint = tokens.accentInk) }
                    } else null,
                    onClick = {
                        expanded = false
                        onSelect(style)
                    }
                )
            }
        }
    }
}

/** iOS "Card at chapter ends" hint (`ReaderLayoutSection`). */
internal const val CHAPTER_CARDS_HINT = "When off, swipe straight to the next chapter. The end tab still opens the card."

/**
 * READ-18: iOS `ReaderLayoutSection`'s "Card at chapter ends" toggle (Settings › Reader and the
 * reader's Themes & Settings). On by default; off, a swipe goes straight to the next chapter and
 * the end tab still opens the card. TalkBack hears iOS's hint as the toggle's state description.
 */
@Composable
internal fun ReaderChapterCardsRow(
    checked: Boolean,
    onCheckedChange: (Boolean) -> Unit,
    leadingIcon: ImageVector? = null
) {
    io.github.cidy02.kudos.ui.subject.SubjectFormRow(
        "Card at chapter ends",
        leadingIcon = leadingIcon,
        trailing = {
            io.github.cidy02.kudos.ui.subject.SubjectToggle(
                checked = checked,
                onCheckedChange = onCheckedChange,
                contentDescription = "Card at chapter ends"
            )
        },
        modifier = Modifier.semantics { stateDescription = CHAPTER_CARDS_HINT }
    )
}
