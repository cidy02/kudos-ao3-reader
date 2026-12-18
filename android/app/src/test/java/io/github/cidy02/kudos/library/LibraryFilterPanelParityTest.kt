package io.github.cidy02.kudos.library

import android.app.Application
import androidx.compose.runtime.mutableStateOf
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsSelected
import androidx.compose.ui.test.hasAnyAncestor
import androidx.compose.ui.test.isDialog
import androidx.compose.ui.test.hasClickAction
import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.network.ao3.search.AO3Warning
import io.github.cidy02.kudos.ui.theme.KudosTheme
import io.github.cidy02.kudos.ui.theme.KudosThemeMode
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], application = Application::class, qualifiers = "en-rUS-w320dp-h760dp")
class LibraryFilterPanelParityTest {
    @get:Rule val compose = createComposeRule()

    private val works = listOf(
        SavedWork(title = "Quiet story", author = "Reader", wordCount = 500, workWarnings = listOf(AO3Warning.NO_WARNINGS.title)),
        SavedWork(
            title = "Tragedy", author = "Reader", wordCount = 75000, workTags = listOf("Angst"), workFreeforms = listOf("Angst"),
            workWarnings = listOf(AO3Warning.DEATH.title)
        )
    )
    private val open = mutableStateOf(true)
    private val applied = mutableStateOf(LibraryFilterState())

    private fun show(matchingItems: List<LibraryDisplayItem>? = null) {
        compose.setContent {
            KudosTheme(KudosThemeMode.Light) {
                if (open.value) {
                    LibraryFilterPanel(
                        filters = applied.value, sort = LibrarySort.Natural,
                        userTags = emptyList(), collections = emptyList(),
                        onFiltersChange = { applied.value = it }, onSortChange = {},
                        onApply = { open.value = false }, onClear = { applied.value = LibraryFilterState() },
                        onDismiss = { open.value = false }, works = works, matchingItems = matchingItems
                    )
                }
            }
        }
    }

    @Test fun warningsHaveSeparateGroupsAndSymbolCardsCycleInclusionAndExclusion() {
        show()
        val headings = compose.onAllNodes(hasText("Overall") or hasText("Content")).fetchSemanticsNodes()
        assertEquals(listOf("Overall", "Content"), headings.map { it.config[SemanticsProperties.Text].single().text })
        compose.onNodeWithText("Overall").performScrollTo().assertIsDisplayed()
        compose.onNodeWithText("Content").performScrollTo().assertIsDisplayed()

        val warning = AO3Warning.NO_WARNINGS
        val card = compose.onNodeWithContentDescription(warning.title)
        card.performScrollTo().performClick()
        compose.onNode(hasContentDescription(warning.title) and state("Included")).performScrollTo().assertIsDisplayed()
        compose.onNodeWithText("Show 1 Work").assertIsDisplayed()
        card.performClick()
        compose.onNode(hasContentDescription(warning.title) and state("Excluded")).performScrollTo().assertIsDisplayed()
        compose.onNodeWithText("Show 1 Work").performClick()
        assertEquals(setOf(warning.title), applied.value.excludedWarnings)
    }

