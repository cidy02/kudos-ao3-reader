package io.github.cidy02.kudos.writing.editor

import io.github.cidy02.kudos.writing.DraftPasteReport
import io.github.cidy02.kudos.writing.rich.RichEditorLossReport
import io.github.cidy02.kudos.writing.rich.RichEditorPasteEvent
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The pure chrome models: iOS `EditorChromeTests` (status line, ••• menu, chapter switcher, paste report, limits),
 * `EditorBoardCopyTests` (notes headers) and the menu, entry-policy, paste-tracker and counter cases of
 * `ChapterEditorScreenTests`. The Format panel and keys bar cases wait for those views (see WRITE-5.md).
 */
class EditorChromeTests {
    // region ChapterEditorScreenTests: ••• menu wiring with fakes

    private fun recordingHandlers(record: (String) -> Unit) = ChapterEditorMoreMenuHandlers(
        postOrUpdate = { record("postOrUpdate") },
        preview = { record("preview") },
        find = { record("find") },
        saveAsAO3Draft = { record("saveAsAO3Draft") },
        chapterMetadata = { record("chapterMetadata") },
        workDetails = { record("workDetails") },
        editTags = { record("editTags") },
        exportFormat = { record("export:${it.name.lowercase()}") },
        copyAsAO3HTML = { record("copyAsAO3HTML") },
        format = { record("format") },
        deleteChapter = { record("deleteChapter") },
    )

    /** iOS `draftAO3ChapterMoreMenuWiresVisibleActionsAndHidesUnimplementedItems`. */
    @Test fun draftAO3ChapterMoreMenuWiresVisibleActionsAndHidesUnimplementedItems() {
        val fired = mutableListOf<String>()
        val wiring = ChapterEditorMoreMenuWiring(
            ChapterEditorMenuCapabilities(
                isPosted = false, hasUnpostedChanges = true, canPostOrUpdate = true, canSaveAsAO3Draft = true,
                canPreview = true, canFind = true, canFormat = true, canEditChapterMetadata = true,
                canOpenWorkDetails = true, canEditTags = true, canCopyAsAO3HTML = true, canDeleteChapter = true,
            ),
            recordingHandlers { fired += it },
        )
        val model = wiring.model()
        val actions = wiring.actions()

        assertEquals(listOf(EditorMoreMenuActionID.PostOrUpdate, EditorMoreMenuActionID.Preview, EditorMoreMenuActionID.Find),
            model.topRow.map { it.id })
        assertEquals("Post", model.topRow.first().title)
        assertEquals(listOf(EditorMoreMenuActionID.SaveAsAO3Draft, EditorMoreMenuActionID.ChapterMetadata,
            EditorMoreMenuActionID.WorkDetails, EditorMoreMenuActionID.EditTags), model.ao3Items.map { it.id })
        assertTrue(model.exportFormats.isEmpty())
        assertEquals(listOf(EditorMoreMenuActionID.CopyAsAO3HTML), model.exportItems.map { it.id })
        assertEquals(listOf(EditorMoreMenuActionID.Format), model.documentItems.map { it.id })
        assertTrue(model.showsDeleteItem)
        assertFalse(model.showsUnpostedDot)

        // Unimplemented items are hidden (never shown disabled).
        val visible = model.allVisibleActionIDs
        listOf(EditorMoreMenuActionID.Share, EditorMoreMenuActionID.CompareWithPosted, EditorMoreMenuActionID.DiscardChanges,
            EditorMoreMenuActionID.SendToBeta, EditorMoreMenuActionID.Print, EditorMoreMenuActionID.VersionHistory,
            EditorMoreMenuActionID.WritingTools).forEach { assertFalse("$it", it in visible) }
        EditorExportFormat.entries.forEach { assertFalse(EditorMoreMenuActionID.ExportFormat(it) in visible) }

        listOf(EditorMoreMenuActionID.PostOrUpdate, EditorMoreMenuActionID.Preview, EditorMoreMenuActionID.Find,
            EditorMoreMenuActionID.SaveAsAO3Draft, EditorMoreMenuActionID.ChapterMetadata, EditorMoreMenuActionID.WorkDetails,
            EditorMoreMenuActionID.EditTags, EditorMoreMenuActionID.CopyAsAO3HTML, EditorMoreMenuActionID.Format,
            EditorMoreMenuActionID.DeleteChapter).forEach(actions::dispatch)
        // Hidden actions are inert even if dispatched directly.
        listOf(EditorMoreMenuActionID.Share, EditorMoreMenuActionID.ExportFormat(EditorExportFormat.Epub),
            EditorMoreMenuActionID.SendToBeta, EditorMoreMenuActionID.Print, EditorMoreMenuActionID.VersionHistory,
            EditorMoreMenuActionID.WritingTools).forEach(actions::dispatch)

        assertEquals(listOf("postOrUpdate", "preview", "find", "saveAsAO3Draft", "chapterMetadata", "workDetails",
            "editTags", "copyAsAO3HTML", "format", "deleteChapter"), fired)
    }

