package io.github.cidy02.kudos.works.converters

import java.io.ByteArrayOutputStream
import java.time.Instant
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter
import java.util.Locale
import java.util.UUID
import java.util.zip.CRC32
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream

object EpubBuilder {
    /**
     * One spine item. [bodyHtml] is an XHTML *fragment* (no `<html>`/`<body>`) and must
     * already be sanitised; it is interpolated verbatim.
     */
    data class Chapter(val title: String, val bodyHtml: String)

    /** iOS `EPUBBuilder.Metadata`. */
    data class Metadata(
        val title: String,
        val author: String = "",
        val summary: String = "",
        val language: String = "en",
        /** Becomes `dc:source`: the AO3/FFN story URL when known, which keeps an AO3 identity. */
        val sourceUrl: String = "",
        /** `dc:subject` entries. */
        val subjects: List<String> = emptyList(),
        /** `dc:identifier`. Injectable so tests can pin it. */
        val identifier: String = UUID.randomUUID().toString().uppercase(Locale.ROOT)
    )

    /**
     * Minimal stylesheet matching iOS `EPUBBuilder.stylesheet`.
     * Exists only so author's notes look like apparatus rather than prose —
     * `currentColor` / `em` keep it inside the reader's typography choices.
     * Class name is stable so a reader-injected rule can dim or hide notes later.
     */
    val AUTHOR_NOTE_STYLESHEET: String = """
.author-note {
  font-size: 0.9em;
  font-style: italic;
  border-inline-start: 3px solid currentColor;
  padding-inline-start: 0.75em;
  margin: 1em 0;
  opacity: 0.75;
}
.author-note p { margin: 0.4em 0; }
""".trimIndent()

    /** Multi-chapter EPUB with only a title; see [archive]. */
    fun buildEpub(title: String, chapters: List<Chapter>): ByteArray =
        archive(Metadata(title = title), chapters)

    /** iOS `EPUBBuilder.BuildError.noChapters`. */
    class NoChaptersException : IllegalArgumentException("This file has no readable text to import.")

    private val DOS_TIME_FLOOR = Instant.parse("1980-01-02T00:00:00Z").toEpochMilli()
    private const val OPF_PATH = "OEBPS/content.opf"
    private const val NAV_PATH = "OEBPS/nav.xhtml"
    private const val STYLESHEET_PATH = "OEBPS/style.css"

    /**
     * iOS `EPUBBuilder.archive`: a minimal EPUB 3 with one spine document per chapter
     * (`chapter-N.xhtml`), an EPUB 3 nav document for Contents, and the work's metadata.
     * Every converted HTML, text and ZIP import is built here, so the reader's Contents,
     * chapter ends and per-chapter progress work, and the package has iOS's shape.
     *
     * Single-body callers (PDF, demo works, tests) keep using [buildEpub] with a body.
     */
    fun archive(metadata: Metadata, chapters: List<Chapter>, modified: Instant = Instant.now()): ByteArray {
        if (chapters.isEmpty()) throw NoChaptersException()
        val names = chapters.indices.map { "chapter-${it + 1}.xhtml" }
        val baos = ByteArrayOutputStream()
        ZipOutputStream(baos).use { zos ->
            // Entry times come from [modified], so pinned inputs give identical bytes. Kept
            // inside the DOS date range: outside it Java adds an extended-timestamp extra
            // field, and OCF forbids an extra field on `mimetype`.
            val entryTime = maxOf(modified.toEpochMilli(), DOS_TIME_FLOOR)
            // Every entry is stored, as iOS's MiniZip writes them: `mimetype` must be, and a
            // stored archive's size depends only on its text's length, so re-importing the
            // same file still matches by size although the identifier and date differ.
            fun entry(name: String, text: String) {
                val data = text.toByteArray(Charsets.UTF_8)
                zos.putNextEntry(ZipEntry(name).apply {
                    time = entryTime
                    method = ZipEntry.STORED
                    size = data.size.toLong()
                    compressedSize = data.size.toLong()
                    crc = CRC32().apply { update(data) }.value
                })
                zos.write(data)
                zos.closeEntry()
            }
            // `mimetype` must come first.
            entry("mimetype", "application/epub+zip")
            entry("META-INF/container.xml", containerXml())
            entry(OPF_PATH, packageDocument(metadata, names, chapters, modified))
            entry(NAV_PATH, navigationDocument(metadata, names, chapters))
            entry(STYLESHEET_PATH, AUTHOR_NOTE_STYLESHEET)
            chapters.forEachIndexed { index, chapter ->
                entry("OEBPS/${names[index]}", chapterDocument(chapter, metadata.language))
            }
        }
        return baos.toByteArray()
    }

