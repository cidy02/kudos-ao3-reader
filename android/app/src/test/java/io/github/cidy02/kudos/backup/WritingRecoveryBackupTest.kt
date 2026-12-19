package io.github.cidy02.kudos.backup

import io.github.cidy02.kudos.network.ao3.writing.recovery.WritingTextRecovery
import java.nio.file.Files
import java.nio.file.Path
import java.time.Instant
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * DATA-6: `manifest.writingRecovery` (iOS `KudosBackupRecoveryCopy`, `Services/BackupAppState.swift`)
 * and the file-by-file fold of `writingRecovery` and `documents` in the pass-through.
 */
class WritingRecoveryBackupTest {
    private val folders = mutableListOf<Path>()
    private val digest = "a".repeat(64)

    private fun temporaryFolder(): Path = Files.createTempDirectory("WritingRecoveryBackupTest").also { folders.add(it) }

    @After fun cleanUp() { folders.forEach { it.toFile().deleteRecursively() } }

    /** Seconds since 2001, as Foundation's `JSONEncoder` writes a `Date`. */
    private fun foundation(epochSeconds: Long): Double = (epochSeconds - 978_307_200L).toDouble()

    private fun entry(text: String, epochSeconds: Long, account: String? = null) =
        WritingTextRecovery.Entry(text, "x", foundation(epochSeconds), account)

    private fun write(folder: Path, name: String, entry: WritingTextRecovery.Entry) {
        Files.createDirectories(folder)
        Files.write(folder.resolve(name), WritingTextRecovery.encode(entry))
    }

    /** iOS `SyncedSettingsTests.writingDraftsArriveAndANewerOneHereIsKept`. */
    @Test fun writingDraftsArriveAndANewerOneHereIsKept() = runBlocking {
        val source = WritingTextRecovery(temporaryFolder())
        val target = WritingTextRecovery(temporaryFolder())
        val name = "$digest.SESSION-1.json"
        write(source.directory, name, entry("first", 1_700_000_000))
        Files.write(source.directory.resolve("notes.json"), "{}".toByteArray()) // not a recovery copy

        val copies = BackupRecoveryCopies.capture(source)
        assertEquals(listOf(name), copies.map { it.fileName })
        BackupRecoveryCopies.apply(copies, target)
        assertEquals("first", target.load(target.directory.resolve(name))?.text)

        write(target.directory, name, entry("kept", 1_700_000_500))
        BackupRecoveryCopies.apply(copies, target)
        assertEquals("kept", target.load(target.directory.resolve(name))?.text)

        val hostile = BackupRecoveryCopy("../../outside.json", entry("first", 1_700_000_000))
        BackupRecoveryCopies.apply(listOf(hostile), target)
        assertFalse(Files.exists(target.directory.parent.resolve("outside.json")))
        assertFalse(Files.exists(target.directory.parent.parent.resolve("outside.json")))
    }

    /** iOS `isValidName`: `<64 hex>.json` or `<64 hex>.<session>.json`. */
    @Test fun onlyTheRecoveryFileNameShapeIsAccepted() {
        val valid = listOf(
            "$digest.json",
            "$digest.0F6B2C8E-1D2A-4B3C-9E8F-7A6B5C4D3E2F.json",
            "$digest.mismatch-0F6B2C8E-1D2A-4B3C-9E8F-7A6B5C4D3E2F-leaving.json",
            "$digest.s_1.json",
            "$digest.${"s".repeat(80)}.json"
        )
        val invalid = listOf(
            "A".repeat(64) + ".json", // digest in capitals
            "a".repeat(63) + ".json",
            "g".repeat(64) + ".json",
            "$digest.${"s".repeat(81)}.json",
            "$digest..json", // empty session
            "$digest.a.b.json",
            "$digest.s 1.json",
            "$digest.sé.json",
            "$digest.s/1.json",
            "$digest.s1.JSON",
            "$digest.s1.json.tmp",
            "$digest",
            "../$digest.json",
            "notes.json",
            ""
        )
        valid.forEach { assertTrue(it, BackupRecoveryCopies.isValidName(it)) }
        invalid.forEach { assertFalse(it, BackupRecoveryCopies.isValidName(it)) }
    }

