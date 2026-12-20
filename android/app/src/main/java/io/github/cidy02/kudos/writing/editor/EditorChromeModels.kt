package io.github.cidy02.kudos.writing.editor

import io.github.cidy02.kudos.network.ao3.writing.DraftExpiry
import io.github.cidy02.kudos.writing.store.WritingAnnotation
import io.github.cidy02.kudos.writing.store.WritingAnnotationKind
import io.github.cidy02.kudos.writing.store.WritingText
import java.text.NumberFormat

// Pure presentation models for the whole-chapter editor's chrome (iOS `Editor/EditorStatusLine.swift`,
// `EditorMoreMenu.swift`, `ChapterSwitcherMenu.swift`, `ChapterNotesBlocks.swift`, `ChapterEditorNotesSheet.swift`
// and `ChapterEditorScreenModel.swift`). The composables draw from these so tests check the same copy.

/** iOS `Int.formatted()`: the locale's grouping. */
internal fun Int.grouped(): String = NumberFormat.getIntegerInstance().format(this)

/**
 * The device in copy, as iOS's `ThisDevice.name` ("this iPhone"). Android names no model: "device" is the word the
 * Settings privacy lines already use (`SettingsThisDeviceName`).
 */
const val EditorThisDeviceName = "device"

// region Status line

/** iOS `EditorSyncState`: the save indicator in `EditorStatusLine`. */
sealed interface EditorSyncState {
    val label: String

    data object Saved : EditorSyncState { override val label = "Saved" }
    data object Saving : EditorSyncState { override val label = "Saving…" }
    data class Synced(val device: String) : EditorSyncState { override val label get() = "Synced with your $device" }
    data object Unsaved : EditorSyncState { override val label = "Unsaved" }
    data object LocalOnly : EditorSyncState { override val label = "Saved on this device" }
}

/** iOS `EditorStatusSummary`, the status line's text and progress. */
class EditorStatusSummary(
    wordsToday: Int,
    dailyGoal: Int? = null,
    noteCount: Int = 0,
    tkCount: Int = 0,
    val syncState: EditorSyncState = EditorSyncState.Saved,
    val ao3DraftDaysLeft: Int? = null,
    chapterWordCount: Int? = null,
) {
    val wordsToday: Int = maxOf(0, wordsToday)
    val dailyGoal: Int? = dailyGoal?.takeIf { it > 0 }
    val noteCount: Int = maxOf(0, noteCount)
    val tkCount: Int = maxOf(0, tkCount)
    val chapterWordCount: Int? = chapterWordCount?.let { maxOf(0, it) }

    val goalProgress: Double get() {
        val goal = dailyGoal ?: return 0.0
        return (wordsToday.toDouble() / goal.toDouble()).coerceIn(0.0, 1.0)
    }

    val todayWordsText: String get() = "${wordsToday.grouped()} today"

    val goalRemainderText: String? get() {
        val goal = dailyGoal ?: return null
        val remaining = goal - wordsToday
        return if (remaining > 0) "${remaining.grouped()} to your goal" else "Goal reached"
    }

    /** Beside the goal ring, e.g. `"640 today · 360 to your goal"`. */
    val goalLineText: String get() = goalRemainderText?.let { "$todayWordsText · $it" } ?: todayWordsText

    val goalAccessibilityLabel: String get() {
        val words = "${wordsToday.grouped()} ${if (wordsToday == 1) "word" else "words"} today"
        val goal = dailyGoal ?: return words
        val remaining = goal - wordsToday
        return if (remaining > 0) "$words, ${remaining.grouped()} to your goal" else "$words, goal reached"
    }

    /** e.g. `"1 note · 1 TK · Saved"`. */
    val trailingStatusText: String get() = buildList {
        if (noteCount > 0) add("${noteCount.grouped()} ${if (noteCount == 1) "note" else "notes"}")
        if (tkCount > 0) add("${tkCount.grouped()} TK")
        add(syncState.label)
    }.joinToString(" · ")

    /** Spoken, with TK expanded. */
    val trailingAccessibilityLabel: String get() = buildList {
        if (noteCount > 0) add("${noteCount.grouped()} ${if (noteCount == 1) "note" else "notes"}")
        if (tkCount > 0) add("${tkCount.grouped()} ${if (tkCount == 1) "TK marker" else "TK markers"}")
        add(syncState.label)
    }.joinToString(", ")

    val ao3DraftChipText: String? get() = ao3DraftDaysLeft?.let { "AO3 draft · ${DraftExpiry.chipText(it)}" }
    val ao3DraftChipAccessibilityLabel: String? get() = ao3DraftDaysLeft?.let { "AO3 draft, ${DraftExpiry.chipText(it)}" }

    val chapterWordCountText: String? get() = chapterWordCount?.let { "${it.grouped()} ${if (it == 1) "word" else "words"}" }

    /** The strip under the header shows only when it has something (iOS `EditorTopMetaStrip` condition). */
    val showsTopMeta: Boolean get() = ao3DraftChipText != null || chapterWordCountText != null
}