    /** iOS `postedAO3ChapterMenuUsesUpdateTitleHidesDraftSaveAndShowsDot`. */
    @Test fun postedAO3ChapterMenuUsesUpdateTitleHidesDraftSaveAndShowsDot() {
        val fired = mutableListOf<String>()
        val wiring = ChapterEditorMoreMenuWiring(
            ChapterEditorMenuCapabilities(
                isPosted = true, hasUnpostedChanges = true, canPostOrUpdate = true,
                canSaveAsAO3Draft = true, // ignored: the chapter is posted
                canPreview = true, canFind = false, canFormat = true, canEditChapterMetadata = true,
                canOpenWorkDetails = true, canEditTags = true, canCopyAsAO3HTML = true, canDeleteChapter = false,
            ),
            recordingHandlers { fired += it },
        )
        val model = wiring.model()
        val actions = wiring.actions()

        assertEquals(listOf(EditorMoreMenuActionID.PostOrUpdate, EditorMoreMenuActionID.Preview), model.topRow.map { it.id })
        assertEquals("Update on AO3", model.topRow.first().title)
        assertTrue(model.showsUnpostedDot)
        listOf(EditorMoreMenuActionID.SaveAsAO3Draft, EditorMoreMenuActionID.Find, EditorMoreMenuActionID.CompareWithPosted,
            EditorMoreMenuActionID.DiscardChanges, EditorMoreMenuActionID.DeleteChapter)
            .forEach { assertFalse("$it", it in model.allVisibleActionIDs) }
        assertFalse(model.showsDeleteItem)

        actions.dispatch(EditorMoreMenuActionID.PostOrUpdate)
        actions.dispatch(EditorMoreMenuActionID.SaveAsAO3Draft)
        actions.dispatch(EditorMoreMenuActionID.DeleteChapter)
        assertEquals(listOf("postOrUpdate"), fired)
    }

    /** iOS `workEditChapter1AndLocalOnlyMenusHideUnavailableActions`. */
    @Test fun workEditChapter1AndLocalOnlyMenusHideUnavailableActions() {
        val workEdit = ChapterEditorMenuCapabilities(
            canPostOrUpdate = true, canSaveAsAO3Draft = true, canPreview = true, canFind = true, canFormat = true,
            canOpenWorkDetails = true, canEditTags = false, canDeleteChapter = false,
        ).menuModel()
        assertFalse(EditorMoreMenuActionID.EditTags in workEdit.allVisibleActionIDs)
        assertFalse(EditorMoreMenuActionID.DeleteChapter in workEdit.allVisibleActionIDs)
        assertTrue(EditorMoreMenuActionID.WorkDetails in workEdit.allVisibleActionIDs)
        assertTrue(EditorMoreMenuActionID.SaveAsAO3Draft in workEdit.allVisibleActionIDs)

        // Local-only chapter (no AO3 account): every AO3 action is hidden.
        val fired = mutableListOf<String>()
        val local = ChapterEditorMoreMenuWiring(
            ChapterEditorMenuCapabilities(canFind = true, canFormat = true, canDeleteChapter = true),
            recordingHandlers { fired += it },
        )
        val model = local.model()
        assertEquals(listOf(EditorMoreMenuActionID.Find), model.topRow.map { it.id })
        assertEquals(listOf(EditorMoreMenuActionID.ChapterMetadata), model.ao3Items.map { it.id })
        listOf(EditorMoreMenuActionID.PostOrUpdate, EditorMoreMenuActionID.Preview, EditorMoreMenuActionID.SaveAsAO3Draft,
            EditorMoreMenuActionID.WorkDetails, EditorMoreMenuActionID.EditTags)
            .forEach { assertFalse("$it", it in model.allVisibleActionIDs) }
        assertTrue(model.showsDeleteItem)

        val actions = local.actions()
        listOf(EditorMoreMenuActionID.PostOrUpdate, EditorMoreMenuActionID.Preview, EditorMoreMenuActionID.WorkDetails,
            EditorMoreMenuActionID.Find, EditorMoreMenuActionID.Format, EditorMoreMenuActionID.DeleteChapter)
            .forEach(actions::dispatch)
        assertEquals(listOf("find", "format", "deleteChapter"), fired)
    }