    @Test fun anUnreadableCopyIsLeftOutOfTheCaptureAndCopiesAreSortedByName() = runBlocking {
        val store = WritingTextRecovery(temporaryFolder())
        write(store.directory, "$digest.b.json", entry("b", 1_700_000_000))
        write(store.directory, "$digest.a.json", entry("a", 1_700_000_100, account = "acct"))
        Files.write(store.directory.resolve("$digest.c.json"), "{not json".toByteArray())
        Files.write(store.directory.resolve("${"b".repeat(64)}.json"), """{"text":"no digest"}""".toByteArray())

        val copies = BackupRecoveryCopies.capture(store)
        assertEquals(listOf("$digest.a.json", "$digest.b.json"), copies.map { it.fileName })
        assertEquals("acct", copies.first().entry.accountDigest)
    }

    @Test fun anUnreadableLocalCopyIsReplacedByTheIncomingOne() = runBlocking {
        val store = WritingTextRecovery(temporaryFolder())
        val name = "$digest.s1.json"
        Files.createDirectories(store.directory)
        Files.write(store.directory.resolve(name), "{broken".toByteArray())
        BackupRecoveryCopies.apply(listOf(BackupRecoveryCopy(name, entry("restored", 1_700_000_000))), store)
        assertEquals("restored", store.load(store.directory.resolve(name))?.text)
    }

    /** iOS writes the copy as `JSONEncoder` writes `Entry` and dates the file `savedAt`. */
    @Test fun aRestoredCopyIsWrittenAsTheEditorWritesItAndDatedByItsSave() = runBlocking {
        val store = WritingTextRecovery(temporaryFolder())
        val key = "$digest.s1.json"
        val older = "$digest.s0.json"
        BackupRecoveryCopies.apply(
            listOf(
                BackupRecoveryCopy(key, entry("newer", 1_700_000_500, account = "d")),
                BackupRecoveryCopy(older, entry("older", 1_700_000_000))
            ),
            store
        )
        val written = Json.parseToJsonElement(Files.readAllBytes(store.directory.resolve(key)).decodeToString()).jsonObject
        assertEquals(JsonPrimitive(foundation(1_700_000_500).toLong()), written["savedAt"])
        assertEquals(JsonPrimitive("d"), written["accountDigest"])
        assertEquals(
            Instant.ofEpochSecond(1_700_000_500),
            Files.getLastModifiedTime(store.directory.resolve(key)).toInstant()
        )
        // The recovery sheet lists the field's copies newest first; nothing was pruned.
        assertEquals(listOf("newer", "older"), store.copies(store.directory.resolve("$digest.json")).map { it.entry.text })
        assertFalse(Files.newDirectoryStream(store.directory).use { files -> files.any { it.fileName.toString().endsWith(".tmp") } })
    }

    /** iOS `KudosBackupContents.clampedArchiveDate`: a save dated past tomorrow is kept as tomorrow. */
    @Test fun aFutureSaveIsClampedToADayAhead() = runBlocking {
        val store = WritingTextRecovery(temporaryFolder())
        val now = Instant.parse("2026-06-01T00:00:00Z")
        val name = "$digest.s1.json"
        BackupRecoveryCopies.apply(listOf(BackupRecoveryCopy(name, entry("future", 4_000_000_000))), store, now)
        val saved = store.load(store.directory.resolve(name))!!
        assertEquals(now.plusSeconds(86_400), WritingTextRecovery.savedAtInstant(saved.savedAt))
        // A genuine later save of the same session still replaces it.
        BackupRecoveryCopies.apply(
            listOf(BackupRecoveryCopy(name, entry("later", now.plusSeconds(90_000).epochSecond))),
            store,
            now.plusSeconds(90_000)
        )
        assertEquals("later", store.load(store.directory.resolve(name))?.text)
    }