/** iOS `StudioWritingGoal`: the goal an unset store reads as. Setting it is Studio's (WRITE-7). */
object EditorWritingGoal {
    const val STORAGE_KEY = "writingStudioDailyWordGoal"
    const val DEFAULT_GOAL = 1_000
    fun resolvedGoal(fromStored: Int): Int? = fromStored.takeIf { it > 0 }
}

/** iOS `ChapterEditorAnnotationCounts`: open notes, open TK markers and resolved ones. */
data class ChapterEditorAnnotationCounts(val openNoteCount: Int, val openTKCount: Int, val resolvedCount: Int) {
    val openTotal: Int get() = openNoteCount + openTKCount

    companion object {
        fun count(annotations: List<WritingAnnotation>): ChapterEditorAnnotationCounts {
            var notes = 0
            var tks = 0
            var resolved = 0
            for (annotation in annotations) {
                when {
                    annotation.resolvedAt != null -> resolved++
                    annotation.kind == WritingAnnotationKind.TK -> tks++
                    else -> notes++
                }
            }
            return ChapterEditorAnnotationCounts(notes, tks, resolved)
        }
    }
}

// endregion

// region Chapter switcher

/** iOS `EditorChapterStatus`. */
enum class EditorChapterStatus(val title: String) {
    Posted("Posted"), AO3Draft("AO3 draft"), Writing("Writing"), Planned("Planned"),
}

/** iOS `EditorChapterSummary`: one row of the chapter switcher. */
data class EditorChapterSummary(
    val id: String,
    val number: Int,
    val title: String,
    val wordCount: Int,
    val status: EditorChapterStatus,
    /** e.g. `"Oct 6"` or `"2 scenes planned"`. */
    val detailText: String? = null,
) {
    val resolvedTitle: String get() = WritingText.trimWhitespaceAndNewlines(title).ifEmpty { "Untitled" }

    /** e.g. `"4 · Slack Water"`. */
    val menuTitle: String get() = "$number · $resolvedTitle"

    /** e.g. `"Ch. 4 · Slack Water"`. */
    val headerTitle: String get() = "Ch. $number · $resolvedTitle"

    val menuSubtitle: String get() {
        val detail = detailText?.let(WritingText::trimWhitespaceAndNewlines)?.takeIf { it.isNotEmpty() }
        return buildList {
            if (wordCount > 0 || (status != EditorChapterStatus.Planned && detail == null)) {
                add("${wordCount.grouped()} ${if (wordCount == 1) "word" else "words"}")
            }
            if (detail != null) add(detailText!!)
            add(status.title)
        }.joinToString(" · ")
    }

    companion object {
        fun accessibilityTriggerLabel(current: EditorChapterSummary?): String =
            current?.let { "Chapter ${it.number}, ${it.resolvedTitle}. Switch chapter" } ?: "Switch chapter"
    }
}

// endregion

// region ••• menu

/** iOS `EditorExportFormat`. No exporter exists yet, so the editor offers none (as iOS). */
enum class EditorExportFormat(val title: String) {
    Epub("EPUB"), Pdf("PDF"), Word("Word"), Html("HTML"), Markdown("Markdown"), PlainText("Plain Text"),
}