    /** iOS `exportAsSubmenuShowsOnlyFormatsWithAnAvailableExporter`. */
    @Test fun exportAsSubmenuShowsOnlyFormatsWithAnAvailableExporter() {
        val fired = mutableListOf<String>()
        val wiring = ChapterEditorMoreMenuWiring(
            ChapterEditorMenuCapabilities(availableExportFormats = listOf(EditorExportFormat.Html, EditorExportFormat.PlainText)),
            recordingHandlers { fired += it },
        )
        val model = wiring.model()
        assertEquals(listOf(EditorExportFormat.Html, EditorExportFormat.PlainText), model.exportFormats)
        assertTrue(EditorMoreMenuActionID.ExportFormat(EditorExportFormat.Html) in model.allVisibleActionIDs)
        assertFalse(EditorMoreMenuActionID.ExportFormat(EditorExportFormat.Pdf) in model.allVisibleActionIDs)
        wiring.actions().dispatch(EditorMoreMenuActionID.ExportFormat(EditorExportFormat.Html))
        wiring.actions().dispatch(EditorMoreMenuActionID.ExportFormat(EditorExportFormat.Pdf))
        assertEquals(listOf("export:html"), fired)
    }

    /** The local editor's menu as [ChapterEditorScreen] builds it in HTML mode: Chapter metadata, Copy, Delete. */
    @Test fun theLocalHTMLModeMenuShowsOnlyWhatWorksThere() {
        val model = ChapterEditorMenuCapabilities(canFormat = false, canDeleteChapter = true, savedVersionCount = 3).menuModel()
        assertTrue(model.topRow.isEmpty())
        assertEquals(listOf("Chapter Title, Summary and Notes"), model.ao3Items.map { it.title })
        assertEquals(listOf("Copy as AO3 HTML"), model.exportItems.map { it.title })
        // Version History stays hidden even with saved versions, as on iOS.
        assertTrue(model.documentItems.isEmpty())
        assertEquals("Delete Chapter", model.deleteItem.title)
        assertTrue(model.showsDeleteItem)
    }

    // endregion

    // region ChapterEditorScreenTests: entry policy

    /** The policy half of iOS `flagOffEntryPointsChooseLegacyEditorForAddChapterAndWorkEdit`. */
    @Test fun flagOffEntryPointsChooseTheLegacyEditor() {
        assertEquals(ChapterEditorEntryDestination.LegacyFieldEditor, ChapterEditorEntryPolicy.addChapterDestination(false))
        assertEquals(ChapterEditorEntryDestination.LegacyFieldEditor,
            ChapterEditorEntryPolicy.workEditChapter1Destination(flagEnabled = false, contentServed = true))
        assertEquals(ChapterEditorEntryDestination.RichChapterEditor, ChapterEditorEntryPolicy.addChapterDestination(true))
        assertEquals(ChapterEditorEntryDestination.RichChapterEditor,
            ChapterEditorEntryPolicy.workEditChapter1Destination(flagEnabled = true, contentServed = true))
        // Multi-chapter drafts whose chapter 1 content AO3 didn't serve never open the chapter editor.
        assertEquals(ChapterEditorEntryDestination.LegacyFieldEditor,
            ChapterEditorEntryPolicy.workEditChapter1Destination(flagEnabled = true, contentServed = false))
    }

    // endregion

    // region ChapterEditorScreenTests: paste report tracking

