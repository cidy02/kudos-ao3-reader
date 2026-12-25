package io.github.cidy02.kudos.works.converters

import io.github.cidy02.kudos.files.ImportedFileFormat
import io.github.cidy02.kudos.files.TextDecoding
import java.io.ByteArrayInputStream
import java.util.zip.ZipInputStream

/**
 * Non-EPUB ZIP handling (iOS `ImportedDocumentConverter.convertArchive`).
 *
 * Two cases, in order:
 *  1. The archive *contains* an EPUB — extract and use it directly.
 *  2. Otherwise, convert each readable HTML/text member and stitch their chapters
 *     into one work, in natural sort order so `chapter2` sorts before `chapter10`.
 */
object ArchiveWorkConverter {

    /** Members bigger than this are almost certainly not a chapter of prose. */
    private const val MAX_MEMBER_BYTES = 8 * 1024 * 1024

    /** ponytail: bounded walk so a zip bomb can't spin us; raise if real works exceed it. */
    private const val MAX_MEMBERS = 512

    /**
     * Every byte the walk inflates, summed over all members (SHELL-13 fix round 1, review P3-1).
     * Without it, 512 members of 8 MB each let a 32 MB file grow to about 4 GB in memory.
     *
     * 64 MiB is twice [io.github.cidy02.kudos.works.PickedDocumentReader.MAX_BYTES], the most a
     * single HTML or text document may be when it is opened by itself. So any work that imports
     * as one document still imports zipped, with as much again for images and other members. Text
     * that size is millions of words, far past the longest works people read; images barely
     * compress, so they inflate to about what they took inside the 32 MB file. Lower than iOS's
     * EPUB profile (500 MB, `MiniZip.Limits.epub`) because Android holds the members in heap.
     */
    const val MAX_TOTAL_BYTES: Long = 64L * 1024 * 1024

    /** iOS `MiniZipError.archiveTooLarge`, word for word. */
    const val TOO_LARGE_MESSAGE = "The archive's total uncompressed size exceeds the allowed limit."

    /** The archive unpacks to more than the total cap; the import is refused with [TOO_LARGE_MESSAGE]. */
    class TooLargeException : Exception(TOO_LARGE_MESSAGE)

    /**
     * EPUB bytes for [bytes], or null when it holds nothing to read (or is a backup).
     * @throws TooLargeException when its members inflate past [maxTotalBytes].
     */
    fun convert(title: String, bytes: ByteArray, maxTotalBytes: Long = MAX_TOTAL_BYTES): ByteArray? {
        val members = readMembers(bytes, maxTotalBytes) ?: return null
        // Backups restore through the review sheet; never extract one of their works as a book.
        if (members.any { (name, body) ->
            name == io.github.cidy02.kudos.backup.BackupPaths.MANIFEST &&
                io.github.cidy02.kudos.works.PickedDocumentReader.isBackupManifest(body)
        }) return null

        // 1. A nested EPUB wins outright — it's already the format we want.
        members.firstOrNull { (name, body) ->
            name.endsWith(".epub", ignoreCase = true) &&
                ImportedFileFormat.sniff(body, name) == ImportedFileFormat.EPUB
        }?.let { return it.second }

        // 2. Stitch readable members together (iOS `convertArchive`): each member is
        //    converted on its own, so a member keeps its own chapter splits and title.
        var metadata = EpubBuilder.Metadata(title = title)
        val chapters = mutableListOf<EpubBuilder.Chapter>()
        members
            .filter { (name, _) -> name.isReadableMember() }
            .sortedWith(compareBy(NaturalOrder) { it.first })
            .forEach { (name, body) ->
                val converted = convertMember(name, body) ?: return@forEach
                // The first member that knows these wins; later ones only fill gaps, so a
                // stray readme.txt cannot rename the work.
                metadata = metadata.copy(
                    author = metadata.author.ifEmpty { converted.metadata.author },
                    summary = metadata.summary.ifEmpty { converted.metadata.summary },
                    sourceUrl = metadata.sourceUrl.ifEmpty { converted.metadata.sourceUrl },
                    subjects = metadata.subjects.ifEmpty { converted.metadata.subjects }
                )
                chapters += converted.chapters
            }

        if (chapters.isEmpty()) return null
        return EpubBuilder.archive(metadata, chapters)
    }

