package io.github.cidy02.kudos.ui.components

import android.app.Application
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.material3.Text
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.test.getBoundsInRoot
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/** Port of iOS `CappedFlowLayoutTests` (KudosTests/CappedFlowLayoutTests.swift), plus the composable. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class CappedFlowRowTest {
    @get:Rule val compose = createComposeRule()

    private val chip = IntSize(40, 20)

    private fun arrange(sizes: List<IntSize>, trailing: IntSize, width: Int) =
        CappedFlow.arrange(sizes, trailing, width, spacing = 10, rowSpacing = 5, maxRows = 2)

    // iOS CappedFlowLayoutTests.stopsAtTwoRowsAndKeepsTheTrailingChip
    @Test fun stopsAtTwoRowsAndKeepsTheTrailingChip() {
        // Width 100 holds two 40s per row (40 + 10 + 40). Five chips + trailing need three rows,
        // so chips drop until the trailing one fits on row two.
        val result = arrange(List(5) { chip }, chip, 100)
        assertEquals(3, result.fitCount)
        assertEquals(IntOffset(50, 25), result.trailing)
        assertEquals(listOf(IntOffset(0, 0), IntOffset(50, 0), IntOffset(0, 25)), result.origins.filterNotNull())
        assertTrue(result.origins.takeLast(2).all { it == null })
        assertEquals(IntSize(90, 45), result.size)
    }

    // iOS CappedFlowLayoutTests.everythingFitsWhenThereIsRoom
    @Test fun everythingFitsWhenThereIsRoom() {
        val result = arrange(listOf(chip, chip), IntSize.Zero, 400)
        assertEquals(2, result.fitCount)
        assertEquals(20, result.size.height)
    }

    @Test fun aTrailingChipWiderThanTwoRowsPlacesNothing() {
        val result = CappedFlow.arrange(listOf(chip), IntSize(500, 20), 100, 10, 5, maxRows = 1)
        assertEquals(0, result.fitCount)
        // The trailing chip alone is wider than the row but starts it, so it is placed.
        assertEquals(IntOffset(0, 0), result.trailing)
        assertNull(result.origins.single())
    }

    @Test fun theComposableShowsTheChipsThatFitAndReportsTheirCount() {
        var fit = -1
        compose.setContent {
            Box(Modifier.width(100.dp)) {
                CappedFlowRow(
                    maxRows = 2,
                    spacing = 10.dp,
                    rowSpacing = 5.dp,
                    onFit = { fit = it },
                    trailing = { Box(Modifier.size(40.dp, 20.dp).testTag("more")) { Text("+N") } }
                ) {
                    repeat(5) { index -> Box(Modifier.size(40.dp, 20.dp).testTag("chip$index")) }
                }
            }
        }
        compose.waitForIdle()
        assertEquals(3, fit)
        val more = compose.onNodeWithTag("more").getBoundsInRoot()
        assertEquals(50f, more.left.value, 0.5f)
        assertEquals(25f, more.top.value, 0.5f)
        val third = compose.onNodeWithTag("chip2").getBoundsInRoot()
        assertEquals(0f, third.left.value, 0.5f)
        assertEquals(25f, third.top.value, 0.5f)
    }
}