    /** iOS `pasteReportAppearsForNewSequenceAndStaysHiddenForSameSequence`. */
    @Test fun pasteReportAppearsForNewSequenceAndStaysHiddenForSameSequence() {
        val tracker = ChapterEditorPasteTracker()
        assertNull(tracker.activeReport)
        assertFalse(tracker.receive(null))

        val first = DraftPasteReport(1, RichEditorPasteEvent(
            loss = RichEditorLossReport(
                dropped = RichEditorLossReport.Dropped(elements = mapOf("script" to 1), attributes = mapOf("style" to 3)),
                unwrapped = mapOf("span" to 2), normalized = 4, preserved = 1,
            ),
            words = 420, kind = "html",
        ))
        assertTrue(tracker.receive(first))
        val report = tracker.activeReport!!
        assertEquals(1, tracker.activeSequence)
        assertEquals(420, report.wordCount)
        assertNull(report.sourceName)
        assertEquals("Pasted 420 words", report.headline)
        assertEquals(listOf("<script> tag", "style attributes"), report.removed.map { it.label })
        assertEquals(listOf(1, 3), report.removed.map { it.count })
        assertEquals(listOf("<span> wrappers", "markup details"), report.normalized.map { it.label })
        assertEquals(listOf(2, 4), report.normalized.map { it.count })
        assertEquals(listOf("preserved HTML block"), report.kept.map { it.label })

        assertFalse(tracker.receive(first))
        tracker.dismiss()
        assertNull(tracker.activeReport)
        assertFalse(tracker.receive(first))
        assertNull(tracker.activeReport)

        assertTrue(tracker.receive(DraftPasteReport(2, RichEditorPasteEvent(RichEditorLossReport(), 12, "text"))))
        assertEquals(2, tracker.activeSequence)
        assertEquals("Pasted 12 words", tracker.activeReport?.headline)
        assertEquals("Ready for AO3.", tracker.activeReport?.summaryText)
    }

    /** iOS `ChapterEditorPasteSourceTests.thePageReportedSourceKeptAndStylesReachTheCard`. */
    @Test fun thePageReportedSourceKeptAndStylesReachTheCard() {
        val event = RichEditorPasteEvent(
            loss = RichEditorLossReport(dropped = RichEditorLossReport.Dropped(elements = mapOf("font" to 2))),
            words = 21, kind = "html", source = "google-docs",
            kept = mapOf("italic" to 3, "bold" to 2, "paragraph" to 5),
            converted = mapOf("em" to 3, "strong" to 2),
            styles = mapOf("font-family" to 12, "color" to 1),
            examples = listOf("font-family ×12"),
        )
        val report = ChapterEditorPasteTracker.makeLossReport(event)
        assertEquals("Google Docs", report.sourceName)
        assertEquals(listOf("italics", "bold", "paragraphs"), report.kept.map { it.label })
        assertEquals(listOf(3, 2, 5), report.kept.map { it.count })
        assertEquals(listOf("elem:font", "style:color", "style:font-family"), report.removed.map { it.id })
        assertEquals("fonts", report.removed.first { it.id == "style:font-family" }.label)
    }

    /** iOS `ChapterEditorPasteSourceTests.plainTextAndUnknownSourcesNameNoApp`. */
    @Test fun plainTextAndUnknownSourcesNameNoApp() {
        assertNull(ChapterEditorPasteTracker.sourceName("text"))
        assertNull(ChapterEditorPasteTracker.sourceName(null))
        assertEquals("Word", ChapterEditorPasteTracker.sourceName("word"))
    }

    /** iOS `EditorChromeTests.pasteLossReportFormatsHeadlineAndSummary`. */
    @Test fun pasteLossReportFormatsHeadlineAndSummary() {
        val report = PasteLossReport(
            wordCount = 2_140, sourceName = "Google Docs",
            kept = listOf(PasteChangeItem("italics", 12), PasteChangeItem("bold", 3), PasteChangeItem("centred lines", 2)),
            removed = listOf(PasteChangeItem("indents", 3, listOf("style=\"margin-left: 36pt\""))),
        )
        assertEquals("Pasted 2,140 words from Google Docs", report.headline)
        assertEquals("Kept italics, bold and centred lines. Removed 3 indents AO3 can’t show.", report.summaryText)
        assertTrue(report.hasChangeDetails)

        val normalizedOnly = PasteLossReport(wordCount = 1, normalized = listOf(PasteChangeItem("wrapper spans", 2)))
        assertEquals("Pasted 1 word", normalizedOnly.headline)
        assertEquals("Normalized 2 markup details for AO3.", normalizedOnly.summaryText)
    }

