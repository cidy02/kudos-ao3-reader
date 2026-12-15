package io.github.cidy02.kudos.network.ao3.search

import java.time.Instant
import okhttp3.HttpUrl.Companion.toHttpUrl
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Mirrors iOS `AO3WorkUpdateSearchTests` (query, batching, resolution, page validation). */
class AO3WorkUpdateSearchTest {
    private fun utc(year: Int, month: Int, day: Int, hour: Int = 12): Instant =
        Instant.parse("%04d-%02d-%02dT%02d:00:00Z".format(year, month, day, hour))

    private fun params(url: String): Map<String, String> {
        val parsed = url.toHttpUrl()
        return parsed.queryParameterNames.associateWith { parsed.queryParameter(it).orEmpty() }
    }

    // iOS AO3WorkUpdateSearchTests.queryStringAndURLForOneTwentyFiveAndTwentySixIDs
    @Test fun queryStringAndUrlForOneTwentyFiveAndTwentySixIds() {
        val dec1 = utc(2026, 12, 1)
        val nov20 = utc(2026, 11, 20)
        val dec4 = utc(2026, 12, 4)

        val one = AO3WorkUpdateSearch.batches(listOf(42L), dec1)
        assertEquals(1, one.size)
        assertEquals(listOf(42L), one[0].workIds)
        assertEquals("(id:42) AND revised_at:>=2026-11-30", AO3WorkUpdateSearch.queryString(one[0]))
        val url = AO3WorkUpdateSearch.searchUrl(one[0])!!
        val oneParams = params(url)
        assertEquals("/works/search", url.toHttpUrl().encodedPath)
        assertEquals("(id:42) AND revised_at:>=2026-11-30", oneParams["work_search[query]"])
        assertEquals("revised_at", oneParams["work_search[sort_column]"])
        assertEquals("desc", oneParams["work_search[sort_direction]"])
        assertEquals("1", oneParams["page"])
        assertNull(oneParams["view_adult"])

        val twentyFive = (1L..25L).map { AO3WorkUpdateSearch.Candidate(it, if (it == 17L) nov20 else dec1) }
        val twentyFiveBatches = AO3WorkUpdateSearch.batches(twentyFive)
        assertEquals(1, twentyFiveBatches.size)
        assertEquals((1L..25L).toList(), twentyFiveBatches[0].workIds)
        val ids25 = (1..25).joinToString(" OR ") { "id:$it" }
        assertEquals("($ids25) AND revised_at:>=2026-11-19", AO3WorkUpdateSearch.queryString(twentyFiveBatches[0]))

        val twentySix = AO3WorkUpdateSearch.batches(twentyFive + AO3WorkUpdateSearch.Candidate(26, dec4))
        assertEquals(2, twentySix.size)
        assertEquals((1L..25L).toList(), twentySix[0].workIds)
        assertEquals(listOf(26L), twentySix[1].workIds)
        assertEquals("($ids25) AND revised_at:>=2026-11-19", AO3WorkUpdateSearch.queryString(twentySix[0]))
        assertEquals("(id:26) AND revised_at:>=2026-12-03", AO3WorkUpdateSearch.queryString(twentySix[1]))
    }

    // iOS AO3WorkUpdateSearchTests.indexLagSafetyMarginSubtractsOneUTCDayAcrossBoundaries
    @Test fun indexLagSafetyMarginSubtractsOneUtcDayAcrossBoundaries() {
        assertEquals(
            "(id:1001) AND revised_at:>=2026-11-30",
            AO3WorkUpdateSearch.queryString(listOf(1001L), utc(2026, 12, 1, hour = 0))
        )
        assertEquals(
            "(id:1001) AND revised_at:>=2025-12-31",
            AO3WorkUpdateSearch.queryString(listOf(1001L), utc(2026, 1, 1, hour = 0))
        )
        val epoch = AO3WorkUpdateSearch.batches(listOf(1001L), utc(1970, 1, 1))
        assertEquals(1, epoch.size)
        assertNull(epoch[0].sinceDate)
        assertEquals("(id:1001)", AO3WorkUpdateSearch.queryString(epoch[0]))
    }

