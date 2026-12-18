package io.github.cidy02.kudos.works

import java.io.BufferedOutputStream
import java.io.ByteArrayInputStream
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.io.StringReader
import java.nio.ByteBuffer
import java.nio.charset.Charset
import java.nio.charset.CodingErrorAction
import java.util.zip.CRC32
import java.util.zip.ZipEntry
import java.util.zip.ZipException
import java.util.zip.ZipFile
import java.util.zip.ZipOutputStream
import javax.xml.parsers.SAXParserFactory
import org.xml.sax.Attributes
import org.xml.sax.InputSource
import org.xml.sax.helpers.DefaultHandler

/**
 * Port of iOS `EPUBCoverExport` (`Reading/EPUBCoverExport.swift`). Changes only the exported copy:
 * the original EPUB and its recorded digest never move.
 *
 * With [copy]'s `includeCover`, an EPUB that declares no cover gets one: a JPEG, an XHTML page that
 * shows it at the front of the spine, and the OPF declarations (an EPUB 2 `<meta name="cover">`, plus
 * `properties="cover-image"` on EPUB 3). An existing declaration always wins, even when this app would
 * choose different art: such a file is copied byte for byte.
 */
object EpubCoverExport {
    /** A failure whose message the export sheet shows as the work's line (iOS `localizedDescription`). */
    class ExportException(message: String) : IOException(message)

    /** iOS `EPUBCoverExport.ExportError.coverUnavailable`. */
    const val COVER_UNAVAILABLE = "A cover could not be created for this work."
    /** iOS `EPUBError.unreadableFile`. */
    const val UNREADABLE_FILE = "This file couldn't be read."
    /** iOS `EPUBError.missingPackage`. */
    const val MISSING_PACKAGE = "The EPUB's package file (OPF) is missing."
    /** iOS `EPUBError.malformedPackage`. */
    const val MALFORMED_PACKAGE = "The EPUB's package file (OPF) couldn't be read."
    /** iOS `MiniZipError.malformedArchive`. */
    const val MALFORMED_ARCHIVE = "The archive's central directory is missing or malformed."

    /** iOS `generatedJPEG(recipe:)`: a 1600 × 2400 render at scale 1. */
    const val GENERATED_WIDTH_PX = 1600
    const val GENERATED_HEIGHT_PX = 2400
    /** iOS `kCGImageSourceThumbnailMaxPixelSize: 2400` for the work's own art. */
    const val EMBEDDED_MAX_PIXEL_SIZE = 2400
    /** iOS `kCGImageDestinationLossyCompressionQuality: 0.86`. */
    const val JPEG_QUALITY = 86

    private const val COVER_IMAGE_ID = "kudos-export-cover-image"
    private const val COVER_PAGE_ID = "kudos-export-cover-page"
    private const val COVER_BASE = "kudos-export-cover"
    private const val MIMETYPE = "application/epub+zip"