    // endregion

    // region AO3 limits (ChapterEditorScreenTests and EditorChromeTests)

    /** iOS `chapterNotesCountersEnforceAO3LimitsIncludingUnicodeScalars`. */
    @Test fun chapterNotesCountersEnforceAO3LimitsIncludingUnicodeScalars() {
        val belowWarn = CharacterLimitStatus.evaluate("a".repeat(1_124), AO3ChapterFieldLimit.Summary)
        assertEquals(CharacterLimitSeverity.Normal, belowWarn.severity)
        assertEquals("1,124 / 1,250", belowWarn.counterText)
        assertNull(belowWarn.overLimitMessage)
        assertEquals(CharacterLimitSeverity.Warning,
            CharacterLimitStatus.evaluate("a".repeat(1_125), AO3ChapterFieldLimit.Summary).severity)
        val atLimit = CharacterLimitStatus.evaluate("a".repeat(1_250), AO3ChapterFieldLimit.Summary)
        assertEquals(CharacterLimitSeverity.Warning, atLimit.severity)
        assertEquals(0, atLimit.remaining)
        assertNull(atLimit.overLimitMessage)
        val over = CharacterLimitStatus.evaluate("a".repeat(1_251), AO3ChapterFieldLimit.Summary)
        assertEquals(CharacterLimitSeverity.Exceeded, over.severity)
        assertEquals(-1, over.remaining)
        assertEquals("AO3 won't accept more than 1,250 characters", over.overLimitMessage)

        assertEquals(AO3ChapterFieldLimit.Notes, ChapterNoteField.NotesBefore.limit)
        assertEquals(AO3ChapterFieldLimit.Notes, ChapterNoteField.NotesAfter.limit)
        assertEquals(CharacterLimitSeverity.Normal, CharacterLimitStatus.evaluate("n".repeat(4_499), AO3ChapterFieldLimit.Notes).severity)
        assertEquals(CharacterLimitSeverity.Warning, CharacterLimitStatus.evaluate("n".repeat(4_500), AO3ChapterFieldLimit.Notes).severity)
        assertEquals(CharacterLimitSeverity.Warning, CharacterLimitStatus.evaluate("n".repeat(5_000), AO3ChapterFieldLimit.Notes).severity)
        val notesOver = CharacterLimitStatus.evaluate("n".repeat(5_001), AO3ChapterFieldLimit.Notes)
        assertEquals(CharacterLimitSeverity.Exceeded, notesOver.severity)
        assertEquals("5,001 / 5,000", notesOver.counterText)
        assertEquals("AO3 won't accept more than 5,000 characters", notesOver.overLimitMessage)

        // "👩‍💻" is three code points (U+1F469, U+200D, U+1F4BB), five UTF-16 units.
        assertEquals(3, CharacterLimitStatus.evaluate("👩‍💻", AO3ChapterFieldLimit.Summary).count)
    }

    /** iOS `summaryCounterThresholdsFollowAO3Limit` and `chapterNotesCounterThresholdsFollowAO3Limit`. */
    @Test fun counterThresholdsFollowAO3Limits() {
        assertEquals(1_250, AO3ChapterFieldLimit.Summary.characterLimit)
        assertEquals(5_000, AO3ChapterFieldLimit.Notes.characterLimit)
        assertEquals(AO3ChapterFieldLimit.Summary, ChapterNoteField.Summary.limit)
        val empty = CharacterLimitStatus.evaluate(0, 1_250)
        assertEquals(CharacterLimitSeverity.Normal, empty.severity)
        assertEquals("0 / 1,250", empty.counterText)
        assertEquals(CharacterLimitSeverity.Normal, CharacterLimitStatus.evaluate(1_124, 1_250).severity)
        assertEquals(CharacterLimitSeverity.Warning, CharacterLimitStatus.evaluate(1_125, 1_250).severity)
        assertEquals(CharacterLimitSeverity.Warning, CharacterLimitStatus.evaluate(1_250, 1_250).severity)
        assertEquals(CharacterLimitSeverity.Exceeded, CharacterLimitStatus.evaluate(1_251, 1_250).severity)
        assertEquals(CharacterLimitSeverity.Normal, CharacterLimitStatus.evaluate(4_499, 5_000).severity)
        assertEquals(CharacterLimitSeverity.Warning, CharacterLimitStatus.evaluate(4_500, 5_000).severity)
        assertEquals(CharacterLimitSeverity.Normal, CharacterLimitStatus.evaluate(-3, 5_000).severity)
    }

