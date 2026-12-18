package io.github.cidy02.kudos.ui.components

import android.app.Application
import android.graphics.BitmapFactory
import android.graphics.Color
import androidx.test.core.app.ApplicationProvider
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.works.EpubCoverExport
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], application = Application::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class GeneratedCoverBitmapTest {
    /** iOS `EPUBCoverExportTests.generatedCoverHasNoWhiteCornerWedge`. */
    @Test fun generatedCoverHasNoWhiteCornerWedge() {
        val context = ApplicationProvider.getApplicationContext<Application>()
        val work = SavedWork(title = "A Generated Cover", author = "Writer")
        val jpeg = GeneratedCoverBitmap.jpeg(
            context, work.generatedCoverRecipe(),
            EpubCoverExport.GENERATED_WIDTH_PX, EpubCoverExport.GENERATED_HEIGHT_PX, EpubCoverExport.JPEG_QUALITY
        )
        assertNotNull(jpeg)
        val image = BitmapFactory.decodeByteArray(jpeg, 0, jpeg!!.size)
        assertEquals(1600, image.width)
        assertEquals(2400, image.height)
        for ((x, y) in listOf(0 to 0, 1599 to 0, 0 to 2399, 1599 to 2399)) {
            val pixel = image.getPixel(x, y)
            assertTrue(
                "corner ($x, $y) is white",
                listOf(Color.red(pixel), Color.green(pixel), Color.blue(pixel)).any { it < 245 }
            )
        }
        // The words are drawn: the cover is not one flat colour.
        val colours = (0 until 2400 step 40).flatMap { y -> (0 until 1600 step 40).map { x -> image.getPixel(x, y) } }.toSet()
        assertTrue(colours.size > 4)
    }
}
