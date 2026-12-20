package io.github.cidy02.kudos.writing.docx

import io.github.cidy02.kudos.backup.BackupError
import io.github.cidy02.kudos.backup.BackupZipArchive
import io.github.cidy02.kudos.backup.ZipArchiveLimits
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.InputStream
import javax.xml.parsers.SAXParserFactory
import org.xml.sax.Attributes
import org.xml.sax.InputSource
import org.xml.sax.SAXException
import org.xml.sax.SAXParseException
import org.xml.sax.ext.DeclHandler
import org.xml.sax.helpers.DefaultHandler

/**
 * iOS `BetaReadingError`: what can go wrong reading a `.docx`. The messages are iOS's. Shared by Studio's Import a
 * Document (WRITE-8) and beta reading (WRITE-12).
 */
sealed class DocxReadingError(message: String) : Exception(message) {
    data class InvalidDocx(val detail: String) : DocxReadingError("Couldn’t open that Word document: $detail")
    data object MissingDocumentXml :
        DocxReadingError("That file doesn’t look like a Word document (missing document body).")
    data class XmlParseFailed(val detail: String) : DocxReadingError("Couldn’t read the document’s contents: $detail")
    data class FileReadFailed(val detail: String) : DocxReadingError("Couldn’t read the selected file: $detail")
    data class FileTooLarge(val maxBytes: Int) :
        DocxReadingError("That file is too large to import (limit is ${maxBytes / (1024 * 1024)} MB).")
}

/**
 * iOS `BetaDOCXReader`'s file and zip half (`Beta/BetaShareHelpers.swift`): the 20 MB file cap, the tight zip profile
 * for untrusted Word documents, reading an entry by name, and a SAX run that refuses entity declarations.
 */
object DocxReader {
    /** iOS `BetaDOCXReader.maxFileBytes`: 20 MB, checked before the file is read into memory. */
    const val MAX_FILE_BYTES: Int = 20 * 1024 * 1024

    /**
     * iOS `BetaDOCXReader.docxLimits`: tighter than an EPUB's (an AO3 chapter is capped at 510,000 characters), so a
     * hostile zip is refused from its central directory before anything is inflated.
     */
    internal val DOCX_LIMITS = ZipArchiveLimits(
        maxEntryCount = 500,
        maxEntryBytes = 25L * 1024 * 1024,
        maxTotalUncompressedBytes = 50L * 1024 * 1024,
        maxCompressionRatio = 200,
    )

    const val ENTITIES_REFUSED = "XML entity declarations are not supported."

    /**
     * iOS `readFileData(at:maxBytes:)`: refuses a file whose reported size is over [maxBytes] before reading, then reads
     * at most one byte past the cap, so a provider that under-reports cannot make it read more.
     */
    fun readFileData(input: InputStream, reportedSize: Long?, maxBytes: Int = MAX_FILE_BYTES): ByteArray {
        if (reportedSize != null && reportedSize > maxBytes) throw DocxReadingError.FileTooLarge(maxBytes)
        val output = ByteArrayOutputStream()
        val buffer = ByteArray(64 * 1024)
        try {
            while (true) {
                val count = input.read(buffer)
                if (count < 0) break
                output.write(buffer, 0, count)
                if (output.size() > maxBytes) throw DocxReadingError.FileTooLarge(maxBytes)
            }
        } catch (error: IOException) {
            throw DocxReadingError.FileReadFailed(error.message ?: "The file could not be read.")
        }
        return output.toByteArray()
    }

    /** The archive's entries, validated against [DOCX_LIMITS]; a refused zip is [DocxReadingError.InvalidDocx]. */
    fun <T> withArchive(docxData: ByteArray, block: (DocxArchive) -> T): T {
        if (docxData.size > MAX_FILE_BYTES) throw DocxReadingError.FileTooLarge(MAX_FILE_BYTES)
        val archive = try {
            BackupZipArchive.open(docxData, DOCX_LIMITS)
        } catch (error: BackupError) {
            throw DocxReadingError.InvalidDocx(zipMessage(error))
        }
        return archive.use { block(DocxArchive(it)) }
    }