    @Test fun aCopyReadsAndWritesAsIOSsManifestEncoderWritesIt() {
        val ios = Json.parseToJsonElement(
            """{"entry":{"accountDigest":"acc","originalDigest":"od","savedAt":"2026-06-26T10:30:00.123Z","text":"Draft \/ é"},"fileName":"$digest.s1.json"}"""
        )
        val copy = requireNotNull(BackupRecoveryCopies.fromJson(ios))
        assertEquals("$digest.s1.json", copy.fileName)
        assertEquals("Draft / é", copy.entry.text)
        assertEquals(Instant.parse("2026-06-26T10:30:00.123Z"), WritingTextRecovery.savedAtInstant(copy.entry.savedAt))
        assertEquals(ios, BackupRecoveryCopies.toJson(copy))
        // Whole seconds and an offset read too; a nil digest is left out.
        val plain = requireNotNull(BackupRecoveryCopies.fromJson(Json.parseToJsonElement(
            """{"fileName":"$digest.json","entry":{"text":"t","originalDigest":"o","savedAt":"2026-06-26T12:30:00+02:00","accountDigest":null}}"""
        )))
        assertNull(plain.entry.accountDigest)
        assertEquals(
            """{"entry":{"originalDigest":"o","savedAt":"2026-06-26T10:30:00.000Z","text":"t"},"fileName":"$digest.json"}""",
            BackupRecoveryCopies.toJson(plain).toString()
        )
    }

    /** iOS `SyncedSettingsTests.oneMalformedEntryLosesOnlyItself` (`LossyArray`), for drafts. */
    @Test fun oneMalformedEntryLosesOnlyItself() {
        val manifest = BackupImporter.decodeManifest(
            """{"version":8,"exportedAt":"2026-06-26T11:00:00Z","writingRecovery":[
                {"fileName":"$digest.a.json","entry":{"text":"a","originalDigest":"o","savedAt":"2026-06-26T10:00:00Z"}},
                {"fileName":7},
                "x",
                {"fileName":"$digest.b.json","entry":{"text":"b","originalDigest":"o","savedAt":"not a date"}},
                {"fileName":"$digest.c.json","entry":{"text":3,"originalDigest":"o","savedAt":"2026-06-26T10:00:00Z"}},
                {"fileName":"$digest.d.json","entry":{"text":"d","savedAt":"2026-06-26T10:00:00Z"}},
                {"fileName":"$digest.e.json","entry":{"text":"e","originalDigest":"o","savedAt":"2026-06-26T10:00:00Z","accountDigest":5}},
                {"fileName":"$digest.f.json","entry":{"text":"f","originalDigest":"o","savedAt":"2026-06-26T10:00:00Z"}}
            ]}""".toByteArray()
        )
        assertEquals(listOf("$digest.a.json", "$digest.f.json"), manifest.writingRecovery?.map { it.fileName })
    }

    /** iOS `try? decodeIfPresent`: a value that is not an array cannot stop the library restoring. */
    @Test fun aWritingRecoveryValueThatIsNotAnArrayReadsAsAbsent() {
        listOf("\"not-an-array\"", "{}", "7", "null").forEach { value ->
            val manifest = BackupImporter.decodeManifest(
                """{"version":8,"exportedAt":"2026-06-26T11:00:00Z","writingRecovery":$value}""".toByteArray()
            )
            assertTrue(value, manifest.writingRecovery.isNullOrEmpty())
        }
    }

    @Test fun aManifestWithoutCopiesOmitsTheKey() {
        val empty = BackupJson.encodeToJsonElement(
            KudosBackupManifest.serializer(),
            BackupLibrarySnapshot().toV2Manifest(Instant.parse("2026-06-26T11:00:00Z"))
        ).jsonObject
        assertFalse("writingRecovery" in empty)
        val one = BackupJson.encodeToJsonElement(
            KudosBackupManifest.serializer(),
            BackupLibrarySnapshot(
                writingRecovery = listOf(BackupRecoveryCopy("$digest.json", entry("t", 1_700_000_000)))
            ).toV2Manifest(Instant.parse("2026-06-26T11:00:00Z"))
        ).jsonObject
        assertEquals("$digest.json", one.getValue("writingRecovery").jsonArray.single().jsonObject["fileName"]?.jsonPrimitive?.content)
    }

