package io.github.cidy02.kudos.network.ao3.search

import io.github.cidy02.kudos.network.ao3.AO3Client
import io.github.cidy02.kudos.network.ao3.AO3Clock
import io.github.cidy02.kudos.network.ao3.AO3Delay
import io.github.cidy02.kudos.network.ao3.AO3HttpResponse
import io.github.cidy02.kudos.network.ao3.AO3NetworkConfig
import io.github.cidy02.kudos.network.ao3.AO3RequestCoordinator
import io.github.cidy02.kudos.network.ao3.AO3Result
import io.github.cidy02.kudos.network.ao3.OkHttpAO3Client
import kotlinx.coroutines.test.runTest
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * FIND-3: AO3's tag-autocomplete addresses, mirroring iOS `KudosTests/TagAutocompleteTests.swift`
 * (`TagAutocompleteTests` and `TagAutocompleteBehaviorTests`, T-665). Every request below is
 * answered by a fake; nothing reaches AO3.
 */
class AO3TagAutocompleteScopeTest {
    private fun url(kind: String, term: String, fandoms: List<String> = emptyList()): HttpUrl {
        val address = AO3TagAutocompleteRepository.autocompleteUrl(kind, term, fandoms)
        assertNotNull("expected an address for $kind / '$term'", address)
        return address!!.toHttpUrl()
    }

    private fun query(url: HttpUrl): Map<String, String?> =
        url.queryParameterNames.associateWith { url.queryParameter(it) }

    /** iOS everyTagKindHitsItsOwnLiveAO3Endpoint. */
    @Test fun everyTagKindHitsItsOwnAO3Endpoint() {
        for (kind in listOf("fandom", "character", "relationship", "freeform", "tag")) {
            val address = url(kind, "time")
            assertEquals("/autocomplete/$kind", address.encodedPath)
            assertEquals("archiveofourown.org", address.host)
            assertEquals("https", address.scheme)
        }
    }

    /** iOS theSearchTermUsesAO3sOwnParameterName. */
    @Test fun theSearchTermUsesAO3sOwnParameterName() {
        assertEquals(mapOf("term" to "time travel"), query(url("freeform", "time travel")))
    }

    /** iOS aBlankTermMakesNoRequest. */
    @Test fun aBlankTermMakesNoAddress() {
        for (blank in listOf("", "   ", "\n\t")) {
            assertNull(AO3TagAutocompleteRepository.autocompleteUrl("fandom", blank))
            assertNull(AO3TagAutocompleteRepository.autocompleteUrl("character", blank, listOf("Star Trek")))
        }
    }

    /** iOS surroundingWhitespaceIsTrimmedRatherThanSent. */
    @Test fun surroundingWhitespaceIsTrimmedRatherThanSent() {
        assertEquals(mapOf("term" to "naruto"), query(url("character", "  naruto  ")))
    }

    /** iOS tagNamesNeedingEscapingSurviveTheRoundTrip. */
    @Test fun tagNamesNeedingEscapingSurviveTheRoundTrip() {
        assertEquals(mapOf("term" to "Steve & Tony/Bucky"), query(url("relationship", "Steve & Tony/Bucky")))
    }

    /** iOS singleFandomScopesCharacterAndRelationshipEndpoints. */
    @Test fun singleFandomScopesCharacterAndRelationshipEndpoints() {
        val character = url("character", "ki", listOf("Star Trek"))
        assertEquals("/autocomplete/character_in_fandom", character.encodedPath)
        assertEquals("archiveofourown.org", character.host)
        assertEquals(mapOf("term" to "ki", "fandom" to "Star Trek"), query(character))

        val relationship = url("relationship", "sp", listOf("Star Trek"))
        assertEquals("/autocomplete/relationship_in_fandom", relationship.encodedPath)
        assertEquals(mapOf("term" to "sp", "fandom" to "Star Trek"), query(relationship))
    }

    /** iOS twoFandomsWithSpacesAmpersandSlashAndPlusEncodeSafely. */
    @Test fun twoFandomsWithSpacesAmpersandSlashAndPlusEncodeSafely() {
        val address = url("character", "ar", listOf("Dungeons & Dragons", "Fate/stay night"))
        assertEquals("/autocomplete/character_in_fandom", address.encodedPath)
        // `&` and the space are percent-encoded, so `&` never splits `fandom` into a second parameter.
        val raw = address.encodedQuery.orEmpty()
        assertTrue(raw, raw.contains("Dungeons%20%26%20Dragons"))
        assertEquals(mapOf("term" to "ar", "fandom" to "Dungeons & Dragons,Fate/stay night"), query(address))

        // `+` must travel as `%2B`, or Rack/Rails reads it as a space.
        val plus = url("relationship", "a+b", listOf("Love+Plus", "  Love+plus  "))
        val plusRaw = plus.encodedQuery.orEmpty()
        assertTrue(plusRaw, plusRaw.contains("term=a%2Bb"))
        assertTrue(plusRaw, plusRaw.contains("fandom=Love%2BPlus"))
        assertEquals(mapOf("term" to "a+b", "fandom" to "Love+Plus"), query(plus))
    }

