package io.github.cidy02.kudos.account

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * The bundled third-party notices and About's credits stay true to what the APK ships.
 *
 * Android mirror of iOS `Scripts/check-invariants.sh` rule 9 (every pinned package identity has a
 * `ThirdPartyNotices.txt` entry) and of the bundled-licence rule beside it, plus iOS
 * `SystemBoardCopyTests.aboutWhatsNewBulletsMatchLiveBoard` for the What's New card.
 */
class ThirdPartyNoticesTest {
    private val notices = File("src/main/res/raw/third_party_notices.txt").readText()
    private val buildFile = File("build.gradle.kts").readText()
    private val catalog = File("../gradle/libs.versions.toml").readText()

    /** `libs.x.y` accessor → `group:artifact` and its pinned version (null when a BOM manages it). */
    private val catalogLibraries: Map<String, Pair<String, String?>> by lazy {
        val versions = section("versions").mapNotNull { line ->
            Regex("""^([A-Za-z0-9_-]+)\s*=\s*"([^"]+)"""").find(line)?.destructured?.let { (k, v) -> k to v }
        }.toMap()
        section("libraries").mapNotNull { line ->
            val alias = Regex("""^([A-Za-z0-9_-]+)\s*=""").find(line)?.groupValues?.get(1) ?: return@mapNotNull null
            val module = Regex("""module\s*=\s*"([^"]+)"""").find(line)?.groupValues?.get(1) ?: return@mapNotNull null
            val version = Regex("""version\.ref\s*=\s*"([^"]+)"""").find(line)?.groupValues?.get(1)?.let { versions.getValue(it) }
            alias.replace('-', '.').replace('_', '.') to (module to version)
        }.toMap()
    }

    private fun section(name: String): List<String> =
        catalog.substringAfter("[$name]").substringBefore("\n[").lines().map { it.trim() }.filter { it.isNotEmpty() }

    /** Catalog accessors the release APK carries: not test, KSP, debug-only or BOM (platform) lines. */
    private val shippedAccessors: List<String> by lazy {
        Regex("""^\s*(implementation|api|runtimeOnly|coreLibraryDesugaring)\(libs\.([A-Za-z0-9.]+)\)""", RegexOption.MULTILINE)
            .findAll(buildFile).map { it.groupValues[2] }.toList()
    }

    @Test fun everyShippedCatalogDependencyHasANoticesEntryAtItsPinnedVersion() {
        assertTrue("found only $shippedAccessors", shippedAccessors.size >= 20)
        val bom = catalogLibraries.getValue("androidx.compose.bom").second
        val missing = shippedAccessors.mapNotNull { accessor ->
            val (module, version) = catalogLibraries[accessor] ?: return@mapNotNull "libs.$accessor (not in the catalog)"
            val line = if (version != null) "Maven: $module:$version" else "Maven: $module (Compose BOM $bom)"
            line.takeUnless { notices.lines().any { it.trim() == line } }
        }
        assertTrue("third_party_notices.txt has no line for: $missing", missing.isEmpty())
    }

    @Test fun everyVendoredLibraryHasANoticesEntry() {
        val vendored = Regex("""files\("libs/([^"]+)"\)""").findAll(buildFile).map { it.groupValues[1] }.toList()
        assertTrue(vendored.isNotEmpty())
        for (name in vendored) {
            assertTrue("no notices entry for vendored $name", notices.lines().any { it.trim() == "Vendored: android/app/libs/$name" })
        }
        // MuPDF is built by a script into jniLibs (not committed), so the build file never names it.
        if (File("../Scripts/build-mupdf.sh").exists()) {
            assertTrue(notices.lines().any { it.trim() == "Vendored: android/Scripts/build-mupdf.sh (libkudosmupdf.so)" })
        }
    }

    @Test fun noticesNameNoDependencyTheBuildNoLongerShips() {
        val shippedModules = shippedAccessors.mapNotNull { catalogLibraries[it]?.first }.toSet()
        val listed = notices.lines().mapNotNull { Regex("""^\s*Maven: ([^\s:]+:[^\s:]+)""").find(it)?.groupValues?.get(1) }
        val stale = listed.filterNot { it in shippedModules }
        assertTrue("notices list modules the build does not declare: $stale", stale.isEmpty())
    }

    @Test fun aboutComponentsCreditEveryNoticesEntryInTheSameOrder() {
        val entries = Regex("""^\d+\. (.+)$""", RegexOption.MULTILINE).findAll(notices).map { it.groupValues[1].trim() }.toList()
        val credited = AboutBoardCopy.components.map { it.name }.filterNot { it == "ao3_api" }
        assertEquals(entries, credited)
        assertEquals("ao3_api", AboutBoardCopy.components.last().name)
        assertEquals("Reference", AboutBoardCopy.components.last().license)
    }

    @Test fun legalNoticePartsMatchTheirComponentLicences() {
        val byName = AboutBoardCopy.components.associateBy { it.name }
        for ((name, license) in AboutBoardCopy.legalNoticeParts) {
            assertEquals(name, byName[name]?.license, license)
        }
    }

    @Test fun componentLicencesMatchTheNoticesEntries() {
        val blocks = notices.split(Regex("""\n-{20,}\n""")).mapNotNull { block ->
            val title = Regex("""^\d+\. (.+)$""", RegexOption.MULTILINE).find(block)?.groupValues?.get(1)?.trim()
            val license = Regex("""^\s*Licen[cs]e: (.+)$""", RegexOption.MULTILINE).find(block)?.groupValues?.get(1)?.trim()
            if (title != null && license != null) title to license else null
        }.toMap()
        for (credit in AboutBoardCopy.components.filterNot { it.name == "ao3_api" }) {
            assertEquals(credit.name, credit.license, blocks[credit.name])
        }
    }

    @Test fun bundledLicenceIsTheRepositoryLicence() {
        val bundled = File("src/main/res/raw/license.txt")
        val root = File("../../LICENSE")
        assertTrue(bundled.exists())
        if (root.exists()) assertArrayEquals(root.readBytes(), bundled.readBytes())
        assertTrue(bundled.readText().contains("GNU AFFERO GENERAL PUBLIC LICENSE"))
    }

    @Test fun noticesCallKudosAgplNotGpl() {
        // iOS ThirdPartyNotices.txt still says GPL-3.0 (audit §4, possible iOS bug 1); Android's must not.
        assertTrue(notices.contains("GNU Affero General Public License"))
        assertFalse(notices.contains("Kudos is free software released under the GNU General Public License"))
        assertFalse(notices.contains("Kudos is GPL-3.0"))
    }

    /** iOS `SystemBoardCopyTests.aboutWhatsNewBulletsMatchLiveBoard` (Android has no Duo line). */
    @Test fun aboutWhatsNewBulletsMatchLiveBoard() {
        assertEquals(
            listOf(
                "Read Aloud with natural voices that run on your phone.",
                "Reading Queues remember where you left off in every work."
            ),
            AboutBoardCopy.whatsNewItems
        )
        assertEquals(
            "Kudos is a fan-made, open-source app. It is not affiliated with the Organization " +
                "for Transformative Works or Archive of Our Own.",
            AboutBoardCopy.DISCLAIMER
        )
    }

    @Test fun documentParagraphsSplitAtBlankLinesAndKeepEveryLine() {
        val text = "Title\n=====\n\n   1. One\n   two\n\n\n\nEnd\n"
        assertEquals(listOf("Title\n=====\n", "   1. One\n   two\n", "End\n"), aboutDocumentParagraphs(text))
        assertEquals(emptyList<String>(), aboutDocumentParagraphs(""))
        val all = aboutDocumentParagraphs(notices).joinToString("")
        assertEquals(notices.lines().filter { it.isNotBlank() }, all.lines().filter { it.isNotBlank() })
    }
}