    /**
     * Writes [destination] from [source]. [ensureActive] is called before any work and between
     * archive entries; whatever it throws (a coroutine's cancellation) leaves no file behind.
     */
    fun copy(
        source: File,
        destination: File,
        includeCover: Boolean,
        coverJpeg: ByteArray? = null,
        ensureActive: () -> Unit = {}
    ) {
        ensureActive()
        if (!includeCover) {
            copyPlain(source, destination)
            return
        }
        val zip = try {
            ZipFile(source)
        } catch (_: ZipException) {
            throw ExportException(MALFORMED_ARCHIVE)
        }
        zip.use {
            val entries = zip.entries().toList()
            val container = readEntry(zip, "META-INF/container.xml") ?: throw ExportException(MISSING_PACKAGE)
            val opfPath = rootfilePath(container) ?: throw ExportException(MISSING_PACKAGE)
            val opfData = readEntry(zip, opfPath) ?: throw ExportException(MISSING_PACKAGE)
            val facts = parsePackage(opfData) ?: throw ExportException(MALFORMED_PACKAGE)
            // Existing declarations win, even when this app would choose different art.
            if (facts.hasCoverDeclaration) {
                copyPlain(source, destination)
                return
            }
            val jpeg = coverJpeg ?: throw ExportException(COVER_UNAVAILABLE)
            var opf = decodePackage(opfData) ?: throw ExportException(MALFORMED_PACKAGE)
            // A UTF-16 source is written as UTF-8 along with its new archive entry.
            opf = UTF16_DECLARATION.replace(opf, "encoding=\"utf-8\"")
            val opfDir = opfPath.substringBeforeLast('/', "")
            fun path(name: String) = if (opfDir.isEmpty()) name else "$opfDir/$name"
            val existingNames = entries.mapTo(hashSetOf()) { it.name.lowercase() }
            var base = COVER_BASE
            while (path("$base.jpg").lowercase() in existingNames || path("$base.xhtml").lowercase() in existingNames) {
                base += "-1"
            }
            var imageId = COVER_IMAGE_ID
            while (imageId in facts.manifestIds) imageId += "-1"
            var pageId = COVER_PAGE_ID
            while (pageId in facts.manifestIds || pageId == imageId) pageId += "-1"
            val edited = addingCoverDeclarations(opf, imageId, pageId, base)
            val page = coverPage(base)
            if (!destination.createNewFile()) throw IOException("The export file could not be created.")
            try {
                ZipOutputStream(BufferedOutputStream(FileOutputStream(destination))).use { out ->
                    putStored(out, "mimetype", MIMETYPE.toByteArray(Charsets.US_ASCII))
                    val written = hashSetOf("mimetype")
                    for (entry in entries) {
                        if (!written.add(entry.name)) continue
                        ensureActive()
                        out.putNextEntry(ZipEntry(entry.name))
                        if (!entry.isDirectory) {
                            if (entry.name == opfPath) {
                                out.write(edited.toByteArray(Charsets.UTF_8))
                            } else {
                                zip.getInputStream(entry).use { it.copyTo(out) }
                            }
                        }
                        out.closeEntry()
                    }
                    ensureActive()
                    out.putNextEntry(ZipEntry(path("$base.jpg")))
                    out.write(jpeg)
                    out.closeEntry()
                    out.putNextEntry(ZipEntry(path("$base.xhtml")))
                    out.write(page.toByteArray(Charsets.UTF_8))
                    out.closeEntry()
                }
            } catch (failure: Throwable) {
                destination.delete()
                throw failure
            }
        }
    }

    private fun copyPlain(source: File, destination: File) {
        if (!source.isFile) throw ExportException(UNREADABLE_FILE)
        try {
            source.copyTo(destination, overwrite = false)
        } catch (failure: Throwable) {
            destination.delete()
            throw failure
        }
    }

    private fun putStored(out: ZipOutputStream, name: String, bytes: ByteArray) {
        val entry = ZipEntry(name).apply {
            method = ZipEntry.STORED
            size = bytes.size.toLong()
            compressedSize = bytes.size.toLong()
            crc = CRC32().apply { update(bytes) }.value
        }
        out.putNextEntry(entry)
        out.write(bytes)
        out.closeEntry()
    }

    private fun readEntry(zip: ZipFile, name: String): ByteArray? {
        val entry = zip.getEntry(name)?.takeIf { !it.isDirectory } ?: return null
        return zip.getInputStream(entry).use { it.readBytes() }
    }

    private fun coverPage(base: String): String = """
        <?xml version="1.0" encoding="utf-8"?>
        <!DOCTYPE html>
        <html xmlns="http://www.w3.org/1999/xhtml"><head><title>Cover</title>
        <style type="text/css">
        html,body{height:100%;margin:0}
        img{display:block;max-width:100%;max-height:100%;width:auto;height:auto;margin:auto}
        </style>
        </head><body><img src="$base.jpg" alt="Cover"/></body></html>
    """.trimIndent()

    /** What iOS's `OPFParser` reports that this export reads. */
    internal data class PackageFacts(
        val coverMetaId: String?,
        val hasGuideCover: Boolean,
        val manifestIds: Set<String>,
        val manifestProperties: Map<String, String>,
        val spine: List<String>,
        val manifest: Map<String, String>
    ) {
        val hasCoverDeclaration: Boolean
            get() = coverMetaId != null || hasGuideCover || manifestProperties.values.any { properties ->
                properties.split(WHITESPACE).contains("cover-image")
            }
    }