    /** iOS unscopedFallbackWhenNoFandomChosenOrKindHasNoScopedRoute. */
    @Test fun unscopedFallbackWhenNoFandomChosenOrKindHasNoScopedRoute() {
        for (empty in listOf(emptyList(), listOf("", "   ", "\n"), listOf(" , "))) {
            val character = url("character", "ki", empty)
            assertEquals("/autocomplete/character", character.encodedPath)
            assertEquals(mapOf("term" to "ki"), query(character))
            val relationship = url("relationship", "sp", empty)
            assertEquals("/autocomplete/relationship", relationship.encodedPath)
            assertEquals(mapOf("term" to "sp"), query(relationship))
        }
        // Fandom, Additional Tags and Tag have no `*_in_fandom` route in otwarchive.
        for (kind in listOf("fandom", "freeform", "tag")) {
            val address = url(kind, "fl", listOf("Star Trek"))
            assertEquals("/autocomplete/$kind", address.encodedPath)
            assertEquals(mapOf("term" to "fl"), query(address))
        }
    }

    /** iOS `normalizedAutocompleteFandoms`: comma lists split, blanks dropped, first spelling kept. */
    @Test fun chosenFandomsAreSplitTrimmedAndDeduplicatedIgnoringCase() {
        assertEquals(listOf("Star Trek", "Star Wars"),
            AO3TagAutocompleteRepository.normalizedAutocompleteFandoms(
                listOf(" Star Trek ", "star trek, Star Wars", "", " , ")))
    }

    /** iOS `TagPickerAutocompleteController.eligibleTerm` counts characters, not UTF-16 units. */
    @Test fun termLengthCountsCharactersAsAReaderDoes() {
        assertEquals(1, AO3TagAutocompleteRepository.autocompleteTermLength("😀"))
        assertEquals(1, AO3TagAutocompleteRepository.autocompleteTermLength("e\u0301"))
        assertEquals(2, AO3TagAutocompleteRepository.autocompleteTermLength("星星"))
    }

    @Test fun searchAsksScopedRouteAndWritingNeverIs() = runTest {
        val urls = mutableListOf<String>()
        val client = object : AO3Client {
            override suspend fun get(url: String, headers: Map<String, String>): AO3Result<AO3HttpResponse> {
                urls += url
                return AO3Result.Success(AO3HttpResponse(url, 200, emptyMap(),
                    """[{"id":"James T. Kirk","name":"James T. Kirk"}]"""))
            }
        }
        val repository = AO3TagAutocompleteRepository(client)
        // Below the two-character gate nothing is asked, scoped or not.
        assertEquals(emptyList<String>(),
            (repository.autocomplete("character", " k ", fandoms = listOf("Star Trek")) as AO3Result.Success).value)
        assertEquals(emptyList<String>(), (repository.autocomplete("character", "😀") as AO3Result.Success).value)
        assertTrue(urls.isEmpty())

        val names = repository.autocomplete("character", "ki", fandoms = listOf("Star Trek"))
        assertEquals(listOf("James T. Kirk"), (names as AO3Result.Success).value)
        assertEquals("/autocomplete/character_in_fandom", urls.last().toHttpUrl().encodedPath)
        assertEquals("Star Trek", urls.last().toHttpUrl().queryParameter("fandom"))

        // The writing tag editor (iOS AO3TagAutocomplete.suggest) stays unscoped.
        repository.editorAutocomplete("character", "k")
        assertEquals("/autocomplete/character", urls.last().toHttpUrl().encodedPath)
        assertNull(urls.last().toHttpUrl().queryParameter("fandom"))
        assertEquals(2, urls.size)
    }

    /** iOS clientScopedAutocompleteRequestsScopedEndpointPacesAndParsesJSON. */
    @Test fun clientScopedAutocompleteRequestsScopedEndpointPacesAndParsesJSON() = runTest {
        val clock = Find3Clock()
        val waits = Find3AdvancingDelay(clock)
        val starts = mutableListOf<Long>()
        val paths = mutableListOf<String>()
        val type = "application/json; charset=utf-8".toMediaType()
        // An application interceptor answers every call itself: no socket is opened.
        val stack = OkHttpClient.Builder().addInterceptor { chain ->
            starts += clock.now
            paths += chain.request().url.encodedPath
            Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(200).message("OK")
                .body("""[{"id":"James T. Kirk","name":"James T. Kirk"},{"id":"Nyota Uhura","name":"Nyota Uhura"}]"""
                    .toResponseBody(type)).build()
        }.build()
        val config = AO3NetworkConfig(minDelayBetweenRequestsMillis = 600, maxConcurrentRequests = 1)
        val client = OkHttpAO3Client(stack, config, coordinator = AO3RequestCoordinator(config, clock, waits))
        val repository = AO3TagAutocompleteRepository(client)

        val first = repository.autocomplete("character", "ki", fandoms = listOf("Star Trek"))
        assertEquals(listOf("James T. Kirk", "Nyota Uhura"), (first as AO3Result.Success).value)
        // A second request at once waits its turn in the shared pacer.
        repository.autocomplete("relationship", "sp", fandoms = listOf("Star Trek", "Star Trek (2009 Reboot)"))

        assertEquals(listOf("/autocomplete/character_in_fandom", "/autocomplete/relationship_in_fandom"), paths)
        assertEquals(listOf(0L, 600L), starts)
        assertEquals(listOf(600L), waits.delays)
    }
}

private class Find3Clock : AO3Clock {
    var now = 0L
    override fun nowMillis(): Long = now
}

private class Find3AdvancingDelay(private val clock: Find3Clock) : AO3Delay {
    val delays = mutableListOf<Long>()
    override suspend fun delay(millis: Long) {
        delays += millis
        clock.now += millis
    }
}