    // endregion

    // region EditorChromeTests: status line

    /** iOS `editorStatusLineFormatsGoalNotesSyncAndDraftChip`. */
    @Test fun editorStatusLineFormatsGoalNotesSyncAndDraftChip() {
        val summary = EditorStatusSummary(wordsToday = 640, dailyGoal = 1_000, noteCount = 1, tkCount = 1,
            syncState = EditorSyncState.Saved, ao3DraftDaysLeft = 22, chapterWordCount = 2_060)
        assertEquals(0.64, summary.goalProgress, 0.0)
        assertEquals("640 today · 360 to your goal", summary.goalLineText)
        assertEquals("640 words today, 360 to your goal", summary.goalAccessibilityLabel)
        assertEquals("1 note · 1 TK · Saved", summary.trailingStatusText)
        assertEquals("1 note, 1 TK marker, Saved", summary.trailingAccessibilityLabel)
        assertEquals("AO3 draft · 22 days left", summary.ao3DraftChipText)
        assertEquals("2,060 words", summary.chapterWordCountText)
        assertTrue(summary.showsTopMeta)
    }

    /** iOS `editorStatusLineHandlesGoalReachedZeroCountsAndLastDay`. */
    @Test fun editorStatusLineHandlesGoalReachedZeroCountsAndLastDay() {
        val reached = EditorStatusSummary(wordsToday = 1_250, dailyGoal = 1_000, syncState = EditorSyncState.Synced("Mac"),
            ao3DraftDaysLeft = 0)
        assertEquals(1.0, reached.goalProgress, 0.0)
        assertEquals("1,250 today · Goal reached", reached.goalLineText)
        assertEquals("Synced with your Mac", reached.trailingStatusText)
        assertEquals("AO3 draft · Last day", reached.ao3DraftChipText)

        val noGoal = EditorStatusSummary(wordsToday = 1, dailyGoal = null, noteCount = 2, tkCount = 3,
            syncState = EditorSyncState.Saving, ao3DraftDaysLeft = 1)
        assertEquals("1 today", noGoal.goalLineText)
        assertEquals("1 word today", noGoal.goalAccessibilityLabel)
        assertEquals("2 notes · 3 TK · Saving…", noGoal.trailingStatusText)
        assertEquals("2 notes, 3 TK markers, Saving…", noGoal.trailingAccessibilityLabel)
        assertEquals("AO3 draft · 1 day left", noGoal.ao3DraftChipText)
    }

    /** The local editor's line: no draft chip, "Saved on this device", and a goal of 0 shows none. */
    @Test fun aLocalManuscriptsStatusLineSaysWhereItIsSaved() {
        val local = EditorStatusSummary(wordsToday = -4, dailyGoal = 0, syncState = EditorSyncState.LocalOnly, chapterWordCount = 1)
        assertEquals("0 today", local.goalLineText)
        assertEquals("Saved on this device", local.trailingStatusText)
        assertNull(local.ao3DraftChipText)
        assertEquals("1 word", local.chapterWordCountText)
        assertEquals(1_000, EditorWritingGoal.DEFAULT_GOAL)
        assertNull(EditorWritingGoal.resolvedGoal(0))
        assertEquals("Unsaved", EditorSyncState.Unsaved.label)
    }

    // endregion

    // region EditorChromeTests: ••• menu variants