    /** iOS `EPUBDocument.rootfilePath(from:)`: the first `rootfile`'s `full-path`. */
    internal fun rootfilePath(container: ByteArray): String? {
        var path: String? = null
        runCatching {
            parse(container, object : DefaultHandler() {
                override fun startElement(uri: String?, localName: String?, qName: String, attributes: Attributes) {
                    if (qName == "rootfile" && path == null) path = attributes.getValue("full-path")
                }
            })
        }
        return path
    }

    /**
     * iOS `OPFParser.parse`: element names lose any prefix, a cover `meta` needs non-blank content and a
     * guide reference of type "cover" counts. Null when the package is not well-formed XML.
     */
    internal fun parsePackage(data: ByteArray): PackageFacts? {
        var coverMetaId: String? = null
        var hasGuideCover = false
        val manifest = linkedMapOf<String, String>()
        val properties = linkedMapOf<String, String>()
        val spine = mutableListOf<String>()
        val parsed = runCatching {
            parse(data, object : DefaultHandler() {
                override fun startElement(uri: String?, localName: String?, qName: String, attributes: Attributes) {
                    when (qName.substringAfterLast(':')) {
                        "item" -> {
                            val id = attributes.getValue("id")
                            val href = attributes.getValue("href")
                            if (id != null && href != null) {
                                manifest[id] = href
                                attributes.getValue("properties")?.let { properties[id] = it } ?: properties.remove(id)
                            }
                        }
                        "itemref" -> attributes.getValue("idref")?.let(spine::add)
                        "meta" -> if (attributes.getValue("name") == "cover") {
                            attributes.getValue("content")?.trim()?.takeIf { it.isNotEmpty() }?.let { coverMetaId = it }
                        }
                        "reference" -> if (attributes.getValue("type")?.lowercase() == "cover") hasGuideCover = true
                    }
                }
            })
        }.isSuccess
        if (!parsed) return null
        return PackageFacts(coverMetaId, hasGuideCover, manifest.keys.toSet(), properties, spine, manifest)
    }

    private fun parse(data: ByteArray, handler: DefaultHandler) {
        val factory = SAXParserFactory.newInstance().apply { isNamespaceAware = false; isValidating = false }
        // Never fetch a DTD or entity: an EPUB is read offline, and a remote id must not reach the network.
        listOf(
            "http://xml.org/sax/features/external-general-entities",
            "http://xml.org/sax/features/external-parameter-entities",
            "http://apache.org/xml/features/nonvalidating/load-external-dtd"
        ).forEach { feature -> runCatching { factory.setFeature(feature, false) } }
        val reader = factory.newSAXParser().xmlReader
        reader.contentHandler = handler
        reader.errorHandler = handler
        reader.setEntityResolver { _, _ -> InputSource(StringReader("")) }
        reader.parse(InputSource(ByteArrayInputStream(data)))
    }

    /**
     * iOS `decodeOPF`: UTF-8 when the bytes are valid UTF-8 with no NUL; UTF-16 only with a byte-order
     * mark or a UTF-16 declaration (BOM-less text is recognised by its leading `<`). Anything else is
     * refused, so a Latin-1 package is never rewritten under a wrong encoding.
     */
    internal fun decodePackage(data: ByteArray): String? {
        if (data.none { it == 0.toByte() }) strictDecode(data, Charsets.UTF_8)?.let { return it }
        fun startsWith(a: Int, b: Int) = data.size >= 2 && data[0] == a.toByte() && data[1] == b.toByte()
        val hasBom = startsWith(0xFE, 0xFF) || startsWith(0xFF, 0xFE)
        val candidate = when {
            hasBom -> strictDecode(data, Charsets.UTF_16)
            startsWith(0x00, 0x3C) -> strictDecode(data, Charsets.UTF_16BE)
            startsWith(0x3C, 0x00) -> strictDecode(data, Charsets.UTF_16LE)
            else -> return null
        } ?: return null
        val hasDeclaration = UTF16_XML_DECLARATION.containsMatchIn(candidate)
        return if (hasBom || hasDeclaration) candidate else null
    }

    private fun strictDecode(data: ByteArray, charset: Charset): String? = runCatching {
        charset.newDecoder()
            .onMalformedInput(CodingErrorAction.REPORT)
            .onUnmappableCharacter(CodingErrorAction.REPORT)
            .decode(ByteBuffer.wrap(data))
            .toString()
    }.getOrNull()

