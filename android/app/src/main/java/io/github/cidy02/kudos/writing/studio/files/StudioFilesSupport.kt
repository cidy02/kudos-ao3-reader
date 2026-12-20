package io.github.cidy02.kudos.writing.studio.files

import io.github.cidy02.kudos.settings.LocalStorageFootprint
import io.github.cidy02.kudos.writing.store.WritingDocumentStore
import java.nio.file.Files
import java.nio.file.Path
import java.time.Duration
import java.time.Instant
import java.text.NumberFormat
import kotlin.io.path.isRegularFile

/** iOS `StudioStorageSummary`: the on-device line in the Files footer. */
data class StudioStorageSummary(val documentCount: Int, val byteCount: Long) {
    val formattedBytes: String get() = LocalStorageFootprint.formatted(byteCount)

    fun summaryText(deviceName: String): String {
        val noun = if (documentCount == 1) "document" else "documents"
        return "${NumberFormat.getIntegerInstance().format(documentCount)} $noun · $formattedBytes on this $deviceName."
    }

    companion object {
        val EMPTY = StudioStorageSummary(0, 0)

        /** Every regular file under [root], hidden ones (a name starting with a dot) left out, as iOS `.skipsHiddenFiles`. */
        fun measure(root: Path, documentCount: Int): StudioStorageSummary {
            if (!Files.exists(root)) return StudioStorageSummary(documentCount, 0)
            var total = 0L
            runCatching {
                Files.walk(root).use { paths ->
                    paths.forEach { path ->
                        val relative = root.relativize(path)
                        val hidden = relative.any { it.toString().startsWith(".") }
                        if (!hidden && path.isRegularFile()) {
                            total += runCatching { Files.size(path) }.getOrDefault(0L)
                        }
                    }
                }
            }
            return StudioStorageSummary(documentCount, total)
        }
    }
}

/** iOS `StudioRecentlyDeletedHelper`: the 30-day countdown and labels for the manuscript bin. */
object StudioRecentlyDeletedHelper {
    const val URGENT_THRESHOLD_DAYS = 7

    /**
     * Whole days left before the sweep removes it, rounded up; 0 once it is due. Null for an entry with no deletion
     * date (the store reads it as the far future: kept until restored or deleted).
     */
    fun daysRemaining(deletedAt: Instant, now: Instant = Instant.now()): Int? {
        if (deletedAt == WritingDocumentStore.DISTANT_FUTURE) return null
        val expiresAt = deletedAt.plus(WritingDocumentStore.RETENTION)
        val remainingMillis = Duration.between(now, expiresAt).toMillis()
        if (remainingMillis <= 0) return 0
        return Math.ceil(remainingMillis / 86_400_000.0).toInt()
    }

    fun countdownText(deletedAt: Instant, now: Instant = Instant.now()): String {
        val days = daysRemaining(deletedAt, now) ?: return "Kept until restored or deleted"
        return when {
            days <= 0 -> "Expires today"
            days == 1 -> "1 day left"
            else -> "$days days left"
        }
    }

    fun isUrgent(deletedAt: Instant, now: Instant = Instant.now()): Boolean {
        val days = daysRemaining(deletedAt, now) ?: return false
        return days <= URGENT_THRESHOLD_DAYS
    }

    fun rowSubtitle(count: Int): String {
        if (count == 0) return "Empty · kept for 30 days"
        val noun = if (count == 1) "document" else "documents"
        return "${NumberFormat.getIntegerInstance().format(count)} $noun · kept for 30 days"
    }
}
