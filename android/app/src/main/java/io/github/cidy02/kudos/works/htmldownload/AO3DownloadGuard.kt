package io.github.cidy02.kudos.works.htmldownload

import io.github.cidy02.kudos.network.ao3.AO3Client
import io.github.cidy02.kudos.works.EpubImportMetadata
import java.io.File
import java.io.FileInputStream

/**
 * iOS `AO3DownloadGuard` (T-675, `Services/AO3DownloadGuard.swift`): decides whether a finished AO3 download may
 * replace a library file.
 *
 * Runs on the raw body and the final response, before the sanitiser. Rejection deletes `tempFile` and tells the caller
 * to leave the stored file and its download timestamp alone. Acceptance does not write the library file: the bytes
 * still have to be sanitised. Nothing here logs or stores a title, author, or fandom.
 *
 * HTML shape is the full XHTML 1.0 Strict declaration at the start of the document (`barebones.html.erb:1`),
 * `<div id="preface">` before `<div id="afterword">`, `id="chapters"`, and a final `</html>`. A copy of those bytes
 * inside an HTML comment is not the document, and a container that merely contains them is not a download. `#chapters`
 * alone is not enough: the work page has it (`works/show.html.erb:44`). The work id is the live work link in the
 * posted-on `p.message` between the live `<div id="preface">` and the next live `<div class="meta">`
 * (`_download_preface.html.erb:4-9`). A comment is not that bound or that link, and the title and the summary are not
 * either. EPUB is `application/epub` (`mime_types.rb:5-6`), ZIP magic on the body, then the package check a restore
 * makes ([EpubImportMetadata.isReadablePackage], iOS `EPUBDocument.inspectPackage`) on a temp file whose bytes are
 * that body. The 64 MiB cap is HTML only.
 *
 * Pure logic. Not wired into any download (iOS T-674).
 */
internal object AO3DownloadGuard {
    enum class Format(val rawValue: String) { HTML("html"), EPUB("epub") }

    /** 64 MiB. HTTP HTML and a Files HTML import share this cap. EPUB does not. */
    const val HTML_BYTE_CAP = 67_108_864

    sealed interface Failure {
        data class Status(val code: Int) : Failure
        data object Maintenance : Failure
        data object Host : Failure
        data object Path : Failure
        data object ContentType : Failure
        data object Empty : Failure
        data object TooLarge : Failure
        data object Truncated : Failure
        data object Shape : Failure
        data object PrefaceMismatch : Failure
        data object NotEPUB : Failure
    }

    data class Assessment(
        val failure: Failure?,
        /** False on every rejection: the caller does not replace the stored file. */
        val replacesStoredFile: Boolean,
        /** False on every rejection: the stored download timestamp stays. */
        val updatesDownloadTimestamp: Boolean,
        /** The URL's `updated_at` when the download was accepted. Null on rejection, so the previous timestamp stays. */
        val downloadUpdatedAt: Long?
    ) {
        val accepted: Boolean get() = failure == null
    }

    /**
     * The final response, as iOS reads it from `HTTPURLResponse`: the status, the final URL after redirects, and the
     * `Content-Type` header (null when absent).
     */
    data class Response(val statusCode: Int, val url: String?, val contentType: String?)

    fun assess(
        body: ByteArray,
        response: Response,
        format: Format,
        workID: Long,
        archiveHost: String,
        tempFile: File? = null
    ): Assessment {
        statusFailure(response.statusCode, body)?.let { return reject(it, tempFile) }
        val url = response.url?.let(AO3DownloadURL::parse)
        hostFailure(url, archiveHost)?.let { return reject(it, tempFile) }
        pathFailure(url, workID, format)?.let { return reject(it, tempFile) }
        if (body.isEmpty()) return reject(Failure.Empty, tempFile)
        val formatFailure = when (format) {
            Format.HTML -> htmlFailure(body, response, workID, archiveHost)
            Format.EPUB -> epubFailure(body, response, tempFile)
        }
        formatFailure?.let { return reject(it, tempFile) }
        return Assessment(
            failure = null,
            replacesStoredFile = true,
            updatesDownloadTimestamp = true,
            downloadUpdatedAt = url?.let { downloadUpdatedAt(it, workID, format) }
        )
    }

    // MARK: - Common