    // iOS AO3WorkUpdateSearchTests.neverCheckedOrDistantPastWorkOmitsRevisedAtClause
    @Test fun neverCheckedOrDistantPastWorkOmitsRevisedAtClause() {
        val batches = AO3WorkUpdateSearch.batches(
            listOf(
                AO3WorkUpdateSearch.Candidate(10, utc(2026, 12, 1)),
                AO3WorkUpdateSearch.Candidate(20, null)
            )
        )
        assertEquals(1, batches.size)
        assertNull(batches[0].sinceDate)
        assertEquals("(id:10 OR id:20)", AO3WorkUpdateSearch.queryString(batches[0]))

        val distantPast = AO3WorkUpdateSearch.batches(listOf(10L), Instant.MIN)
        assertNull(distantPast.single().sinceDate)
        assertEquals("(id:10)", AO3WorkUpdateSearch.queryString(distantPast.single()))
    }

    @Test fun unprobedWorkRunsItsBatchUnfilteredAndDuplicatesKeepTheOldestCheck() {
        val dec1 = utc(2026, 12, 1)
        val unprobed = AO3WorkUpdateSearch.batches(
            listOf(AO3WorkUpdateSearch.Candidate(1, dec1), AO3WorkUpdateSearch.Candidate(2, dec1)),
            probedWorkIds = setOf(1L)
        )
        assertNull(unprobed.single().sinceDate)

        val duplicates = AO3WorkUpdateSearch.batches(
            listOf(
                AO3WorkUpdateSearch.Candidate(5, utc(2026, 12, 3)),
                AO3WorkUpdateSearch.Candidate(5, dec1),
                AO3WorkUpdateSearch.Candidate(-1, dec1)
            )
        )
        assertEquals(listOf(5L), duplicates.single().workIds)
        assertEquals(dec1, duplicates.single().sinceDate)
    }

    // iOS AO3WorkUpdateSearchTests.emittedQuerySurvivesOtwarchiveQueryCleanerAndWorkSearchForm
    @Test fun emittedQuerySurvivesOtwarchiveQueryCleanerAndWorkSearchForm() {
        val batch = AO3WorkUpdateSearch.batches(listOf(1001L, 1002L, 1003L), utc(2026, 12, 1)).first()
        val raw = params(AO3WorkUpdateSearch.searchUrl(batch)!!).getValue("work_search[query]")

        var cleaned = raw.replace("&gt;", ">").replace("&lt;", "<")
        for (term in listOf("word", "kudo", "comment", "bookmark", "hit")) {
            val countable = Regex("${term}s?\\s*(?:_?count)?\\s*:?\\s*((?:<|>|=|:)\\s*\\d+(?:-\\d+)?)", RegexOption.IGNORE_CASE)
            assertFalse(countable.containsMatchIn(cleaned))
        }
        val sorting = Regex("sort(?:ed)?\\s*(?:by)?\\s*:?\\s*(<|>|=|:)\\s*(\\w+)\\s*(ascending|descending)?", RegexOption.IGNORE_CASE)
        assertFalse(sorting.containsMatchIn(cleaned))
        cleaned = cleaned.replace(">", "&gt;").replace("<", "&lt;").trim()
        assertEquals("(id:1001 OR id:1002 OR id:1003) AND revised_at:&gt;=2026-11-30", cleaned)

        val restored = cleaned.replace("&gt;", ">").replace("&lt;", "<")
        assertFalse(restored.contains("/"))
        assertFalse(restored.contains(" -"))
        assertEquals("(id:1001 OR id:1002 OR id:1003) AND revised_at:>=2026-11-30", restored)
    }

    // iOS AO3WorkUpdateSearchTests.fixtureResultsPageResolvesChangedAndUnchangedWorks
    @Test fun fixtureResultsPageResolvesChangedAndUnchangedWorks() {
        val page = AO3SearchParser().parseUpdateSearchPage(fixture(), 1)
        val batch = AO3WorkUpdateSearch.batches(listOf(1001L, 1002L, 1003L), utc(2026, 12, 1)).first()

        val seen = AO3WorkUpdateSearch.resolve(batch, page.works, seenBySearch = setOf(1001L, 1002L, 1003L))
        assertEquals(setOf(1001L, 1002L), seen.matched.keys)
        assertEquals("3/?", seen.matched[1001]?.chapters)
        assertEquals(false, seen.matched[1001]?.isRestricted)
        assertEquals("8/8", seen.matched[1002]?.chapters)
        assertEquals(true, seen.matched[1002]?.isComplete)
        // iOS also expects isRestricted for 1002 (its lock icon). Android's blurb parser does not
        // read the lock image yet; the update check does not use it (see parity review NET).
        assertEquals(listOf(1003L), seen.unchangedWorkIds)
        assertTrue(seen.fallbackWorkIds.isEmpty())

        val unseen = AO3WorkUpdateSearch.resolve(batch, page.works)
        assertTrue(unseen.unchangedWorkIds.isEmpty())
        assertEquals(listOf(1003L), unseen.fallbackWorkIds)

        val truncated = AO3WorkUpdateSearch.resolve(batch, page.works, setOf(1003L), isTruncated = true)
        assertEquals(listOf(1003L), truncated.fallbackWorkIds)
    }

