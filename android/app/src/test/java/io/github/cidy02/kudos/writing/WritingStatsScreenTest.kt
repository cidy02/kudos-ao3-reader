package io.github.cidy02.kudos.writing

import android.app.Application
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.junit4.StateRestorationTester
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import io.github.cidy02.kudos.network.ao3.AO3Error
import io.github.cidy02.kudos.network.ao3.AO3Result
import io.github.cidy02.kudos.network.ao3.author.AO3UserStats
import io.github.cidy02.kudos.ui.theme.KudosTheme
import io.github.cidy02.kudos.ui.theme.KudosThemeMode
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import java.util.Locale

/**
 * WORK-14: the Stats screen your own Works opens (iOS `WritingStatsView`'s totals and its loading, error and
 * empty states). Invented figures; the read is a fake.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class WritingStatsScreenTest {
    @get:Rule val compose = createComposeRule()
    private lateinit var locale: Locale
    private val reads = mutableListOf<Boolean>()

    @Before fun pinLocale() { locale = Locale.getDefault(); Locale.setDefault(Locale.US) }
    @After fun restoreLocale() { Locale.setDefault(locale) }

    private fun show(answers: List<AO3Result<AO3UserStats>?>) {
        compose.setContent {
            KudosTheme(KudosThemeMode.Light) {
                WritingStatsScreen(sessionKey = "tester" to 1, load = { bypassCache ->
                    reads += bypassCache
                    answers[(reads.size - 1).coerceAtMost(answers.size - 1)]
                })
            }
        }
        compose.waitForIdle()
    }

    private val figures = AO3UserStats(wordCount = 248_400, kudos = 3_812, hits = 51_000, bookmarks = 120,
        commentThreads = 44, subscriptions = 30, userSubscriptions = 9)

    @Test fun totalsShowHitsAndKudosThenTheRestGrouped() {
        show(listOf(AO3Result.Success(figures)))
        for (text in listOf("51,000", "Hits", "3,812", "Kudos", "44", "Comment Threads", "120", "Bookmarks",
            "30", "Subscriptions", "9", "User Subscriptions", "248,400", "Word Count")) {
            compose.onNodeWithText(text).assertExists()
        }
        assertEquals("the kept stats page is read first, as the Works line and the Studio glance", listOf(false), reads)
    }

    @Test fun anAccountWithNoPostedWorksSeesTheEmptyState() {
        show(listOf(AO3Result.Success(AO3UserStats())))
        compose.onNodeWithText("No stats for this year").assertExists()
        compose.onNodeWithText("AO3 has no posted-work statistics for this selection.").assertExists()
        compose.onAllNodesWithText("Hits").assertCountEquals(0)
    }

    @Test fun aFailureOffersTryAgainWhichReadsPastTheKeptPage() {
        show(listOf(AO3Result.Failure(AO3Error.NotFound), AO3Result.Success(AO3UserStats(kudos = 9))))
        compose.onNodeWithText("AO3 could not find that page.").assertExists()
        compose.onNodeWithText("Try Again").performClick()
        compose.waitForIdle()
        compose.onNodeWithText("Kudos").assertExists()
        compose.onAllNodesWithText("Try Again").assertCountEquals(0)
        assertEquals(listOf(false, true), reads)
    }

    // Review round 1: a cold start onto Stats waits for the sign-in instead of asking for one.
    @Test fun whileTheSignInIsRestoringItWaitsAndDoesNotAskForALogin() {
        var restoring by mutableStateOf(true)
        var key by mutableStateOf<Any?>(null to 0)
        compose.setContent {
            KudosTheme(KudosThemeMode.Light) {
                WritingStatsScreen(sessionKey = key, restoring = restoring, load = { bypassCache ->
                    reads += bypassCache
                    AO3Result.Success(figures)
                })
            }
        }
        compose.waitForIdle()
        compose.onNodeWithText("Loading stats…").assertExists()
        compose.onAllNodesWithText("AO3 requires login.").assertCountEquals(0)
        assertEquals(emptyList<Boolean>(), reads)
        compose.runOnIdle { restoring = false; key = "tester" to 1 }
        compose.waitForIdle()
        compose.onNodeWithText("Hits").assertExists()
        assertEquals(listOf(false), reads)
    }

    // Review round 1: Try Again's read past the kept page is for that tap only, not for a restored screen.
    @Test fun aRestoredScreenAfterTryAgainReadsTheKeptPage() {
        val restoration = StateRestorationTester(compose)
        val answers = listOf<AO3Result<AO3UserStats>>(AO3Result.Failure(AO3Error.NotFound), AO3Result.Success(figures))
        restoration.setContent {
            KudosTheme(KudosThemeMode.Light) {
                WritingStatsScreen(sessionKey = "tester" to 1, load = { bypassCache ->
                    reads += bypassCache
                    answers[(reads.size - 1).coerceAtMost(answers.size - 1)]
                })
            }
        }
        compose.waitForIdle()
        compose.onNodeWithText("Try Again").performClick()
        compose.waitForIdle()
        assertEquals(listOf(false, true), reads)
        restoration.emulateSavedInstanceStateRestore()
        compose.waitForIdle()
        assertEquals(listOf(false, true, false), reads)
    }

    @Test fun withNoSignedInAccountItAsksForALogin() {
        show(listOf(null))
        compose.onNodeWithText("AO3 requires login.").assertExists()
    }
}