    private fun document(name: String, modifiedAt: String?, data: String = "e30="): JsonObject = JsonObject(
        buildMap {
            put("name", JsonPrimitive(name))
            put("data", JsonPrimitive(data))
            modifiedAt?.let { put("modifiedAt", JsonPrimitive(it)) }
        }
    )

    private val documents = namedFileLists.first { it.key == "documents" }
    private val recovery = namedFileLists.first { it.key == "writingRecovery" }

    /**
     * iOS `SyncedSettingsTests.dataFilesTravelOnlyUnderKnownNames` ("an older copy does not replace
     * it") and `KudosBackupDocument.apply`: per file, the newer one stands; nothing is removed.
     */
    @Test fun dataFilesFoldByNameAndTheNewerFileStands() {
        val scan = "subscriptionScan/user%3Aalice.json"
        val primary = JsonArray(listOf(
            document(scan, "2026-06-26T10:00:00.000Z", data = "primary"),
            document("mail/updates.json", "2026-06-26T09:00:00.000Z", data = "primary-mail"),
            document("subscriptionScan/tie.json", "2026-06-26T09:00:00.000Z", data = "primary-tie"),
            JsonObject(mapOf("name" to JsonPrimitive(7)))
        ))
        val fallback = JsonArray(listOf(
            document(scan, "2026-06-26T08:00:00.000Z", data = "older"),
            document("mail/updates.json", "2026-06-26T11:00:00.000Z", data = "newer-mail"),
            document("subscriptionScan/tie.json", "2026-06-26T09:00:00.000Z", data = "fallback-tie"),
            document("subscriptionScan/bob.json", "2026-06-26T07:00:00.000Z", data = "only-fallback"),
            JsonPrimitive("x")
        ))
        val folded = foldNamedFiles(primary, fallback, documents)!!.jsonArray
        assertEquals(
            listOf("primary", "newer-mail", "primary-tie", null, "only-fallback"),
            folded.map { (it as? JsonObject)?.get("data")?.jsonPrimitive?.content }
        )
        assertEquals(JsonObject(mapOf("name" to JsonPrimitive(7))), folded[3])
    }

    @Test fun anUndatedFileLosesAndADuplicateKeepsTheNewest() {
        val primary = JsonArray(listOf(
            document("subscriptionScan/a.json", null, data = "undated"),
            document("subscriptionScan/b.json", "2026-06-26T08:00:00.000Z", data = "b-old"),
            document("subscriptionScan/b.json", "2026-06-26T09:00:00.000Z", data = "b-new")
        ))
        val fallback = JsonArray(listOf(document("subscriptionScan/a.json", "2020-01-01T00:00:00.000Z", data = "dated")))
        val folded = foldNamedFiles(primary, fallback, documents)!!.jsonArray
        assertEquals(listOf("dated", "b-new"), folded.map { it.jsonObject["data"]?.jsonPrimitive?.content })
    }

    @Test fun aSideThatIsNotAnArrayLeavesThePrimaryAsItWas() {
        val array = JsonArray(listOf(document("mail/updates.json", "2026-06-26T09:00:00.000Z")))
        assertEquals(JsonPrimitive("raw"), foldNamedFiles(JsonPrimitive("raw"), array, documents))
        assertEquals(array, foldNamedFiles(array, JsonPrimitive("raw"), documents))
        assertEquals(array, foldNamedFiles(null, array, documents))
        assertEquals(array, foldNamedFiles(kotlinx.serialization.json.JsonNull, array, documents))
        assertNull(foldNamedFiles(null, null, documents))
    }

