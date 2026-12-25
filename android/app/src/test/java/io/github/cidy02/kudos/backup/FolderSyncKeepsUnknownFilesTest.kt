package io.github.cidy02.kudos.backup

import android.content.Context
import android.net.Uri
import androidx.datastore.preferences.core.PreferenceDataStoreFactory
import androidx.documentfile.provider.DocumentFile
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.data.local.KudosDatabase
import io.github.cidy02.kudos.data.local.entity.toEntity
import io.github.cidy02.kudos.data.preferences.SettingsRepository
import io.github.cidy02.kudos.files.FontFileStore
import io.github.cidy02.kudos.files.WorkFileStore
import io.github.cidy02.kudos.works.converters.EpubBuilder
import java.io.File
import java.nio.file.Files
import java.time.Instant
import java.util.Locale
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * DATA-16 (iOS T-685, written by the iOS orchestrator for Android): Folder Sync keeps what it
 * does not know and refuses newer manifests. iOS writes no HTML copies or v9 manifest into a
 * shared folder until Android ships this (owner, option (a), 2026-12-12), so there is no iOS
 * test to mirror yet: the folders here are invented from the planned v9 names in
 * `docs/html-library/DESIGN.md` (`Works/<uuid>.html`, `HTMLOriginals/<uuid>.html` and its
 * sidecar). iOS's own pruning (`FolderSyncService.removeOrphans`, `removeOrphanedOriginals`) and
 * `CrossPlatformFolderSyncTests` are the behaviour around them.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class FolderSyncKeepsUnknownFilesTest {
    private lateinit var context: Context
    private lateinit var database: KudosDatabase
    private lateinit var settingsScope: CoroutineScope
    private lateinit var settingsRepository: SettingsRepository
    private lateinit var workFileStore: WorkFileStore
    private lateinit var fontFileStore: FontFileStore
    private lateinit var syncRepository: SyncRepository
    private lateinit var backupRepository: BackupRepository
    private lateinit var persistenceGate: PersistenceGate
    private lateinit var safRoot: File
    private lateinit var treeUri: Uri
    private lateinit var provider: FakeTempDocumentsProvider

    @Before
    fun setUp() {
        context = ApplicationProvider.getApplicationContext()
        database = Room.inMemoryDatabaseBuilder(context, KudosDatabase::class.java)
            .allowMainThreadQueries()
            .build()
        settingsScope = CoroutineScope(Dispatchers.IO + SupervisorJob())
        val settingsDir = Files.createTempDirectory("kudos-data16-settings").toFile()
        settingsRepository = SettingsRepository(
            PreferenceDataStoreFactory.create(
                scope = settingsScope,
                produceFile = { File(settingsDir, "settings.preferences_pb") }
            )
        )
        val filesRoot = Files.createTempDirectory("kudos-data16-files")
        workFileStore = WorkFileStore(filesRoot)
        fontFileStore = FontFileStore(filesRoot)
        persistenceGate = PersistenceGate()
        backupRepository = BackupRepository(
            database = database,
            workFileStore = workFileStore,
            fontFileStore = fontFileStore,
            settingsRepository = settingsRepository,
            persistenceGate = persistenceGate,
            clock = { CLOCK },
            uuidFactory = { "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb" },
            appVersion = "test"
        )
        safRoot = Files.createTempDirectory("kudos-data16-saf").toFile()
        provider = FakeTempDocumentsProvider()
        treeUri = provider.install(context, safRoot)
        syncRepository = newSyncRepository()
        runBlocking {
            settingsRepository.updateSyncFolderUri(treeUri.toString())
            settingsRepository.updateSyncIsEnabled(true)
        }
    }

    /** A new instance, as after an app restart: nothing but what is stored carries over. */
    private fun newSyncRepository() = SyncRepository(
        context = context,
        settingsRepository = settingsRepository,
        backupRepository = backupRepository,
        workFileStore = workFileStore,
        fontFileStore = fontFileStore,
        persistenceGate = persistenceGate,
        clock = { CLOCK },
        scheduleBackgroundSync = {}
    )

    @After
    fun tearDown() {
        BackupLimits.manifestReadLimitOverride = null
        database.close()
        settingsScope.cancel()
        safRoot.deleteRecursively()
    }

    // ------------------------------------------------------------------ names

    @Test
    fun onlyAnEpubNamedByAWorksUuidIsAPrunableWorksFile() {
        assertTrue(BackupPaths.isSyncEpubFileName("${IOS_WORK.uppercase(Locale.ROOT)}.epub"))
        assertTrue("older Android builds wrote lowercase", BackupPaths.isSyncEpubFileName("$IOS_WORK.epub"))
        listOf(
            "${IOS_WORK.uppercase(Locale.ROOT)}.html", // iOS v9 HTML copy
            "$IOS_WORK.html",
            "${IOS_WORK.uppercase(Locale.ROOT)}.EPUB",
            "${IOS_WORK.uppercase(Locale.ROOT)}.pdf",
            "${IOS_WORK.uppercase(Locale.ROOT)} (1).epub", // a provider's conflict copy
            "${IOS_WORK.uppercase(Locale.ROOT)}.epub.icloud",
            "CCCCcccc-cccc-4ccc-8ccc-cccccccccccc.epub", // neither app writes mixed case
            "1-1-1-1-1.epub", // Java's UUID parser takes this; it is not a work's name
            "zzzzzzzz-zzzz-4zzz-8zzz-zzzzzzzzzzzz.epub",
            "notes.epub",
            ".epub",
            "index.json"
        ).forEach { assertFalse(it, BackupPaths.isSyncEpubFileName(it)) }
    }

    @Test
    fun onlyATrueTypeOrOpenTypeFontIsAPrunableFontsFile() {
        listOf("reader.otf", "Reader.TTF", "Café.otf", "reader-restored-1.otf")
            .forEach { assertTrue(it, BackupPaths.isSyncFontFileName(it)) }
        listOf("reader.woff2", "fonts.json", "reader.ttc", "README", ".hidden.otf", "a".repeat(130) + ".otf")
            .forEach { assertFalse(it, BackupPaths.isSyncFontFileName(it)) }
    }

    // ------------------------------------------------------------------ pruning

    @Test
    fun pruningRemovesOnlyOrphanedEpubsAndFontsAndKeepsHtmlCopiesAndOtherFormats() = runTest {
        // A readable v8 manifest (iOS today) that already carries keys a v9 build would add,
        // beside a folder holding HTML copies, an HTML original and files of other formats.
        seedLocalWork(ANDROID_WORK, "Android's work")
        val kudos = ensureKudosLibrary()
        writeChild(kudos, BackupPaths.MANIFEST, iosManifest(version = BackupVersion.CURRENT).toByteArray())
        val works = kudos.createDirectory(BackupPaths.WORKS_DIRECTORY)!!
        writeChild(works, "${IOS_WORK.uppercase(Locale.ROOT)}.epub", IOS_EPUB)
        writeChild(works, "${IOS_WORK.uppercase(Locale.ROOT)}.html", IOS_HTML)
        // Of no listed work: the two EPUBs are this app's names and go; the rest stay.
        writeChild(works, "${ORPHAN_UPPER.uppercase(Locale.ROOT)}.epub", "gone".toByteArray())
        writeChild(works, "$ORPHAN_LOWER.epub", "gone too".toByteArray())
        val kept = mapOf(
            "${ORPHAN_UPPER.uppercase(Locale.ROOT)}.html" to IOS_HTML,
            "${ORPHAN_UPPER.uppercase(Locale.ROOT)}.pdf" to "%PDF-1.7".toByteArray(),
            "${ORPHAN_UPPER.uppercase(Locale.ROOT)} (1).epub" to "provider copy".toByteArray(),
            "notes.txt" to "someone else's".toByteArray()
        )
        kept.forEach { (name, bytes) -> writeChild(works, name, bytes) }
        val fonts = kudos.createDirectory(BackupPaths.FONTS_DIRECTORY)!!
        writeChild(fonts, "orphan.otf", "gone".toByteArray())
        writeChild(fonts, "orphan.TTF", "gone".toByteArray())
        writeChild(fonts, "fonts.json", "{}".toByteArray())
        writeChild(fonts, "orphan.woff2", "kept".toByteArray())
        val htmlOriginals = kudos.createDirectory(HTML_ORIGINALS)!!
        writeChild(htmlOriginals, "${IOS_WORK.uppercase(Locale.ROOT)}.html", IOS_HTML)
        writeChild(htmlOriginals, "${IOS_WORK.uppercase(Locale.ROOT)}.sha256", "digest".toByteArray())
        writeChild(htmlOriginals, "${ORPHAN_UPPER.uppercase(Locale.ROOT)}.html", IOS_HTML)
        provider.deletions.clear()

        val result = syncRepository.runSync()
        assertTrue("$result", result is SyncResult.Success)

        assertEquals(
            setOf(
                "${ORPHAN_UPPER.uppercase(Locale.ROOT)}.epub", "$ORPHAN_LOWER.epub",
                "orphan.otf", "orphan.TTF"
            ),
            provider.deletions.toSet()
        )
        val worksAfter = requireKudosLibrary().findFile(BackupPaths.WORKS_DIRECTORY)!!
        val names = worksAfter.listFiles().mapNotNull { it.name }.toSet()
        assertEquals(
            kept.keys + setOf(
                "${IOS_WORK.uppercase(Locale.ROOT)}.epub",
                "${IOS_WORK.uppercase(Locale.ROOT)}.html",
                BackupPaths.iosEpubAssetIdentifier(ANDROID_WORK)
            ),
            names
        )
        kept.forEach { (name, bytes) -> assertArrayEquals(name, bytes, readDocument(worksAfter.findFile(name)!!)) }
        assertArrayEquals(IOS_HTML, readDocument(worksAfter.findFile("${IOS_WORK.uppercase(Locale.ROOT)}.html")!!))
        assertEquals(
            setOf("fonts.json", "orphan.woff2"),
            requireKudosLibrary().findFile(BackupPaths.FONTS_DIRECTORY)!!.listFiles().mapNotNull { it.name }.toSet()
        )
        assertEquals(
            "Android never touches HTMLOriginals/",
            3, requireKudosLibrary().findFile(HTML_ORIGINALS)!!.listFiles().size
        )

        // What the manifest held that this build does not model stays in the one it writes.
        val written = Json.parseToJsonElement(
            readDocument(requireKudosLibrary().findFile(BackupPaths.MANIFEST)!!).toString(Charsets.UTF_8)
        ).jsonObject
        assertEquals(BackupVersion.CURRENT, written["version"]!!.jsonPrimitive.content.toInt())
        assertEquals(IOS_HTML_ORIGINALS_KEY, written["htmlOriginals"])
        val iosRecord = written["works"]!!.jsonArray.map { it.jsonObject }
            .single { it["id"]!!.jsonPrimitive.content.equals(IOS_WORK, ignoreCase = true) }
        assertEquals(JsonPrimitive(true), iosRecord["hasHTML"])
        assertEquals(JsonPrimitive(HTML_DIGEST), iosRecord["htmlDigest"])
    }

    // ------------------------------------------------------------------ newer manifests

    // The v9 manifest is v8-shaped apart from its version and the HTML keys: it would decode
    // but for the version, and is refused for that alone.
    @Test
    fun aNewerManifestWithNoBakStopsTheSyncAndNothingInTheFolderChanges() = runTest {
        assertRefused(live = iosManifest(version = 9).toByteArray(), bak = null)
    }

    @Test
    fun aNewerManifestWithAReadableBakStopsTheSyncAndNothingInTheFolderChanges() = runTest {
        // The .bak is never read in place of a live manifest that is whole JSON.
        assertRefused(
            live = iosManifest(version = 9).toByteArray(),
            bak = iosManifest(version = BackupVersion.CURRENT, exportedAt = "2025-12-01T00:00:00Z").toByteArray()
        )
    }

    @Test
    fun aNewerManifestWithANewerBakStopsTheSyncAndNothingInTheFolderChanges() = runTest {
        assertRefused(
            live = iosManifest(version = 9).toByteArray(),
            bak = iosManifest(version = 9, exportedAt = "2025-12-01T00:00:00Z").toByteArray()
        )
    }

    @Test
    fun aCutShortManifestWithANewerBakStopsTheSync() = runTest {
        // Cut short, the live file is damage; the .bak that stands in for it is a newer
        // version's, and a manifest written from this library would drop what it lists.
        val v9 = iosManifest(version = 9).toByteArray()
        assertRefused(live = v9.copyOf(v9.size / 2), bak = iosManifest(version = 9, exportedAt = "2025-12-01T00:00:00Z").toByteArray())
    }

    @Test
    fun aMissingManifestWithANewerBakStopsTheSync() = runTest {
        assertRefused(live = null, bak = iosManifest(version = 9, exportedAt = "2025-12-01T00:00:00Z").toByteArray())
    }

    @Test
    fun aCutShortManifestWithAReadableBakRecoversAndPrunesNothing() = runTest {
        // Damage, not a newer version: no device can read the live file, and the .bak is this
        // folder's previous manifest. The run writes a whole manifest and, having read only the
        // .bak, prunes nothing, the HTML copies included.
        seedLocalWork(ANDROID_WORK, "Android's work")
        val live = iosManifest(version = BackupVersion.CURRENT).toByteArray()
        seedMixedV9Folder(
            live = live.copyOf(live.size / 2),
            bak = iosManifest(version = BackupVersion.CURRENT, exportedAt = "2025-12-01T00:00:00Z").toByteArray()
        )
        val orphan = "${ORPHAN_UPPER.uppercase(Locale.ROOT)}.epub"
        writeChild(requireKudosLibrary().findFile(BackupPaths.WORKS_DIRECTORY)!!, orphan, "kept".toByteArray())
        provider.deletions.clear()

        val result = syncRepository.runSync()
        assertTrue("$result", result is SyncResult.Success)

        assertTrue("nothing pruned: ${provider.deletions}", provider.deletions.isEmpty())
        val works = requireKudosLibrary().findFile(BackupPaths.WORKS_DIRECTORY)!!
        listOf(orphan, "${IOS_WORK.uppercase(Locale.ROOT)}.html", "${ORPHAN_UPPER.uppercase(Locale.ROOT)}.html")
            .forEach { assertTrue(it, works.findFile(it) != null) }
        BackupValidator.decodeManifest(readDocument(requireKudosLibrary().findFile(BackupPaths.MANIFEST)!!))
    }

    @Test
    fun aNewerConflictCopyIsKeptAndNothingIsPrunedWhileItIsThere() = runTest {
        // A provider's "manifest (1).json" this build cannot read is left where it is (iOS
        // `foldConflictVersions` leaves an unreadable version unresolved), and the run prunes
        // nothing while it is there. The live manifest is readable, so the run still writes.
        seedLocalWork(ANDROID_WORK, "Android's work")
        val kudos = ensureKudosLibrary()
        writeChild(kudos, BackupPaths.MANIFEST, iosManifest(version = BackupVersion.CURRENT).toByteArray())
        val conflict = iosManifest(version = 9, exportedAt = "2026-02-01T00:00:00Z").toByteArray()
        writeChild(kudos, "manifest (1).json", conflict)
        val works = kudos.createDirectory(BackupPaths.WORKS_DIRECTORY)!!
        writeChild(works, "${IOS_WORK.uppercase(Locale.ROOT)}.epub", IOS_EPUB)
        val orphan = "${ORPHAN_UPPER.uppercase(Locale.ROOT)}.epub"
        writeChild(works, orphan, "listed only in the newer copy".toByteArray())
        provider.deletions.clear()

        assertTrue(syncRepository.runSync() is SyncResult.Success)

        assertTrue("nothing pruned: ${provider.deletions}", provider.deletions.isEmpty())
        assertArrayEquals(conflict, readDocument(requireKudosLibrary().findFile("manifest (1).json")!!))
        assertTrue(requireKudosLibrary().findFile(BackupPaths.WORKS_DIRECTORY)!!.findFile(orphan) != null)
    }

    // ------------------------------------------------------------------ fix round 1

    // Review P3-1: a .bak over this device's read limit is not "no manifest". Taken as one, the
    // run published this library alone over a folder whose index it never read.
    @Test
    fun aCutShortManifestWithABakOverTheReadLimitStopsTheSyncAsALiveOneDoes() = runTest {
        val live = iosManifest(version = BackupVersion.CURRENT).toByteArray()
        val bak = iosManifest(version = BackupVersion.CURRENT, exportedAt = "2025-12-01T00:00:00Z").toByteArray()
        BackupLimits.manifestReadLimitOverride = bak.size.toLong() - 1
        assertRefused(live = live.copyOf(live.size / 4), bak = bak, message = UNREADABLE_MANIFEST_MESSAGE)
    }

    @Test
    fun aMissingManifestWithABakOverTheReadLimitStopsTheSync() = runTest {
        val bak = iosManifest(version = BackupVersion.CURRENT, exportedAt = "2025-12-01T00:00:00Z").toByteArray()
        BackupLimits.manifestReadLimitOverride = bak.size.toLong() - 1
        assertRefused(live = null, bak = bak, message = UNREADABLE_MANIFEST_MESSAGE)
    }

    @Test
    fun afterARecoveryLaterRunsKeepWhatTheLostManifestListedUntilAnotherDeviceWritesOverIt() = runTest {
        // Review P2-1. The live manifest is cut short and there is no .bak: the run publishes
        // this library and prunes nothing. The runs after it read that manifest as current;
        // they used to prune every EPUB, font and original it does not list, another device's.
        seedLocalWork(ANDROID_WORK, "Android's work")
        seedLocalWork(DELETED_HERE, "Deleted here after the recovery")
        val kudos = ensureKudosLibrary()
        writeChild(kudos, BackupPaths.MANIFEST, "{ \"version\": 8, \"works\": [".toByteArray())
        val works = kudos.createDirectory(BackupPaths.WORKS_DIRECTORY)!!
        val listedLater = "${IOS_WORK.uppercase(Locale.ROOT)}.epub"
        val neverListed = "${ORPHAN_UPPER.uppercase(Locale.ROOT)}.epub"
        writeChild(works, listedLater, IOS_EPUB)
        writeChild(works, neverListed, "the lost manifest listed it".toByteArray())
        writeChild(kudos.createDirectory(BackupPaths.FONTS_DIRECTORY)!!, "theirs.otf", "a font".toByteArray())
        val originalName = "${ORPHAN_UPPER.uppercase(Locale.ROOT)}.pdf"
        writeChild(kudos.createDirectory(BackupPaths.ORIGINALS_DIRECTORY)!!, originalName, "%PDF-1.7".toByteArray())
        val theirs = listOf(
            "${BackupPaths.WORKS_DIRECTORY}/$listedLater",
            "${BackupPaths.WORKS_DIRECTORY}/$neverListed",
            "${BackupPaths.FONTS_DIRECTORY}/theirs.otf",
            "${BackupPaths.ORIGINALS_DIRECTORY}/$originalName"
        )
        provider.deletions.clear()

        // The recovery.
        assertTrue(syncRepository.runSync() is SyncResult.Success)
        BackupValidator.decodeManifest(readDocument(requireKudosLibrary().findFile(BackupPaths.MANIFEST)!!))
        assertTrue("${provider.deletions}", provider.deletions.isEmpty())

        // Two runs, an app restart before them: the manifest each reads is this device's own.
        syncRepository = newSyncRepository()
        repeat(2) { assertTrue(syncRepository.runSync() is SyncResult.Success) }
        assertTrue("nothing of the other device's is pruned: ${provider.deletions}", provider.deletions.isEmpty())
        theirs.forEach { assertTrue(it, it in snapshot()) }

        // The hold keeps only those: a work deleted here since still loses its EPUB.
        database.workDao().deleteById(DELETED_HERE)
        workFileStore.deleteWorkEpub(DELETED_HERE)
        syncRepository = newSyncRepository()
        assertTrue(syncRepository.runSync() is SyncResult.Success)
        assertEquals(listOf(BackupPaths.iosEpubAssetIdentifier(DELETED_HERE)), provider.deletions)
        theirs.forEach { assertTrue(it, it in snapshot()) }
        provider.deletions.clear()

        // Another device writes over this device's manifest from its own view of the folder.
        writeChild(requireKudosLibrary(), BackupPaths.MANIFEST, iosManifest(version = BackupVersion.CURRENT).toByteArray())
        syncRepository = newSyncRepository()
        assertTrue(syncRepository.runSync() is SyncResult.Success)

        // Pruning is as it was: what that manifest lists stays, and the rest goes.
        assertEquals(setOf(neverListed, "theirs.otf", originalName), provider.deletions.toSet())
        assertTrue(snapshot().containsKey("${BackupPaths.WORKS_DIRECTORY}/$listedLater"))
        assertTrue(snapshot().containsKey("${BackupPaths.WORKS_DIRECTORY}/${BackupPaths.iosEpubAssetIdentifier(ANDROID_WORK)}"))
        assertTrue(
            "the hold is gone",
            context.getSharedPreferences(FolderSyncRecoveryHold.PREFERENCES, Context.MODE_PRIVATE).all.isEmpty()
        )
    }

    @Test
    fun aFolderWithFilesAndNoManifestKeepsThemPastTheRunsAfterItsFirstWrite() = runTest {
        // Review P2-1, the other way in: EPUBs in the folder and no manifest at all.
        seedLocalWork(ANDROID_WORK, "Android's work")
        val works = ensureKudosLibrary().createDirectory(BackupPaths.WORKS_DIRECTORY)!!
        val theirs = "${ORPHAN_UPPER.uppercase(Locale.ROOT)}.epub"
        writeChild(works, theirs, "another device's".toByteArray())
        provider.deletions.clear()

        repeat(3) { run ->
            if (run == 1) syncRepository = newSyncRepository()
            assertTrue(syncRepository.runSync() is SyncResult.Success)
        }

        assertTrue("${provider.deletions}", provider.deletions.isEmpty())
        assertTrue(snapshot().containsKey("${BackupPaths.WORKS_DIRECTORY}/$theirs"))
    }

    // ------------------------------------------------------------------ helpers

    /** iOS v9-style folder: Works/ with EPUBs and HTML copies, HTMLOriginals/, a font. */
    private fun seedMixedV9Folder(live: ByteArray?, bak: ByteArray?) {
        val kudos = ensureKudosLibrary()
        live?.let { writeChild(kudos, BackupPaths.MANIFEST, it) }
        bak?.let { writeChild(kudos, BackupPaths.MANIFEST_BACKUP, it) }
        val works = kudos.createDirectory(BackupPaths.WORKS_DIRECTORY)!!
        writeChild(works, "${IOS_WORK.uppercase(Locale.ROOT)}.epub", IOS_EPUB)
        writeChild(works, "${IOS_WORK.uppercase(Locale.ROOT)}.html", IOS_HTML)
        writeChild(works, "${ORPHAN_UPPER.uppercase(Locale.ROOT)}.html", IOS_HTML)
        val htmlOriginals = kudos.createDirectory(HTML_ORIGINALS)!!
        writeChild(htmlOriginals, "${IOS_WORK.uppercase(Locale.ROOT)}.html", IOS_HTML)
        val fonts = kudos.createDirectory(BackupPaths.FONTS_DIRECTORY)!!
        writeChild(fonts, "unlisted.otf", "a font no manifest this build read lists".toByteArray())
    }

    private suspend fun assertRefused(live: ByteArray?, bak: ByteArray?, message: String = NEWER_MANIFEST_MESSAGE) {
        seedLocalWork(ANDROID_WORK, "Android's work")
        seedMixedV9Folder(live = live, bak = bak)
        val before = snapshot()
        provider.deletions.clear()
        provider.renames.clear()

        val result = syncRepository.runSync()

        assertEquals(SyncResult.Error(message), result)
        val after = snapshot()
        assertEquals("no file or folder added or removed", before.keys, after.keys)
        before.forEach { (path, bytes) -> assertArrayEquals(path, bytes, after.getValue(path)) }
        assertTrue("${provider.deletions}", provider.deletions.isEmpty())
        assertTrue("${provider.renames}", provider.renames.isEmpty())
        // Nothing of the folder's was taken into this library, and no sync is remembered.
        assertNull(database.workDao().getById(IOS_WORK))
        assertNull(settingsRepository.settings.first().sync.lastManifestDigest)
    }

    /** Every file and folder under KudosLibrary by path, files with their bytes. */
    private fun snapshot(): Map<String, ByteArray> {
        fun walk(dir: DocumentFile, prefix: String): List<Pair<String, ByteArray>> =
            dir.listFiles().flatMap { file ->
                val path = prefix + file.name
                if (file.isDirectory) listOf("$path/" to ByteArray(0)) + walk(file, "$path/")
                else listOf(path to readDocument(file))
            }
        return walk(requireKudosLibrary(), "").toMap()
    }

    private fun iosManifest(version: Int, exportedAt: String = "2026-01-01T00:00:00Z"): String {
        val work = JsonObject(
            mapOf(
                "id" to JsonPrimitive(IOS_WORK.uppercase(Locale.ROOT)),
                "title" to JsonPrimitive("Saved on iPhone"),
                "author" to JsonPrimitive("Invented Author"),
                "summary" to JsonPrimitive(""),
                "sourceURL" to JsonPrimitive("https://archiveofourown.org/works/900000001"),
                "dateAdded" to JsonPrimitive("2026-01-01T00:00:00Z"),
                "isFavorite" to JsonPrimitive(false),
                "isSaved" to JsonPrimitive(true),
                "isFinished" to JsonPrimitive(false),
                "hasEPUB" to JsonPrimitive(true),
                "isComplete" to JsonPrimitive(true),
                "lastSpineIndex" to JsonPrimitive(0),
                "lastScrollFraction" to JsonPrimitive(0.0),
                // Planned v9 work keys (DESIGN.md "Backups and Folder Sync").
                "hasHTML" to JsonPrimitive(true),
                "htmlDigest" to JsonPrimitive(HTML_DIGEST)
            )
        )
        return JsonObject(
            mapOf(
                "version" to JsonPrimitive(version),
                "exportedAt" to JsonPrimitive(exportedAt),
                "exportedBy" to JsonObject(
                    mapOf(
                        "platform" to JsonPrimitive("ios"),
                        "appVersion" to JsonPrimitive("invented"),
                        "schemaVersion" to JsonPrimitive(version)
                    )
                ),
                "works" to JsonArray(listOf(work)),
                "bookmarks" to JsonArray(emptyList()),
                "fonts" to JsonArray(emptyList()),
                "settings" to Json.parseToJsonElement(BackupJson.encodeToString(BackupSettingsPayload())),
                "htmlOriginals" to IOS_HTML_ORIGINALS_KEY
            )
        ).toString()
    }

    private suspend fun seedLocalWork(id: String, title: String) {
        database.workDao().upsert(
            SavedWork(
                id = id, title = title, author = "Author", dateAdded = CLOCK, isSaved = true, hasEpub = true
            ).toEntity()
        )
        workFileStore.writeWorkEpub(id, EpubBuilder.buildEpub(title, "<p>Android.</p>"))
    }

    private fun ensureKudosLibrary(): DocumentFile {
        val root = DocumentFile.fromTreeUri(context, treeUri)!!
        return root.findFile("KudosLibrary") ?: root.createDirectory("KudosLibrary")!!
    }

    private fun requireKudosLibrary(): DocumentFile =
        DocumentFile.fromTreeUri(context, treeUri)!!.findFile("KudosLibrary") ?: error("KudosLibrary missing")

    private fun writeChild(dir: DocumentFile, name: String, bytes: ByteArray) {
        val file = dir.findFile(name) ?: dir.createFile("application/octet-stream", name) ?: error("create $name")
        context.contentResolver.openOutputStream(file.uri, "wt")!!.use { it.write(bytes) }
    }

    private fun readDocument(file: DocumentFile): ByteArray =
        context.contentResolver.openInputStream(file.uri)!!.use { it.readBytes() }

    companion object {
        private val CLOCK: Instant = Instant.parse("2026-06-26T12:00:00Z")
        private const val HTML_ORIGINALS = "HTMLOriginals"
        private const val ANDROID_WORK = "a0000000-aaaa-4aaa-8aaa-00000000000a"
        private const val IOS_WORK = "c0000000-cccc-4ccc-8ccc-00000000000c"
        private const val ORPHAN_UPPER = "d0000000-dddd-4ddd-8ddd-00000000000d"
        private const val ORPHAN_LOWER = "e0000000-eeee-4eee-8eee-00000000000e"
        private const val DELETED_HERE = "f0000000-ffff-4fff-8fff-00000000000f"
        private const val HTML_DIGEST = "0f0e0d0c0b0a09080706050403020100"
        private val IOS_HTML_ORIGINALS_KEY = Json.parseToJsonElement(
            """[{"workID":"C0000000-CCCC-4CCC-8CCC-00000000000C","fileName":"C0000000-CCCC-4CCC-8CCC-00000000000C.html"}]"""
        )
        private val IOS_EPUB = EpubBuilder.buildEpub("Saved on iPhone", "<p>Invented text.</p>")
        private val IOS_HTML =
            "<!DOCTYPE html><html><body><div id=\"preface\"></div><div id=\"chapters\"><p>Invented.</p></div></body></html>"
                .toByteArray()
    }
}
