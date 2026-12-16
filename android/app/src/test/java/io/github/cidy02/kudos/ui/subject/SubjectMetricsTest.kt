package io.github.cidy02.kudos.ui.subject

import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.unit.dp
import io.github.cidy02.kudos.ui.theme.KudosType
import androidx.compose.ui.text.font.FontWeight
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * SHELL-2: the T-484 metrics, the screen roles, heading collapse, soft breaks and type roles,
 * pinned to iOS's own tests.
 */
class SubjectMetricsTest {

    // iOS ShapeAndSpaceTokensTests.everyCardTileCoverAndPanelTakesSixteen
    @Test fun everyCardTileCoverAndPanelTakesSixteen() {
        assertEquals(16.dp, SubjectMetrics.cornerRadius)
        // The names from before T-484 are the same number now (were 18, 14, 8).
        assertEquals(SubjectMetrics.cornerRadius, SubjectMetrics.rowRadius)
        assertEquals(SubjectMetrics.cornerRadius, SubjectMetrics.heroRadius)
        assertEquals(SubjectMetrics.cornerRadius, SubjectMetrics.panelRadius)
        assertEquals(SubjectMetrics.cornerRadius, SubjectMetrics.chipRadius)
    }

    // iOS ShapeAndSpaceTokensTests.theScreenEdgeIsSixteenEverywhere
    @Test fun theScreenEdgeIsSixteenEverywhere() {
        assertEquals(16.dp, SubjectMetrics.gutter)
        assertEquals(SubjectMetrics.gutter, SubjectMetrics.accountGutter)
        // Were 26 and 22.
        assertEquals(SubjectMetrics.gutter, SubjectMetrics.headerGutter)
        assertEquals(SubjectMetrics.gutter, SubjectMetrics.panelGutter)
    }

    // iOS ShapeAndSpaceTokensTests.contentScreenSectionsAreTwentySixApart
    @Test fun contentScreenSectionsAreTwentySixApart() {
        assertEquals(26.dp, SubjectMetrics.sectionSpacing)
    }

    @Test fun chromeKickerAndRingNumbersMatchSubjectMetrics() {
        assertEquals(34.dp, SubjectMetrics.chromeButton)
        assertEquals(22.dp, SubjectMetrics.kickerRuleWidth)
        assertEquals(26.dp, SubjectMetrics.pageRuleWidth)
        assertEquals(2.5.dp, SubjectMetrics.kickerRuleHeight)
        assertEquals(68.dp, SubjectMetrics.ringDiameter)
        assertEquals(5.dp, SubjectMetrics.ringStroke)
        assertEquals(380.dp, SubjectMetrics.defaultWashHeight)
    }

    // iOS ShapeAndSpaceTokensTests.controlsAreCapsulesUntilTheirLabelCanWrap
    @Test fun controlsAreCapsulesUntilTheirLabelCanWrap() {
        assertEquals(RoundedCornerShape(percent = 50), SubjectMetrics.capsuleShape)
        assertEquals(RoundedCornerShape(16.dp), SubjectMetrics.cardShape)
        // iOS .large and .xxxLarge are Android 1.0 and 1.3; AX1 and AX5 sit at 1.5 to 2.0.
        for (scale in listOf(0.85f, 1f, 1.15f, 1.3f)) {
            assertFalse("$scale", isAccessibilityFontScale(scale))
            assertSame(SubjectMetrics.capsuleShape, SubjectMetrics.controlShape(isAccessibilityFontScale(scale)))
        }
        for (scale in listOf(1.5f, 1.8f, 2f)) {
            assertTrue("$scale", isAccessibilityFontScale(scale))
            assertSame(SubjectMetrics.cardShape, SubjectMetrics.controlShape(isAccessibilityFontScale(scale)))
        }
    }

