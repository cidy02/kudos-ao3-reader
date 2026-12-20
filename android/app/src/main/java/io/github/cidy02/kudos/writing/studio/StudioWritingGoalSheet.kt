package io.github.cidy02.kudos.writing.studio

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.SubjectToggle
import io.github.cidy02.kudos.ui.subject.isAccessibilityFontScale
import io.github.cidy02.kudos.ui.subject.subjectPanel
import io.github.cidy02.kudos.writing.editor.EditorThisDeviceName
import io.github.cidy02.kudos.writing.editor.grouped

/**
 * iOS `StudioWritingGoalSheet`: turn the daily goal on or off and pick a target. Opened from Settings › Writing, the
 * Today card and the Writing More menu.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun StudioWritingGoalSheet(storedGoal: Int, onSave: (Int) -> Unit, onDismiss: () -> Unit) {
    val tokens = LocalKudosTokens.current
    val draft = remember { StudioWritingGoalDraft(storedGoal) }
    fun change(block: StudioWritingGoalDraft.() -> Unit) = draft.block()

    ModalBottomSheet(onDismissRequest = onDismiss, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = tokens.formSheetGround, contentColor = tokens.primaryInk) {
        Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).navigationBarsPadding()) {
            Row(Modifier.fillMaxWidth().padding(horizontal = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                TextButton(onClick = onDismiss) { Text("Cancel", color = tokens.scopePalette.controlInk) }
                Text("Writing Goal", color = tokens.primaryInk, fontSize = 17.sp, lineHeight = 22.sp,
                    fontWeight = FontWeight.SemiBold, textAlign = TextAlign.Center,
                    modifier = Modifier.weight(1f).semantics { heading() })
                TextButton(enabled = draft.canSave, onClick = { onSave(draft.valueToStore()); onDismiss() }) {
                    Text("Save", color = if (draft.canSave) tokens.scopePalette.controlInk else tokens.tertiaryInk,
                        fontWeight = FontWeight.SemiBold)
                }
            }
            Column(Modifier.fillMaxWidth().padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Row(Modifier.fillMaxWidth().subjectPanel().padding(horizontal = 14.dp, vertical = 10.dp),
                    verticalAlignment = Alignment.CenterVertically) {
                    Text("Daily writing goal", color = tokens.primaryInk, fontSize = 17.sp, lineHeight = 22.sp,
                        modifier = Modifier.weight(1f))
                    SubjectToggle(checked = draft.isEnabled, onCheckedChange = { change { setGoalEnabled(it) } },
                        contentDescription = "Daily writing goal")
                }
                Text("Counts words you write in the Kudos editor on this $EditorThisDeviceName. " +
                    "Turn off to track your word count without a daily target.",
                    color = tokens.secondaryInk, fontSize = 13.sp, lineHeight = 18.sp, modifier = Modifier.padding(horizontal = 14.dp))
                if (draft.isEnabled) {
                    Spacer(Modifier.heightIn(min = 12.dp))
                    Text("Daily target", color = tokens.secondaryInk, fontSize = 13.sp, lineHeight = 18.sp,
                        modifier = Modifier.padding(horizontal = 14.dp))
                    Column(Modifier.fillMaxWidth().subjectPanel().padding(14.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                        val columns = if (isAccessibilityFontScale()) 2 else 3
                        StudioWritingGoal.PRESETS.chunked(columns).forEach { row ->
                            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                row.forEach { preset ->
                                    PresetButton(preset, draft.resolvedDraftGoal == preset, Modifier.weight(1f)) {
                                        change { selectPreset(preset) }
                                    }
                                }
                                repeat(columns - row.size) { Spacer(Modifier.weight(1f)) }
                            }
                        }
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                            Text("Custom words", color = tokens.primaryInk, fontSize = 17.sp, lineHeight = 22.sp,
                                modifier = Modifier.weight(1f))
                            OutlinedTextField(
                                value = draft.customText,
                                onValueChange = { change { updateCustomText(it) } },
                                placeholder = { Text("1000") },
                                singleLine = true,
                                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number),
                                textStyle = androidx.compose.ui.text.TextStyle(textAlign = TextAlign.End, fontSize = 17.sp),
                                modifier = Modifier.widthIn(max = 130.dp).semantics { contentDescription = "Custom daily word goal" },
                            )
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun PresetButton(preset: Int, selected: Boolean, modifier: Modifier, onClick: () -> Unit) {
    val tokens = LocalKudosTokens.current
    val shape = RoundedCornerShape(10.dp)
    val fill = tokens.scopePalette.solidButtonFill
    Text(
        preset.grouped(),
        color = if (selected) tokens.scopePalette.solidButtonLabel else tokens.primaryInk,
        fontSize = 15.sp, lineHeight = 20.sp, fontWeight = FontWeight.SemiBold, textAlign = TextAlign.Center,
        modifier = modifier.heightIn(min = 40.dp)
            .background(if (selected) fill else tokens.glassFill(0.10), shape)
            .border(0.5.dp, if (selected) Color.Transparent else tokens.glassStroke(0.14), shape)
            .clickable(role = Role.Button, onClick = onClick)
            .semantics {
                contentDescription = "${preset.grouped()} words per day"
                this.selected = selected
            }
            .padding(vertical = 10.dp),
    )
}