/** iOS `EditorMoreMenuActionID`. */
sealed interface EditorMoreMenuActionID {
    data object PostOrUpdate : EditorMoreMenuActionID
    data object Preview : EditorMoreMenuActionID
    data object Share : EditorMoreMenuActionID
    data object Find : EditorMoreMenuActionID
    data object SaveAsAO3Draft : EditorMoreMenuActionID
    data object CompareWithPosted : EditorMoreMenuActionID
    data object DiscardChanges : EditorMoreMenuActionID
    data object ChapterMetadata : EditorMoreMenuActionID
    data object WorkDetails : EditorMoreMenuActionID
    data object EditTags : EditorMoreMenuActionID
    data class ExportFormat(val format: EditorExportFormat) : EditorMoreMenuActionID
    data object CopyAsAO3HTML : EditorMoreMenuActionID
    data object SendToBeta : EditorMoreMenuActionID
    data object Print : EditorMoreMenuActionID
    data object VersionHistory : EditorMoreMenuActionID
    data object WritingTools : EditorMoreMenuActionID
    data object StartSprint : EditorMoreMenuActionID
    data object EndSprint : EditorMoreMenuActionID
    data object AddNote : EditorMoreMenuActionID
    data object Format : EditorMoreMenuActionID
    data object DeleteChapter : EditorMoreMenuActionID
}

/** iOS `EditorMoreMenuModel`: the structure the ••• menu draws, in iOS's sections and order. */
data class EditorMoreMenuModel(
    val isPosted: Boolean,
    val hasUnpostedChanges: Boolean,
    val topRow: List<Item>,
    val ao3Items: List<Item>,
    val exportFormats: List<EditorExportFormat>,
    val exportItems: List<Item>,
    val documentItems: List<Item>,
    val deleteItem: Item,
    val showsDeleteItem: Boolean,
) {
    data class Item(
        val id: EditorMoreMenuActionID,
        val title: String,
        val subtitle: String? = null,
        val isDestructive: Boolean = false,
        val isEnabled: Boolean = true,
    )

    val allVisibleActionIDs: Set<EditorMoreMenuActionID> get() = buildSet {
        (topRow + ao3Items + exportItems + documentItems).forEach { add(it.id) }
        exportFormats.forEach { add(EditorMoreMenuActionID.ExportFormat(it)) }
        if (showsDeleteItem) add(deleteItem.id)
    }

    val showsUnpostedDot: Boolean get() = showsUnpostedDot(isPosted, hasUnpostedChanges)
    val triggerAccessibilityLabel: String get() = triggerAccessibilityLabel(isPosted, hasUnpostedChanges)

    companion object {
        fun showsUnpostedDot(isPosted: Boolean, hasUnpostedChanges: Boolean): Boolean = isPosted && hasUnpostedChanges

        fun triggerAccessibilityLabel(isPosted: Boolean, hasUnpostedChanges: Boolean): String {
            if (isPosted) {
                val base = "More: Update on AO3, AO3 actions, export"
                return if (hasUnpostedChanges) "$base. Changes not yet on AO3" else base
            }
            return "More: Post, AO3 actions, export"
        }

        fun build(
            isPosted: Boolean,
            hasUnpostedChanges: Boolean,
            savedVersionCount: Int? = null,
            deviceName: String = EditorThisDeviceName,
            visibleActions: Set<EditorMoreMenuActionID>? = null,
            availableExportFormats: List<EditorExportFormat>? = null,
        ): EditorMoreMenuModel {
            val allTopRow = listOf(
                Item(EditorMoreMenuActionID.PostOrUpdate, if (isPosted) "Update on AO3" else "Post"),
                Item(EditorMoreMenuActionID.Preview, "Preview"),
                Item(EditorMoreMenuActionID.Share, "Share"),
                Item(EditorMoreMenuActionID.Find, "Find"),
            )
            val allExportItems = listOf(
                Item(EditorMoreMenuActionID.CopyAsAO3HTML, "Copy as AO3 HTML"),
                Item(EditorMoreMenuActionID.SendToBeta, "Send to a Beta"),
                Item(EditorMoreMenuActionID.Print, "Print"),
            )
            val versionSubtitle = savedVersionCount?.let {
                "${it.grouped()} saved ${if (it == 1) "version" else "versions"} on this $deviceName"
            }
            val allDocumentItems = buildList {
                if (visibleActions?.contains(EditorMoreMenuActionID.AddNote) == true) {
                    add(Item(EditorMoreMenuActionID.AddNote, "Add Note"))
                }
                if (visibleActions?.contains(EditorMoreMenuActionID.Format) == true) {
                    add(Item(EditorMoreMenuActionID.Format, "Format"))
                }
                add(Item(EditorMoreMenuActionID.VersionHistory, "Version History", subtitle = versionSubtitle))
                add(Item(EditorMoreMenuActionID.WritingTools, "Writing Tools"))
                if (visibleActions?.contains(EditorMoreMenuActionID.StartSprint) == true) {
                    add(Item(EditorMoreMenuActionID.StartSprint, "Start Sprint"))
                }
                if (visibleActions?.contains(EditorMoreMenuActionID.EndSprint) == true) {
                    add(Item(EditorMoreMenuActionID.EndSprint, "End Sprint"))
                }
            }
            val filter: (List<Item>) -> List<Item> = { items ->
                if (visibleActions == null) items else items.filter { it.id in visibleActions }
            }
            val exportFormats = availableExportFormats
                ?: visibleActions?.let { visible ->
                    EditorExportFormat.entries.filter { EditorMoreMenuActionID.ExportFormat(it) in visible }
                }
                ?: EditorExportFormat.entries
            return EditorMoreMenuModel(
                isPosted = isPosted,
                hasUnpostedChanges = hasUnpostedChanges,
                topRow = filter(allTopRow),
                ao3Items = filter(ao3Items(isPosted, hasUnpostedChanges)),
                exportFormats = exportFormats,
                exportItems = filter(allExportItems),
                documentItems = filter(allDocumentItems),
                deleteItem = Item(EditorMoreMenuActionID.DeleteChapter, "Delete Chapter", isDestructive = true),
                showsDeleteItem = visibleActions?.contains(EditorMoreMenuActionID.DeleteChapter) ?: true,
            )
        }

        private fun ao3Items(isPosted: Boolean, hasUnpostedChanges: Boolean): List<Item> = buildList {
            if (isPosted) {
                add(Item(EditorMoreMenuActionID.CompareWithPosted, "Compare with Posted", isEnabled = hasUnpostedChanges))
                add(Item(EditorMoreMenuActionID.DiscardChanges, "Discard Changes", isDestructive = true,
                    isEnabled = hasUnpostedChanges))
            } else {
                add(Item(EditorMoreMenuActionID.SaveAsAO3Draft, "Save as AO3 Draft",
                    subtitle = "AO3 keeps drafts for ${DraftExpiry.noticeOffsetDays} days"))
            }
            add(Item(EditorMoreMenuActionID.ChapterMetadata, "Chapter Title, Summary and Notes"))
            add(Item(EditorMoreMenuActionID.WorkDetails, "Work Details"))
            add(Item(EditorMoreMenuActionID.EditTags, "Edit Tags"))
        }
    }
}

