package io.github.cidy02.kudos.writing.studio.files

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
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
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.SubjectFieldLabel
import io.github.cidy02.kudos.ui.subject.SubjectToggle
import io.github.cidy02.kudos.ui.subject.subjectControlShape
import io.github.cidy02.kudos.ui.subject.subjectPanel
import io.github.cidy02.kudos.writing.store.WritingStoryNote
import io.github.cidy02.kudos.writing.store.WritingStoryNoteKind
import io.github.cidy02.kudos.writing.store.WritingText
import io.github.cidy02.kudos.writing.studio.documents.StudioDeviceName

/** The state of iOS `StudioStoryNoteEditorSheet`: the kind, name, details and pin, trimmed on Save. */
class StudioStoryNoteDraft(mode: StudioStoryNoteSheetMode) {
    val existing: WritingStoryNote? = (mode as? StudioStoryNoteSheetMode.Edit)?.note
    var kind by mutableStateOf(existing?.kind ?: WritingStoryNoteKind.CHARACTER)
    var name by mutableStateOf(existing?.name.orEmpty())
    var detail by mutableStateOf(existing?.detail.orEmpty())
    var pinned by mutableStateOf(existing?.pinned ?: false)

    val title: String get() = if (existing == null) "New Story Note" else "Edit Story Note"

    /** iOS disables Save while the trimmed name is empty. */
    val canSave: Boolean get() = WritingText.trimWhitespaceAndNewlines(name).isNotEmpty()

    val trimmedName: String get() = WritingText.trimWhitespaceAndNewlines(name)
    val trimmedDetail: String get() = WritingText.trimWhitespaceAndNewlines(detail)

    companion object {
        /** iOS `allKinds`, in its order. */
        val KINDS = listOf(
            WritingStoryNoteKind.CHARACTER,
            WritingStoryNoteKind.PLACE,
            WritingStoryNoteKind.CANON,
            WritingStoryNoteKind.TIMELINE,
            WritingStoryNoteKind.OTHER,
        )
        val FOOTER = "Story notes stay on this ${StudioDeviceName.SENTENCE} and never go to AO3."
    }
}

/** iOS `StudioStoryNoteEditorSheet`: Cancel / title / Save over the Story Note form and its footer. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun StudioStoryNoteEditorDialog(
    mode: StudioStoryNoteSheetMode,
    onDismiss: () -> Unit,
    onSave: (WritingStoryNoteKind, String, String, Boolean, WritingStoryNote?) -> Unit,
) {
    val tokens = LocalKudosTokens.current
    val draft = remember(mode) { StudioStoryNoteDraft(mode) }
    ModalBottomSheet(onDismissRequest = onDismiss, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = tokens.formSheetGround, contentColor = tokens.primaryInk) {
        Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).navigationBarsPadding()) {
            Row(Modifier.fillMaxWidth().padding(horizontal = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                TextButton(onClick = onDismiss) { Text("Cancel", color = tokens.scopePalette.controlInk) }
                Text(draft.title, color = tokens.primaryInk, fontSize = 17.sp, lineHeight = 22.sp,
                    fontWeight = FontWeight.SemiBold, textAlign = TextAlign.Center,
                    modifier = Modifier.weight(1f).semantics { heading() })
                TextButton(enabled = draft.canSave, onClick = {
                    onSave(draft.kind, draft.trimmedName, draft.trimmedDetail, draft.pinned, draft.existing)
                }) {
                    Text("Save", color = if (draft.canSave) tokens.scopePalette.controlInk else tokens.tertiaryInk,
                        fontWeight = FontWeight.SemiBold)
                }
            }
            Column(Modifier.fillMaxWidth().padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                SubjectFieldLabel("Story Note")
                Row(Modifier.fillMaxWidth().semantics { contentDescription = "Kind" },
                    horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    StudioStoryNoteDraft.KINDS.forEach { kind ->
                        val isSelected = draft.kind == kind
                        val shape = subjectControlShape()
                        Text(
                            StudioWorkFilesLogic.storyNoteKindTitle(kind),
                            color = if (isSelected) tokens.scopePalette.controlInk else tokens.primaryInk,
                            fontSize = 13.sp,
                            lineHeight = 18.sp,
                            fontWeight = if (isSelected) FontWeight.SemiBold else FontWeight.Normal,
                            maxLines = 1,
                            modifier = Modifier
                                .then(if (isSelected) Modifier.background(tokens.glassFill(0.16), shape) else Modifier)
                                .clickable(role = Role.RadioButton) { draft.kind = kind }
                                .semantics { selected = isSelected }
                                .heightIn(min = 36.dp)
                                .padding(horizontal = 8.dp, vertical = 8.dp),
                        )
                    }
                }
                OutlinedTextField(
                    value = draft.name,
                    onValueChange = { draft.name = it },
                    singleLine = true,
                    placeholder = { Text("Name") },
                    modifier = Modifier.fillMaxWidth().semantics { contentDescription = "Story note name" },
                )
                OutlinedTextField(
                    value = draft.detail,
                    onValueChange = { draft.detail = it },
                    minLines = 3,
                    maxLines = 8,
                    placeholder = { Text("Details") },
                    modifier = Modifier.fillMaxWidth().semantics { contentDescription = "Story note details" },
                )
                Row(Modifier.fillMaxWidth().subjectPanel().padding(horizontal = 14.dp, vertical = 10.dp),
                    verticalAlignment = Alignment.CenterVertically) {
                    Text("Pinned", color = tokens.primaryInk, fontSize = 17.sp, lineHeight = 22.sp,
                        modifier = Modifier.weight(1f))
                    SubjectToggle(checked = draft.pinned, onCheckedChange = { draft.pinned = it }, contentDescription = "Pinned")
                }
                Text(StudioStoryNoteDraft.FOOTER, color = tokens.secondaryInk, fontSize = 13.sp, lineHeight = 18.sp)
            }
        }
    }
}