    // iOS AO3WorkUpdateSearchTests.parseUpdateSearchPageAcceptsEmptyResultsAndRejectsFlashErrorOrUnknownHTML
    @Test fun parseUpdateSearchPageAcceptsEmptyResultsAndRejectsFlashErrorOrUnknownHtml() {
        assertTrue(AO3SearchParser().parseUpdateSearchPage(EMPTY_SEARCH_RESULTS_HTML, 1).works.isEmpty())
        for (html in listOf(SYNTAX_ERROR_SEARCH_HTML, minimalWorkHtml(1001, "2/?"))) {
            try {
                AO3SearchParser().parseUpdateSearchPage(html, 1)
                throw AssertionError("Expected the page to be rejected")
            } catch (_: AO3SearchParseException) {
            }
        }
    }

    // iOS AO3WorkUpdateSearchTests.seenStoreCapEvictionFailsTowardPerWorkFallback (store part)
    @Test fun seenStoreKeepsTheNewestIdsAndMovesIdsBetweenSets() {
        val store = WorkUpdateSearchSeenStore(MemoryKudosStringStore(), maxStoredIds = 2)
        store.record(listOf(1003L, 1001L, 1002L))
        assertEquals(setOf(1001L, 1002L), store.load())
        assertEquals(setOf(1001L, 1002L), store.loadProbed())

        val filtered = AO3WorkUpdateSearch.batches(listOf(1001L, 1002L, 1003L), utc(2026, 12, 1)).first()
        val resolution = AO3WorkUpdateSearch.resolve(filtered, emptyList(), store.load())
        assertEquals(listOf(1003L), resolution.fallbackWorkIds)
        assertEquals(listOf(1001L, 1002L), resolution.unchangedWorkIds)

        store.recordInvisible(listOf(1001L))
        assertEquals(setOf(1002L), store.load())
        assertEquals(setOf(1001L), store.loadInvisible())
        store.record(listOf(1001L))
        assertEquals(setOf(1001L, 1002L), store.load())
        assertTrue(store.loadInvisible().isEmpty())
        store.clear(1001L)
        assertEquals(setOf(1002L), store.loadProbed())
    }

    companion object {
        fun fixture(): String = checkNotNull(
            AO3WorkUpdateSearchTest::class.java.classLoader?.getResourceAsStream("ao3/search/ao3_update_search_results.html")
        ).readBytes().decodeToString()

        const val EMPTY_SEARCH_RESULTS_HTML = """<html><body><div id="main" class="works-search region">
  <h2 class="heading">Search Results</h2>
  <h4 class="heading">You searched for: (id:1001) AND revised_at:&gt;=2026-12-01</h4>
  <p>No results found. You may want to edit your search to make it less specific.</p>
</div></body></html>"""

        const val SYNTAX_ERROR_SEARCH_HTML = """<html><body>
  <div class="flash error">Your search failed because of a syntax error. Please try again.</div>
  <div id="main" class="works-search region">
    <h2 class="heading">Search Results</h2>
    <p>No results found. You may want to edit your search to make it less specific.</p>
  </div>
</body></html>"""

        /** iOS `AO3WorkUpdateSearchTests.minimalWorkHTML`: an invented work page. */
        fun minimalWorkHtml(id: Long, chapters: String, restricted: Boolean = false): String {
            val lock = if (restricted) {
                """<img src="/images/lockblue.png" width="15" height="15" alt="(Restricted)" title="Restricted">"""
            } else {
                ""
            }
            return """<html><body>
<h2 class="title heading">${lock}Work $id</h2>
<h3 class="byline heading"><a rel="author" href="/users/alice">alice</a></h3>
<dl class="work meta group">
  <dd class="fandom tags"><ul class="commas"><li><a class="tag" href="#">Fandom</a></li></ul></dd>
  <dl class="stats"><dd class="chapters">$chapters</dd></dl>
</dl>
</body></html>"""
        }
    }
}