/** iOS `EditorMoreMenuActions`: every handler defaults to nothing. */
class EditorMoreMenuActions {
    var onPostOrUpdate: () -> Unit = {}
    var onPreview: () -> Unit = {}
    var onShare: () -> Unit = {}
    var onFind: () -> Unit = {}
    var onSaveAsAO3Draft: () -> Unit = {}
    var onCompareWithPosted: () -> Unit = {}
    var onDiscardChanges: () -> Unit = {}
    var onChapterMetadata: () -> Unit = {}
    var onWorkDetails: () -> Unit = {}
    var onEditTags: () -> Unit = {}
    var onExport: (EditorExportFormat) -> Unit = {}
    var onCopyAsAO3HTML: () -> Unit = {}
    var onSendToBeta: () -> Unit = {}
    var onPrint: () -> Unit = {}
    var onVersionHistory: () -> Unit = {}
    var onWritingTools: () -> Unit = {}
    var onAddNote: () -> Unit = {}
    var onFormat: () -> Unit = {}
    /** Start Sprint and End Sprint share one handler. */
    var onSprint: () -> Unit = {}
    var onDeleteChapter: () -> Unit = {}

    fun dispatch(actionID: EditorMoreMenuActionID) {
        when (actionID) {
            EditorMoreMenuActionID.PostOrUpdate -> onPostOrUpdate()
            EditorMoreMenuActionID.Preview -> onPreview()
            EditorMoreMenuActionID.Share -> onShare()
            EditorMoreMenuActionID.Find -> onFind()
            EditorMoreMenuActionID.SaveAsAO3Draft -> onSaveAsAO3Draft()
            EditorMoreMenuActionID.CompareWithPosted -> onCompareWithPosted()
            EditorMoreMenuActionID.DiscardChanges -> onDiscardChanges()
            EditorMoreMenuActionID.ChapterMetadata -> onChapterMetadata()
            EditorMoreMenuActionID.WorkDetails -> onWorkDetails()
            EditorMoreMenuActionID.EditTags -> onEditTags()
            is EditorMoreMenuActionID.ExportFormat -> onExport(actionID.format)
            EditorMoreMenuActionID.CopyAsAO3HTML -> onCopyAsAO3HTML()
            EditorMoreMenuActionID.SendToBeta -> onSendToBeta()
            EditorMoreMenuActionID.Print -> onPrint()
            EditorMoreMenuActionID.VersionHistory -> onVersionHistory()
            EditorMoreMenuActionID.WritingTools -> onWritingTools()
            EditorMoreMenuActionID.AddNote -> onAddNote()
            EditorMoreMenuActionID.Format -> onFormat()
            EditorMoreMenuActionID.StartSprint, EditorMoreMenuActionID.EndSprint -> onSprint()
            EditorMoreMenuActionID.DeleteChapter -> onDeleteChapter()
        }
    }
}

