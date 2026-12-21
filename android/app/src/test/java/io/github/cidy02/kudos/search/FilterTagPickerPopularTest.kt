package io.github.cidy02.kudos.search

import androidx.compose.runtime.*
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createComposeRule
import io.github.cidy02.kudos.network.ao3.*
import io.github.cidy02.kudos.network.ao3.search.AO3TagAutocompleteRepository
import io.github.cidy02.kudos.ui.theme.KudosTheme
import io.github.cidy02.kudos.ui.theme.KudosThemeMode
import okhttp3.HttpUrl.Companion.toHttpUrl
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class FilterTagPickerPopularTest {
    @get:Rule val compose = createComposeRule()

    /** FIND-3, iOS pickerEnforcesTwoCharacterFloor (T-665): one character asks AO3 nothing. */
    @Test fun oneCharacterAsksNothingAndTwoReachTheAutocompleteClient() {
        val urls = java.util.concurrent.CopyOnWriteArrayList<String>()
        val repository = AO3TagAutocompleteRepository(object : AO3Client {
            override suspend fun get(url: String, headers: Map<String, String>): AO3Result<AO3HttpResponse> {
                urls += url
                return AO3Result.Success(AO3HttpResponse(url, 200, emptyMap(), "[]"))
            }
        })
        compose.setContent { KudosTheme(KudosThemeMode.Light) {
            FilterTagRow("Fandoms", "fandom", "", "", emptyList(), repository, emptyList(), { _, _ -> })
        } }
        compose.onNodeWithText("Fandoms").performClick()
        compose.onNode(hasSetTextAction()).performTextInput("A")
        compose.onNodeWithContentDescription("Searching…").assertDoesNotExist()
        val askedForOne = runCatching { compose.waitUntil(1_500) { urls.isNotEmpty() } }.isSuccess
        assertFalse(askedForOne)
        assertTrue(urls.isEmpty())
        compose.onNode(hasSetTextAction()).performTextInput("b")
        compose.waitUntil(5_000) { urls.any { it.contains("term=Ab") } }
        assertEquals(1, urls.size)
        assertTrue(urls.single().contains("/autocomplete/fandom?"))
    }

    /**
     * FIND-3: with a fandom chosen, Characters asks AO3's fandom-scoped route (iOS
     * `autocompleteURL(kind:term:fandoms:)`), and a typed name is added in AO3's spelling.
     */
    @Test fun charactersAskTheChosenFandomAndTypedNamesTakeAO3sSpelling() {
        val urls = java.util.concurrent.CopyOnWriteArrayList<String>()
        val repository = AO3TagAutocompleteRepository(object : AO3Client {
            override suspend fun get(url: String, headers: Map<String, String>): AO3Result<AO3HttpResponse> {
                urls += url
                val body = if ("/autocomplete/" in url) """[{"id":"James T. Kirk","name":"James T. Kirk"}]""" else "<html></html>"
                return AO3Result.Success(AO3HttpResponse(url, 200, emptyMap(), body))
            }
        })
        var included by mutableStateOf("")
        compose.setContent { KudosTheme(KudosThemeMode.Light) {
            FilterTagRow("Characters", "character", included, "", emptyList(), repository,
                fandomContext = listOf("Star Trek"), onChange = { yes, _ -> included = yes })
        } }
        compose.onNodeWithText("Characters").performClick()
        compose.onNode(hasSetTextAction()).performTextInput("james t. kirk")
        compose.waitUntil(5_000) {
            compose.onAllNodesWithText("James T. Kirk").fetchSemanticsNodes().isNotEmpty()
        }
        val asked = urls.map { it.toHttpUrl() }.filter { it.encodedPath.startsWith("/autocomplete/") }
        assertEquals(1, asked.size)
        assertEquals("/autocomplete/character_in_fandom", asked.single().encodedPath)
        assertEquals("Star Trek", asked.single().queryParameter("fandom"))
        assertEquals("james t. kirk", asked.single().queryParameter("term"))
        // Only the field still holds the reader's casing: the row is AO3's.
        assertEquals(1, compose.onAllNodesWithText("james t. kirk").fetchSemanticsNodes().size)
        compose.onNodeWithText("James T. Kirk").performClick()
        assertEquals("James T. Kirk", included)
    }

    @Test fun anOutstandingTagSearchShowsTheSharedPlaceholder() {
        val pending = kotlinx.coroutines.CompletableDeferred<Unit>()
        val repository = AO3TagAutocompleteRepository(object : AO3Client {
            override suspend fun get(url: String, headers: Map<String, String>): AO3Result<AO3HttpResponse> {
                pending.await()
                return AO3Result.Success(AO3HttpResponse(url, 200, emptyMap(), "[]"))
            }
        })
        compose.setContent { KudosTheme(KudosThemeMode.Light) {
            FilterTagRow("Fandoms", "fandom", "", "", emptyList(), repository, emptyList(), { _, _ -> })
        } }
        compose.onNodeWithText("Fandoms").performClick()
        compose.onNode(hasSetTextAction()).performTextInput("Ab")
        compose.onNodeWithContentDescription("Searching…").assertExists()
        compose.onNodeWithText("Searching…").assertDoesNotExist()
        pending.complete(Unit)
    }

    @Test fun emptyFandomQueryKeepsSelectedStatesAndWaitsForTypingToSuggest() {
        var included by mutableStateOf("Doctor Who")
        var excluded by mutableStateOf("Star Wars")
        compose.setContent {
            KudosTheme(KudosThemeMode.Light) {
                FilterTagRow("Fandoms", "fandom", included, excluded, listOf("Naruto"), null, emptyList(),
                    onChange = { yes, no -> included = yes; excluded = no })
            }
        }
        compose.onNodeWithText("Fandoms").performClick()
        compose.onNodeWithText("SELECTED").assertExists()
        compose.onNodeWithText("RESULTS").assertExists()
        compose.onNodeWithText("Type above to search AO3 fandoms.").assertExists()
        compose.onNodeWithText("Naruto").assertDoesNotExist()
        compose.onNode(hasText("Doctor Who") and SemanticsMatcher.expectValue(
            androidx.compose.ui.semantics.SemanticsProperties.StateDescription, "Included")).assertExists()
        compose.onNode(hasText("Star Wars") and SemanticsMatcher.expectValue(
            androidx.compose.ui.semantics.SemanticsProperties.StateDescription, "Excluded")).assertExists()
        compose.onNode(hasSetTextAction()).performTextInput("Naru")
        // Below the Selected rows; the default Robolectric screen is too short to draw it unscrolled.
        compose.onNode(hasScrollToNodeAction()).performScrollToNode(hasText("Naruto"))
        compose.onNodeWithText("Naruto").assertExists().performClick()
        assertEquals("Doctor Who, Naruto", included)
        assertEquals("Star Wars", excluded)
    }

    /** A86: after a comma the next tag is empty, so the library's fandoms wait for typing, as when the field is empty. */
    @Test fun aTrailingCommaWaitsForTheNextTagBeforeSuggesting() {
        compose.setContent {
            KudosTheme(KudosThemeMode.Light) {
                FilterTagRow("Fandoms", "fandom", "", "", listOf("Naruto"), null, emptyList(), onChange = { _, _ -> })
            }
        }
        compose.onNodeWithText("Fandoms").performClick()
        compose.onNode(hasSetTextAction()).performTextInput("Doctor Who, ")
        compose.onNodeWithText("Naruto").assertDoesNotExist()
        compose.onNode(hasSetTextAction()).performTextInput("Na")
        compose.onNode(hasScrollToNodeAction()).performScrollToNode(hasText("Naruto"))
        compose.onNodeWithText("Naruto").assertExists()
    }

    @Test fun emptyNonFandomQueryExplainsHowToGetPopularTags() {
        var kind by mutableStateOf("character")
        compose.setContent {
            KudosTheme(KudosThemeMode.Light) {
                FilterTagRow("Characters", kind, "", "", emptyList(), null, emptyList(), { _, _ -> })
            }
        }
        compose.onNodeWithText("Characters").performClick()
        compose.onNodeWithText("Type above to search AO3 characters.").assertExists()
        val hint = "Choose a fandom to see its most-used characters here."
        compose.onNodeWithText(hint).assertExists()
        compose.onNode(hasSetTextAction()).performTextInput("Leia")
        compose.onNodeWithText(hint).assertDoesNotExist()
        compose.onNode(hasSetTextAction()).performTextClearance()
        compose.runOnIdle { kind = "fandom" }
        compose.onNodeWithText(hint).assertDoesNotExist()
    }

    @Test fun openingShowsPopularTagsAndCyclesWithoutAnotherRead() {
        val urls = mutableListOf<String>()
        val repository = AO3TagAutocompleteRepository(object : AO3Client {
            override suspend fun get(url: String, headers: Map<String, String>): AO3Result<AO3HttpResponse> {
                urls += url
                return AO3Result.Success(AO3HttpResponse(url, 200, emptyMap(),
                    "<label><input type='checkbox' name='include_work_search[character_ids][]'>Leia (42)</label>"))
            }
        })
        var included by mutableStateOf("")
        var excluded by mutableStateOf("")
        compose.setContent {
            KudosTheme(KudosThemeMode.Light) {
                FilterTagRow("Characters", "character", included, excluded, emptyList(), repository,
                    fandomContext = listOf("Star Wars"), onChange = { yes, no -> included = yes; excluded = no })
            }
        }
        assertTrue(urls.isEmpty())
        compose.onNodeWithText("Characters").performClick()
        compose.waitUntil(10_000) { compose.onAllNodesWithText("Leia").fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithText("POPULAR IN STAR WARS").assertExists() // SubjectFieldLabel draws capitals
        compose.onNodeWithText("Choose a fandom to see its most-used characters here.").assertDoesNotExist()
        compose.onNodeWithText("Leia").performClick()
        assertEquals("Leia", included)
        val capsule = compose.onNodeWithContentDescription("Included: Leia")
        val actions = capsule.fetchSemanticsNode().config[androidx.compose.ui.semantics.SemanticsActions.CustomActions]
        assertEquals(listOf("Cycle tag"), actions.map { it.label })
        compose.runOnIdle { assertTrue(actions.single().action()) }
        assertEquals("Leia", excluded)
        // Cycle back to included before testing the ordinary row's tap.
        compose.onAllNodesWithText("Leia").onLast().performClick()
        compose.onAllNodesWithText("Leia").onLast().performClick()
        // The selected section and underlying form both carry it; act on the sheet's first row.
        compose.onAllNodesWithText("Leia").onLast().performClick()
        assertEquals("Leia", excluded)
        compose.onAllNodesWithText("Leia").onLast().performClick()
        assertEquals("", included); assertEquals("", excluded)
        assertEquals(1, urls.size)
    }
}