    @Test fun selectedAndExcludedTagLabelsAndLengthPresetsAreStagedUntilShowWorks() {
        show()
        compose.onNodeWithText("Tags and creators").performScrollTo().assertIsDisplayed()
        compose.onNodeWithText("Additional Tags").performScrollTo().performClick()
        compose.onNode(hasText("Angst") and hasAnyAncestor(isDialog()) and
            SemanticsMatcher.keyIsDefined(SemanticsProperties.Selected)).performClick()
        compose.onNodeWithContentDescription("Done").performClick()
        compose.onNode(hasText("Angst") and state("Included") and !hasClickAction()).performScrollTo().assertIsDisplayed()
        compose.onNodeWithText("Exclude Tags").performScrollTo().performClick()
        compose.onNode(hasText("Angst") and hasAnyAncestor(isDialog()) and
            SemanticsMatcher.keyIsDefined(SemanticsProperties.Selected)).performClick()
        compose.onNodeWithContentDescription("Done").performClick()
        compose.onNode(hasText("Angst") and state("Excluded") and !hasClickAction()).performScrollTo().assertIsDisplayed()
        compose.onNodeWithText("Length and status").performScrollTo().assertIsDisplayed()
        val length = compose.onNodeWithContentDescription("50k+ word length preset")
        length.performScrollTo().performClick()
        length.performScrollTo().assertIsSelected()
        assertEquals(LibraryFilterState(), applied.value)
        compose.onNodeWithContentDescription("Cancel").performClick()
        compose.runOnIdle { open.value = true }
        compose.onNodeWithText("Show 2 Works").assertIsDisplayed()
        length.performScrollTo().performClick()
        compose.onNodeWithText("Show 1 Work").performClick()
        assertEquals("50000", applied.value.wordsFrom)
    }

    @Test fun obscuredWorksCountWithoutContributingTheirFacetLabels() {
        show(listOf(
            LibraryDisplayItem(LibraryWorkListItem(works[0]), LibraryPrivacyVisibility.Visible),
            LibraryDisplayItem(LibraryWorkListItem(works[1]), LibraryPrivacyVisibility.Obscured)
        ))
        compose.onNodeWithText("Show 2 Works").assertIsDisplayed()
        compose.onNodeWithText("Additional Tags").performScrollTo().performClick()
        compose.onNodeWithText("Your Library has no additional tags yet.").assertIsDisplayed()
        compose.onNodeWithText("Angst").assertDoesNotExist()
    }

    /** LIB-3: iOS `LibraryFacet.authors`, its own group under Sort and Rating, offered from uncovered works only. */
    @Test fun authorsGroupOffersOnlyUncoveredBylinesAndStagesTheSelection() {
        val open = SavedWork(title = "Open", author = "Open Writer, Second Hand", ao3WorkID = 41)
        val covered = SavedWork(title = "Covered", author = "ZZQ Hidden Writer 7735", rating = "Explicit")
        show(listOf(
            LibraryDisplayItem(LibraryWorkListItem(open), LibraryPrivacyVisibility.Visible),
            LibraryDisplayItem(LibraryWorkListItem(covered), LibraryPrivacyVisibility.Obscured)
        ))
        compose.onNodeWithText("Show 2 Works").assertIsDisplayed()
        val headings = compose.onAllNodes(
            hasText("Authors") or hasText("Categories") or hasText("Tags and creators"), useUnmergedTree = true
        ).fetchSemanticsNodes().map { it.config[SemanticsProperties.Text].single().text }
        assertEquals(listOf("Authors", "Authors", "Categories", "Tags and creators"), headings)
        // The group's heading reads "Authors" too: the row is the second.
        compose.onAllNodesWithText("Authors")[1].performScrollTo().performClick()
        compose.onAllNodes(hasText("ZZQ Hidden Writer 7735")).assertCountEquals(0)
        compose.onNode(hasText("Second Hand") and hasAnyAncestor(isDialog()) and
            SemanticsMatcher.keyIsDefined(SemanticsProperties.Selected)).assertExists()
        compose.onNode(hasText("Open Writer") and hasAnyAncestor(isDialog()) and
            SemanticsMatcher.keyIsDefined(SemanticsProperties.Selected)).performClick()
        compose.onNodeWithContentDescription("Done").performClick()
        compose.onNode(hasText("Open Writer") and state("Included") and !hasClickAction()).performScrollTo().assertIsDisplayed()
        assertEquals(LibraryFilterState(), applied.value)
        compose.onNodeWithText("Show 1 Work").performClick()
        assertEquals(setOf("Open Writer"), applied.value.authors)
    }

    private fun state(value: String) = SemanticsMatcher.expectValue(SemanticsProperties.StateDescription, value)
}