    @Test fun recoveryCopiesFoldByFileNameAndSave() {
        fun copy(session: String, savedAt: String, text: String) = Json.parseToJsonElement(
            """{"fileName":"$digest.$session.json","entry":{"originalDigest":"o","savedAt":"$savedAt","text":"$text"}}"""
        )
        val folded = foldNamedFiles(
            JsonArray(listOf(copy("s1", "2026-06-26T10:00:00.000Z", "older"), copy("s2", "2026-06-26T10:00:00.000Z", "two"))),
            JsonArray(listOf(copy("s1", "2026-06-26T11:00:00.000Z", "newer"), copy("s3", "2026-06-26T09:00:00.000Z", "three"))),
            recovery
        )!!.jsonArray
        assertEquals(
            listOf("newer", "two", "three"),
            folded.map { it.jsonObject.getValue("entry").jsonObject["text"]?.jsonPrimitive?.content }
        )
    }

    /** The whole-manifest fold (conflict copies, an import over the stored overlay) goes file by file. */
    @Test fun aConflictCopyCannotTakeANewerDataFileAway() {
        val newer = JsonObject(mapOf(
            "version" to JsonPrimitive(8),
            "exportedAt" to JsonPrimitive("2026-06-26T12:00:00.000Z"),
            "documents" to JsonArray(listOf(document("mail/updates.json", "2026-06-26T08:00:00.000Z", data = "stale")))
        ))
        val older = JsonObject(mapOf(
            "version" to JsonPrimitive(8),
            "exportedAt" to JsonPrimitive("2026-06-26T11:00:00.000Z"),
            "documents" to JsonArray(listOf(
                document("mail/updates.json", "2026-06-26T10:00:00.000Z", data = "fresh"),
                document("subscriptionScan/x.json", "2026-06-26T10:00:00.000Z", data = "scan")
            ))
        ))
        val merged = mergeImportedManifestJson(newer, older)
        assertEquals(
            listOf("fresh", "scan"),
            merged.getValue("documents").jsonArray.map { it.jsonObject["data"]?.jsonPrimitive?.content }
        )
        assertEquals(JsonPrimitive("2026-06-26T12:00:00.000Z"), merged["exportedAt"])
    }

    @Test fun replaceKeepsTheOverlaysDataFiles() {
        val incoming = JsonObject(mapOf(
            "version" to JsonPrimitive(8),
            "documents" to JsonArray(listOf(document("subscriptionScan/a.json", "2026-06-26T08:00:00.000Z", data = "incoming")))
        ))
        val previous = JsonObject(mapOf(
            "futureKey" to JsonPrimitive("dropped by Replace"),
            "documents" to JsonArray(listOf(document("mail/updates.json", "2026-06-26T10:00:00.000Z", data = "kept")))
        ))
        val result = carryDocumentsAcrossReplace(incoming, previous)
        assertEquals(
            listOf("incoming", "kept"),
            result.getValue("documents").jsonArray.map { it.jsonObject["data"]?.jsonPrimitive?.content }
        )
        assertFalse("futureKey" in result)
        assertEquals(incoming, carryDocumentsAcrossReplace(incoming, null))
        assertEquals(incoming, carryDocumentsAcrossReplace(incoming, JsonObject(emptyMap())))
    }

    @Test fun savedAtSurvivesTheManifestsMilliseconds() {
        val instant = Instant.parse("2026-06-26T10:30:00.123Z")
        assertEquals(instant, WritingTextRecovery.savedAtInstant(WritingTextRecovery.savedAtValue(instant)))
        // A device's own save keeps sub-millisecond precision on disk; the manifest truncates it,
        // so the copy that comes back is never newer than the one it came from.
        val fine = WritingTextRecovery.savedAtValue(Instant.parse("2026-06-26T10:30:00.123456Z"))
        val travelled = BackupRecoveryCopies.fromJson(
            BackupRecoveryCopies.toJson(BackupRecoveryCopy("$digest.json", WritingTextRecovery.Entry("t", "o", fine)))
        )!!
        assertTrue(WritingTextRecovery.savedAtInstant(travelled.entry.savedAt) <= WritingTextRecovery.savedAtInstant(fine))
    }
}