    /** iOS `editorMoreMenuDraftVariantMatchesDesignOrderAndSections` (29 days: iOS bug 1, kept until WRITE-9). */
    @Test fun editorMoreMenuDraftVariantMatchesDesignOrderAndSections() {
        val model = EditorMoreMenuModel.build(isPosted = false, hasUnpostedChanges = true, savedVersionCount = 14, deviceName = "iPhone")
        assertEquals(listOf("Post", "Preview", "Share", "Find"), model.topRow.map { it.title })
        assertEquals(listOf("Save as AO3 Draft", "Chapter Title, Summary and Notes", "Work Details", "Edit Tags"),
            model.ao3Items.map { it.title })
        assertEquals("AO3 keeps drafts for 29 days", model.ao3Items.first().subtitle)
        assertEquals(listOf("EPUB", "PDF", "Word", "HTML", "Markdown", "Plain Text"), model.exportFormats.map { it.title })
        assertEquals(listOf("Copy as AO3 HTML", "Send to a Beta", "Print"), model.exportItems.map { it.title })
        assertEquals(listOf("Version History", "Writing Tools"), model.documentItems.map { it.title })
        assertEquals("14 saved versions on this iPhone", model.documentItems.first().subtitle)
        assertEquals("Delete Chapter", model.deleteItem.title)
        assertTrue(model.deleteItem.isDestructive)
        assertFalse(model.showsUnpostedDot)
        assertEquals("More: Post, AO3 actions, export", model.triggerAccessibilityLabel)
    }

    /** iOS `editorMoreMenuPostedVariantSwapsPostAddsDiffAndShowsDot`. */
    @Test fun editorMoreMenuPostedVariantSwapsPostAddsDiffAndShowsDot() {
        val dirty = EditorMoreMenuModel.build(isPosted = true, hasUnpostedChanges = true, savedVersionCount = 1, deviceName = "Mac")
        assertEquals("Update on AO3", dirty.topRow.first().title)
        assertTrue(dirty.showsUnpostedDot)
        assertTrue(dirty.triggerAccessibilityLabel.contains("Changes not yet on AO3"))
        assertEquals(listOf("Compare with Posted", "Discard Changes", "Chapter Title, Summary and Notes", "Work Details", "Edit Tags"),
            dirty.ao3Items.map { it.title })
        assertTrue(dirty.ao3Items.first { it.id == EditorMoreMenuActionID.CompareWithPosted }.isEnabled)
        val discard = dirty.ao3Items.first { it.id == EditorMoreMenuActionID.DiscardChanges }
        assertTrue(discard.isDestructive)
        assertTrue(discard.isEnabled)
        assertEquals("1 saved version on this Mac", dirty.documentItems.first().subtitle)

        val clean = EditorMoreMenuModel.build(isPosted = true, hasUnpostedChanges = false)
        assertFalse(clean.showsUnpostedDot)
        assertFalse(clean.ao3Items.first { it.id == EditorMoreMenuActionID.CompareWithPosted }.isEnabled)
        assertFalse(clean.ao3Items.first { it.id == EditorMoreMenuActionID.DiscardChanges }.isEnabled)
        assertEquals("More: Update on AO3, AO3 actions, export", clean.triggerAccessibilityLabel)
    }

    /** iOS `editorMoreMenuDispatchesCallbacks`. */
    @Test fun editorMoreMenuDispatchesCallbacks() {
        val fired = mutableListOf<String>()
        val actions = EditorMoreMenuActions().apply {
            onPostOrUpdate = { fired += "post" }
            onCompareWithPosted = { fired += "compare" }
            onDiscardChanges = { fired += "discard" }
            onExport = { fired += "export:${it.name.lowercase()}" }
            onDeleteChapter = { fired += "delete" }
        }
        actions.dispatch(EditorMoreMenuActionID.PostOrUpdate)
        actions.dispatch(EditorMoreMenuActionID.CompareWithPosted)
        actions.dispatch(EditorMoreMenuActionID.DiscardChanges)
        actions.dispatch(EditorMoreMenuActionID.ExportFormat(EditorExportFormat.Epub))
        actions.dispatch(EditorMoreMenuActionID.DeleteChapter)
        assertEquals(listOf("post", "compare", "discard", "export:epub", "delete"), fired)
    }

    // endregion

    // region EditorChromeTests: chapter switcher

    /** iOS `chapterSummaryFormatsAllFourStatusesAndUntitled`. */
    @Test fun chapterSummaryFormatsAllFourStatusesAndUntitled() {
        val posted = EditorChapterSummary("1", 1, "The Turning", 2_410, EditorChapterStatus.Posted, "Oct 6")
        val draft = EditorChapterSummary("4", 4, "Slack Water", 2_060, EditorChapterStatus.AO3Draft)
        val writing = EditorChapterSummary("5", 5, "", 0, EditorChapterStatus.Writing)
        val planned = EditorChapterSummary("6", 6, "", 0, EditorChapterStatus.Planned, "2 scenes planned")
        assertEquals("1 · The Turning", posted.menuTitle)
        assertEquals("2,410 words · Oct 6 · Posted", posted.menuSubtitle)
        assertEquals("Ch. 4 · Slack Water", draft.headerTitle)
        assertEquals("2,060 words · AO3 draft", draft.menuSubtitle)
        assertEquals("5 · Untitled", writing.menuTitle)
        assertEquals("0 words · Writing", writing.menuSubtitle)
        assertEquals("2 scenes planned · Planned", planned.menuSubtitle)
        assertEquals("Chapter 4, Slack Water. Switch chapter", EditorChapterSummary.accessibilityTriggerLabel(draft))
        assertEquals("Switch chapter", EditorChapterSummary.accessibilityTriggerLabel(null))
    }

