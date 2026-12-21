package io.github.cidy02.kudos.search

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * FIND-3: the filter tag picker's autocomplete, mirroring iOS
 * `KudosTests/TagAutocompleteTests.swift` `TagAutocompleteBehaviorTests` (the
 * `TagPickerAutocompleteController` cases, T-665). Virtual time stands in for iOS's sleep gate;
 * the fetch is a fake, so nothing reaches AO3.
 */
@OptIn(ExperimentalCoroutinesApi::class)
class FilterTagAutocompleteControllerTest {
    private data class Call(val kind: String, val term: String, val fandoms: List<String>)

    // The test scope itself, not backgroundScope: advanceUntilIdle does not wait for background work.

    private fun TestScope.controller(
        calls: MutableList<Call>,
        answer: suspend (Call) -> List<String>? = { listOf("James T. Kirk") }
    ) = FilterTagAutocompleteController(this) { kind, term, fandoms ->
        val call = Call(kind, term, fandoms)
        calls += call
        answer(call)
    }

    /** iOS pickerEnforcesTwoCharacterFloor. */
    @Test fun pickerEnforcesTwoCharacterFloor() = runTest {
        val calls = mutableListOf<Call>()
        val autocomplete = controller(calls)
        for (tooShort in listOf("", "   ", "k", " k ", "\tk\n", "😀")) {
            autocomplete.update(tooShort, "character", listOf("Star Trek"))
            advanceUntilIdle()
            assertFalse(autocomplete.isSearching)
            assertTrue(autocomplete.results.isEmpty())
        }
        assertTrue(calls.isEmpty())

        // Two trimmed characters pass the floor, wait 300 ms, and carry the fandoms through.
        autocomplete.update("  ki  ", "character", listOf("Star Trek"))
        assertTrue(autocomplete.isSearching)
        advanceTimeBy(FilterTagAutocompleteController.DEBOUNCE_MILLIS - 1)
        runCurrent()
        assertTrue(calls.isEmpty())
        advanceTimeBy(1)
        runCurrent()
        assertFalse(autocomplete.isSearching)
        assertEquals(listOf("James T. Kirk"), autocomplete.results)
        assertEquals(listOf(Call("character", "ki", listOf("Star Trek"))), calls)

        // Deleting back below two characters clears the results without asking.
        autocomplete.update("k", "character", listOf("Star Trek"))
        advanceUntilIdle()
        assertFalse(autocomplete.isSearching)
        assertTrue(autocomplete.results.isEmpty())
        assertEquals(1, calls.size)
    }

    /** iOS pickerDebouncesAndCancelsSupersededTermBeforeFetching. */
    @Test fun pickerDebouncesAndCancelsSupersededTermBeforeFetching() = runTest {
        val calls = mutableListOf<Call>()
        val autocomplete = controller(calls) { listOf("Result for ${it.term}") }
        autocomplete.update("ki", "character", listOf("Star Trek"))
        advanceTimeBy(200)
        runCurrent()
        assertTrue(calls.isEmpty())
        // The term changes before the wait ends: "ki" is never asked.
        autocomplete.update("kir", "character", listOf("Star Trek"))
        advanceUntilIdle()
        assertEquals(listOf(Call("character", "kir", listOf("Star Trek"))), calls)
        assertEquals(listOf("Result for kir"), autocomplete.results)
        assertFalse(autocomplete.isSearching)
    }

    /** iOS pickerCancelsInFlightRequestWhenTermChanges. */
    @Test fun pickerCancelsInFlightRequestWhenTermChanges() = runTest {
        val calls = mutableListOf<Call>()
        val firstGate = CompletableDeferred<Unit>()
        var firstCancelled = false
        val fandoms = listOf("Star Trek", "Star Trek (2009 Reboot)")
        val autocomplete = controller(calls) { call ->
            if (call.term == "ki") {
                try {
                    firstGate.await()
                } catch (cancelled: CancellationException) {
                    firstCancelled = true
                    throw cancelled
                }
            }
            listOf("Match: ${call.term}")
        }
        autocomplete.update("ki", "relationship", fandoms)
        advanceTimeBy(FilterTagAutocompleteController.DEBOUNCE_MILLIS)
        runCurrent()
        assertEquals(1, calls.size) // "ki" is in flight

        autocomplete.update("sp", "relationship", fandoms)
        runCurrent()
        assertTrue(firstCancelled)
        firstGate.complete(Unit)
        advanceUntilIdle()
        assertEquals(listOf(Call("relationship", "ki", fandoms), Call("relationship", "sp", fandoms)), calls)
        assertEquals(listOf("Match: sp"), autocomplete.results)
        assertFalse(autocomplete.isSearching)
    }

    /** iOS pickerCancelStopsPendingSearch: closing the picker asks nothing more. */
    @Test fun pickerCancelStopsPendingSearch() = runTest {
        val calls = mutableListOf<Call>()
        val autocomplete = controller(calls) { listOf("Unexpected") }
        autocomplete.update("ki", "character", listOf("Star Trek"))
        advanceTimeBy(100)
        autocomplete.cancel()
        advanceUntilIdle()
        assertFalse(autocomplete.isSearching)
        assertTrue(calls.isEmpty())
        assertTrue(autocomplete.results.isEmpty())
    }

