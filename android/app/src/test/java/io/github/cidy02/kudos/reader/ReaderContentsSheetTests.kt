package io.github.cidy02.kudos.reader

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** READ-11: names and expectations ported from iOS `KudosTests/ReaderContentsSheetTests.swift`. */
class ReaderContentsSheetTests {
    @Test fun annotationCountsAppearOnlyWhenNonzero() {
        assertEquals("Contents", ReaderContentsLabels.segmentTitle(ReaderContentsSegment.CHAPTERS, 8))
        assertEquals("Bookmarks · 3", ReaderContentsLabels.segmentTitle(ReaderContentsSegment.BOOKMARKS, 3))
        assertEquals("Highlights · 2", ReaderContentsLabels.segmentTitle(ReaderContentsSegment.NOTES, 2))
        assertEquals("Bookmarks", ReaderContentsLabels.segmentTitle(ReaderContentsSegment.BOOKMARKS, 0))
        assertEquals("Highlights", ReaderContentsLabels.segmentTitle(ReaderContentsSegment.NOTES, 0))
    }

    @Test fun progressIncludesExistingWorkEstimateWhenAvailable() {
        assertEquals("22% of the work · about 4 hr 10 min left", ReaderContentsLabels.progress(22, 273))
    }

    @Test fun progressKeepsThePercentWhenNoEstimateIsAvailable() {
        assertEquals("22% of the work", ReaderContentsLabels.progress(22, null))
        assertEquals("99% of the work", ReaderContentsLabels.progress(99, 0))
    }

    @Test fun chapterRowPresentationMatchesBoard28() {
        val preface = ReaderSection("preface.xhtml", "Preface and summary", ReaderSectionKind.PREFACE, 0, null)
        val ch1 = ReaderSection("ch1.xhtml", "Instruments", ReaderSectionKind.CHAPTER, 1, 1)
        val ch7 = ReaderSection("ch7.xhtml", "The Salt Road", ReaderSectionKind.CHAPTER, 7, 7)
        val ch8 = ReaderSection("ch8.xhtml", "White Ground", ReaderSectionKind.CHAPTER, 8, 8)
        val ch9 = ReaderSection("ch9.xhtml", "Copper Light", ReaderSectionKind.CHAPTER, 9, 9)
        // ch8 -> words[7] = 3600 (18 min); ch9 -> words[8] = 4200 (21 min).
        val words = listOf(1000, 1000, 1000, 1000, 1000, 1000, 1000, 3600, 4200)

        val prefaceRow = ReaderContentsLabels.chapterRow(preface, 7, 0.22, words)
        assertEquals("", prefaceRow.number)
        assertFalse(prefaceRow.isCurrent)
        assertEquals("", prefaceRow.state)
        assertEquals("Preface and summary", prefaceRow.accessibilityLabel)

        val ch1Row = ReaderContentsLabels.chapterRow(ch1, 7, 0.22, words)
        assertEquals("1", ch1Row.number)
        assertFalse(ch1Row.isCurrent)
        assertEquals("read", ch1Row.state)
        assertEquals("1, Instruments, read", ch1Row.accessibilityLabel)

        val ch7Row = ReaderContentsLabels.chapterRow(ch7, 7, 0.22, words)
        assertEquals("7", ch7Row.number)
        assertTrue(ch7Row.isCurrent)
        assertEquals("22% · reading", ch7Row.state)
        assertEquals("7, The Salt Road, 22% · reading", ch7Row.accessibilityLabel)

        val ch8Row = ReaderContentsLabels.chapterRow(ch8, 7, 0.22, words)
        assertEquals("8", ch8Row.number)
        assertFalse(ch8Row.isCurrent)
        assertEquals("18 min", ch8Row.state)
        assertEquals("8, White Ground, 18 min", ch8Row.accessibilityLabel)

        val ch9Row = ReaderContentsLabels.chapterRow(ch9, 7, 0.22, words)
        assertEquals("9", ch9Row.number)
        assertEquals("21 min", ch9Row.state)
        assertEquals("9, Copper Light, 21 min", ch9Row.accessibilityLabel)

        val ch8NoWords = ReaderContentsLabels.chapterRow(ch8, 7, 0.22, null)
        assertEquals("8", ch8NoWords.number)
        assertEquals("", ch8NoWords.state)
        assertEquals("8, White Ground", ch8NoWords.accessibilityLabel)
    }

    /** Edges of iOS `chapterRow` the board test leaves out. */
    @Test fun chapterRowEdgesFollowIos() {
        val ch2 = ReaderSection("ch2.xhtml", "Two", ReaderSectionKind.CHAPTER, 2, 2)
        val afterword = ReaderSection("end.xhtml", "Afterword", ReaderSectionKind.AFTERWORD, 3, null)
        // No known place: no state on any row.
        assertEquals("", ReaderContentsLabels.chapterRow(ch2, null, 0.5, listOf(100, 100)).state)
        // A current chapter with no progression yet reads 0%; progression is clamped.
        assertEquals("0% · reading", ReaderContentsLabels.chapterRow(ch2, 2, null, null).state)
        assertEquals("100% · reading", ReaderContentsLabels.chapterRow(ch2, 2, 1.4, null).state)
        assertEquals("0% · reading", ReaderContentsLabels.chapterRow(ch2, 2, -0.2, null).state)
        // A short chapter still reads at least a minute; an unknown or zero count says nothing.
        assertEquals("1 min", ReaderContentsLabels.chapterRow(ch2, 0, null, listOf(10, 10)).state)
        assertEquals("", ReaderContentsLabels.chapterRow(ch2, 0, null, listOf(10, 0)).state)
        assertEquals("", ReaderContentsLabels.chapterRow(ch2, 0, null, listOf(10)).state)
        // An hour or more uses hours, as iOS `durationLabel`.
        assertEquals("1 hr 15 min", ReaderContentsLabels.chapterRow(ch2, 0, null, listOf(10, 15_000)).state)
        // Back matter is never "read" or timed.
        assertEquals("", ReaderContentsLabels.chapterRow(afterword, 5, null, listOf(1, 1, 1, 1)).state)
        assertEquals("", ReaderContentsLabels.chapterRow(afterword, 1, null, listOf(1, 1, 1, 1)).state)
    }
}