    // endregion

    // region EditorBoardCopyTests: chapter notes headers

    /** iOS `EditorBoardCopyTests.chapterNotesHeaderTrailingMatchesStudioEditorBoard`. */
    @Test fun chapterNotesHeaderTrailingMatchesStudioEditorBoard() {
        val normalSummary = CharacterLimitStatus.evaluate(46, 1_250)
        assertEquals(ChapterNoteHeaderTrailing.None,
            ChapterNoteField.Summary.headerTrailing(isExpanded = false, showsCollapsedPreview = true, status = normalSummary))
        assertEquals(ChapterNoteHeaderTrailing.Counter(normalSummary.counterText),
            ChapterNoteField.Summary.headerTrailing(isExpanded = true, showsCollapsedPreview = true, status = normalSummary))
        val warnSummary = CharacterLimitStatus.evaluate(1_200, 1_250)
        assertEquals(ChapterNoteHeaderTrailing.Counter(warnSummary.counterText),
            ChapterNoteField.Summary.headerTrailing(isExpanded = false, showsCollapsedPreview = true, status = warnSummary))

        val normalBefore = CharacterLimitStatus.evaluate(72, 5_000)
        assertEquals(ChapterNoteHeaderTrailing.Counter(normalBefore.counterText),
            ChapterNoteField.NotesBefore.headerTrailing(isExpanded = true, showsCollapsedPreview = false, status = normalBefore))
        assertEquals(ChapterNoteHeaderTrailing.None, ChapterNoteField.NotesBefore.headerTrailing(
            isExpanded = false, showsCollapsedPreview = false, status = CharacterLimitStatus.evaluate(0, 5_000)))

        val normalAfter = CharacterLimitStatus.evaluate(65, 5_000)
        assertEquals(ChapterNoteHeaderTrailing.Helper("Shown at the end on AO3"),
            ChapterNoteField.NotesAfter.headerTrailing(isExpanded = true, showsCollapsedPreview = false, status = normalAfter))
        assertEquals(ChapterNoteHeaderTrailing.Helper("Shown at the end on AO3"),
            ChapterNoteField.NotesAfter.headerTrailing(isExpanded = false, showsCollapsedPreview = false, status = normalAfter))
        val overAfter = CharacterLimitStatus.evaluate(5_001, 5_000)
        assertEquals(ChapterNoteHeaderTrailing.Counter(overAfter.counterText),
            ChapterNoteField.NotesAfter.headerTrailing(isExpanded = true, showsCollapsedPreview = false, status = overAfter))
    }

    /** iOS `ChapterCollapsibleNoteBlock.headerAccessibilityLabel`. */
    @Test fun aNotesHeaderSpeaksItsPreviewCountHelperAndError() {
        assertEquals("Summary, Ines waits, 10 of 1,250 characters",
            ChapterNoteField.Summary.headerAccessibilityLabel("Ines waits", isExpanded = false, showsCollapsedPreview = true))
        assertEquals("Notes after the chapter, 0 of 5,000 characters, Shown at the end on AO3",
            ChapterNoteField.NotesAfter.headerAccessibilityLabel("", isExpanded = false, showsCollapsedPreview = false))
        assertEquals("Notes before the chapter, 5,001 of 5,000 characters, AO3 won't accept more than 5,000 characters",
            ChapterNoteField.NotesBefore.headerAccessibilityLabel("x".repeat(5_001), isExpanded = true, showsCollapsedPreview = false))
        assertEquals(listOf("For AO3", "In Chapter", "Story Notes"), ChapterEditorNotesTab.entries.map { it.title })
    }

    // endregion
}