    @Test fun pillsStayCapsulesWhileOtherChipsTakeTheCardCornerAtAccessibilitySizes() {
        val stating = listOf(SubjectChipStyle.Neutral, SubjectChipStyle.Tinted, SubjectChipStyle.Dashed)
        for (style in stating) {
            assertSame(SubjectMetrics.capsuleShape, subjectChipShape(style, isAccessibilitySize = false))
            assertSame(SubjectMetrics.cardShape, subjectChipShape(style, isAccessibilitySize = true))
        }
        for (selected in listOf(true, false)) {
            assertSame(SubjectMetrics.capsuleShape, subjectChipShape(SubjectChipStyle.Pill(selected), false))
            assertSame(SubjectMetrics.capsuleShape, subjectChipShape(SubjectChipStyle.Pill(selected), true))
        }
        assertEquals(3, SubjectChipAccessibilityLines)
    }

    // iOS SubjectScreenRoleTests.onlyTheSubjectRoleUsesAnIdentityWash
    @Test fun onlyTheSubjectRoleUsesAnIdentityWash() {
        assertFalse(SubjectScreenRole.Content.usesSubjectWash)
        assertFalse(SubjectScreenRole.Grouped.usesSubjectWash)
        assertTrue(SubjectScreenRole.SubjectWash.usesSubjectWash)
    }

    // iOS SubjectScreenRoleTests.rolesMapToTheCorrectBaseSurface
    @Test fun rolesMapToTheCorrectBaseSurface() {
        assertEquals(AppScreenSurfaceRole.Content, SubjectScreenRole.Content.baseSurface)
        assertEquals(AppScreenSurfaceRole.Grouped, SubjectScreenRole.Grouped.baseSurface)
        assertEquals(AppScreenSurfaceRole.Content, SubjectScreenRole.SubjectWash.baseSurface)
    }

    // iOS SubjectScreenRoleTests.contentBackdropPinsAllFourThemes
    @Test fun contentBackdropPinsAllFourThemes() {
        assertEquals(Color.White, ReaderTheme.Light.contentBackdrop)
        assertNotEquals(ReaderTheme.Light.cardBackdrop, ReaderTheme.Light.contentBackdrop)
        assertEquals(ReaderTheme.Sepia.cardBackdrop, ReaderTheme.Sepia.contentBackdrop)
        assertEquals(ReaderTheme.Dark.cardBackdrop, ReaderTheme.Dark.contentBackdrop)
        assertEquals("#16161B", hex(ReaderTheme.Dark.contentBackdrop))
        assertEquals(ReaderTheme.Oled.cardBackdrop, ReaderTheme.Oled.contentBackdrop)
        assertEquals("#000000", hex(ReaderTheme.Oled.contentBackdrop))
        for (theme in ReaderTheme.entries) {
            assertEquals(theme.contentBackdrop, theme.screenBackdrop(SubjectScreenRole.Content))
            assertEquals(theme.contentBackdrop, theme.screenBackdrop(SubjectScreenRole.SubjectWash))
            assertEquals(theme.cardBackdrop, theme.screenBackdrop(SubjectScreenRole.Grouped))
        }
    }

    // iOS SubjectScreenRoleTests.washGeometryMatchesTheSharedRule
    @Test fun washGeometryMatchesTheSharedRule() {
        assertEquals(380.dp, SubjectMetrics.defaultWashHeight)
        assertEquals(listOf(0f, 0.35f, 0.65f, 1f), SubjectWashGeometry.locations)
    }

    // iOS SubjectHeadingScrollCollapseTests.clampedOffsetPinsOverscrollAndStopsBeyondMaxTracked
    @Test fun clampedOffsetPinsOverscrollAndStopsBeyondMaxTracked() {
        assertEquals(0f, SubjectHeadingScrollCollapse.clampedOffset(-32f))
        assertEquals(0f, SubjectHeadingScrollCollapse.clampedOffset(0f))
        assertEquals(24f, SubjectHeadingScrollCollapse.clampedOffset(23.6f))
        assertEquals(60f, SubjectHeadingScrollCollapse.clampedOffset(60f))
        assertEquals(60f, SubjectHeadingScrollCollapse.clampedOffset(240f))
    }