    /** iOS `chaptersFromMember`: the member's file name, without extension, is its fallback title. */
    private fun convertMember(name: String, body: ByteArray): HTMLWorkConverter.Result? {
        val text = TextDecoding.decode(body) ?: return null
        val fallbackTitle = name.substringAfterLast('/').substringBeforeLast('.')
        return if (name.substringAfterLast('.').lowercase() in HTML_EXTENSIONS) {
            HTMLWorkConverter().convertHtml(text, fallbackTitle)
        } else {
            PlainTextWorkConverter().convertText(text, fallbackTitle)
        }
    }

    private fun String.isReadableMember(): Boolean {
        val lower = substringAfterLast('/').lowercase()
        if (lower.isEmpty() || lower.startsWith(".") || contains("__MACOSX")) return false
        return lower.substringAfterLast('.', "") in READABLE_EXTENSIONS
    }

    private val HTML_EXTENSIONS = setOf("html", "htm", "xhtml")
    private val READABLE_EXTENSIONS = HTML_EXTENSIONS + setOf("txt", "text", "md", "markdown")

    /** Only these members are kept in memory: the manifest check, a nested EPUB and readable text. */
    private fun String.isUsedMember(): Boolean =
        this == io.github.cidy02.kudos.backup.BackupPaths.MANIFEST ||
            endsWith(".epub", ignoreCase = true) || isReadableMember()

    private fun readMembers(bytes: ByteArray, maxTotalBytes: Long): List<Pair<String, ByteArray>>? {
        val out = mutableListOf<Pair<String, ByteArray>>()
        var inflated = 0L
        try {
            ZipInputStream(ByteArrayInputStream(bytes)).use { zip ->
                val chunk = ByteArray(16 * 1024)
                repeat(MAX_MEMBERS) {
                    val entry = zip.nextEntry ?: return@use
                    // Every member is read to its end here, so each inflated byte is counted
                    // (nextEntry would otherwise inflate the rest uncounted). A directory entry is
                    // drained the same way and never kept: one that carries data counts toward the
                    // cap like any member (fix round 2, review N3).
                    var kept = if (!entry.isDirectory && entry.name.isUsedMember()) {
                        java.io.ByteArrayOutputStream()
                    } else {
                        null
                    }
                    while (true) {
                        val read = zip.read(chunk)
                        if (read <= 0) break
                        inflated += read
                        if (inflated > maxTotalBytes) throw TooLargeException()
                        val target = kept ?: continue
                        // Members bigger than MAX_MEMBER_BYTES are skipped, as before.
                        if (target.size() + read > MAX_MEMBER_BYTES) kept = null else target.write(chunk, 0, read)
                    }
                    kept?.let { out += entry.name to it.toByteArray() }
                }
            }
        } catch (tooLarge: TooLargeException) {
            throw tooLarge
        } catch (unreadable: Throwable) {
            return null
        }
        return out.takeIf { it.isNotEmpty() }
    }

    /** `chapter2.html` must sort before `chapter10.html`. */
    internal object NaturalOrder : Comparator<String> {
        private val chunk = Regex("\\d+|\\D+")
        override fun compare(a: String, b: String): Int {
            val left = chunk.findAll(a.lowercase()).map { it.value }.toList()
            val right = chunk.findAll(b.lowercase()).map { it.value }.toList()
            for (i in 0 until minOf(left.size, right.size)) {
                val l = left[i]; val r = right[i]
                val ln = l.toLongOrNull(); val rn = r.toLongOrNull()
                val cmp = if (ln != null && rn != null) ln.compareTo(rn) else l.compareTo(r)
                if (cmp != 0) return cmp
            }
            return left.size.compareTo(right.size)
        }
    }
}