    /** iOS `onChange(of: fandomContext)`: new fandoms ask again, scoped to them. */
    @Test fun changedFandomsAskAgainForTheSameTerm() = runTest {
        val calls = mutableListOf<Call>()
        val autocomplete = controller(calls)
        autocomplete.update("ki", "character", listOf("Star Trek"))
        advanceUntilIdle()
        autocomplete.update("ki", "character", listOf("Star Trek", "Star Wars"))
        advanceUntilIdle()
        assertEquals(listOf(Call("character", "ki", listOf("Star Trek")),
            Call("character", "ki", listOf("Star Trek", "Star Wars"))), calls)
    }

    /** iOS: a failed answer shows as no results and stops the placeholder. */
    @Test fun aFailedAnswerShowsNoResults() = runTest {
        val calls = mutableListOf<Call>()
        var fail = false
        val autocomplete = controller(calls) { if (fail) null else listOf("Fluff") }
        autocomplete.update("fl", "freeform", emptyList())
        advanceUntilIdle()
        assertEquals(listOf("Fluff"), autocomplete.results)
        fail = true
        autocomplete.update("flu", "freeform", emptyList())
        advanceUntilIdle()
        assertTrue(autocomplete.results.isEmpty())
        assertFalse(autocomplete.isSearching)
        // Names AO3 spelled earlier stay known for casing.
        assertEquals(listOf("Fluff"), autocomplete.seenNames)
    }

    @Test fun eligibleTermTrimsAndNeedsTwoCharacters() {
        assertNull(FilterTagAutocompleteController.eligibleTerm(" k "))
        assertNull(FilterTagAutocompleteController.eligibleTerm("\u00a0k\u3000"))
        assertEquals("ki", FilterTagAutocompleteController.eligibleTerm("  ki\n"))
        assertEquals("星星", FilterTagAutocompleteController.eligibleTerm("星星"))
    }

    /** iOS TagPickerCopy.resultsSectionHeader. */
    @Test fun resultsHeaderNamesTheAskedTerm() {
        assertEquals("Results", filterTagResultsHeader(""))
        assertEquals("Results", filterTagResultsHeader("   "))
        assertEquals("Matching “ki”", filterTagResultsHeader(" ki "))
    }
}

/**
 * FIND-3 free text kept (an Android extra) but spelled as AO3 spells it. Mirrors iOS
 * `KudosTests/AO3TagAutocompleteTests.swift` (`aTermNoSuggestionMatchesIsOfferedOnItsOwnRow`,
 * `aTermASuggestionAlreadyIsNeverDuplicated`, `aTermAlreadyChosenIsNotOfferedAgain`,
 * `aTermWithNoSuggestionsAtAllStillPosts`).
 */
class FilterTagPickerRowsTest {
    @Test fun aTypedNameNoSuggestionMatchesIsOfferedOnItsOwnRow() {
        assertEquals(listOf("Fluffy", "Fluff"),
            filterTagPickerRows(listOf("Fluffy"), emptyList(), listOf("Fluff"), emptyList(), emptyList()))
    }

    @Test fun aTypedNameASuggestionAlreadyIsTakenInAO3sSpellingOnce() {
        assertEquals(listOf("Fluff", "Fluff and Angst"),
            filterTagPickerRows(listOf("fluff"), emptyList(), listOf("Fluff", "Fluff and Angst"), emptyList(), emptyList()))
    }

    @Test fun anEarlierTagInTheListKeepsTheSpellingAO3AnsweredBefore() {
        // "time travel, fl": the current answer is for "fl"; "Time Travel" was answered earlier.
        assertEquals(listOf("Time Travel", "fl", "Fluff"),
            filterTagPickerRows(listOf("time travel", "fl"), emptyList(), listOf("Fluff"),
                ao3Spellings = listOf("Time Travel", "Time Travel Fix-It"), selected = emptyList()))
    }

    @Test fun aTypedNameAlreadyChosenIsNotOfferedAgain() {
        assertEquals(listOf("Angst"),
            filterTagPickerRows(listOf("doctor who"), emptyList(), listOf("Angst"), emptyList(), listOf("Doctor Who")))
    }

    @Test fun aTypedNameWithNoSuggestionsAtAllStaysAsTyped() {
        assertEquals(listOf("my own tag"),
            filterTagPickerRows(listOf("my own tag"), emptyList(), emptyList(), emptyList(), emptyList()))
    }

    @Test fun libraryNamesTakeAO3sSpellingAndAreNotRepeated() {
        assertEquals(listOf("Na", "Naruto Uzumaki"),
            filterTagPickerRows(listOf("Na"), listOf("naruto uzumaki"), listOf("Naruto Uzumaki"), emptyList(), emptyList()))
    }

    @Test fun aWronglyCasedChosenTagStillLetsAO3sSpellingBeAdded() {
        assertEquals(listOf("Fluff"),
            filterTagPickerRows(listOf("fluff"), emptyList(), listOf("Fluff"), emptyList(), listOf("fluff")))
    }
}