    /**
     * 418 is maintenance regardless of body. Any other 2xx is not read: a chapter may say the words. A non-2xx body is
     * maintenance when it is the live page ([AO3Client.isMaintenancePage]) or `public/nomaintenance.html` (`#main` /
     * `error-503-maintenance` / "Error 503" / the h3). That static file's h2 is "Error 503", so `isMaintenancePage`
     * does not see it.
     */
    private fun statusFailure(status: Int, body: ByteArray): Failure? {
        if (status == 418) return Failure.Maintenance
        if (status in 200..299) return null
        if (AO3Client.isMaintenancePage(body) || isSnapshotMaintenancePage(body)) return Failure.Maintenance
        return Failure.Status(status)
    }

    /**
     * The session host, compared case-insensitively. https only, no userinfo, and no port other than 443. A path that
     * merely contains the host name is not the archive. An empty `archiveHost` fails the compare.
     */
    private fun hostFailure(url: AO3DownloadURL?, archiveHost: String): Failure? {
        if (url == null ||
            url.scheme?.lowercase(java.util.Locale.ROOT) != "https" ||
            url.host?.lowercase(java.util.Locale.ROOT) != archiveHost.lowercase(java.util.Locale.ROOT) ||
            !(url.port == null || url.port == 443) ||
            url.hasUserInfo
        ) return Failure.Host
        return null
    }

    /** `/downloads/<id>/<name>.<ext>?updated_at=<integer>`. Not `/404`, `/users/login`, or `/works/<id>`. */
    private fun pathFailure(url: AO3DownloadURL?, workID: Long, format: Format): Failure? {
        if (url == null || downloadUpdatedAt(url, workID, format) == null) return Failure.Path
        return null
    }

    /**
     * The route is exactly three non-empty segments of the percent-encoded path, so a trailing or a doubled slash adds
     * a segment and fails. The id segment is compared raw: `%39` is not `9`. The file segment has to end in the
     * lowercase format that was requested (`.HTML` is not `html`, and `%2ehtml` is not `.html`).
     */
    private fun downloadUpdatedAt(url: AO3DownloadURL, workID: Long, format: Format): Long? {
        val encoded = url.encodedPath.split('/')
        if (encoded.size != 4 || encoded[0].isNotEmpty() || encoded[1] != "downloads") return null
        if (encoded[2] != workID.toString()) return null
        if (!downloadFileName(encoded[3], format)) return null
        val value = url.queryItems?.firstOrNull { it.first == "updated_at" }?.second ?: return null
        if (!value.all { it in '0'..'9' }) return null
        return value.toLongOrNull()
    }

    /**
     * True when the raw segment ends in `.<format>`. Only the title is decoded, so `%2ehtml` is not the extension. An
     * empty title, `.`, `..`, `/`, or a null is not a download name.
     */
    private fun downloadFileName(encodedSegment: String, format: Format): Boolean {
        val suffix = ".${format.rawValue}"
        if (!encodedSegment.endsWith(suffix)) return false
        val title = AO3DownloadURL.percentDecoded(encodedSegment.dropLast(suffix.length)) ?: return false
        if (title.isEmpty() || title == "." || title == "..") return false
        if ('/' in title || '\u0000' in title) return false
        return true
    }

    // MARK: - HTML

    private fun htmlFailure(body: ByteArray, response: Response, workID: Long, archiveHost: String): Failure? {
        if (body.size > HTML_BYTE_CAP) return Failure.TooLarge
        if (mediaType(response) != "text/html") return Failure.ContentType
        // A page that is not a download fails here only. The live maintenance fixture has no `</html>`;
        // nomaintenance.html has one. Neither is a chopped download, and neither has this work's preface link.
        if (!htmlDownloadMarkersHold(body)) return Failure.Shape
        if (!htmlIsClosed(body)) return Failure.Truncated
        if (prefaceWorkID(body, archiveHost) != workID) return Failure.PrefaceMismatch
        return null
    }

    /**
     * Charset and any other parameter are ignored. `application/xhtml+xml` is not this type (`Download#mime_type` is
     * Marcel's type for `.html`).
     */
    private fun mediaType(response: Response): String {
        val raw = response.contentType ?: return ""
        val type = raw.substringBefore(';')
        return SwiftText.trimWhitespaceAndNewlines(type).lowercase(java.util.Locale.ROOT)
    }

