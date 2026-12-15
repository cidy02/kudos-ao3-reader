package io.github.cidy02.kudos.reader.speech.kokoro

import android.content.Context
import java.io.File
import java.io.FileInputStream
import java.io.IOException
import java.io.InputStream
import java.security.MessageDigest
import java.util.zip.ZipInputStream
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.longOrNull

/**
 * The Kokoro v1.0 English pack, hosted on this repo's GitHub Releases and pinned by SHA-256,
 * after iOS `KokoroGitHubPack` (never Hugging Face). Built by
 * `android/Scripts/build-kokoro-v1-pack.sh`; its layout is that script's header.
 *
 * To republish (the owner's step; see docs/android/parity-reviews/KOKORO-ENGINE.md):
 * 1. `sh android/Scripts/build-kokoro-v1-pack.sh out.zip` prints the zip's size and SHA-256.
 * 2. `gh release create <TAG> out.zip --repo cidy02/kudos-ao3-reader` (asset name [ZIP_NAME]).
 * 3. Set [TAG], [EXPECTED_SHA256] and [EXPECTED_BYTES] here.
 * [TAG] is also the install marker's contents, so a new tag makes every device reinstall, as on iOS.
 */
object KokoroV1Pack {
    // OWNER-PUBLISH: not yet uploaded. The values below are what build-kokoro-v1-pack.sh produced
    // on 2026-12-15 (Python 3.13, zlib 1.3); confirm them against the zip you upload.
    const val TAG = "kokoro-v1_0-onnx-en-1"
    const val ZIP_NAME = "kokoro-v1_0-onnx-en.zip"
    const val EXPECTED_SHA256 = "f139676425edf8ae262b7bdc3b50cc17151627bb7517e8f3b82cb0fac24ce5ce"
    const val EXPECTED_BYTES = 77_898_299L
    const val DOWNLOAD_URL = "https://github.com/cidy02/kudos-ao3-reader/releases/download/$TAG/$ZIP_NAME"

    /** iOS `selectedPackSizeLabel`'s shape: the download, in MB. */
    const val SIZE_LABEL = "78 MB"

    /** The zip's one top-level folder, and the installed folder's name under `tts_models/`. */
    const val ROOT_NAME = "kokoro-v1_0-onnx-en"
    const val MANIFEST = "manifest.json"
    const val MARKER = ".kudos-pack-tag"

    /** Unpacked it is about 113 MB; the zip and the unpacked copy sit side by side while installing. */
    const val REQUIRED_FREE_BYTES = 300_000_000L
    /** Zip-bomb limits, as iOS's MiniZip `.kokoroAne` limits bound its archive. */
    const val MAX_ENTRIES = 256
    const val MAX_UNPACKED_BYTES = 400_000_000L

    fun directory(context: Context): File = directory(context.filesDir)
    fun directory(filesDir: File): File = File(filesDir, "tts_models/$ROOT_NAME")

    fun isInstalled(context: Context): Boolean = isInstalled(directory(context))

    /**
     * iOS `KokoroAneAvailability.isPackInstalled`: the marker this tag wrote, which is written only
     * after every file was verified, and the files the engine opens. The full check is at install.
     */
    fun isInstalled(dir: File): Boolean {
        val marker = File(dir, MARKER)
        if (!marker.isFile || runCatching { marker.readText().trim() }.getOrNull() != TAG) return false
        val manifest = runCatching { Manifest.parse(File(dir, MANIFEST).readText()) }.getOrNull() ?: return false
        return (listOf(manifest.model, manifest.vocab) + manifest.voices.map(Manifest::voicePath))
            .all { File(dir, it).let { file -> file.isFile && file.length() > 0 } }
    }

    data class FileEntry(val bytes: Long, val sha256: String)