/**
 * iOS `ChapterEditorMenuCapabilities`: which actions this editor can do here. Anything it can't is hidden from the
 * ••• menu, never shown disabled; Share, Print, Version History, Writing Tools and the export formats are never
 * visible (no exporter yet, as on iOS).
 */
data class ChapterEditorMenuCapabilities(
    val isPosted: Boolean = false,
    val hasUnpostedChanges: Boolean = false,
    val canPostOrUpdate: Boolean = false,
    val canSaveAsAO3Draft: Boolean = false,
    val canPreview: Boolean = false,
    val canFind: Boolean = false,
    val canAddNote: Boolean = false,
    val canFormat: Boolean = true,
    val canEditChapterMetadata: Boolean = true,
    val canOpenWorkDetails: Boolean = false,
    val canEditTags: Boolean = false,
    val canCopyAsAO3HTML: Boolean = true,
    val canSendToBeta: Boolean = false,
    val availableExportFormats: List<EditorExportFormat> = emptyList(),
    val canDeleteChapter: Boolean = false,
    val savedVersionCount: Int? = null,
    val canStartSprint: Boolean = false,
    val isSprintRunning: Boolean = false,
    val canCompareWithPosted: Boolean = false,
    val canDiscardChanges: Boolean = false,
) {
    val visibleActions: Set<EditorMoreMenuActionID> get() = buildSet {
        if (canPostOrUpdate) add(EditorMoreMenuActionID.PostOrUpdate)
        if (canPreview) add(EditorMoreMenuActionID.Preview)
        if (canFind) add(EditorMoreMenuActionID.Find)
        if (canSaveAsAO3Draft && !isPosted) add(EditorMoreMenuActionID.SaveAsAO3Draft)
        if (canCompareWithPosted && isPosted) add(EditorMoreMenuActionID.CompareWithPosted)
        if (canDiscardChanges && isPosted) add(EditorMoreMenuActionID.DiscardChanges)
        if (canEditChapterMetadata) add(EditorMoreMenuActionID.ChapterMetadata)
        if (canOpenWorkDetails) add(EditorMoreMenuActionID.WorkDetails)
        if (canEditTags) add(EditorMoreMenuActionID.EditTags)
        if (canCopyAsAO3HTML) add(EditorMoreMenuActionID.CopyAsAO3HTML)
        if (canSendToBeta) add(EditorMoreMenuActionID.SendToBeta)
        if (canAddNote) add(EditorMoreMenuActionID.AddNote)
        if (canFormat) add(EditorMoreMenuActionID.Format)
        if (canDeleteChapter) add(EditorMoreMenuActionID.DeleteChapter)
        if (canStartSprint) add(if (isSprintRunning) EditorMoreMenuActionID.EndSprint else EditorMoreMenuActionID.StartSprint)
        availableExportFormats.forEach { add(EditorMoreMenuActionID.ExportFormat(it)) }
    }

    fun menuModel(deviceName: String = EditorThisDeviceName): EditorMoreMenuModel = EditorMoreMenuModel.build(
        isPosted = isPosted,
        hasUnpostedChanges = hasUnpostedChanges,
        savedVersionCount = savedVersionCount,
        deviceName = deviceName,
        visibleActions = visibleActions,
        availableExportFormats = availableExportFormats,
    )
}

