package io.github.cidy02.kudos.backup

import com.google.crypto.tink.subtle.Ed25519Sign
import io.github.cidy02.kudos.core.model.SyncTombstone
import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.security.MessageDigest
import java.time.Instant
import java.util.Locale
import java.util.UUID
import java.util.zip.CRC32
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive

/**
 * Builds the v8 manifests a `docs/sync-fixtures` v8-compat case describes, following
 * `docs/sync-fixtures/_v8-builder.json`: a record names only what the case varies and
 * every other field is the builder's default, so each run builds the same bytes.
 *
 * The incoming manifest is iOS-shaped (uppercase ids, as iOS writes them); the local
 * library is Android-shaped (lowercase ids). Both platforms read either.
 */
internal class SyncFixtureBuilder(
    private val fixtureId: String,
    private val ids: Map<String, String>,
    private val harness: JsonObject
) {
    /** Every id this builder minted, lowercase, back to the symbolic name the fixture used. */
    val namesById = linkedMapOf<String, String>()

    /** Digest (lowercase hex) of each EPUB this builder made, back to its fixture label. */
    val labelsByDigest = linkedMapOf<String, String>()

    private val epubBytesByLabel = linkedMapOf<String, ByteArray>()

    init {
        ids.forEach { (name, id) -> namesById[id.lowercase(Locale.ROOT)] = name }
    }

    fun id(name: String): String {
        val id = ids[name] ?: uuid5(NAMESPACE, "$fixtureId/$name").toString()
        namesById[id.lowercase(Locale.ROOT)] = name
        return id.lowercase(Locale.ROOT)
    }

    fun nameOf(id: String): String = namesById[BackupPaths.normalizeIdForComparison(id)] ?: id

    fun epubBytes(label: String): ByteArray = epubBytesByLabel.getOrPut(label) {
        val spec = (harness["assetBytes"] as? JsonObject)?.get(label) as? JsonObject
        val size = spec?.get("size")?.jsonPrimitive?.intOrNull ?: 0
        fixtureEpub(label, size).also { labelsByDigest[sha256Hex(it)] = label }
    }

    fun labelOfDigest(digest: String?): String? =
        digest?.takeIf { it.isNotBlank() }?.let { labelsByDigest[it.lowercase(Locale.ROOT)] ?: "digest:$it" }

    /**
     * One side of a case as a manifest. [uppercase] writes ids the way iOS does. [preserved]
     * applies `harness.preserved` (the receiving device's own copy), so only the local side
     * passes true. Returns the manifest JSON and its EPUBs by work id.
     */
    fun manifest(side: JsonObject, uppercase: Boolean, preserved: Boolean): Pair<JsonObject, Map<String, ByteArray>> {
        fun wire(name: String) = id(name).let { if (uppercase) it.uppercase(Locale.ROOT) else it }
        val epubs = linkedMapOf<String, ByteArray>()
        val preservedKeys = if (preserved) (harness["preserved"] as? JsonObject).orEmpty() else emptyMap()
        val works = side.fixtureList("works").map { spec ->
            val key = spec.fixtureText("key")!!
            val ao3 = spec["ao3WorkID"]?.jsonPrimitive?.intOrNull
            val dateAdded = spec.fixtureText("dateAdded") ?: DEFAULT_DATE
            val lastModified = spec.fixtureText("lastModifiedAt") ?: dateAdded
            val deleted = spec["isDeleted"]?.jsonPrimitive?.booleanOrNull ?: (spec.fixtureText("lifecycle") == "deleted")
            val epub = spec.fixtureText("epub")
            val fields = linkedMapOf<String, JsonElement>(
                "id" to JsonPrimitive(wire(key)),
                "title" to JsonPrimitive("T"),
                "author" to JsonPrimitive("A"),
                "summary" to JsonPrimitive(""),
                "sourceURL" to JsonPrimitive("https://archiveofourown.org/works/${ao3 ?: ""}"),
                "dateAdded" to JsonPrimitive(dateAdded),
                "createdAt" to JsonPrimitive(dateAdded),
                "lastModifiedAt" to JsonPrimitive(lastModified),
                // The builder's `assets` rule: a work naming no EPUB has no file and hasEPUB false.
                "hasEPUB" to JsonPrimitive(epub != null),
                "isDeleted" to JsonPrimitive(deleted),
                "workTags" to JsonArray(emptyList()),
                "userTags" to JsonArray(emptyList()),
                "lastSpineIndex" to JsonPrimitive(0),
                "lastScrollFraction" to JsonPrimitive(0),
                "wordCount" to JsonPrimitive(1000),
                "kudos" to JsonPrimitive(1),
                "isFavorite" to JsonPrimitive(false),
                "isSaved" to JsonPrimitive(true),
                "isFinished" to JsonPrimitive(false),
                "epubPreservationStatusRaw" to JsonPrimitive(
                    if (preservedKeys[key]?.jsonPrimitive?.booleanOrNull == true) "preserved" else "notPreserved"
                )
            )
            if (deleted && spec.fixtureText("deletedAt") == null) fields["deletedAt"] = JsonPrimitive(lastModified)
            if (epub != null) {
                val bytes = epubBytes(epub)
                fields["epubDigest"] = JsonPrimitive(sha256Hex(bytes))
                epubs[wire(key)] = bytes
            }
            spec.forEach { (name, value) -> if (name !in BUILDER_ONLY_KEYS) fields[name] = value }
            JsonObject(fields)
        }
        val memberships = side.fixtureList("memberships").map { spec ->
            val queued = spec.fixtureText("queuedAt") ?: DEFAULT_DATE
            JsonObject(linkedMapOf(
                "id" to JsonPrimitive(wire(spec.fixtureText("id")!!)),
                "queueID" to JsonPrimitive(wire(spec.fixtureText("queue")!!)),
                "workID" to JsonPrimitive(wire(spec.fixtureText("work")!!)),
                "queuedAt" to JsonPrimitive(queued),
                "lastModifiedAt" to JsonPrimitive(spec.fixtureText("lastModifiedAt") ?: queued),
                "sortOrderInQueue" to JsonPrimitive(spec["rank"]?.jsonPrimitive?.intOrNull ?: 0),
                "note" to JsonPrimitive(spec.fixtureText("note") ?: "")
            ))
        }
        val queues = side.fixtureList("queues").map { spec ->
            val key = spec.fixtureText("key")!!
            val created = spec.fixtureText("dateCreated") ?: DEFAULT_DATE
            val updated = side.fixtureList("memberships").filter { it.fixtureText("queue") == key }
                .map { it.fixtureText("lastModifiedAt") ?: it.fixtureText("queuedAt") ?: DEFAULT_DATE }
                .maxByOrNull { Instant.parse(it) } ?: created
            JsonObject(linkedMapOf(
                "id" to JsonPrimitive(wire(key)),
                "name" to JsonPrimitive(spec.fixtureText("name") ?: "Later"),
                "kindRaw" to JsonPrimitive("custom"),
                "sortOrder" to JsonPrimitive(1),
                "dateCreated" to JsonPrimitive(created),
                "dateUpdated" to JsonPrimitive(updated)
            ))
        }
        val annotations = side.fixtureList("annotations").map { spec ->
            val created = spec.fixtureText("createdAt") ?: DEFAULT_DATE
            JsonObject(linkedMapOf(
                "id" to JsonPrimitive(wire(spec.fixtureText("id")!!)),
                "workID" to JsonPrimitive(wire(spec.fixtureText("work")!!)),
                "kindRaw" to JsonPrimitive(if (spec.fixtureText("kind") == "bookmark") "bookmark" else "highlight"),
                "colorRaw" to JsonPrimitive("yellow"),
                "locatorString" to JsonPrimitive(spec.fixtureText("locator") ?: ""),
                "selectedText" to JsonPrimitive(""),
                "note" to JsonPrimitive(spec.fixtureText("note") ?: ""),
                "progression" to JsonPrimitive(0),
                "spineIndex" to JsonPrimitive(0),
                "chapterTitle" to JsonPrimitive(""),
                "createdAt" to JsonPrimitive(created),
                "lastModifiedAt" to JsonPrimitive(spec.fixtureText("lastModifiedAt") ?: created),
                "isPendingDeletion" to JsonPrimitive(false)
            ))
        }
        val sessions = side.fixtureList("readingSessions").map { spec ->
            JsonObject(linkedMapOf(
                "id" to JsonPrimitive(wire(spec.fixtureText("id")!!)),
                "workID" to JsonPrimitive(wire(spec.fixtureText("work")!!)),
                "startedAt" to JsonPrimitive("2026-09-01T00:00:00Z"),
                "endedAt" to JsonPrimitive("2026-09-01T00:30:00Z"),
                "durationSeconds" to JsonPrimitive(1800),
                "modeRaw" to JsonPrimitive("read"),
                "lastModifiedAt" to JsonPrimitive("2026-09-01T00:30:00Z")
            ))
        }
        val tombstones = side.fixtureList("tombstones").mapIndexed { index, spec ->
            val recordName = spec.fixtureText("recordID")!!
            val work = side.fixtureList("works").firstOrNull { it.fixtureText("key") == recordName }
            val ao3 = work?.get("ao3WorkID")?.jsonPrimitive?.intOrNull ?: DEFAULT_TOMBSTONE_AO3_ID
            val tombstone = signedTombstone(
                id = wire("tombstone/$index"),
                recordId = wire(recordName),
                type = spec.fixtureText("type") ?: "savedWork",
                createdAt = spec.fixtureText("createdAt")!!,
                reason = spec.fixtureText("reason") ?: "",
                ao3WorkId = ao3,
                signer = spec.fixtureText("signer")
            )
            JsonObject(linkedMapOf(
                "id" to JsonPrimitive(tombstone.id.let { if (uppercase) it.uppercase(Locale.ROOT) else it }),
                "recordID" to JsonPrimitive(tombstone.recordID.let { if (uppercase) it.uppercase(Locale.ROOT) else it }),
                "recordTypeRaw" to JsonPrimitive(tombstone.recordTypeRaw),
                "createdAt" to JsonPrimitive(spec.fixtureText("createdAt")!!),
                "lastModifiedAt" to JsonPrimitive(spec.fixtureText("createdAt")!!),
                "sourceURL" to JsonPrimitive(tombstone.sourceURL),
                "ao3WorkID" to JsonPrimitive(ao3),
                "deletedOnDeviceID" to JsonPrimitive("dev-1"),
                "deletionReason" to JsonPrimitive(tombstone.deletionReason),
                "signerPublicKey" to JsonPrimitive(tombstone.signerPublicKey),
                "signature" to JsonPrimitive(tombstone.signature)
            ))
        }
        val manifest = linkedMapOf<String, JsonElement>(
            "version" to JsonPrimitive(8),
            "exportedAt" to JsonPrimitive(EXPORTED_AT),
            "works" to JsonArray(works),
            "bookmarks" to JsonArray(emptyList()),
            "fonts" to JsonArray(emptyList()),
            "settings" to JsonObject(emptyMap()),
            "collections" to JsonArray(emptyList()),
            "savedSearches" to JsonArray(emptyList()),
            "readingQueues" to JsonArray(queues),
            "readingQueueMemberships" to JsonArray(memberships),
            "annotations" to JsonArray(annotations),
            "readingSessions" to JsonArray(sessions),
            "readingFavorites" to JsonArray(emptyList()),
            "fandomReadWatermarks" to JsonArray(emptyList()),
            "tombstones" to JsonArray(tombstones)
        )
        // `omitKeys` and the "<absent>" value: the key is not written at all.
        side["omitKeys"]?.jsonArray?.forEach { manifest.remove(it.jsonPrimitive.content) }
        side.forEach { (key, value) ->
            if ((value as? JsonPrimitive)?.contentOrNull == ABSENT) manifest.remove(key)
        }
        return JsonObject(manifest) to epubs
    }

    /**
     * Signed as `_v8-builder.json` `signing` says: the named signer's seed is
     * SHA-256("kudos-fixture-signer/<name>"). With `harness.signatureValid` false the
     * signature is 64 zero bytes. No signer: unsigned.
     */
    private fun signedTombstone(
        id: String,
        recordId: String,
        type: String,
        createdAt: String,
        reason: String,
        ao3WorkId: Int,
        signer: String?
    ): SyncTombstone {
        val unsigned = SyncTombstone(
            id = id.lowercase(Locale.ROOT),
            recordID = recordId.lowercase(Locale.ROOT),
            recordTypeRaw = type,
            createdAt = Instant.parse(createdAt),
            sourceURL = "https://archiveofourown.org/works/$ao3WorkId",
            ao3WorkID = ao3WorkId,
            deletedOnDeviceID = "dev-1",
            deletionReason = reason
        )
        if (signer == null) return unsigned
        val signed = TombstoneSigning.signWithRawKey(unsigned, signerSeed(signer), signerPublicKeyHex(signer))
        val valid = (harness["signatureValid"] as? JsonPrimitive)?.booleanOrNull ?: true
        return if (valid) signed else signed.copy(signature = "00".repeat(64))
    }

    companion object {
        val NAMESPACE: UUID = UUID.fromString("6b0b8f0e-6a4c-4a45-9c1c-9e6f1f2d7a10")
        const val EXPORTED_AT = "2026-10-03T00:00:00Z"
        const val DEFAULT_DATE = "2026-09-01T00:00:00Z"
        const val ABSENT = "<absent>"

        /** The builder names no AO3 id for a tombstone whose work is not in the same manifest. */
        const val DEFAULT_TOMBSTONE_AO3_ID = 111
        private val BUILDER_ONLY_KEYS = setOf("key", "lifecycle", "epub")

        fun signerSeed(name: String): ByteArray = sha256("kudos-fixture-signer/$name".toByteArray(Charsets.UTF_8))

        fun signerPublicKeyHex(name: String): String =
            Ed25519Sign.KeyPair.newKeyPairFromSeed(signerSeed(name)).publicKey.toLowerHex()

        fun sha256(bytes: ByteArray): ByteArray = MessageDigest.getInstance("SHA-256").digest(bytes)

        fun sha256Hex(bytes: ByteArray): String = sha256(bytes).toLowerHex()

        fun uuid5(namespace: UUID, name: String): UUID {
            val sha1 = MessageDigest.getInstance("SHA-1")
            sha1.update(
                ByteBuffer.allocate(16)
                    .putLong(namespace.mostSignificantBits)
                    .putLong(namespace.leastSignificantBits)
                    .array()
            )
            sha1.update(name.toByteArray(Charsets.UTF_8))
            val hash = sha1.digest()
            hash[6] = ((hash[6].toInt() and 0x0f) or 0x50).toByte()
            hash[8] = ((hash[8].toInt() and 0x3f) or 0x80).toByte()
            val buffer = ByteBuffer.wrap(hash, 0, 16)
            return UUID(buffer.long, buffer.long)
        }

        /**
         * `_v8-builder.json` `assetBytesRule`: four stored entries in a fixed order, DOS date
         * 1980-01-01, no extras, and `ch1.xhtml` padded so the file has the stated size. A size
         * below the package's own length (the rule's d1 asks for 1000 bytes, the fixed parts
         * already take more) gets no padding: the label alone tells the files apart.
         */
        fun fixtureEpub(label: String, size: Int): ByteArray {
            val container = "<?xml version=\"1.0\"?>\n<container version=\"1.0\" " +
                "xmlns=\"urn:oasis:names:tc:opendocument:xmlns:container\"><rootfiles><rootfile " +
                "full-path=\"OEBPS/content.opf\" media-type=\"application/oebps-package+xml\"/></rootfiles></container>\n"
            val opf = "<?xml version=\"1.0\"?>\n<package xmlns=\"http://www.idpf.org/2007/opf\" version=\"3.0\" " +
                "unique-identifier=\"id\"><metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\"><dc:identifier " +
                "id=\"id\">urn:kudos-fixture:$label</dc:identifier><dc:title>$label</dc:title><dc:language>en" +
                "</dc:language></metadata><manifest><item id=\"c1\" href=\"ch1.xhtml\" " +
                "media-type=\"application/xhtml+xml\"/></manifest><spine><itemref idref=\"c1\"/></spine></package>\n"
            fun chapter(fill: String) =
                "<html xmlns=\"http://www.w3.org/1999/xhtml\"><body><p>$label</p><!--$fill--></body></html>\n"
            fun entries(fill: String) = listOf(
                "mimetype" to "application/epub+zip",
                "META-INF/container.xml" to container,
                "OEBPS/content.opf" to opf,
                "OEBPS/ch1.xhtml" to chapter(fill)
            ).map { (name, text) -> name to text.toByteArray(Charsets.UTF_8) }
            val bare = storedZip(entries("")).size
            val seed = sha256Hex("kudos-fixture-epub/$label".toByteArray(Charsets.UTF_8))
            val fillLength = (size - bare).coerceAtLeast(0)
            val fill = buildString { while (length < fillLength) append(seed) }.take(fillLength)
            return storedZip(entries(fill))
        }

        private fun storedZip(entries: List<Pair<String, ByteArray>>): ByteArray {
            val out = ByteArrayOutputStream()
            val central = ByteArrayOutputStream()
            fun le(stream: ByteArrayOutputStream, value: Long, bytes: Int) {
                val buffer = ByteBuffer.allocate(8).order(ByteOrder.LITTLE_ENDIAN).putLong(value).array()
                stream.write(buffer, 0, bytes)
            }
            entries.forEach { (name, data) ->
                val nameBytes = name.toByteArray(Charsets.UTF_8)
                val crc = CRC32().apply { update(data) }.value
                val offset = out.size().toLong()
                le(out, 0x04034b50, 4); le(out, 20, 2); le(out, 0, 2); le(out, 0, 2)
                le(out, 0, 2); le(out, 0x0021, 2); le(out, crc, 4)
                le(out, data.size.toLong(), 4); le(out, data.size.toLong(), 4)
                le(out, nameBytes.size.toLong(), 2); le(out, 0, 2)
                out.write(nameBytes); out.write(data)
                le(central, 0x02014b50, 4); le(central, 20, 2); le(central, 20, 2); le(central, 0, 2)
                le(central, 0, 2); le(central, 0, 2); le(central, 0x0021, 2); le(central, crc, 4)
                le(central, data.size.toLong(), 4); le(central, data.size.toLong(), 4)
                le(central, nameBytes.size.toLong(), 2); le(central, 0, 2); le(central, 0, 2)
                le(central, 0, 2); le(central, 0, 2); le(central, 0, 4); le(central, offset, 4)
                central.write(nameBytes)
            }
            val centralOffset = out.size().toLong()
            val centralBytes = central.toByteArray()
            out.write(centralBytes)
            le(out, 0x06054b50, 4); le(out, 0, 2); le(out, 0, 2)
            le(out, entries.size.toLong(), 2); le(out, entries.size.toLong(), 2)
            le(out, centralBytes.size.toLong(), 4); le(out, centralOffset, 4); le(out, 0, 2)
            return out.toByteArray()
        }

        /** The repository's `docs/sync-fixtures`, found by walking up from the working directory. */
        fun fixtureDirectory(): File {
            var candidate: File? = File(System.getProperty("user.dir")).absoluteFile
            while (candidate != null) {
                val directory = File(candidate, "docs/sync-fixtures")
                if (File(directory, "_schema.json").isFile) return directory
                candidate = candidate.parentFile
            }
            error("docs/sync-fixtures not found above ${System.getProperty("user.dir")}")
        }

        fun readJson(file: File): JsonObject = Json.parseToJsonElement(file.readText()).jsonObject
    }
}

internal fun JsonObject.fixtureText(key: String): String? = (get(key) as? JsonPrimitive)?.takeIf { it.isString }?.contentOrNull

internal fun JsonObject.fixtureList(key: String): List<JsonObject> =
    (get(key) as? JsonArray)?.map { it.jsonObject }.orEmpty()
