package io.github.cidy02.kudos.reader.speech.kokoro

import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.security.MessageDigest
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

/** The v1.0 pack's pin, manifest and install, with an invented pack (no real model). */
class KokoroV1PackTest {
    private val temp = Files.createTempDirectory("kokoro-v1-pack").toFile()

    @After fun tearDown() { temp.deleteRecursively() }

    private val root = KokoroV1Pack.ROOT_NAME

    /** Invented pack contents; the manifest lists each with its size and SHA-256. */
    private fun packFiles(tag: String = KokoroV1Pack.TAG, voices: List<String> = listOf("af_heart", "bm_lewis")):
        Map<String, ByteArray> {
        val files = linkedMapOf(
            "model.onnx" to "not a model".toByteArray(),
            "vocab.json" to """{"a":43}""".toByteArray()
        )
        voices.forEach { files[KokoroV1Pack.Manifest.voicePath(it)] = ByteArray(16) { i -> i.toByte() } }
        val listed = files.entries.joinToString(",") { (name, bytes) ->
            """"$name":{"bytes":${bytes.size},"sha256":"${sha(bytes)}"}"""
        }
        val manifest = """{"format":1,"tag":"$tag","model":"model.onnx","vocab":"vocab.json",""" +
            """"voices":[${voices.joinToString(",") { "\"$it\"" }}],"lexicons":[],"g2p":[],"files":{$listed}}"""
        return files + (KokoroV1Pack.MANIFEST to manifest.toByteArray())
    }

    private fun sha(bytes: ByteArray) = KokoroV1Pack.hex(MessageDigest.getInstance("SHA-256").digest(bytes))

    private fun zip(entries: Map<String, ByteArray>, prefix: String = "$root/"): File {
        val out = ByteArrayOutputStream()
        ZipOutputStream(out).use { zip ->
            entries.forEach { (name, bytes) ->
                zip.putNextEntry(ZipEntry(prefix + name))
                zip.write(bytes)
                zip.closeEntry()
            }
        }
        return File.createTempFile("pack", ".zip", temp).apply { writeBytes(out.toByteArray()) }
    }

    private fun writeDir(entries: Map<String, ByteArray>): File {
        val dir = File(temp, "dir-${System.nanoTime()}")
        entries.forEach { (name, bytes) -> File(dir, name).apply { parentFile?.mkdirs(); writeBytes(bytes) } }
        return dir
    }

    /** iOS `KokoroAneAvailabilityTests.githubPackURLIsThisReposReleaseAsset`. */
    @Test fun packURLIsThisReposReleaseAssetAndTheHashIsPinned() {
        assertTrue(KokoroV1Pack.DOWNLOAD_URL.startsWith("https://github.com/cidy02/kudos-ao3-reader/releases/download/"))
        assertTrue(KokoroV1Pack.DOWNLOAD_URL.endsWith("/${KokoroV1Pack.ZIP_NAME}"))
        assertFalse(KokoroV1Pack.DOWNLOAD_URL.contains("huggingface"))
        assertTrue(Regex("[0-9a-f]{64}").matches(KokoroV1Pack.EXPECTED_SHA256))
        assertTrue(KokoroV1Pack.EXPECTED_BYTES > 0)
        assertNotEquals(KokoroV1Pack.EXPECTED_SHA256, KokoroV1Pack.sha256Hex(ByteArrayInputStream(ByteArray(0))))
    }

    /** iOS `KokoroGitHubPackHashTests` (KokoroAneHealthTests.swift): `chunkedFileHashMatchesInMemoryHash`, `emptyFileHashesWithoutHanging`. */
    @Test fun streamedHashMatchesTheInMemoryHashAndAnEmptyFileHashes() {
        val bytes = ByteArray(200_000) { (it * 31).toByte() }
        val file = File(temp, "big.bin").apply { writeBytes(bytes) }
        assertEquals(sha(bytes), KokoroV1Pack.sha256Hex(file))
        val empty = File(temp, "empty.bin").apply { writeBytes(ByteArray(0)) }
        assertEquals("e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", KokoroV1Pack.sha256Hex(empty))
    }

    @Test fun manifestParsesAndAMalformedOneIsRefused() {
        val manifest = KokoroV1Pack.Manifest.parse(String(packFiles().getValue(KokoroV1Pack.MANIFEST)))
        assertEquals(listOf("af_heart", "bm_lewis"), manifest.voices)
        assertEquals(16L, manifest.files.getValue("voices/af_heart.bin").bytes)
        listOf(
            """{"tag":"t","model":"m","vocab":"v","files":{}}""",
            """{"format":1,"model":"m","vocab":"v","files":{}}""",
            """{"format":1,"tag":"t","model":"m","vocab":"v","files":{"m":{"bytes":1,"sha256":"ABC"}}}""",
            """{"format":1,"tag":"t","model":"m","vocab":"v","files":{"m":{"bytes":-1,"sha256":"${"a".repeat(64)}"}}}"""
        ).forEach {
            try { KokoroV1Pack.Manifest.parse(it); fail(it) } catch (_: IOException) {}
        }
    }

