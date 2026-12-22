package io.github.cidy02.kudos.app

import java.io.File
import javax.xml.parsers.DocumentBuilderFactory
import kotlin.math.hypot
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.double
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.w3c.dom.Document
import org.w3c.dom.Element

/**
 * SHELL-10: the launcher icon, its themed layer and the in-app mark are iOS's app icon, not new art.
 *
 * iOS has no test for its icon; these hold the Android drawables to the files iOS builds from:
 * the Icon Composer layers in `kudos-ao3-reader/Kudos.icon` (paths and layer positions) and the flat
 * composite in `Design/IconComposer/AppIconArt-composite.svg` (colours), so a change to one side
 * shows up here.
 */
class LauncherIconArtTest {
    private val android = "http://schemas.android.com/apk/res/android"
    private val res = File("src/main/res")
    private val iconComposer = File("../../kudos-ao3-reader/Kudos.icon")

    private fun parse(file: File): Document =
        DocumentBuilderFactory.newInstance().apply { isNamespaceAware = true }.newDocumentBuilder().parse(file)

    private fun Element.a(name: String): String = getAttributeNS(android, name)

    private fun groups(doc: Document): Map<String, Element> {
        val list = doc.getElementsByTagName("group")
        return (0 until list.length).map { list.item(it) as Element }.associateBy { it.a("name") }
    }

    private fun Element.paths(): List<Element> {
        val list = getElementsByTagName("path")
        return (0 until list.length).map { list.item(it) as Element }
    }

    private fun squash(text: String) = text.replace(Regex("\\s+"), " ").trim()

    /** The art, from the shadow to the heart, as XML text with whitespace squashed. */
    private fun artBlock(file: File): String {
        val text = file.readText()
        val start = text.indexOf("<!-- Soft contact shadow")
        val end = text.indexOf("</group>", text.indexOf("android:name=\"heart\"")) + "</group>".length
        assertTrue("no art block in ${file.name}", start >= 0 && end > start)
        return squash(text.substring(start, end))
    }

    private fun svgAttribute(file: File, tag: String, attribute: String, index: Int = 0): String {
        val list = parse(file).getElementsByTagName(tag)
        return (list.item(index) as Element).getAttribute(attribute)
    }

    private fun roundedRectPath(file: File, index: Int): String {
        val rect = parse(file).getElementsByTagName("rect").item(index) as Element
        fun n(name: String) = rect.getAttribute(name).toDouble()
        fun f(v: Double) = if (v == Math.floor(v)) v.toLong().toString() else v.toString()
        val x = n("x"); val y = n("y"); val w = n("width"); val h = n("height"); val r = n("rx")
        return "M${f(x + r)},${f(y)}H${f(x + w - r)}A${f(r)},${f(r)} 0,0 1,${f(x + w)},${f(y + r)}" +
            "V${f(y + h - r)}A${f(r)},${f(r)} 0,0 1,${f(x + w - r)},${f(y + h)}H${f(x + r)}" +
            "A${f(r)},${f(r)} 0,0 1,${f(x)},${f(y + h - r)}V${f(y + r)}A${f(r)},${f(r)} 0,0 1,${f(x + r)},${f(y)}Z"
    }

    @Test fun foregroundAndMarkDrawTheSameLayers() {
        assertEquals(artBlock(File(res, "drawable/ic_launcher_foreground.xml")), artBlock(File(res, "drawable/ic_kudos_mark.xml")))
    }

    @Test fun layerPathsAreTheIconComposerSvgs() {
        val layers = groups(parse(File(res, "drawable/ic_launcher_foreground.xml")))
        val assets = File(iconComposer, "Assets")
        assertEquals(
            squash(svgAttribute(File(assets, "kudos_bookmark_black 2.svg"), "path", "d")),
            squash(layers.getValue("bookmark").paths().single().a("pathData"))
        )
        assertEquals(
            squash(svgAttribute(File(assets, "05_optional_white_heart_insert.svg"), "path", "d")),
            squash(layers.getValue("heart").paths().single().a("pathData"))
        )
        val book = layers.getValue("book").paths()
        assertEquals(roundedRectPath(File(assets, "kudos_book_red 2.svg"), 0), book[0].a("pathData"))
        assertEquals(roundedRectPath(File(assets, "kudos_book_red 2.svg"), 1), book[1].a("pathData"))
        assertEquals(svgAttribute(File(assets, "kudos_book_red 2.svg"), "rect", "opacity", 1), book[1].a("fillAlpha"))
    }

