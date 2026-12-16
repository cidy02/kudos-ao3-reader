package io.github.cidy02.kudos.home

import android.app.Application
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.assertContentDescriptionEquals
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.graphics.Color
import io.github.cidy02.kudos.ui.theme.KudosTheme
import io.github.cidy02.kudos.ui.theme.KudosThemeMode
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** Home's stats line as iOS `HomeView.statsLine` draws and announces it. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], application = Application::class, qualifiers = "en-rUS-w390dp-h800dp")
class HomeStatsLineComposeTest {
    @get:Rule val compose = createComposeRule()

    // iOS HomeView.statsText: figures and words in one line.
    @Test
    fun statsTextReadsLikeIOS() {
        val text = homeStatsText(
            HomeReadingStats(durationSeconds = 15000.0, finishedCount = 2, streakDays = 9),
            Color.Black,
            Color.Gray
        )
        assertEquals("4 h 10 m this week · 2 finished · 9-day streak", text.text)
        // The three figures are the emphasised runs.
        val figures = text.spanStyles.filter { it.item.color == Color.Black }
            .map { text.text.substring(it.start, it.end) }
        assertEquals(listOf("4 h 10 m", "2", "9-day"), figures)
    }

    // iOS: one accessibility element with the spoken label and the hint "Opens reading insights".
    @Test
    fun lineIsOneButtonWithIOSLabelAndOpensInsights() {
        var opened = 0
        compose.setContent {
            KudosTheme(KudosThemeMode.Light) {
                HomeStatsLine(
                    stats = HomeReadingStats(durationSeconds = 2100.0, finishedCount = 1, streakDays = 3),
                    onOpen = { opened++ }
                )
            }
        }
        val node = compose.onNodeWithTag(HomeStatsLineTag)
        node.assertContentDescriptionEquals("35 minutes this week, 1 finished, 3-day streak")
        val config = node.fetchSemanticsNode().config
        assertEquals("open reading insights", config.getOrNull(SemanticsActions.OnClick)?.label)
        // The visible text is not read a second time.
        assertEquals(null, config.getOrNull(SemanticsProperties.Text))
        node.performClick()
        assertEquals(1, opened)
    }
}