    private fun containerXml(): String = listOf(
        """<?xml version="1.0" encoding="UTF-8"?>""",
        """<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">""",
        """  <rootfiles>""",
        """    <rootfile full-path="$OPF_PATH" media-type="application/oebps-package+xml"/>""",
        """  </rootfiles>""",
        """</container>"""
    ).joinToString("\n")

    private fun language(metadata: Metadata): String = escaped(metadata.language.ifEmpty { "en" })

    private fun packageDocument(
        metadata: Metadata,
        names: List<String>,
        chapters: List<Chapter>,
        modified: Instant
    ): String {
        val metadataLines = mutableListOf(
            """    <dc:identifier id="bookid">${escaped(metadata.identifier)}</dc:identifier>""",
            "    <dc:title>${escaped(metadata.title)}</dc:title>",
            "    <dc:language>${language(metadata)}</dc:language>",
            """    <meta property="dcterms:modified">${timestamp(modified)}</meta>"""
        )
        if (metadata.author.isNotEmpty()) metadataLines += "    <dc:creator>${escaped(metadata.author)}</dc:creator>"
        if (metadata.summary.isNotEmpty()) {
            metadataLines += "    <dc:description>${escaped(metadata.summary)}</dc:description>"
        }
        if (metadata.sourceUrl.isNotEmpty()) metadataLines += "    <dc:source>${escaped(metadata.sourceUrl)}</dc:source>"
        // A converted work has no AO3 stats page, so its length is stated here under the
        // key calibre uses (iOS converter v8).
        val words = wordCount(chapters)
        if (words > 0) metadataLines += """    <meta name="calibre:word_count" content="$words"/>"""
        metadataLines += metadata.subjects.map { "    <dc:subject>${escaped(it)}</dc:subject>" }

        val manifestItems = names.mapIndexed { index, name ->
            """    <item id="chapter-${index + 1}" href="$name" media-type="application/xhtml+xml"/>"""
        }
        val spineItems = names.indices.map { """    <itemref idref="chapter-${it + 1}"/>""" }
        return (
            listOf(
                """<?xml version="1.0" encoding="UTF-8"?>""",
                """<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="bookid">""",
                """  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">"""
            ) + metadataLines + listOf(
                "  </metadata>",
                "  <manifest>",
                """    <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>""",
                """    <item id="style" href="style.css" media-type="text/css"/>"""
            ) + manifestItems + listOf(
                "  </manifest>",
                "  <spine>"
            ) + spineItems + listOf(
                "  </spine>",
                "</package>"
            )
        ).joinToString("\n")
    }

    /** EPUB 3 navigation document; Readium builds Contents from it, so no NCX is written. */
    private fun navigationDocument(metadata: Metadata, names: List<String>, chapters: List<Chapter>): String {
        val items = names.zip(chapters).map { (name, chapter) ->
            """        <li><a href="$name">${escaped(chapter.title)}</a></li>"""
        }
        return (
            listOf(
                """<?xml version="1.0" encoding="UTF-8"?>""",
                "<!DOCTYPE html>",
                """<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" """ +
                    """xml:lang="${language(metadata)}">""",
                "  <head>",
                """    <meta charset="utf-8"/>""",
                "    <title>${escaped(metadata.title)}</title>",
                "  </head>",
                "  <body>",
                """    <nav epub:type="toc" id="toc">""",
                "      <h1>Contents</h1>",
                "      <ol>"
            ) + items + listOf(
                "      </ol>",
                "    </nav>",
                "  </body>",
                "</html>"
            )
        ).joinToString("\n")
    }

    /** The `epub:` prefix is declared so a chapter carrying `epub:type="note"` stays well-formed. */
    private fun chapterDocument(chapter: Chapter, language: String): String = listOf(
        """<?xml version="1.0" encoding="UTF-8"?>""",
        "<!DOCTYPE html>",
        """<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" """ +
            """xml:lang="${escaped(language.ifEmpty { "en" })}">""",
        "  <head>",
        """    <meta charset="utf-8"/>""",
        "    <title>${escaped(chapter.title)}</title>",
        """    <link rel="stylesheet" type="text/css" href="style.css"/>""",
        "  </head>",
        "  <body>",
        "    <h1>${escaped(chapter.title)}</h1>",
        chapter.bodyHtml,
        "  </body>",
        "</html>"
    ).joinToString("\n")

    /** Whitespace-separated words of every chapter body with tags stripped (iOS `wordCount(of:)`). */
    internal fun wordCount(chapters: List<Chapter>): Int = chapters.sumOf { chapter ->
        var words = 0
        var inWord = false
        for (character in TAG.replace(chapter.bodyHtml, " ")) {
            if (character.isWhitespace()) {
                inWord = false
            } else if (!inWord) {
                inWord = true
                words += 1
            }
        }
        words
    }