    @Test fun layerPositionsAreTheIconComposerOnes() {
        val icon = Json.parseToJsonElement(File(iconComposer, "icon.json").readText()).jsonObject
        val layers = icon.getValue("groups").jsonArray
            .flatMap { (it.jsonObject["layers"] as? JsonArray).orEmpty() }
            .map { it.jsonObject }
            .associateBy { it.getValue("image-name").jsonPrimitive.content }
        val groups = groups(parse(File(res, "drawable/ic_launcher_foreground.xml")))
        fun check(imageName: String, group: String) {
            val position = layers.getValue(imageName).getValue("position") as JsonObject
            val scale = position.getValue("scale").jsonPrimitive.double
            val (tx, ty) = position.getValue("translation-in-points").jsonArray.map { it.jsonPrimitive.double }
            val element = groups.getValue(group)
            assertEquals("512", element.a("pivotX"))
            assertEquals("512", element.a("pivotY"))
            assertEquals(group, scale, element.a("scaleX").toDouble(), 1e-9)
            assertEquals(group, scale, element.a("scaleY").toDouble(), 1e-9)
            assertEquals(group, tx, element.a("translateX").ifEmpty { "0" }.toDouble(), 1e-9)
            assertEquals(group, ty, element.a("translateY").ifEmpty { "0" }.toDouble(), 1e-9)
        }
        check("kudos_bookmark_black 2.svg", "bookmark")
        check("kudos_book_red 2.svg", "book")
        check("05_optional_white_heart_insert.svg", "heart")
    }

    @Test fun coloursAreTheFlatCompositeOnes() {
        val composite = File("../../Design/IconComposer/AppIconArt-composite.svg").readText()
        val layers = groups(parse(File(res, "drawable/ic_launcher_foreground.xml")))
        val bookmark = layers.getValue("bookmark").paths().single().a("fillColor")
        val (cover, spine) = layers.getValue("book").paths().map { it.a("fillColor") }
        for (colour in listOf(bookmark, cover, spine)) {
            assertTrue("$colour is not in the composite", composite.contains("fill=\"$colour\""))
        }
        assertEquals("#080808", bookmark)
        assertEquals("#A40303", cover)
        // Kudos.icon's fill is solid white: the adaptive background and the mark's ground.
        assertTrue(File(res, "values/colors.xml").readText().contains("<color name=\"ic_launcher_background\">#FFFFFF</color>"))
    }

    @Test fun adaptiveIconsHaveAllThreeLayers() {
        for (name in listOf("ic_launcher", "ic_launcher_round")) {
            val doc = parse(File(res, "mipmap-anydpi/$name.xml"))
            fun layer(tag: String) = (doc.getElementsByTagName(tag).item(0) as Element).a("drawable")
            assertEquals("@color/ic_launcher_background", layer("background"))
            assertEquals("@drawable/ic_launcher_foreground", layer("foreground"))
            assertEquals("@drawable/ic_launcher_monochrome", layer("monochrome"))
        }
    }

    @Test fun manifestUsesTheAdaptiveIconAndTheLaunchTheme() {
        val doc = parse(File("src/main/AndroidManifest.xml"))
        val application = doc.getElementsByTagName("application").item(0) as Element
        assertEquals("@mipmap/ic_launcher", application.a("icon"))
        assertEquals("@mipmap/ic_launcher_round", application.a("roundIcon"))
        // The application theme stays Theme.Kudos: only MainActivity starts on the launch theme.
        assertEquals("@style/Theme.Kudos", application.a("theme"))
        val activities = doc.getElementsByTagName("activity")
        val main = (0 until activities.length).map { activities.item(it) as Element }.single { it.a("name") == ".MainActivity" }
        assertEquals("@style/Theme.Kudos.Starting", main.a("theme"))
    }