    /** `barebones.html.erb:1` at 212662125. The system identifier and the closing `>` are part of it. */
    private val XHTML_STRICT_DOCTYPE =
        """<!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.0 Strict//EN" "http://www.w3.org/TR/xhtml1/DTD/xhtml1-strict.dtd">"""
            .encodeToByteArray()
    private val COMMENT_OPEN = "<!--".encodeToByteArray()
    private val COMMENT_CLOSE = "-->".encodeToByteArray()
    private val PREFACE_MARKER = """<div id="preface">""".encodeToByteArray()
    private val AFTERWORD_MARKER = """<div id="afterword">""".encodeToByteArray()
    private val CHAPTERS_MARKER = """id="chapters"""".encodeToByteArray()
    private val META_MARKER = """<div class="meta">""".encodeToByteArray()
    private val MESSAGE_MARKER = """<p class="message">""".encodeToByteArray()
    private val PARAGRAPH_CLOSE = "</p>".encodeToByteArray()
    private val ANCHOR_HREF = "<a href=\"".encodeToByteArray()
    private val QUOTE = "\"".encodeToByteArray()
    private val CLOSING_HTML = "</html>".encodeToByteArray()

    /** A byte range `[start, end)`, Swift's `Range<Data.Index>`. */
    private data class Found(val start: Int, val end: Int)

    /**
     * The doctype is the start of the document. Each marker is its own guard, and each has to sit outside an HTML
     * comment: a file missing only one of them is not a download. The preface div has to precede the afterword div.
     */
    private fun htmlDownloadMarkersHold(body: ByteArray): Boolean {
        if (!startsWith(body, XHTML_STRICT_DOCTYPE)) return false
        val preface = firstOutsideComment(PREFACE_MARKER, body) ?: return false
        val afterword = firstOutsideComment(AFTERWORD_MARKER, body) ?: return false
        if (preface.end >= afterword.start) return false
        return firstOutsideComment(CHAPTERS_MARKER, body) != null
    }

    /**
     * The first [needle] that is not inside an HTML comment. A comment runs from `<!--` through `-->`. An unclosed one
     * runs to the end, so a landmark or a work link that exists only there is not in the document. Comment state
     * starts at byte 0: a comment opened before [limitStart] still hides it.
     */
    private fun firstOutsideComment(
        needle: ByteArray,
        body: ByteArray,
        limitStart: Int = 0,
        limitEnd: Int = body.size
    ): Found? {
        var cursor = 0
        var inComment = false
        while (cursor < limitEnd) {
            if (inComment) {
                val end = find(body, COMMENT_CLOSE, cursor, body.size) ?: return null
                inComment = false
                cursor = end.end
                continue
            }
            if (cursor < limitStart) {
                val open = find(body, COMMENT_OPEN, cursor, limitStart)
                if (open != null) {
                    inComment = true
                    cursor = open.end
                    continue
                }
                cursor = limitStart
                continue
            }
            val found = find(body, needle, cursor, limitEnd) ?: return null
            val open = find(body, COMMENT_OPEN, cursor, found.start)
            if (open != null) {
                inComment = true
                cursor = open.end
                continue
            }
            return found
        }
        return null
    }

    /** `Data.range(of:in:)`: the first occurrence that lies wholly inside `[from, to)`. */
    private fun find(body: ByteArray, needle: ByteArray, from: Int, to: Int): Found? {
        if (needle.isEmpty() || to - from < needle.size) return null
        val last = to - needle.size
        var index = from
        val first = needle[0]
        outer@ while (index <= last) {
            if (body[index] != first) {
                index += 1
                continue
            }
            for (offset in 1 until needle.size) {
                if (body[index + offset] != needle[offset]) {
                    index += 1
                    continue@outer
                }
            }
            return Found(index, index + needle.size)
        }
        return null
    }

    private fun startsWith(body: ByteArray, prefix: ByteArray): Boolean {
        if (body.size < prefix.size) return false
        for (index in prefix.indices) if (body[index] != prefix[index]) return false
        return true
    }

    /**
     * The document's last non-whitespace bytes. A `</html>` inside the chapter does not close the file, and a file cut
     * off after that string is truncated.
     */
    private fun htmlIsClosed(body: ByteArray): Boolean {
        var end = body.size
        while (end > 0 && isAsciiSpace(body[end - 1])) end -= 1
        if (end < CLOSING_HTML.size) return false
        val start = end - CLOSING_HTML.size
        for (index in CLOSING_HTML.indices) if (body[start + index] != CLOSING_HTML[index]) return false
        return true
    }

    private fun isAsciiSpace(byte: Byte): Boolean =
        byte == 0x20.toByte() || byte == 0x09.toByte() || byte == 0x0A.toByte() || byte == 0x0D.toByte()

