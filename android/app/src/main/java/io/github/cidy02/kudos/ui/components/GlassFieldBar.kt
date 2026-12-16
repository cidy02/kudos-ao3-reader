package io.github.cidy02.kudos.ui.components

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.unit.dp
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.SubjectMetrics
import io.github.cidy02.kudos.ui.theme.KudosType

/**
 * Compact glass search field (iOS `GlassFieldBar`): the Search field and the Browse address bar.
 * The leading and trailing slots are the caller's magnifying glass and clear button. Like iOS it
 * neither capitalises nor autocorrects (a search or an address is not prose), sits 120 to 680 wide,
 * and with [focusOnOpen] takes the keyboard when it first appears.
 */
@Composable
fun GlassFieldBar(
    text: String,
    onTextChange: (String) -> Unit,
    placeholder: String,
    modifier: Modifier = Modifier,
    imeAction: ImeAction = ImeAction.Search,
    onSubmit: () -> Unit = {},
    focusOnOpen: Boolean = false,
    leading: @Composable () -> Unit = {},
    trailing: @Composable () -> Unit = {}
) {
    val tokens = LocalKudosTokens.current
    val shape = SubjectMetrics.capsuleShape
    val focus = remember { FocusRequester() }
    if (focusOnOpen) {
        LaunchedEffect(Unit) { runCatching { focus.requestFocus() } }
    }
    BasicTextField(
        value = text,
        onValueChange = onTextChange,
        singleLine = true,
        textStyle = KudosType.body.copy(color = tokens.primaryInk),
        cursorBrush = SolidColor(tokens.accent),
        keyboardOptions = KeyboardOptions(
            capitalization = KeyboardCapitalization.None,
            autoCorrectEnabled = false,
            imeAction = imeAction
        ),
        keyboardActions = KeyboardActions(onAny = { onSubmit() }),
        modifier = modifier.widthIn(min = 120.dp, max = 680.dp).focusRequester(focus),
        decorationBox = { inner ->
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(shape)
                    .background(tokens.glassFill(), shape)
                    .border(0.5.dp, tokens.glassStroke(), shape)
                    .padding(horizontal = 12.dp, vertical = 6.dp),
                horizontalArrangement = androidx.compose.foundation.layout.Arrangement.spacedBy(6.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                leading()
                Box(Modifier.weight(1f)) {
                    if (text.isEmpty()) {
                        Text(placeholder, color = tokens.secondaryInk, style = KudosType.body)
                    }
                    inner()
                }
                trailing()
            }
        }
    )
}