    // iOS SubjectHeadingScrollCollapseTests.inlineTitleUsesHysteresisBandBetweenShowAndHideThresholds
    @Test fun inlineTitleUsesHysteresisBandBetweenShowAndHideThresholds() {
        val c = SubjectHeadingScrollCollapse
        assertFalse(c.showsInlineTitle(0f, previouslyVisible = false))
        assertFalse(c.showsInlineTitle(28f, previouslyVisible = false))
        assertFalse(c.showsInlineTitle(36f, previouslyVisible = false))
        assertTrue(c.showsInlineTitle(44f, previouslyVisible = false))

        assertTrue(c.showsInlineTitle(43f, previouslyVisible = true))
        assertTrue(c.showsInlineTitle(29f, previouslyVisible = true))
        assertFalse(c.showsInlineTitle(28f, previouslyVisible = true))
    }

    // iOS SubjectHeadingScrollCollapseTests.headingScaleAndOpacityShrinkIntoTheNavigationBar
    @Test fun headingScaleAndOpacityShrinkIntoTheNavigationBar() {
        val c = SubjectHeadingScrollCollapse
        assertEquals(1f, c.headingScale(0f))
        assertEquals(1f, c.headingScale(-10f))
        assertEquals(0.96f, c.headingScale(22f), 0.0001f)
        assertEquals(0.92f, c.headingScale(44f), 0.0001f)
        assertEquals(0.92f, c.headingScale(60f), 0.0001f)

        assertEquals(1f, c.headingOpacity(0f))
        assertEquals(1f, c.headingOpacity(12f))
        val mid = c.headingOpacity(31f)
        assertTrue(mid > 0f && mid < 1f)
        assertEquals(0f, c.headingOpacity(50f))
        assertEquals(0f, c.headingOpacity(60f))
    }

    // iOS HomeAccessibilityLayoutTests.softBreaksLeaveAFittingWordAndOpenATokenThatCannot
    @Test fun softBreaksLeaveAFittingWordAndOpenATokenThatCannot() {
        val zwsp = AccessibilitySoftBreak.ZERO_WIDTH_SPACE
        assertEquals("Chapters", AccessibilitySoftBreak.opportunities("Chapters"))
        assertEquals("New Chapters", AccessibilitySoftBreak.opportunities("New Chapters"))
        val subscriptions = AccessibilitySoftBreak.opportunities("Subscriptions")
        assertTrue(subscriptions.contains(zwsp))
        assertEquals("Subscriptions", subscriptions.replace(zwsp, ""))
        assertEquals("nine_${zwsp}of_${zwsp}wands", AccessibilitySoftBreak.opportunities("nine_of_wands"))
        // A character made of two UTF-16 units is never split.
        val emoji = AccessibilitySoftBreak.opportunities("📚📚📚📚📚📚📚📚📚")
        emoji.split(zwsp).forEach { assertEquals("📚", it) }
    }

    @Test fun oneWordTitlesShrinkToSixtyPercentInWholeAutoSizeSteps() {
        assertEquals(20.5f, oneWordMinimum(34f))
        assertEquals(17f, oneWordMinimum(28f))
        for (size in listOf(34f, 28f)) {
            val steps = (size - oneWordMinimum(size)) / 0.25f
            assertEquals(steps.toInt().toFloat(), steps)
        }
    }

    @Test fun typeRolesAreIosTextStylesAtTheDefaultSize() {
        val expected = mapOf(
            "largeTitle" to (34f to 41f), "title1" to (28f to 34f), "title2" to (22f to 28f),
            "title3" to (20f to 25f), "headline" to (17f to 22f), "body" to (17f to 22f),
            "callout" to (16f to 21f), "subheadline" to (15f to 20f), "footnote" to (13f to 18f),
            "caption1" to (12f to 16f), "caption2" to (11f to 13f)
        )
        assertEquals(expected.keys.toList(), KudosType.all.map { it.first })
        for ((name, style) in KudosType.all) {
            val (size, leading) = expected.getValue(name)
            assertEquals(name, size, style.fontSize.value)
            assertTrue(name, style.fontSize.isSp)
            assertEquals(name, leading, style.lineHeight.value)
            val weight = if (name == "headline") FontWeight.SemiBold else FontWeight.Normal
            assertEquals(name, weight, style.fontWeight)
        }
    }

    private fun hex(color: Color): String = "#%06X".format(color.toArgb() and 0xFFFFFF)
}