/** iOS `ChapterEditorMoreMenuHandlers`. */
data class ChapterEditorMoreMenuHandlers(
    val postOrUpdate: () -> Unit = {},
    val preview: () -> Unit = {},
    val find: () -> Unit = {},
    val saveAsAO3Draft: () -> Unit = {},
    val chapterMetadata: () -> Unit = {},
    val workDetails: () -> Unit = {},
    val editTags: () -> Unit = {},
    val exportFormat: (EditorExportFormat) -> Unit = {},
    val copyAsAO3HTML: () -> Unit = {},
    val sendToBeta: () -> Unit = {},
    val addNote: () -> Unit = {},
    val format: () -> Unit = {},
    val deleteChapter: () -> Unit = {},
    val sprint: () -> Unit = {},
    val compareWithPosted: () -> Unit = {},
    val discardChanges: () -> Unit = {},
)

/** iOS `ChapterEditorMoreMenuWiring`: only visible, implemented actions reach a handler. */
class ChapterEditorMoreMenuWiring(
    val capabilities: ChapterEditorMenuCapabilities,
    val handlers: ChapterEditorMoreMenuHandlers,
) {
    fun model(deviceName: String = EditorThisDeviceName): EditorMoreMenuModel = capabilities.menuModel(deviceName)

    fun actions(): EditorMoreMenuActions {
        val visible = capabilities.visibleActions
        val actions = EditorMoreMenuActions()
        if (EditorMoreMenuActionID.PostOrUpdate in visible) actions.onPostOrUpdate = handlers.postOrUpdate
        if (EditorMoreMenuActionID.Preview in visible) actions.onPreview = handlers.preview
        if (EditorMoreMenuActionID.Find in visible) actions.onFind = handlers.find
        if (EditorMoreMenuActionID.SaveAsAO3Draft in visible) actions.onSaveAsAO3Draft = handlers.saveAsAO3Draft
        if (EditorMoreMenuActionID.CompareWithPosted in visible) actions.onCompareWithPosted = handlers.compareWithPosted
        if (EditorMoreMenuActionID.DiscardChanges in visible) actions.onDiscardChanges = handlers.discardChanges
        if (EditorMoreMenuActionID.ChapterMetadata in visible) actions.onChapterMetadata = handlers.chapterMetadata
        if (EditorMoreMenuActionID.WorkDetails in visible) actions.onWorkDetails = handlers.workDetails
        if (EditorMoreMenuActionID.EditTags in visible) actions.onEditTags = handlers.editTags
        if (capabilities.availableExportFormats.isNotEmpty()) {
            val allowed = capabilities.availableExportFormats.toSet()
            actions.onExport = { format -> if (format in allowed) handlers.exportFormat(format) }
        }
        if (EditorMoreMenuActionID.CopyAsAO3HTML in visible) actions.onCopyAsAO3HTML = handlers.copyAsAO3HTML
        if (EditorMoreMenuActionID.SendToBeta in visible) actions.onSendToBeta = handlers.sendToBeta
        if (EditorMoreMenuActionID.AddNote in visible) actions.onAddNote = handlers.addNote
        if (EditorMoreMenuActionID.Format in visible) actions.onFormat = handlers.format
        if (EditorMoreMenuActionID.DeleteChapter in visible) actions.onDeleteChapter = handlers.deleteChapter
        if (EditorMoreMenuActionID.StartSprint in visible || EditorMoreMenuActionID.EndSprint in visible) {
            actions.onSprint = handlers.sprint
        }
        return actions
    }
}

/** iOS `ChapterEditorEntryDestination` / `ChapterEditorEntryPolicy`: which editor the AO3 chapter forms open. */
enum class ChapterEditorEntryDestination { LegacyFieldEditor, RichChapterEditor }

object ChapterEditorEntryPolicy {
    fun addChapterDestination(flagEnabled: Boolean): ChapterEditorEntryDestination =
        if (flagEnabled) ChapterEditorEntryDestination.RichChapterEditor else ChapterEditorEntryDestination.LegacyFieldEditor

    fun workEditChapter1Destination(flagEnabled: Boolean, contentServed: Boolean): ChapterEditorEntryDestination =
        if (flagEnabled && contentServed) ChapterEditorEntryDestination.RichChapterEditor
        else ChapterEditorEntryDestination.LegacyFieldEditor
}

// endregion

// region Chapter notes and AO3 limits

/**
 * AO3's limits for a chapter's summary and notes (otwarchive `config/config.yml` at `452391b6`:
 * `SUMMARY_MAX = 1250`, `NOTES_MAX = 5000`).
 */
enum class AO3ChapterFieldLimit(val characterLimit: Int) { Summary(1_250), Notes(5_000) }