    /** The pack's `manifest.json`. */
    data class Manifest(
        val format: Int,
        val tag: String,
        val model: String,
        val vocab: String,
        val voices: List<String>,
        val lexicons: List<String>,
        val g2p: List<String>,
        val files: Map<String, FileEntry>
    ) {
        companion object {
            const val FORMAT = 1

            fun voicePath(voice: String) = "voices/$voice.bin"

            fun parse(json: String): Manifest {
                val root = Json.parseToJsonElement(json).jsonObject
                fun string(key: String) = (root[key] as? JsonPrimitive)?.contentOrNull
                    ?: throw IOException("Voice pack manifest has no $key")
                fun strings(key: String) = (root[key] as? JsonArray).orEmpty()
                    .map { (it as? JsonPrimitive)?.contentOrNull ?: throw IOException("Voice pack manifest $key is not text") }
                val files = (root["files"] as? JsonObject ?: throw IOException("Voice pack manifest has no files"))
                    .mapValues { (name, value) ->
                        val entry = value as? JsonObject ?: throw IOException("Voice pack manifest entry $name is malformed")
                        val bytes = (entry["bytes"] as? JsonPrimitive)?.longOrNull
                        val sha = (entry["sha256"] as? JsonPrimitive)?.contentOrNull
                        if (bytes == null || bytes < 0 || sha == null || !SHA256_HEX.matches(sha)) {
                            throw IOException("Voice pack manifest entry $name is malformed")
                        }
                        FileEntry(bytes, sha)
                    }
                return Manifest(
                    format = (root["format"] as? JsonPrimitive)?.intOrNull ?: throw IOException("Voice pack manifest has no format"),
                    tag = string("tag"),
                    model = string("model"),
                    vocab = string("vocab"),
                    voices = strings("voices"),
                    lexicons = strings("lexicons"),
                    g2p = strings("g2p"),
                    files = files
                )
            }
        }
    }

    /**
     * Throws unless [dir] holds what [expectedTag]'s manifest lists: the format and tag this build
     * reads, the model, vocabulary and every voice listed among the files, and each listed file
     * with its size and SHA-256. Paths are checked as [safePath] would extract them.
     */
    fun verify(dir: File, expectedTag: String = TAG): Manifest {
        val manifest = Manifest.parse(File(dir, MANIFEST).readText())
        if (manifest.format != Manifest.FORMAT) throw IOException("Voice pack format ${manifest.format} is not supported.")
        if (manifest.tag != expectedTag) throw IOException("Voice pack is ${manifest.tag}, expected $expectedTag.")
        if (manifest.voices.isEmpty()) throw IOException("Voice pack has no voices.")
        val required = listOf(manifest.model, manifest.vocab) + manifest.voices.map(Manifest::voicePath) +
            manifest.lexicons + manifest.g2p
        for (name in required) if (name !in manifest.files) throw IOException("Voice pack manifest does not list $name.")
        for ((name, entry) in manifest.files) {
            if (safePath(name) == null) throw IOException("Voice pack lists an unsafe path.")
            val file = File(dir, name)
            if (!file.isFile || file.length() != entry.bytes) throw IOException("Voice pack file $name is missing or the wrong size.")
            if (sha256Hex(file) != entry.sha256) throw IOException("Voice pack file $name failed SHA-256 verification.")
        }
        return manifest
    }

    /** iOS `KokoroGitHubPack.sha256Hex(ofFileAt:)`: streamed, never a second copy in memory. */
    fun sha256Hex(file: File): String = FileInputStream(file).use { sha256Hex(it) }

    fun sha256Hex(input: InputStream): String {
        val digest = MessageDigest.getInstance("SHA-256")
        val buffer = ByteArray(1 shl 16)
        while (true) {
            val read = input.read(buffer)
            if (read < 0) break
            digest.update(buffer, 0, read)
        }
        return hex(digest.digest())
    }

    fun hex(bytes: ByteArray): String {
        val digits = "0123456789abcdef"
        val out = StringBuilder(bytes.size * 2)
        for (byte in bytes) {
            val value = byte.toInt() and 0xff
            out.append(digits[value ushr 4]).append(digits[value and 0x0f])
        }
        return out.toString()
    }

