package io.github.cidy02.kudos.files

import io.github.cidy02.kudos.backup.BackupFileUndo
import io.github.cidy02.kudos.backup.BackupPaths
import io.github.cidy02.kudos.backup.PersistenceGate
import java.io.IOException
import java.nio.file.Files
import java.nio.file.Path
import java.nio.file.StandardCopyOption
import java.util.UUID
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

open class WorkFileStore(
    private val filesRoot: Path,
    private val persistenceGate: PersistenceGate? = null
) {
    internal val worksDirectory: Path
        get() = filesRoot.resolve("works").normalize()

    /**
     * EPUB, original, and the conversion record beside an original wait on the
     * same lock a Replace or the launch sweep already holds. Empty bytes never
     * touch the disk, so they do not take the lock. Reads stay outside it.
     */
    private suspend fun <T> withPersistenceGate(block: suspend () -> T): T {
        val gate = persistenceGate ?: return block()
        return gate.withLock { block() }
    }

    open suspend fun writeWorkEpub(workId: String, bytes: ByteArray): FileWriteResult {
        if (bytes.isEmpty()) return FileWriteResult.Failure("EPUB download was empty.")
        return withPersistenceGate { withContext(Dispatchers.IO) {
            try {
                val destination = workEpubPath(workId)
                Files.createDirectories(worksDirectory)
                val temp = Files.createTempFile(worksDirectory, ".$workId-", ".tmp")
                try {
                    Files.write(temp, bytes)
                    try {
                        Files.move(
                            temp,
                            destination,
                            StandardCopyOption.REPLACE_EXISTING,
                            StandardCopyOption.ATOMIC_MOVE
                        )
                    } catch (_: IOException) {
                        Files.move(temp, destination, StandardCopyOption.REPLACE_EXISTING)
                    }
                    FileWriteResult.Success(destination)
                } finally {
                    Files.deleteIfExists(temp)
                }
            } catch (error: Exception) {
                FileWriteResult.Failure(error.message ?: "Could not write EPUB file.", error)
            }
        } }
    }

    open suspend fun deleteWorkEpub(workId: String): Boolean = withPersistenceGate {
        withContext(Dispatchers.IO) {
            runCatching { Files.deleteIfExists(workEpubPath(workId)) }.getOrDefault(false)
        }
    }

    open suspend fun workEpubExists(workId: String): Boolean {
        return withContext(Dispatchers.IO) {
            runCatching { Files.isRegularFile(workEpubPath(workId)) }.getOrDefault(false)
        }
    }

    suspend fun workEpubSize(workId: String): Long? = withContext(Dispatchers.IO) {
        runCatching { Files.size(workEpubPath(workId)) }.getOrNull()
    }

    fun workEpubPath(workId: String): Path {
        val uuid = UUID.fromString(workId).toString()
        val path = worksDirectory.resolve("$uuid.epub").normalize()
        require(path.startsWith(worksDirectory)) { "Unsafe work EPUB path." }
        return path
    }

    /**
     * Archives the bytes a converted work was built *from* (iOS
     * `UserDocumentImport` + `WorkConversionRecord`), so "Rebuild from Original"
     * can re-run a newer converter over the same source without asking the user
     * to find the file again. Kept independently of the EPUB download.
     */
    suspend fun writeOriginal(workId: String, extension: String, bytes: ByteArray): FileWriteResult {
        if (bytes.isEmpty()) return FileWriteResult.Failure("Original file was empty.")
        return try {
            withFileUndo { undo ->
                val staged = stageOriginal(bytes)
                try {
                    FileWriteResult.Success(installOriginal(workId, extension, staged, null, undo))
                } finally {
                    discardStagedOriginal(staged)
                }
            }
        } catch (error: IOException) {
            FileWriteResult.Failure(error.message ?: "Could not archive the original file.", error)
        } catch (error: IllegalArgumentException) {
            FileWriteResult.Failure(error.message ?: "Could not archive the original file.", error)
        }
    }

    internal fun stageOriginal(bytes: ByteArray): Path {
        Files.createDirectories(originalsDirectory)
        val staged = Files.createTempFile(originalsDirectory, ".original-import-", ".tmp")
        try {
            return Files.write(staged, bytes)
        } catch (error: IOException) {
            discardStagedOriginal(staged)
            throw error
        }
    }

    internal fun discardStagedOriginal(staged: Path) {
        runCatching { Files.deleteIfExists(staged) }
    }

    internal suspend fun <T> withFileUndo(action: suspend (BackupFileUndo) -> T): T =
        withPersistenceGate {
            withContext(Dispatchers.IO) {
                val undo = BackupFileUndo()
                try {
                    action(undo).also { undo.discard() }
                } catch (error: Throwable) {
                    undo.rollback(error)
                    throw error
                }
            }
        }

    /** Caller holds the persistence gate and owns the undo through its database commit. */
    internal fun installOriginal(
        workId: String, extension: String, staged: Path, record: ByteArray?, undo: BackupFileUndo,
        clearMissingRecord: Boolean = true
    ): Path {
        if (Files.size(staged) == 0L) throw IOException("Original file was empty.")
        val previous = findOriginal(workId)
        val destination = originalPath(workId, extension)
        undo.beforeWrite(destination, keepInPlace = true)
        Files.move(staged, destination, StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING)
        val sidecar = conversionRecordPath(workId)
        if (record != null || clearMissingRecord) {
            undo.beforeWrite(sidecar, keepInPlace = true)
            if (record == null) Files.deleteIfExists(sidecar)
            else writeConversionRecordAtomically(sidecar, record)
        }
        if (previous != null && previous != destination) undo.beforeWrite(previous)
        return destination
    }

    /** The archived original, if this work was converted from one. */
    suspend fun readOriginal(workId: String): Pair<String, ByteArray>? {
        return withContext(Dispatchers.IO) {
            runCatching {
                findOriginal(workId)?.let { path ->
                    path.fileName.toString().substringAfterLast('.') to Files.readAllBytes(path)
                }
            }.getOrNull()
        }
    }

    suspend fun originalExists(workId: String): Boolean =
        withContext(Dispatchers.IO) { runCatching { findOriginal(workId) != null }.getOrDefault(false) }

    suspend fun deleteOriginal(workId: String): Boolean = withPersistenceGate {
        withContext(Dispatchers.IO) { runCatching { deleteOriginalFiles(workId) }.getOrDefault(false) }
    }

    /** The archived original's file, if there is one: for its size and name without reading it. */
    fun originalFile(workId: String): Path? = runCatching { findOriginal(workId) }.getOrNull()

    /**
     * iOS `WorkConversionRecord`, `<work>.conversion.json` beside the original: which converter
     * made the EPUB, and from which file. Backup and sync preserve foreign records byte for byte;
     * a successful local conversion replaces the stamp with Android's own version.
     */
    suspend fun conversionRecordExists(workId: String): Boolean = withContext(Dispatchers.IO) {
        runCatching { Files.isRegularFile(conversionRecordPath(workId)) }.getOrDefault(false)
    }

    suspend fun readConversionRecord(workId: String): ByteArray? = withContext(Dispatchers.IO) {
        runCatching {
            conversionRecordPath(workId).takeIf { Files.isRegularFile(it) }?.let { Files.readAllBytes(it) }
        }.getOrNull()
    }

    suspend fun writeConversionRecord(workId: String, bytes: ByteArray): Boolean = withPersistenceGate {
        withContext(Dispatchers.IO) {
            runCatching { writeConversionRecordAtomically(conversionRecordPath(workId), bytes) }.isSuccess
        }
    }

    internal fun writeConversionRecordAtomically(destination: Path, bytes: ByteArray) {
        Files.createDirectories(originalsDirectory)
        val temp = Files.createTempFile(originalsDirectory, ".conversion-", ".tmp")
        try {
            Files.write(temp, bytes)
            Files.move(temp, destination, StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING)
        } finally {
            Files.deleteIfExists(temp)
        }
    }

    private fun findOriginal(workId: String): Path? {
        val uuid = UUID.fromString(workId).toString()
        if (!Files.isDirectory(originalsDirectory)) return null
        val record = conversionRecordPath(workId)
        Files.newDirectoryStream(originalsDirectory, "$uuid.*").use { stream ->
            // Records and undo asides share the prefix but must never be treated as originals.
            return stream.firstOrNull {
                Files.isRegularFile(it) && it != record &&
                    !it.fileName.toString().endsWith(BackupFileUndo.UNDO_SUFFIX)
            }
        }
    }

    private fun deleteOriginalFiles(workId: String): Boolean {
        // The record describes the original it sits beside, and goes with it.
        Files.deleteIfExists(conversionRecordPath(workId))
        val existing = findOriginal(workId) ?: return false
        return Files.deleteIfExists(existing)
    }

    internal fun conversionRecordPath(workId: String): Path =
        originalsDirectory.resolve("${UUID.fromString(workId)}${BackupPaths.CONVERSION_RECORD_SUFFIX}").normalize()

    internal val originalsDirectory: Path
        get() = filesRoot.resolve("originals").normalize()

    internal fun originalPath(workId: String, extension: String): Path {
        val uuid = UUID.fromString(workId).toString()
        val safeExtension = extension.lowercase().filter { it.isLetterOrDigit() }.ifEmpty { "bin" }
        val path = originalsDirectory.resolve("$uuid.$safeExtension").normalize()
        require(path.startsWith(originalsDirectory)) { "Unsafe original file path." }
        return path
    }

    fun fontPath(fileName: String): Path {
        BackupPaths.requireSafeFontFileName(fileName)
        val fontsDirectory = filesRoot.resolve("fonts").normalize()
        val path = fontsDirectory.resolve(fileName).normalize()
        require(path.startsWith(fontsDirectory)) { "Unsafe font path." }
        return path
    }

    suspend fun fontExists(fileName: String): Boolean {
        return withContext(Dispatchers.IO) {
            val path = runCatching { fontPath(fileName) }.getOrNull() ?: return@withContext false
            runCatching { Files.isRegularFile(path) }.getOrDefault(false)
        }
    }
}