    /**
     * The work id in the preface header, the bytes between the live `<div id="preface">` and the next live
     * `<div class="meta">` (`_download_preface.html.erb:4-9`). The posted-on `<p class="message">` and its `</p>` have
     * to sit in that span, and each of those four tags is ignored inside a comment. The summary is inside `.meta` and
     * may link to some other work. `href="` bytes in the title are not an anchor. The afterword's comment link is
     * another `p.message`.
     */
    private fun prefaceWorkID(body: ByteArray, archiveHost: String): Long? {
        val preface = firstOutsideComment(PREFACE_MARKER, body) ?: return null
        val meta = firstOutsideComment(META_MARKER, body, preface.end, body.size) ?: return null
        val headerStart = preface.end
        val headerEnd = meta.start
        val open = firstOutsideComment(MESSAGE_MARKER, body, headerStart, headerEnd) ?: return null
        val close = firstOutsideComment(PARAGRAPH_CLOSE, body, open.end, headerEnd) ?: return null
        return firstWorkID(body, open.end, close.start, archiveHost)
    }

    private fun firstWorkID(body: ByteArray, rangeStart: Int, rangeEnd: Int, archiveHost: String): Long? {
        var cursor = rangeStart
        while (cursor < rangeEnd) {
            val found = firstOutsideComment(ANCHOR_HREF, body, cursor, rangeEnd) ?: break
            val valueStart = found.end
            val closing = find(body, QUOTE, valueStart, rangeEnd) ?: return null
            workID(body.copyOfRange(valueStart, closing.start), archiveHost)?.let { return it }
            cursor = closing.end
        }
        return null
    }

    /** `https://<archive host>/works/<id>`, nothing else in the path, no leading zero. */
    private fun workID(href: ByteArray, archiveHost: String): Long? {
        val text = AO3DownloadURL.strictUtf8(href) ?: return null
        val url = AO3DownloadURL.parse(text) ?: return null
        if (url.scheme?.lowercase(java.util.Locale.ROOT) != "https" ||
            url.host?.lowercase(java.util.Locale.ROOT) != archiveHost.lowercase(java.util.Locale.ROOT)
        ) return null
        val encoded = url.encodedPath.split('/')
        if (encoded.size != 3 || encoded[1] != "works") return null
        val id = encoded[2]
        val value = id.toLongOrNull() ?: return null
        return if (value.toString() == id) value else null
    }

    private val SNAPSHOT_MAINTENANCE_MARKERS = listOf(
        """id="main"""",
        "error-503-maintenance",
        "Error 503",
        "AO3 is temporarily down for maintenance."
    ).map { it.encodeToByteArray() }

    /** `public/nomaintenance.html` at 212662125 (`:101-103`). All of the markers, so one quoted sentence is not it. */
    private fun isSnapshotMaintenancePage(body: ByteArray): Boolean {
        val window = minOf(body.size, 64 * 1024)
        return SNAPSHOT_MAINTENANCE_MARKERS.all { find(body, it, 0, window) != null }
    }

    // MARK: - EPUB

    private val ZIP_MAGIC = byteArrayOf(0x50, 0x4B, 0x03, 0x04)

    private fun epubFailure(body: ByteArray, response: Response, tempFile: File?): Failure? {
        if (mediaType(response) != "application/epub") return Failure.ContentType
        if (!startsWith(body, ZIP_MAGIC)) return Failure.NotEPUB
        // The package check has to read the file that is about to be stored. A different valid EPUB there would
        // approve a body that is not that file.
        if (tempFile == null || !tempFileIsTheBody(tempFile, body)) return Failure.NotEPUB
        if (!EpubImportMetadata.isReadablePackage(body)) return Failure.NotEPUB
        return null
    }

    /** Compared in chunks, so a large EPUB is not held in memory twice (iOS follow-up P2 on T-675). */
    private fun tempFileIsTheBody(file: File, body: ByteArray): Boolean = runCatching {
        if (!file.isFile || file.length() != body.size.toLong()) return@runCatching false
        FileInputStream(file).use { input ->
            val buffer = ByteArray(64 * 1024)
            var offset = 0
            while (true) {
                val read = input.read(buffer)
                if (read < 0) break
                if (offset + read > body.size) return@runCatching false
                for (index in 0 until read) if (buffer[index] != body[offset + index]) return@runCatching false
                offset += read
            }
            offset == body.size
        }
    }.getOrDefault(false)

    // MARK: - Rejection

    private fun reject(failure: Failure, tempFile: File?): Assessment {
        // A file only: a directory passed as the temp file is not removed (iOS follow-up P2 on T-675).
        if (tempFile != null && tempFile.isFile) tempFile.delete()
        return Assessment(
            failure = failure,
            replacesStoredFile = false,
            updatesDownloadTimestamp = false,
            downloadUpdatedAt = null
        )
    }
}
