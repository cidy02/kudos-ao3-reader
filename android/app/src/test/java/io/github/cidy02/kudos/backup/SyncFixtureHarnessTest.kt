package io.github.cidy02.kudos.backup

import com.google.crypto.tink.subtle.Ed25519Sign
import io.github.cidy02.kudos.core.model.SyncTombstoneRecordType
import io.github.cidy02.kudos.works.WorkRepository
import java.io.File
import java.nio.file.Files
import java.time.Instant
import java.time.temporal.ChronoUnit
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * DATA-9: runs every `docs/sync-fixtures` case on Android, read in place from the repository
 * (as [CrossPlatformRestoreTest] reads `KudosTests/Fixtures`).
 *
 * A v8-compat case builds its local library and incoming manifest with `_v8-builder.json`, runs
 * Android's shipped merge ([BackupMergeService.merge], the code the fixtures' `BMS:` refs name)
 * at `harness.opClock`, and compares the outcome with both columns:
 * - Android matches `expected.ios`: parity. The case passes only if `expected.android` says the
 *   same, or the case is in [STALE_ANDROID_COLUMNS] (Android was fixed after the fixture was
 *   written; the column is out of date).
 * - Android matches `expected.android` but not `expected.ios`: a known gap. It passes only if
 *   the case is in [KNOWN_GAPS], tagged with the package that closes it, so the gap is asserted
 *   as it is today and the fix has to update this table.
 * - Anything else fails.
 *
 * v9-concurrency fixtures describe the op-log protocol no shipped build implements. Their
 * envelope is checked and they are listed, not run ([V9_NOT_RUN]).
 *
 * iOS reference: the fixture columns themselves (docs/SYNC_OPERATION_MATRIX.md); iOS has no
 * runner yet (its half of DATA-9 is written up in docs/android/parity-reviews/DATA-9.md).
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class SyncFixtureHarnessTest {
    private lateinit var cacheDirectory: File

    @Before
    fun setUp() {
        // The receiving device's own key, for tombstones the merge mints (dedupe, Replace).
        val local = Ed25519Sign.KeyPair.newKeyPairFromSeed(SyncFixtureBuilder.signerSeed("receiving-device"))
        TombstoneSigning.initializeWithRawKeyPair(local.privateKey, local.publicKey)
        cacheDirectory = Files.createTempDirectory("kudos-sync-fixtures").toFile()
    }

    @After
    fun tearDown() {
        TombstoneSigning.resetForTests()
        cacheDirectory.deleteRecursively()
    }

    @Test
    fun everyFixtureHasTheSchemaEnvelopeAndIsRunOrListed() {
        val fixtures = fixtures()
        assertTrue("no fixtures found", fixtures.isNotEmpty())
        val schema = SyncFixtureBuilder.readJson(File(SyncFixtureBuilder.fixtureDirectory(), "_schema.json"))
        val schemaId = schema.fixtureText("\$id")
        val problems = mutableListOf<String>()
        fixtures.forEach { (file, fixture) ->
            val where = file.name
            if (fixture.fixtureText("schema") != schemaId) problems += "$where: schema ${fixture.fixtureText("schema")}"
            listOf("id", "slice", "kind", "title", "ids").forEach {
                if (fixture[it] == null) problems += "$where: missing $it"
            }
            when (fixture.fixtureText("kind")) {
                "v8-compat" -> {
                    listOf("harness", "v9Outcome").forEach { if (fixture[it] == null) problems += "$where: missing $it" }
                    val cases = v8Cases(fixture)
                    if (cases.isEmpty()) problems += "$where: no cases"
                    cases.forEach { case ->
                        if ((case.route ?: "") !in ROUTES) problems += "${case.key}: route ${case.route}"
                        listOf("ios", "android").forEach {
                            if (case.expected[it] !is JsonObject) problems += "${case.key}: expected.$it missing"
                        }
                    }
                }
                "v9-concurrency" -> {
                    if (fixture["universes"] !is JsonArray) problems += "$where: no universes"
                    if (fixture.fixtureText("id") !in V9_NOT_RUN.keys) problems += "$where: v9 fixture not listed in V9_NOT_RUN"
                }
                else -> problems += "$where: kind ${fixture.fixtureText("kind")}"
            }
        }
        val v9Ids = fixtures.map { it.second }.filter { it.fixtureText("kind") == "v9-concurrency" }.mapNotNull { it.fixtureText("id") }
        assertEquals("V9_NOT_RUN must list exactly the v9 fixtures", V9_NOT_RUN.keys, v9Ids.toSet())
        assertTrue(problems.joinToString("\n"), problems.isEmpty())
    }

    @Test
    fun v8CompatCasesMatchIosOrARecordedAndroidGap() {
        val cases = fixtures().map { it.second }.filter { it.fixtureText("kind") == "v8-compat" }.flatMap { v8Cases(it) }
        val keys = cases.map { it.key }.toSet()
        val failures = mutableListOf<String>()
        (KNOWN_GAPS.keys + STALE_ANDROID_COLUMNS.keys).filterNot { it in keys }.forEach {
            failures += "$it: listed, but no such fixture case"
        }
        val report = StringBuilder()
        cases.forEach { case ->
            val attempt = runCatching { runCase(case) }
            val outcome = attempt.getOrElse { error ->
                failures += "${case.key}: merge threw ${error::class.simpleName}: ${error.message}"
                report.appendLine("${case.key}: THREW $error")
                return@forEach
            }
            val iosMismatches = outcome.mismatches(case.expected.getValue("ios").jsonObject)
            val androidMismatches = outcome.mismatches(case.expected.getValue("android").jsonObject)
            val gap = KNOWN_GAPS[case.key]
            val stale = STALE_ANDROID_COLUMNS[case.key]
            val verdict = when {
                gap != null -> {
                    // The gap is closed once Android matches the column the gap differs from.
                    val current = gap.currentAndroid?.let { BackupJson.parseToJsonElement(it).jsonObject }
                    val currentMismatches = if (current == null) androidMismatches else outcome.mismatches(current)
                    val closed = if (current == null) iosMismatches.isEmpty() else androidMismatches.isEmpty()
                    when {
                        closed -> "FAIL: the gap is closed; take it out of KNOWN_GAPS (and update the fixture if needed)"
                        currentMismatches.isEmpty() -> "known gap (${gap.tag}): ${gap.rule}"
                        else -> "FAIL: listed gap, but Android no longer behaves as recorded: $currentMismatches"
                    }
                }
                stale != null && iosMismatches.isEmpty() && androidMismatches.isNotEmpty() ->
                    "parity; expected.android is stale ($stale)"
                stale != null && iosMismatches.isEmpty() -> "FAIL: expected.android now matches; take it out of STALE_ANDROID_COLUMNS"
                stale != null -> "FAIL: listed stale, but Android does not match expected.ios"
                iosMismatches.isEmpty() && androidMismatches.isEmpty() -> "parity"
                iosMismatches.isEmpty() -> "FAIL: matches iOS but not expected.android; list it in STALE_ANDROID_COLUMNS"
                androidMismatches.isEmpty() -> "FAIL: matches expected.android but not iOS; list it in KNOWN_GAPS"
                else -> "FAIL: matches neither column"
            }
            if (verdict.startsWith("FAIL")) {
                failures += "${case.key}: $verdict\n  ios: $iosMismatches\n  android: $androidMismatches\n  actual: ${outcome.summary}"
            }
            if ((case.disagreement != null || case.agree == false) && gap == null && stale == null) {
                failures += "${case.key}: the fixture marks a disagreement; list it in KNOWN_GAPS or STALE_ANDROID_COLUMNS"
            }
            report.appendLine("${case.key}: $verdict")
            report.appendLine("  actual: ${outcome.summary}")
            if (iosMismatches.isNotEmpty()) report.appendLine("  vs ios: $iosMismatches")
            if (androidMismatches.isNotEmpty()) report.appendLine("  vs android: $androidMismatches")
        }
        println("DATA-9 sync fixture report\n$report")
        assertTrue(failures.joinToString("\n") + "\n\nReport:\n" + report, failures.isEmpty())
    }

    // region Running a case

    private data class V8Case(
        val fixtureId: String,
        val name: String?,
        val route: String?,
        val harness: JsonObject,
        val ids: Map<String, String>,
        val local: JsonObject,
        val incoming: JsonObject,
        val expected: JsonObject,
        val agree: Boolean?,
        val disagreement: String?
    ) {
        val key: String get() = if (name == null) fixtureId else "$fixtureId/$name"
    }

    private fun v8Cases(fixture: JsonObject): List<V8Case> {
        val id = fixture.fixtureText("id")!!
        val ids = fixture["ids"]!!.jsonObject.mapValues { it.value.jsonPrimitive.content }
        val harness = fixture["harness"] as? JsonObject ?: JsonObject(emptyMap())
        val fixtureAgree = fixture["agree"]?.jsonPrimitive?.booleanOrNull
        val cases = fixture["cases"] as? JsonArray
            ?: return listOf(
                V8Case(
                    id, null, fixture.fixtureText("route"), harness, ids,
                    fixture["local"]!!.jsonObject, fixture["incoming"]!!.jsonObject, fixture["expected"]!!.jsonObject,
                    fixtureAgree, fixture.fixtureText("disagreement")
                )
            )
        return cases.map { element ->
            val case = element.jsonObject
            val caseHarness = case["harness"] as? JsonObject
            V8Case(
                fixtureId = id,
                name = case.fixtureText("name"),
                route = case.fixtureText("route") ?: fixture.fixtureText("route"),
                harness = if (caseHarness == null) harness else JsonObject(harness + caseHarness),
                ids = ids,
                local = case["local"]!!.jsonObject,
                incoming = case["incoming"]!!.jsonObject,
                expected = case["expected"]!!.jsonObject,
                agree = case["agree"]?.jsonPrimitive?.booleanOrNull ?: fixtureAgree,
                disagreement = case.fixtureText("disagreement") ?: fixture.fixtureText("disagreement")
            )
        }
    }

    private fun runCase(case: V8Case): Outcome {
        val builder = SyncFixtureBuilder(case.fixtureId, case.ids, case.harness)
        val opClock = Instant.parse(case.harness.fixtureText("opClock")!!)
        val (localJson, localEpubs) = builder.manifest(case.local, uppercase = false, preserved = true)
        val (incomingJson, incomingEpubs) = builder.manifest(case.incoming, uppercase = true, preserved = false)
        val local = localSnapshot(BackupJson.decodeFromJsonElement(KudosBackupManifest.serializer(), localJson))
        val pack = KudosBackupPackage(
            manifest = BackupJson.decodeFromJsonElement(KudosBackupManifest.serializer(), incomingJson),
            epubFilesByWorkId = incomingEpubs,
            rawManifestJson = incomingJson
        )
        val trusted = case.harness["trust"]?.jsonArray.orEmpty()
            .map { SyncFixtureBuilder.signerPublicKeyHex(it.jsonPrimitive.content) }.toSet()
        val wallBefore = Instant.now()
        val result = BackupMergeService.merge(
            current = local,
            backup = pack,
            mode = when (case.route) {
                "merge" -> BackupImportMode.MERGE
                "replace" -> BackupImportMode.REPLACE_LIBRARY
                else -> BackupImportMode.RECONCILE
            },
            now = opClock,
            trustedPublicKeys = trusted,
            cacheDirectory = cacheDirectory
        )
        val wallAfter = Instant.now()
        val knownTombstoneIds = (local.tombstones.map { it.id } +
            pack.manifest.tombstones.map { it.id }).map(BackupPaths::normalizeIdForComparison).toSet()
        val installed = localEpubs.mapKeys { BackupPaths.normalizeIdForComparison(it.key) } +
            result.epubFilesToWriteByWorkId.mapKeys { BackupPaths.normalizeIdForComparison(it.key) }
        val namedAnnotationIds = (case.local.fixtureList("annotations") + case.incoming.fixtureList("annotations"))
            .map { builder.id(it.fixtureText("id")!!) }.toSet()
        // DATA-7 (X-5): what Replace's apply step does with annotations the snapshot omits
        // (`BackupRepository.removeRecordsAbsentFromReplaceSnapshot`): the row stays, marked pending
        // deletion, with no tombstone. That is iOS's "hidden"; the merge alone only lists them.
        val snapshot = if (case.route == "replace") {
            result.snapshot.copy(
                annotations = result.snapshot.annotations + result.removedAnnotations.map {
                    if (it.isPendingDeletion) it else it.copy(isPendingDeletion = true, deletedAt = opClock)
                }
            )
        } else {
            result.snapshot
        }
        return Outcome(
            builder = builder,
            opClock = opClock,
            wallClock = wallBefore..wallAfter,
            snapshot = snapshot,
            installedDigests = installed.mapValues { SyncFixtureBuilder.sha256Hex(it.value) },
            mintedTombstones = result.snapshot.tombstones
                .count { BackupPaths.normalizeIdForComparison(it.id) !in knownTombstoneIds },
            namedAnnotationIds = namedAnnotationIds
        )
    }

    /** The receiving device's library, through the same mappers a restore uses. */
    private fun localSnapshot(manifest: KudosBackupManifest) = BackupLibrarySnapshot(
        works = manifest.works.map { it.toSavedWork(hasEpub = it.hasEPUB) },
        readingQueues = manifest.readingQueues.orEmpty().map { it.toReadingQueue() },
        readingQueueMemberships = manifest.readingQueueMemberships.orEmpty().map { it.toReadingQueueMembership() },
        annotations = manifest.annotations.orEmpty().map { it.toReadingAnnotation() },
        readingSessions = manifest.readingSessions.orEmpty().map { it.toReadingSession() },
        tombstones = manifest.tombstones.map { it.toSyncTombstone() }
    )

    // endregion

    // region Comparing with a column

    private class Outcome(
        val builder: SyncFixtureBuilder,
        val opClock: Instant,
        val wallClock: ClosedRange<Instant>,
        val snapshot: BackupLibrarySnapshot,
        val installedDigests: Map<String, String>,
        val mintedTombstones: Int,
        val namedAnnotationIds: Set<String>
    ) {
        private fun name(id: String) = builder.nameOf(id)

        private fun isLive(annotation: io.github.cidy02.kudos.core.model.ReadingAnnotation) =
            !annotation.isPendingDeletion && annotation.deletedAt == null

        private fun annotationTombstone(id: String) = snapshot.tombstones.firstOrNull {
            it.recordTypeRaw == SyncTombstoneRecordType.READING_ANNOTATION &&
                BackupPaths.normalizeIdForComparison(it.recordID) == BackupPaths.normalizeIdForComparison(id)
        }

        val summary: JsonObject by lazy {
            buildJsonObject {
                put("works", buildJsonArray {
                    snapshot.works.forEach { work ->
                        add(buildJsonObject {
                            put("key", name(work.id))
                            put("lifecycle", if (work.isDeleted) "deleted" else "live")
                            work.deletedAt?.let { put("deletedAt", it.toString()) }
                            work.permanentDeletionScheduledAt?.let { put("deadline", it.toString()) }
                            builder.labelOfDigest(installedDigests[BackupPaths.normalizeIdForComparison(work.id)])
                                ?.let { put("installedDigest", it) }
                            builder.labelOfDigest(work.epubDigest)?.let { put("recordDigest", it) }
                        })
                    }
                })
                put("memberships", buildJsonArray {
                    snapshot.readingQueueMemberships.forEach {
                        add(buildJsonObject {
                            put("id", name(it.id)); put("queue", name(it.queueID))
                            put("work", name(it.workID)); put("rank", it.sortOrderInQueue)
                        })
                    }
                })
                put("annotations", buildJsonArray {
                    snapshot.annotations.forEach {
                        add(buildJsonObject {
                            put("id", name(it.id)); put("work", name(it.workID)); put("note", it.note)
                            put("live", isLive(it)); put("softDeleted", it.isPendingDeletion)
                            annotationTombstone(it.id)?.let { t -> put("tombstone", t.deletionReason) }
                        })
                    }
                })
                put("readingSessions", buildJsonArray { snapshot.readingSessions.forEach { add(JsonPrimitive(name(it.id))) } })
                put("tombstones", buildJsonArray {
                    snapshot.tombstones.forEach {
                        add(JsonPrimitive("${it.recordTypeRaw}:${name(it.recordID)}:${it.deletionReason}"))
                    }
                })
                put("tombstonesMinted", mintedTombstones)
            }
        }

        /** Every way this outcome differs from [column]; empty means it matches. */
        fun mismatches(column: JsonObject): List<String> {
            val problems = mutableListOf<String>()
            column.forEach { (key, value) ->
                when (key) {
                    "works" -> compareWorks(value.jsonArray, problems)
                    "memberships" -> compareMemberships(value.jsonArray, problems)
                    "annotations" -> compareAnnotations(value.jsonArray, problems)
                    "readingSessions" -> {
                        val expected = value.jsonArray.map { it.jsonPrimitive.content }.toSet()
                        val actual = snapshot.readingSessions.map { name(it.id) }.toSet()
                        if (expected != actual) problems += "readingSessions $actual, expected $expected"
                    }
                    "tombstonesMinted" -> {
                        val expected = value.jsonPrimitive.intOrNull
                        if (expected != mintedTombstones) problems += "tombstonesMinted $mintedTombstones, expected $expected"
                    }
                    else -> problems += "column key '$key' has no Android reading in this harness"
                }
            }
            return problems
        }

        private fun compareWorks(expected: JsonArray, problems: MutableList<String>) {
            val byKey = snapshot.works.associateBy { name(it.id) }
            val expectedKeys = expected.map { (it as? JsonPrimitive)?.content ?: it.jsonObject.fixtureText("key")!! }
            if (expectedKeys.toSet() != byKey.keys) problems += "works ${byKey.keys}, expected $expectedKeys"
            expected.mapNotNull { it as? JsonObject }.forEach { spec ->
                val key = spec.fixtureText("key")!!
                val work = byKey[key] ?: return@forEach
                val workId = BackupPaths.normalizeIdForComparison(work.id)
                spec.forEach { (field, value) ->
                    val want = value.jsonPrimitive.contentOrNull
                    val got: String? = when (field) {
                        "key" -> key
                        "lifecycle" -> if (work.isDeleted) "deleted" else "live"
                        "deletedAt" -> work.deletedAt?.toString()
                        "deadline" -> deadline(work.permanentDeletionScheduledAt, want)
                        "epub", "installedDigest" -> builder.labelOfDigest(installedDigests[workId])
                        "recordDigest" -> builder.labelOfDigest(work.epubDigest)
                        else -> "<no Android reading for $field>"
                    }
                    val same = if (field == "deletedAt" && want != null && got != null) {
                        Instant.parse(want) == Instant.parse(got)
                    } else {
                        want == got
                    }
                    if (!same) problems += "works.$key.$field $got, expected $want"
                }
            }
        }

        /**
         * A countdown started on this device runs from the receiving clock. The fixtures pin that
         * clock to opClock; Android's restore has no seam for it (`BackupMappers.restoredDeletionState`
         * reads `Instant.now()`, the fixture's own clockSubstitution note), so a deadline of
         * opClock + 90 d is checked as wall clock + 90 d at the moment of the merge.
         */
        private fun deadline(actual: Instant?, expected: String?): String? {
            actual ?: return null
            if (expected == null) return actual.toString()
            val wanted = Instant.parse(expected)
            if (wanted == opClock.plus(WorkRepository.RECOVERY_WINDOW)) {
                val earliest = wallClock.start.plus(WorkRepository.RECOVERY_WINDOW).truncatedTo(ChronoUnit.SECONDS)
                val latest = wallClock.endInclusive.plus(WorkRepository.RECOVERY_WINDOW).plusSeconds(1)
                if (actual == wanted || (actual >= earliest && actual <= latest)) return expected
            }
            return actual.toString()
        }

        private fun compareMemberships(expected: JsonArray, problems: MutableList<String>) {
            expected.map { it.jsonObject }.forEach { spec ->
                val queue = spec.fixtureText("queue")!!
                val work = spec.fixtureText("work")!!
                val rows = snapshot.readingQueueMemberships.filter { name(it.queueID) == queue && name(it.workID) == work }
                val where = "memberships($queue, $work)"
                spec.forEach { (field, value) ->
                    when (field) {
                        "queue", "work" -> Unit
                        "count" -> if (rows.size != value.jsonPrimitive.intOrNull) {
                            problems += "$where.count ${rows.size}, expected $value"
                        }
                        "id" -> if (rows.map { name(it.id) } != listOf(value.jsonPrimitive.content)) {
                            problems += "$where.id ${rows.map { name(it.id) }}, expected $value"
                        }
                        "rank" -> if (rows.map { it.sortOrderInQueue } != listOf(value.jsonPrimitive.intOrNull)) {
                            problems += "$where.rank ${rows.map { it.sortOrderInQueue }}, expected $value"
                        }
                        "ids" -> {
                            val want = value.jsonArray.map { it.jsonPrimitive.content }.toSet()
                            val got = rows.map { name(it.id) }.toSet()
                            if (want != got) problems += "$where.ids $got, expected $want"
                        }
                        "ranks" -> {
                            val want = value.jsonObject.mapValues { it.value.jsonPrimitive.intOrNull }
                            val got = rows.associate { name(it.id) to it.sortOrderInQueue }
                            if (want != got) problems += "$where.ranks $got, expected $want"
                        }
                        else -> problems += "$where: no Android reading for $field"
                    }
                }
            }
        }

        private fun compareAnnotations(expected: JsonArray, problems: MutableList<String>) {
            val unmatched = snapshot.annotations.toMutableList()
            expected.map { it.jsonObject }.forEach { spec ->
                if (spec["parkedSibling"]?.jsonPrimitive?.booleanOrNull == true) {
                    val note = spec.fixtureText("note")
                    val sibling = unmatched.firstOrNull {
                        BackupPaths.normalizeIdForComparison(it.id) !in namedAnnotationIds && it.note == note
                    }
                    if (sibling == null) {
                        problems += "annotations: no parked sibling with note '$note'"
                        return@forEach
                    }
                    unmatched -= sibling
                    val wantLive = spec["live"]?.jsonPrimitive?.booleanOrNull
                    if (wantLive != null && isLive(sibling) != wantLive) {
                        problems += "annotations.parkedSibling.live ${isLive(sibling)}, expected $wantLive"
                    }
                    return@forEach
                }
                val idName = spec.fixtureText("id")!!
                val id = builder.id(idName)
                val row = snapshot.annotations.firstOrNull { BackupPaths.normalizeIdForComparison(it.id) == id }
                if (row != null) unmatched -= row
                val where = "annotations.$idName"
                spec.forEach { (field, value) ->
                    val primitive = value.jsonPrimitive
                    when (field) {
                        "id" -> Unit
                        "work" -> if (row == null || name(row.workID) != primitive.content) {
                            problems += "$where.work ${row?.let { name(it.workID) }}, expected ${primitive.content}"
                        }
                        "note" -> if (row?.note != primitive.content) problems += "$where.note ${row?.note}, expected ${primitive.content}"
                        "live" -> {
                            val live = row != null && isLive(row)
                            if (live != primitive.booleanOrNull) problems += "$where.live $live, expected $primitive"
                        }
                        "softDeleted" -> {
                            val soft = row != null && row.isPendingDeletion
                            if (soft != primitive.booleanOrNull) problems += "$where.softDeleted $soft, expected $primitive"
                        }
                        "hardDeleted", "removed" -> {
                            val gone = row == null
                            if (gone != primitive.booleanOrNull) problems += "$where.$field $gone, expected $primitive"
                        }
                        // iOS's Replace hides an annotation the snapshot omits by marking it pending
                        // deletion; Android's apply step does the same (see runCase).
                        "hidden" -> {
                            val hidden = row != null && row.isPendingDeletion
                            if (hidden != primitive.booleanOrNull) problems += "$where.hidden $hidden, expected $primitive"
                        }
                        "tombstone" -> {
                            val reason = annotationTombstone(id)?.deletionReason
                            val wanted = if (primitive.isString) primitive.content else null
                            if (primitive.booleanOrNull == false && reason != null) {
                                problems += "$where.tombstone $reason, expected none"
                            } else if (wanted != null && reason != wanted) {
                                problems += "$where.tombstone $reason, expected $wanted"
                            }
                        }
                        else -> problems += "$where: no Android reading for $field"
                    }
                }
            }
            if (unmatched.isNotEmpty()) {
                problems += "annotations not in the column: ${unmatched.map { "${name(it.id)}(${it.note}, live=${isLive(it)})" }}"
            }
        }
    }

    // endregion

    private fun fixtures(): List<Pair<File, JsonObject>> =
        SyncFixtureBuilder.fixtureDirectory().listFiles { file -> file.name.endsWith(".json") && !file.name.startsWith("_") }
            .orEmpty().sortedBy { it.name }.map { it to SyncFixtureBuilder.readJson(it) }

    /**
     * [currentAndroid] is for a case whose `expected.android` is itself wrong about Android: it
     * holds what Android does today (in the column's own shape), and the gap is closed once
     * Android matches `expected.android`. Without it, today's behaviour is `expected.android`
     * and the gap is closed once Android matches `expected.ios`.
     */
    private data class Gap(val tag: String, val rule: String, val currentAndroid: String? = null)

    private companion object {
        val ROUTES = setOf("merge", "reconcile", "replace", "folderImport")

        /**
         * Android behaves as `expected.android` says and differs from iOS. Each entry names the
         * package that closes it (docs/android/PARITY_AUDIT.md). When that package lands, this
         * test fails until the entry is removed, which is the point.
         */
        val KNOWN_GAPS = mapOf(
            "b3/empty-string locator" to Gap(
                "iOS (X-10, DEC-21: blank anchors never dedupe; Android is the decided behaviour)",
                "X-10: iOS dedupes two bookmarks with an empty locator"
            ),
            "b3/whitespace-only locator" to Gap(
                "iOS (X-10, DEC-21: blank anchors never dedupe; Android is the decided behaviour)",
                "X-10: iOS dedupes two bookmarks with a whitespace-only locator"
            )
        )

        /**
         * Android now matches `expected.ios`; `expected.android` records the behaviour before a
         * later fix. The fixture column should be updated by whoever next edits the fixtures.
         */
        val STALE_ANDROID_COLUMNS = mapOf(
            "b3/Replace, annotations key absent" to "A-563: an absent key keeps rows",
            "e1/key omitted" to "A-563: an absent key keeps rows and mints no tombstones",
            "b1" to "DATA-4 (X-4): memberships match by (queue, work) and keep the local id",
            "b1r" to "DATA-4 (X-4): memberships match by (queue, work) and keep the local id",
            "a2/trusted non-permanent tombstone within the window" to
                "DATA-7 (X-6): the archive's Recently Deleted copy is restored while its window is open",
            "b3/Replace, annotations key present and []" to
                "DATA-7 (X-5): Replace hides the omitted annotation (pending deletion, no tombstone), as iOS"
        )

        /** v9 op-log fixtures: no shipped build has a v9 reducer, so neither platform runs them. */
        val V9_NOT_RUN = mapOf(
            "a4" to "v9 lifecycle", "a5" to "v9 reacquire after purge", "b2" to "v9 duplicate identity",
            "c2" to "v9 asset versions", "c3" to "v9 pending asset reference", "d1" to "v9 membership epochs",
            "d2" to "v9 setting entry reset", "f1" to "v9 incomparable cuts", "f2" to "v9 retention equivalence",
            "g1" to "v9 round-6 goldens", "h1" to "v9 split LWW"
        )
    }
}