    private val TAG = Regex("<[^>]+>")

    /** iOS `EPUBBuilder.escaped`: quotes too, so it is safe in attribute position. */
    fun escaped(value: String): String {
        val result = StringBuilder(value.length)
        for (character in value) {
            when (character) {
                '&' -> result.append("&amp;")
                '<' -> result.append("&lt;")
                '>' -> result.append("&gt;")
                '"' -> result.append("&quot;")
                '\'' -> result.append("&apos;")
                else -> result.append(character)
            }
        }
        return result.toString()
    }

    /** EPUB 3's `dcterms:modified`: UTC, no fractional seconds. */
    private fun timestamp(instant: Instant): String = TIMESTAMP.format(instant)

    private val TIMESTAMP: DateTimeFormatter =
        DateTimeFormatter.ofPattern("yyyy-MM-dd'T'HH:mm:ss'Z'", Locale.ROOT).withZone(ZoneOffset.UTC)

    private fun escape(value: String): String =
        value.replace("&", "&amp;").replace("<", "&lt;")

    fun buildEpub(title: String, contentHtml: String): ByteArray {
        val baos = ByteArrayOutputStream()
        val zos = ZipOutputStream(baos)
        val safeTitle = escape(title)

        // 1. mimetype (must be uncompressed)
        val mimetype = "application/epub+zip".toByteArray(Charsets.UTF_8)
        val mimeEntry = ZipEntry("mimetype").apply {
            method = ZipEntry.STORED
            size = mimetype.size.toLong()
            crc = CRC32().apply { update(mimetype) }.value
        }
        zos.putNextEntry(mimeEntry)
        zos.write(mimetype)
        zos.closeEntry()

        // 2. META-INF/container.xml
        val containerXml = """
            <?xml version="1.0" encoding="UTF-8"?>
            <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
                <rootfiles>
                    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
                </rootfiles>
            </container>
        """.trimIndent().toByteArray(Charsets.UTF_8)
        zos.putNextEntry(ZipEntry("META-INF/container.xml"))
        zos.write(containerXml)
        zos.closeEntry()

        // 3. OEBPS/content.opf
        val contentOpf = """
            <?xml version="1.0" encoding="UTF-8"?>
            <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="pub-id">
                <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
                    <dc:title>$safeTitle</dc:title>
                    <dc:language>en</dc:language>
                    <dc:identifier id="pub-id">urn:uuid:12345</dc:identifier>
                </metadata>
                <manifest>
                    <item id="content" href="content.html" media-type="application/xhtml+xml"/>
                    <item id="style" href="style.css" media-type="text/css"/>
                    <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
                </manifest>
                <spine toc="ncx">
                    <itemref idref="content"/>
                </spine>
            </package>
        """.trimIndent().toByteArray(Charsets.UTF_8)
        zos.putNextEntry(ZipEntry("OEBPS/content.opf"))
        zos.write(contentOpf)
        zos.closeEntry()

        // 4. OEBPS/toc.ncx
        val tocNcx = """
            <?xml version="1.0" encoding="UTF-8"?>
            <ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
                <head>
                    <meta name="dtb:uid" content="urn:uuid:12345"/>
                </head>
                <docTitle><text>$safeTitle</text></docTitle>
                <navMap>
                    <navPoint id="navPoint-1" playOrder="1">
                        <navLabel><text>Content</text></navLabel>
                        <content src="content.html"/>
                    </navPoint>
                </navMap>
            </ncx>
        """.trimIndent().toByteArray(Charsets.UTF_8)
        zos.putNextEntry(ZipEntry("OEBPS/toc.ncx"))
        zos.write(tocNcx)
        zos.closeEntry()

        // 5. OEBPS/style.css — author's note apparatus (iOS EPUBBuilder parity)
        zos.putNextEntry(ZipEntry("OEBPS/style.css"))
        zos.write(AUTHOR_NOTE_STYLESHEET.toByteArray(Charsets.UTF_8))
        zos.closeEntry()

        // 6. OEBPS/content.html
        val fullHtml = """
            <?xml version="1.0" encoding="UTF-8"?>
            <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
            <head>
                <title>$safeTitle</title>
                <link rel="stylesheet" type="text/css" href="style.css"/>
            </head>
            <body>
                $contentHtml
            </body>
            </html>
        """.trimIndent().toByteArray(Charsets.UTF_8)
        zos.putNextEntry(ZipEntry("OEBPS/content.html"))
        zos.write(fullHtml)
        zos.closeEntry()

        zos.close()
        return baos.toByteArray()
    }
}