    /**
     * An entry name inside [ROOT_NAME]/ made safe to join to the install folder, or null for one
     * that would leave it (absolute, `..`, backslashes, empty parts).
     */
    fun safePath(relative: String): String? {
        if (relative.isEmpty() || relative.startsWith("/") || '\\' in relative || '\u0000' in relative) return null
        val parts = relative.split('/')
        if (parts.any { it.isEmpty() || it == "." || it == ".." }) return null
        return relative
    }

    /**
     * Unzips [input] into [destination], keeping only entries under `ROOT_NAME/` and refusing the
     * archive when an entry would land outside [destination] or the limits are passed.
     * [onEntry] runs between entries, so cancellation can stop it.
     */
    fun unzip(
        input: InputStream,
        destination: File,
        maxEntries: Int = MAX_ENTRIES,
        maxBytes: Long = MAX_UNPACKED_BYTES,
        onEntry: () -> Unit = {}
    ) {
        val prefix = "$ROOT_NAME/"
        var entries = 0
        var total = 0L
        val base = destination.canonicalFile
        ZipInputStream(input).use { zip ->
            val buffer = ByteArray(1 shl 16)
            while (true) {
                onEntry()
                val entry = zip.nextEntry ?: break
                if (++entries > maxEntries) throw IOException("Voice pack has too many files.")
                val name = entry.name
                if (!name.startsWith(prefix)) throw IOException("Voice pack has a file outside $ROOT_NAME/.")
                val relative = name.removePrefix(prefix)
                if (entry.isDirectory || relative.isEmpty()) continue
                val safe = safePath(relative) ?: throw IOException("Voice pack has an unsafe path.")
                val out = File(base, safe)
                if (!out.canonicalPath.startsWith(base.path + File.separator)) throw IOException("Voice pack has an unsafe path.")
                out.parentFile?.mkdirs()
                out.outputStream().use { stream ->
                    while (true) {
                        val read = zip.read(buffer)
                        if (read < 0) break
                        total += read
                        if (total > maxBytes) throw IOException("Voice pack unpacks larger than expected.")
                        stream.write(buffer, 0, read)
                    }
                }
            }
        }
    }

    /**
     * Installs a downloaded zip into `tts_models/[ROOT_NAME]` under [filesDir], after iOS
     * `CoreMLKokoroPackInstaller.fetchAndUnpack`: the whole archive's SHA-256 first, then unpack
     * into a sibling staging folder, then every file against the manifest, then the marker, then
     * a swap through a sibling so a failure never leaves a half pack behind a valid marker.
     */
    fun installZip(
        zip: File,
        filesDir: File,
        expectedSha256: String = EXPECTED_SHA256,
        expectedTag: String = TAG,
        checkCancelled: () -> Unit = {}
    ): Manifest {
        if (sha256Hex(zip) != expectedSha256) throw IOException("The voice pack failed SHA-256 verification.")
        checkCancelled()
        val destination = directory(filesDir)
        val parent = destination.parentFile ?: throw IOException("No folder for the voice pack.")
        parent.mkdirs()
        val staging = File(parent, "$ROOT_NAME.staging-${System.nanoTime()}")
        val previous = File(parent, "$ROOT_NAME.replacing-${System.nanoTime()}")
        try {
            staging.mkdirs()
            zip.inputStream().buffered().use { unzip(it, staging, onEntry = checkCancelled) }
            checkCancelled()
            val manifest = verify(staging, expectedTag)
            checkCancelled()
            File(staging, MARKER).writeText(expectedTag)
            val hadPrevious = destination.exists()
            if (hadPrevious && !destination.renameTo(previous)) throw IOException("Could not replace the installed voice pack.")
            if (!staging.renameTo(destination)) {
                if (hadPrevious) previous.renameTo(destination)
                throw IOException("Could not install the voice pack.")
            }
            previous.deleteRecursively()
            return manifest
        } finally {
            staging.deleteRecursively()
        }
    }

    private val SHA256_HEX = Regex("[0-9a-f]{64}")
}
