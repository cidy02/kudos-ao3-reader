package io.github.cidy02.kudos.author

import io.github.cidy02.kudos.account.AO3AccountListCountsCache.Count
import io.github.cidy02.kudos.network.ao3.author.AO3AuthorHeader
import io.github.cidy02.kudos.network.ao3.author.AO3AuthorRoute
import io.github.cidy02.kudos.network.ao3.author.AO3AuthorSeriesSummary
import io.github.cidy02.kudos.network.ao3.author.AO3AuthorWebAction
import io.github.cidy02.kudos.network.ao3.author.AO3UserStats
import io.github.cidy02.kudos.writing.WritingStatsFigure
import io.github.cidy02.kudos.writing.WritingStatsTotals
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Before
import org.junit.Test
import java.util.Locale

/** WORK-14: the own-profile segments, their figures and the "Posting as" line (iOS board 41). */
class YourWorksSegmentTest {
    private val base = "https://archiveofourown.org/users/Tester"
    private lateinit var locale: Locale

    @Before fun pinLocale() { locale = Locale.getDefault(); Locale.setDefault(Locale.US) }
    @After fun restoreLocale() { Locale.setDefault(locale) }

    // iOS YourWorksSegmentTests.segmentTitlesWithCounts
    @Test fun segmentTitlesWithCounts() {
        assertEquals("Works · 6", YourWorksSegment.Works.title("6"))
        assertEquals("Series · 1", YourWorksSegment.Series.title("1"))
        assertEquals("Drafts · 2", YourWorksSegment.Drafts.title("2"))
    }

    // iOS YourWorksSegmentTests.segmentTitlesWithoutCounts
    @Test fun segmentTitlesWithoutCounts() {
        assertEquals("Works", YourWorksSegment.Works.title(null))
        assertEquals("Series", YourWorksSegment.Series.title(null))
        assertEquals("Drafts", YourWorksSegment.Drafts.title(null))
    }

    // iOS YourWorksSegmentTests.segmentTitlesWithEmptyCount
    @Test fun segmentTitlesWithEmptyCount() {
        assertEquals("Works", YourWorksSegment.formatTitle("Works", ""))
        assertEquals("Works", YourWorksSegment.formatTitle("Works", "   "))
    }

    // iOS YourWorksSegmentTests.segmentTitlesWithFormattedCounts
    @Test fun segmentTitlesWithFormattedCounts() {
        assertEquals("Works · 12", YourWorksSegment.formatTitle("Works", "12"))
        assertEquals("Works · 220+", YourWorksSegment.formatTitle("Works", "220+"))
    }

    private fun action(label: String, path: String) = AO3AuthorWebAction(label, "$base$path", AO3AuthorWebAction.Kind.Other)

    private fun series(id: Long) = AO3AuthorSeriesSummary(id, "Series $id", listOf("Tester"), emptyList(), "", null, null,
        "2026-01-01", null, "$base/series/$id")

    private fun header(actions: List<AO3AuthorWebAction> = emptyList(), recentSeries: List<AO3AuthorSeriesSummary>? = null) =
        AO3AuthorHeader(username = "Tester", displayName = "Tester", avatarUrl = null, userId = null, pseuds = emptyList(),
            fandoms = emptyList(), subscriptionForm = null, actions = actions, recentSeries = recentSeries)

    private val route = AO3AuthorRoute("Tester")

    /** iOS `yourWorksCountText`: AO3's dashboard figure, then the count cache, then the loaded rows, else none. */
    @Test fun worksCountPrefersTheDashboardThenTheCacheThenTheLoadedRows() {
        val dashboard = header(listOf(action("Works (1204)", "/works")))
        assertEquals("1,204", YourWorksFacts.works(dashboard, route, Count(exact = 9), loadedWorks = 3))
        assertEquals("9", YourWorksFacts.works(header(), route, Count(exact = 9), loadedWorks = 3))
        assertEquals("1,200+", YourWorksFacts.works(header(), route, Count(lowerBound = 1200), loadedWorks = 3))
        assertEquals("a zero floor is not a count", "3",
            YourWorksFacts.works(header(), route, Count(lowerBound = 0), loadedWorks = 3))
        assertEquals("3", YourWorksFacts.works(null, route, null, loadedWorks = 3))
        assertNull(YourWorksFacts.works(header(), route, null, loadedWorks = 0))
        assertEquals("an exact zero is shown", "0", YourWorksFacts.works(header(), route, Count(exact = 0), 0))
    }