    @Test fun verifyChecksEveryListedFile() {
        KokoroV1Pack.verify(writeDir(packFiles()))
        fun refused(files: Map<String, ByteArray>, tag: String = KokoroV1Pack.TAG) {
            try { KokoroV1Pack.verify(writeDir(files), tag); fail() } catch (_: IOException) {}
        }
        refused(packFiles() + ("voices/af_heart.bin" to ByteArray(15)))           // wrong size
        refused(packFiles() + ("voices/af_heart.bin" to ByteArray(16)))           // wrong hash
        refused(packFiles() - "model.onnx")                                         // missing
        refused(packFiles(tag = "kokoro-v1_0-onnx-en-0"))                          // another tag
        refused(packFiles(voices = emptyList()))                                    // no voices
        val unlisted = packFiles().toMutableMap()
        unlisted[KokoroV1Pack.MANIFEST] = String(unlisted.getValue(KokoroV1Pack.MANIFEST))
            .replace(""""voices":["af_heart","bm_lewis"]""", """"voices":["af_heart","bm_lewis","af_sky"]""").toByteArray()
        refused(unlisted)                                                           // voice not in files
        val format = packFiles().toMutableMap()
        format[KokoroV1Pack.MANIFEST] = String(format.getValue(KokoroV1Pack.MANIFEST)).replace("\"format\":1", "\"format\":2").toByteArray()
        refused(format)
    }

    @Test fun pathsThatWouldLeaveThePackAreRefused() {
        assertEquals("voices/af_heart.bin", KokoroV1Pack.safePath("voices/af_heart.bin"))
        listOf("", "/etc/x", "../x", "voices/../../x", "a//b", "./a", "a\\b", "a/").forEach {
            assertNull(it, KokoroV1Pack.safePath(it))
        }
        fun unzipRefused(entries: Map<String, ByteArray>, prefix: String) {
            val dest = File(temp, "out-${System.nanoTime()}")
            try {
                KokoroV1Pack.unzip(zip(entries, prefix).inputStream(), dest); fail()
            } catch (_: IOException) {}
            assertFalse(File(temp, "escaped").exists())
        }
        unzipRefused(mapOf("../escaped" to ByteArray(1)), "$root/")
        unzipRefused(mapOf("escaped" to ByteArray(1)), "other/")
        try {
            KokoroV1Pack.unzip(zip(mapOf("a" to ByteArray(10))).inputStream(), File(temp, "small"), maxBytes = 5); fail()
        } catch (_: IOException) {}
        try {
            KokoroV1Pack.unzip(zip(mapOf("a" to ByteArray(1), "b" to ByteArray(1))).inputStream(), File(temp, "few"), maxEntries = 1); fail()
        } catch (_: IOException) {}
    }

    @Test fun installVerifiesTheZipAndSwapsThePackIn() {
        val filesDir = File(temp, "files")
        val archive = zip(packFiles())
        val manifest = KokoroV1Pack.installZip(archive, filesDir, expectedSha256 = KokoroV1Pack.sha256Hex(archive))
        val dir = KokoroV1Pack.directory(filesDir)
        assertEquals(listOf("af_heart", "bm_lewis"), manifest.voices)
        assertTrue(KokoroV1Pack.isInstalled(dir))
        assertEquals(KokoroV1Pack.TAG, File(dir, KokoroV1Pack.MARKER).readText())

        // A reinstall replaces the pack whole and leaves no staging folder behind.
        val second = zip(packFiles(voices = listOf("af_sky")))
        KokoroV1Pack.installZip(second, filesDir, expectedSha256 = KokoroV1Pack.sha256Hex(second))
        assertFalse(File(dir, "voices/af_heart.bin").exists())
        assertTrue(File(dir, "voices/af_sky.bin").isFile)
        assertEquals(listOf(root), dir.parentFile!!.list()!!.toList())
    }

    @Test fun aZipWithTheWrongHashOrABadFileInstallsNothing() {
        val filesDir = File(temp, "files")
        try {
            KokoroV1Pack.installZip(zip(packFiles()), filesDir, expectedSha256 = "0".repeat(64)); fail()
        } catch (_: IOException) {}
        val bad = zip(packFiles() + ("vocab.json" to "{}".toByteArray()))
        try {
            KokoroV1Pack.installZip(bad, filesDir, expectedSha256 = KokoroV1Pack.sha256Hex(bad)); fail()
        } catch (_: IOException) {}
        assertFalse(KokoroV1Pack.isInstalled(KokoroV1Pack.directory(filesDir)))
        assertTrue(KokoroV1Pack.directory(filesDir).parentFile!!.list().orEmpty().isEmpty())
    }

    /** iOS `KokoroAneAvailabilityTests.usableForPlaybackTracksTheInstallMarkerOnly`. */
    @Test fun aPackWithoutTheMarkerIsNotInstalled() {
        val dir = writeDir(packFiles())
        assertFalse(KokoroV1Pack.isInstalled(dir))
        File(dir, KokoroV1Pack.MARKER).writeText("kokoro-v1_0-onnx-en-0")
        assertFalse(KokoroV1Pack.isInstalled(dir))
        File(dir, KokoroV1Pack.MARKER).writeText(KokoroV1Pack.TAG)
        assertTrue(KokoroV1Pack.isInstalled(dir))
    }
}
