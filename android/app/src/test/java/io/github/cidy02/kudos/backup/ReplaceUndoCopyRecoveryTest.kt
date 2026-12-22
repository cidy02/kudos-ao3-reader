package io.github.cidy02.kudos.backup

import android.content.Context
import androidx.datastore.preferences.core.PreferenceDataStoreFactory
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import io.github.cidy02.kudos.core.model.Bookmark
import io.github.cidy02.kudos.core.model.SavedSearch
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.data.local.KudosDatabase
import io.github.cidy02.kudos.data.local.entity.toEntity
import io.github.cidy02.kudos.data.preferences.SettingsRepository
import io.github.cidy02.kudos.files.FontFileStore
import io.github.cidy02.kudos.files.WorkFileStore
import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.file.Files
import java.time.Instant
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * iOS `ReplaceUndoCopyRecoveryTests`: what the Replace step's footer promises, held to what restore
 * does. Replace removes a saved link and a saved search the backup does not list and remembers them
 * as deleted; importing the undo copy with Replace brings them back, and with Merge it does not.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class ReplaceUndoCopyRecoveryTest {
    private val root = Files.createTempDirectory("kudos-replace-undo")
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val db = Room.inMemoryDatabaseBuilder(
        ApplicationProvider.getApplicationContext<Context>(), KudosDatabase::class.java
    ).allowMainThreadQueries().build()
    private val repository = BackupRepository(
        database = db,
        workFileStore = WorkFileStore(root),
        fontFileStore = FontFileStore(root),
        settingsRepository = SettingsRepository(PreferenceDataStoreFactory.create(scope = scope) {
            File(root.toFile(), "settings.preferences_pb")
        }),
        persistenceGate = PersistenceGate(),
        clock = { NOW },
        appVersion = "test"
    )

    @After fun tearDown() {
        db.close()
        scope.cancel()
        root.toFile().deleteRecursively()
        TombstoneSigning.resetForTests()
    }

    /** The undo copy, taken while the records exist, and a newer backup that omits both. */
    private suspend fun fixture(): Pair<ByteArray, ByteArray> {
        db.workDao().upsert(SavedWork(id = id(1), title = "Keep", author = "A", dateAdded = CREATED).toEntity())
        db.bookmarkDao().upsert(Bookmark(id = id(2), title = "Local only",
            urlString = "https://archiveofourown.org/works/1", dateAdded = CREATED).toEntity())
        db.savedSearchDao().upsert(SavedSearch(id = id(3), name = "Local search", dateAdded = CREATED).toEntity())
        val undoCopy = repository.exportV2ZipBytes()
        val manifest = checkNotNull(BackupImporter.importV2Zip(undoCopy).rawManifestJson)
        val incoming = JsonObject(manifest + mapOf(
            "bookmarks" to JsonArray(emptyList()),
            "savedSearches" to JsonArray(emptyList())
        ))
        return undoCopy to zipManifest(incoming)
    }

    @Test fun importingTheUndoCopyWithReplaceBringsBackWhatReplaceRemoved() = runTest {
        val (undoCopy, incoming) = fixture()
        repository.importV2ZipBytes(incoming, BackupImportMode.REPLACE_LIBRARY)

        // Replace took them, as it is meant to.
        assertTrue(db.bookmarkDao().getAll().isEmpty())
        assertTrue(db.savedSearchDao().getAll().isEmpty())

        repository.importV2ZipBytes(undoCopy, BackupImportMode.REPLACE_LIBRARY)

        // Replacing with the undo copy is a real undo: Replace skips tombstones, its own included.
        assertEquals(1, db.bookmarkDao().getAll().size)
        assertEquals(1, db.savedSearchDao().getAll().size)
    }

    /** The reason the footer names Replace and not Merge. */
    @Test fun importingTheUndoCopyWithMergeDoesNotBringThemBack() = runTest {
        val (undoCopy, incoming) = fixture()
        repository.importV2ZipBytes(incoming, BackupImportMode.REPLACE_LIBRARY)

        repository.importV2ZipBytes(undoCopy, BackupImportMode.MERGE)

        assertTrue(db.bookmarkDao().getAll().isEmpty())
        assertTrue(db.savedSearchDao().getAll().isEmpty())
    }

    private companion object {
        val CREATED: Instant = Instant.parse("2024-01-01T00:00:00Z")
        val NOW: Instant = Instant.parse("2026-11-24T00:00:00Z")

        fun id(n: Int) = "e0000000-0000-4000-8000-${n.toString().padStart(12, '0')}"

        fun zipManifest(manifest: JsonObject): ByteArray {
            val bytes = ByteArrayOutputStream()
            ZipOutputStream(bytes).use { zip ->
                zip.putNextEntry(ZipEntry(BackupPaths.MANIFEST))
                zip.write(manifest.toString().toByteArray())
                zip.closeEntry()
            }
            return bytes.toByteArray()
        }
    }
}