    /**
     * iOS `addingCoverDeclarations`: tag positions are matched after masking comments, and the edits
     * are made at those offsets in the original text, last first.
     */
    internal fun addingCoverDeclarations(opf: String, imageId: String, pageId: String, base: String): String {
        val masked = COMMENT.replace(opf) { " ".repeat(it.value.length) }
        fun tag(pattern: Regex): Pair<IntRange, String> {
            val match = pattern.find(masked) ?: throw ExportException(MALFORMED_PACKAGE)
            return match.range to opf.substring(match.range)
        }
        val metadata = tag(METADATA_CLOSE)
        val manifest = tag(MANIFEST_CLOSE)
        val spine = tag(SPINE_OPEN)
        fun prefix(tag: String, name: String): String {
            val match = Regex("(?:[A-Za-z_][\\w.-]*:)?$name", RegexOption.IGNORE_CASE).find(tag) ?: return ""
            val qualified = match.value
            return if (qualified.contains(':')) qualified.substringBefore(':') + ":" else ""
        }
        val metaPrefix = prefix(metadata.second, "metadata")
        val itemPrefix = prefix(manifest.second, "manifest")
        val spinePrefix = prefix(spine.second, "spine")
        val packageTag = tag(PACKAGE_OPEN)
        val epub2 = EPUB2_VERSION.containsMatchIn(packageTag.second)
        val imageProperties = if (epub2) "" else " properties=\"cover-image\""
        val meta = "<${metaPrefix}meta name=\"cover\" content=\"$imageId\"/>"
        val items = "<${itemPrefix}item id=\"$imageId\" href=\"$base.jpg\" media-type=\"image/jpeg\"$imageProperties/>" +
            "<${itemPrefix}item id=\"$pageId\" href=\"$base.xhtml\" media-type=\"application/xhtml+xml\"/>"
        val itemref = "<${spinePrefix}itemref idref=\"$pageId\"/>"
        val selfClosing = spine.second.trim().endsWith("/>")
        // (start, end exclusive, replacement)
        val spineEdit = if (selfClosing) {
            Triple(spine.first.first, spine.first.last + 1,
                spine.second.dropLast(2) + ">" + itemref + "</${spinePrefix}spine>")
        } else {
            Triple(spine.first.last + 1, spine.first.last + 1, itemref)
        }
        val edits = listOf(
            Triple(metadata.first.first, metadata.first.first, meta),
            Triple(manifest.first.first, manifest.first.first, items),
            spineEdit
        )
        val result = StringBuilder(opf)
        for ((start, end, replacement) in edits.sortedByDescending { it.first }) {
            result.replace(start, end, replacement)
        }
        return result.toString()
    }

    private val WHITESPACE = Regex("\\s+")
    private val COMMENT = Regex("<!--[\\s\\S]*?-->")
    private val UTF16_DECLARATION = Regex("encoding\\s*=\\s*(['\"])utf-16(?:le|be)?\\1", RegexOption.IGNORE_CASE)
    private val UTF16_XML_DECLARATION =
        Regex("<\\?xml\\b[^>]*\\bencoding\\s*=\\s*['\"]utf-16(?:le|be)?['\"]", RegexOption.IGNORE_CASE)
    private val METADATA_CLOSE = Regex("</\\s*(?:[A-Za-z_][\\w.-]*:)?metadata\\s*>", RegexOption.IGNORE_CASE)
    private val MANIFEST_CLOSE = Regex("</\\s*(?:[A-Za-z_][\\w.-]*:)?manifest\\s*>", RegexOption.IGNORE_CASE)
    private val SPINE_OPEN =
        Regex("<\\s*(?:[A-Za-z_][\\w.-]*:)?spine\\b(?:[^>\"']|\"[^\"]*\"|'[^']*')*>", RegexOption.IGNORE_CASE)
    private val PACKAGE_OPEN =
        Regex("<\\s*(?:[A-Za-z_][\\w.-]*:)?package\\b(?:[^>\"']|\"[^\"]*\"|'[^']*')*>", RegexOption.IGNORE_CASE)
    private val EPUB2_VERSION = Regex("\\bversion\\s*=\\s*['\"]2\\.")
}
