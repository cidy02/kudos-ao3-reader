package io.github.cidy02.kudos.backup

/**
 * Cross-platform `.kudosbackup` manifest versions.
 *
 * Apple (`hig-review`) currently writes **v8** (annotations). Android must accept
 * every version Apple still restores: 1…8. New fields are always optional with
 * defaults so older archives keep decoding.
 *
 * | Version | Notable content |
 * |---|---|
 * | 1 | Apple directory package (legacy read) |
 * | 2 | ZIP package baseline |
 * | 3–6 | Collections, queues, preservation, sync fields |
 * | 7 | Recently Deleted / permanentDeletionScheduledAt |
 * | 8 | In-book annotations (bookmarks/highlights/notes) |
 */
object BackupVersion {
    const val APPLE_V1 = 1
    const val ZIP_V2 = 2

    /** Matches Apple `KudosBackupManifest.currentVersion`. */
    const val CURRENT = 8

    val supported: Set<Int> = (APPLE_V1..CURRENT).toSet()

    fun isSupported(version: Int): Boolean = version in supported

    fun isZipCompatible(version: Int): Boolean {
        // v1 may appear as a directory package *or* (rarely) as a ZIP; accept
        // any supported version inside a ZIP so Apple v2–v8 imports work.
        return isSupported(version)
    }
}

/**
 * Container limits, iOS `MiniZip.Limits.backup` (`Reading/MiniZip.swift`): what an archive may claim
 * before anything trusts it. Export refuses what import would refuse (iOS `writeArchive`'s preflight).
 * There is no separate archive-size or manifest cap on iOS: the manifest is one entry like any other.
 *
 * Android holds a manifest, and one EPUB or original at a time, in the heap, so two device budgets sit
 * under the format limits ([manifestReadLimit], [inMemoryEntryLimit]). They never go below the caps
 * Android had before (8 MiB manifest, 128 MiB entry), so no archive that restored before is refused now.
 */
object BackupLimits {
    const val MAX_ENTRY_COUNT: Int = 250_000
    /** iOS `maxSingleEntryUncompressedSize` (1 GB, decimal as on iOS). */
    const val MAX_ENTRY_BYTES: Long = 1_000_000_000L
    /** iOS `maxTotalUncompressedSize` (64 GB): the sum of every entry's uncompressed size. */
    const val MAX_TOTAL_UNCOMPRESSED_BYTES: Long = 64_000_000_000L
    /** iOS `maxCompressionRatio`: DEFLATE's ceiling is about 1032:1, so more is a lie or a bomb. */
    const val MAX_COMPRESSION_RATIO: Long = 1100L
    /** The manifest is an ordinary entry on iOS. */
    const val MAX_MANIFEST_BYTES: Long = MAX_ENTRY_BYTES
    /** iOS `KudosBackupContents.maxFontEntryBytes` / `maxTotalFontBytes`: unchanged. */
    const val MAX_FONT_ENTRY_BYTES: Long = 4L * 1024L * 1024L
    const val MAX_TOTAL_FONT_BYTES: Long = 32L * 1024L * 1024L

    /** What Android read before DATA-8; the device budgets never drop below these. */
    const val LEGACY_MANIFEST_BYTES: Long = 8L * 1024L * 1024L
    const val LEGACY_ENTRY_BYTES: Long = 128L * 1024L * 1024L

    /**
     * Test hook: the manifest budget is otherwise a share of this process's heap, which a test cannot
     * pick. Null in production.
     */
    @Volatile
    internal var manifestReadLimitOverride: Long? = null

    /**
     * The largest manifest this device decodes. A manifest becomes bytes, a JSON tree and typed rows at
     * once (about eight times its size at peak), so the budget is an eighth of the heap, between the old
     * 8 MiB cap and the format limit. Past it the import fails with "too large" instead of running
     * out of memory. Reading sessions grow without bound, so an iPhone's manifest can pass 8 MiB.
     */
    fun manifestReadLimit(maxHeapBytes: Long = Runtime.getRuntime().maxMemory()): Long =
        manifestReadLimitOverride ?: (maxHeapBytes / 8).coerceIn(LEGACY_MANIFEST_BYTES, MAX_MANIFEST_BYTES)

    /**
     * The largest EPUB or original this device reads into memory to check and install. About a third of
     * the heap, between the old 128 MiB cap and the format limit. A larger entry is left out of the
     * restore as unreadable (iOS reports a refused entry the same way), never an out-of-memory crash.
     */
    fun inMemoryEntryLimit(maxHeapBytes: Long = Runtime.getRuntime().maxMemory()): Long =
        (maxHeapBytes / 3).coerceIn(LEGACY_ENTRY_BYTES, MAX_ENTRY_BYTES)
}