/** Grey normally, amber within 10% of the limit, red over it. */
enum class CharacterLimitSeverity { Normal, Warning, Exceeded }

/** iOS `CharacterLimitStatus`. */
data class CharacterLimitStatus(val count: Int, val limit: Int, val severity: CharacterLimitSeverity) {
    val remaining: Int get() = limit - count
    val counterText: String get() = "${count.grouped()} / ${limit.grouped()}"
    val overLimitMessage: String? get() =
        if (severity == CharacterLimitSeverity.Exceeded) "AO3 won't accept more than ${limit.grouped()} characters" else null

    companion object {
        /** Integer arithmetic, so the 10% boundary has no floating-point drift. */
        fun evaluate(count: Int, limit: Int): CharacterLimitStatus {
            val clamped = maxOf(0, count)
            val severity = when {
                clamped > limit -> CharacterLimitSeverity.Exceeded
                limit > 0 && clamped.toLong() * 10 >= limit.toLong() * 9 -> CharacterLimitSeverity.Warning
                else -> CharacterLimitSeverity.Normal
            }
            return CharacterLimitStatus(clamped, limit, severity)
        }

        /** Counts Unicode code points, as AO3's Ruby `String#length` (iOS `unicodeScalars.count`). */
        fun evaluate(text: String, field: AO3ChapterFieldLimit): CharacterLimitStatus =
            evaluate(text.codePointCount(0, text.length), field.characterLimit)
    }
}

/** What sits on the trailing side of a notes block header. */
sealed interface ChapterNoteHeaderTrailing {
    data object None : ChapterNoteHeaderTrailing
    data class Counter(val text: String) : ChapterNoteHeaderTrailing
    data class Helper(val text: String) : ChapterNoteHeaderTrailing
}

/** iOS `ChapterNoteField`: the collapsible blocks around the chapter text. */
enum class ChapterNoteField(val title: String, val placeholder: String, val limit: AO3ChapterFieldLimit) {
    Summary("Summary", "Add a summary for this chapter", AO3ChapterFieldLimit.Summary),
    NotesBefore("Notes before the chapter", "Add notes shown before the chapter", AO3ChapterFieldLimit.Notes),
    NotesAfter("Notes after the chapter", "Add notes shown after the chapter", AO3ChapterFieldLimit.Notes);

    val helperCaption: String? get() = if (this == NotesAfter) "Shown at the end on AO3" else null

    /**
     * Warning and exceeded counters always win; a collapsed Summary hides its normal counter so the preview line
     * breathes; Notes after shows its helper while within the normal range.
     */
    fun headerTrailing(isExpanded: Boolean, showsCollapsedPreview: Boolean, status: CharacterLimitStatus): ChapterNoteHeaderTrailing {
        if (status.severity != CharacterLimitSeverity.Normal) return ChapterNoteHeaderTrailing.Counter(status.counterText)
        if (showsCollapsedPreview && !isExpanded && status.count > 0) return ChapterNoteHeaderTrailing.None
        helperCaption?.let { return ChapterNoteHeaderTrailing.Helper(it) }
        if (isExpanded || status.count > 0) return ChapterNoteHeaderTrailing.Counter(status.counterText)
        return ChapterNoteHeaderTrailing.None
    }

    /** iOS `headerAccessibilityLabel`: the button replaces its children, so the preview and helper are spoken here. */
    fun headerAccessibilityLabel(text: String, isExpanded: Boolean, showsCollapsedPreview: Boolean): String {
        val status = CharacterLimitStatus.evaluate(text, limit)
        val trailing = headerTrailing(isExpanded, showsCollapsedPreview, status)
        return buildList {
            add(title)
            if (showsCollapsedPreview && !isExpanded && text.isNotEmpty()) add(text)
            add("${status.count.grouped()} of ${status.limit.grouped()} characters")
            if (trailing is ChapterNoteHeaderTrailing.Helper) add(trailing.text)
            status.overLimitMessage?.let(::add)
        }.joinToString(", ")
    }
}

/** Which blocks to draw: above the text, below it, or all (the For AO3 sheet). */
enum class ChapterNotesPlacement { BeforeChapter, AfterChapter, All }

/** iOS `ChapterEditorNotesTab`. */
enum class ChapterEditorNotesTab(val title: String) {
    ForAO3("For AO3"), ChapterNotes("In Chapter"), StoryNotes("Story Notes"),
}

// endregion