    /**
     * Runs [handler] over [data] with no DTD fetched and no entity declared: iOS's delegates abort on any entity
     * declaration, so a billion-laughs or external-entity file is refused instead of expanded.
     */
    fun parse(data: ByteArray, handler: DefaultHandler) {
        if (declaresEntities(data)) throw DocxReadingError.XmlParseFailed(ENTITIES_REFUSED)
        val factory = SAXParserFactory.newInstance().apply {
            isNamespaceAware = true
            isValidating = false
        }
        listOf(
            "http://xml.org/sax/features/external-general-entities",
            "http://xml.org/sax/features/external-parameter-entities",
            "http://apache.org/xml/features/nonvalidating/load-external-dtd",
        ).forEach { feature -> runCatching { factory.setFeature(feature, false) } }
        try {
            val reader = factory.newSAXParser().xmlReader
            reader.contentHandler = handler
            reader.errorHandler = handler
            runCatching { reader.setProperty("http://xml.org/sax/properties/declaration-handler", RefuseEntities) }
            reader.setEntityResolver { _, _ -> throw SAXException(ENTITIES_REFUSED) }
            reader.parse(InputSource(ByteArrayInputStream(data)))
        } catch (error: DocxReadingError) {
            throw error
        } catch (error: SAXParseException) {
            throw DocxReadingError.XmlParseFailed(error.message ?: "Malformed document")
        } catch (error: SAXException) {
            (error.exception as? DocxReadingError)?.let { throw it }
            throw DocxReadingError.XmlParseFailed(error.message ?: "Malformed document")
        } catch (error: IOException) {
            throw DocxReadingError.XmlParseFailed(error.message ?: "Malformed document")
        }
    }

    /**
     * Prefixed (`w:val`, `r:id`) or plain, whichever the parser reports, as iOS's `attribute(_:in:)`.
     */
    fun attribute(name: String, attributes: Attributes): String? {
        for (index in 0 until attributes.length) {
            val qName = attributes.getQName(index).orEmpty()
            val local = attributes.getLocalName(index).orEmpty()
            if (qName == name || local == name || qName.endsWith(":$name")) return attributes.getValue(index)
        }
        return null
    }

    /** An attribute named exactly [name] (iOS `attributeDict[name]`), prefix included. */
    fun exactAttribute(name: String, attributes: Attributes): String? {
        for (index in 0 until attributes.length) {
            val qName = attributes.getQName(index).orEmpty().ifEmpty { attributes.getLocalName(index).orEmpty() }
            if (qName == name) return attributes.getValue(index)
        }
        return null
    }

    /** An element's local name whatever the parser reports. */
    fun localName(localName: String?, qName: String?): String =
        localName?.takeIf { it.isNotEmpty() } ?: qName.orEmpty().substringAfter(':')

    private fun zipMessage(error: BackupError): String = when (error) {
        is BackupError.UnsafePath -> "The archive contains an entry with an unsafe path."
        is BackupError.EntryTooLarge -> "An entry in the archive exceeds the allowed size limit."
        is BackupError.ArchiveTooLarge -> BackupZipArchive.ARCHIVE_TOO_LARGE
        is BackupError.DuplicateEntry -> BackupZipArchive.MALFORMED
        else -> error.message ?: BackupZipArchive.MALFORMED
    }

    /** A `<!ENTITY` anywhere in the file, in UTF-8 or UTF-16 of either order. */
    private fun declaresEntities(data: ByteArray): Boolean {
        val marker = "<!ENTITY"
        if (String(data, Charsets.ISO_8859_1).contains(marker)) return true
        val hasNul = data.take(4096).any { it == 0.toByte() }
        if (!hasNul) return false
        return String(data, Charsets.UTF_16LE).contains(marker) || String(data, Charsets.UTF_16BE).contains(marker)
    }

    private object RefuseEntities : DeclHandler {
        override fun elementDecl(name: String?, model: String?) = Unit
        override fun attributeDecl(eName: String?, aName: String?, type: String?, mode: String?, value: String?) = Unit
        override fun internalEntityDecl(name: String?, value: String?) = throw SAXException(ENTITIES_REFUSED)
        override fun externalEntityDecl(name: String?, publicId: String?, systemId: String?) =
            throw SAXException(ENTITIES_REFUSED)
    }
}

/** A validated `.docx` archive. Entries are read against their declared size and CRC. */
class DocxArchive internal constructor(private val archive: BackupZipArchive) {
    val names: List<String> get() = archive.entries.map { it.name }

    /**
     * iOS `entryData(named:in:)`: the exact name, else the first entry whose name matches ignoring case. An entry that
     * fails to read is treated as missing, as iOS's `MiniZip.data(named:)` returns nil.
     */
    fun entryData(target: String): ByteArray? {
        val entry = archive.entry(target)
            ?: archive.entries.firstOrNull { it.name.lowercase() == target.lowercase() }
            ?: return null
        if (entry.isDirectory) return null
        return try {
            archive.readBytes(entry, DocxReader.DOCX_LIMITS.maxEntryBytes)
        } catch (_: Exception) {
            null
        }
    }
}