    /** iOS `yourSeriesCountText`: as Works, then the dashboard's recent series. */
    @Test fun seriesCountFallsBackToTheDashboardsRecentSeries() {
        assertEquals("4", YourWorksFacts.series(header(listOf(action("Series (4)", "/series"))), route, Count(exact = 2), 1))
        assertEquals("2", YourWorksFacts.series(header(), route, Count(exact = 2), 1))
        assertEquals("1", YourWorksFacts.series(header(), route, null, 1))
        assertEquals("2", YourWorksFacts.series(header(recentSeries = listOf(series(1), series(2))), route, null, 0))
        assertNull(YourWorksFacts.series(header(recentSeries = emptyList()), route, null, 0))
        assertNull(YourWorksFacts.series(null, route, null, 0))
    }

    /** iOS `yourDraftsCountText`: the dashboard's "Drafts (N)" link, then the count cache; drafts are never loaded here. */
    @Test fun draftsCountReadsTheDraftsLinkThenTheCache() {
        assertEquals("2", YourWorksFacts.drafts(header(listOf(action("Drafts (2)", "/works/drafts"))), Count(exact = 7)))
        assertEquals("7", YourWorksFacts.drafts(header(), Count(exact = 7)))
        assertEquals("40+", YourWorksFacts.drafts(header(), Count(lowerBound = 40)))
        assertNull(YourWorksFacts.drafts(header(), null))
        assertNull(YourWorksFacts.drafts(null, null))
    }

    /** iOS `postingPseud`: the page's pseud, then the chosen posting pseud, then the account name. */
    @Test fun postingPseudPrefersThePagePseudThenTheChoiceThenTheAccount() {
        assertEquals("Night Ink", YourWorksFacts.postingPseud("Night Ink", "Day Ink", "Tester"))
        assertEquals("Day Ink", YourWorksFacts.postingPseud(null, "Day Ink", "Tester"))
        assertEquals("Day Ink", YourWorksFacts.postingPseud("", "Day Ink", "Tester"))
        assertEquals("Tester", YourWorksFacts.postingPseud(null, "", "Tester"))
        assertNull(YourWorksFacts.postingPseud(null, null, null))
    }

    /** iOS `accountHeader`: "Posting as Tester" over "Tester" would print the name twice. */
    @Test fun theCountsLineIsDroppedOnlyWhenItRepeatsThePostingPseud() {
        assertNull(YourWorksFacts.subtitleBelowPostingLine("Tester", "Tester"))
        assertEquals("12 works · Tester", YourWorksFacts.subtitleBelowPostingLine("12 works · Tester", "Tester"))
        assertEquals("Tester", YourWorksFacts.subtitleBelowPostingLine("Tester", "Night Ink"))
        assertNull(YourWorksFacts.subtitleBelowPostingLine(null, "Tester"))
    }

    /** iOS `WritingStatsTotalsPanel`: Hits and Kudos large, then the rest in AO3's order; a missing figure is left out. */
    @Test fun statsTotalsKeepIOSOrderAndLeaveOutWhatAO3DidNotGive() {
        val stats = AO3UserStats(wordCount = 248_400, kudos = 3_812, hits = 51_000, bookmarks = 120, commentThreads = 44,
            subscriptions = 30, userSubscriptions = 9)
        assertEquals(listOf(WritingStatsFigure(51_000, "Hits"), WritingStatsFigure(3_812, "Kudos")),
            WritingStatsTotals.heroFigures(stats))
        assertEquals(listOf("Comment Threads", "Bookmarks", "Subscriptions", "User Subscriptions", "Word Count"),
            WritingStatsTotals.secondaryFigures(stats).map { it.label })
        assertEquals(listOf(WritingStatsFigure(9, "Kudos")), WritingStatsTotals.heroFigures(AO3UserStats(kudos = 9)))
        assertEquals(emptyList<WritingStatsFigure>(), WritingStatsTotals.secondaryFigures(AO3UserStats(kudos = 9)))
    }
}