    /** The themed layer's points are the foreground's layer transforms applied by hand; check them. */
    @Test fun monochromeIsTheSameShapeInsideTheSafeZone() {
        val doc = parse(File(res, "drawable/ic_launcher_monochrome.xml"))
        val icon = groups(doc).getValue("icon")
        assertEquals("256", icon.a("translateX"))
        assertEquals("256", icon.a("translateY"))
        val (bookAndHeart, bookmark) = icon.paths()
        assertEquals("evenOdd", bookAndHeart.a("fillType"))

        fun numbers(path: String) = Regex("-?\\d+(\\.\\d+)?").findAll(path).map { it.value.toDouble() }.toList()
        fun transform(v: Double, scale: Double, translate: Double) = 512 + (v - 512) * scale + translate

        // The heart: iOS's absolute path, scaled 0.75 about the centre and moved down 68.25.
        val iosHeart = numbers(svgAttribute(File(iconComposer, "Assets/05_optional_white_heart_insert.svg"), "path", "d"))
        val heart = numbers(bookAndHeart.a("pathData").substringAfter("Z").trim())
        assertEquals(iosHeart.size, heart.size)
        iosHeart.forEachIndexed { i, v ->
            val expected = if (i % 2 == 0) transform(v, 0.75, 0.0) else transform(v, 0.75, 68.25)
            assertEquals("heart number $i", expected, heart[i], 0.01)
        }

        // The book: iOS's rect (220, 140, 584 x 744, corner 84) scaled 0.85 about the centre.
        val book = bookAndHeart.a("pathData").substringBefore("Z")
        assertTrue(book, book.startsWith("M335.2,195.8H688.8A71.4,71.4 0,0 1,760.2,267.2"))
        assertEquals(transform(220.0, 0.85, 0.0), 263.8, 1e-9)
        assertEquals(transform(884.0, 0.85, 0.0), 828.2, 1e-9)

        // The bookmark: its corner points, from iOS's path box (642..734 x 122..414).
        val tx = -277.8956301208592
        val ty = 472.1030828500418
        val mark = numbers(bookmark.a("pathData"))
        assertEquals(transform(642.0, 0.85, tx), mark.filterIndexed { i, _ -> i % 2 == 0 }.min(), 0.01)
        assertEquals(transform(122.0, 0.85, ty), mark.filterIndexed { i, _ -> i % 2 == 1 }.min(), 0.01)
        assertEquals(transform(414.0, 0.85, ty), mark.filterIndexed { i, _ -> i % 2 == 1 }.max(), 0.01)

        // Everything stays inside the adaptive icon's 66 dp safe circle (108 dp = 1536 units).
        val safeRadius = 33.0 / 108.0 * 1536.0
        val bookmarkFarthest = hypot(transform(642.0, 0.85, tx) - 512, transform(414.0, 0.85, ty) - 512)
        val bookCornerFarthest = hypot(335.2 - 512, 267.2 - 512) + 71.4
        assertTrue("bookmark at $bookmarkFarthest", bookmarkFarthest < safeRadius)
        assertTrue("book corner at $bookCornerFarthest", bookCornerFarthest < safeRadius)
    }

    @Test fun launchThemeUsesTheForegroundOnTheSystemBackground() {
        val styles = File(res, "values/styles.xml").readText()
        val starting = styles.substringAfter("<style name=\"Theme.Kudos.Starting\" parent=\"Theme.SplashScreen\">").substringBefore("</style>")
        assertTrue(starting.contains("<item name=\"windowSplashScreenAnimatedIcon\">@drawable/ic_launcher_foreground</item>"))
        assertTrue(starting.contains("<item name=\"windowSplashScreenBackground\">@color/kudos_launch_background</item>"))
        assertTrue(starting.contains("<item name=\"postSplashScreenTheme\">@style/Theme.Kudos</item>"))
        // iOS's generated launch screen: the system background, white or black.
        assertTrue(File(res, "values/colors.xml").readText().contains("<color name=\"kudos_launch_background\">#FFFFFF</color>"))
        assertTrue(File(res, "values-night/colors.xml").readText().contains("<color name=\"kudos_launch_background\">#000000</color>"))
    }
}
