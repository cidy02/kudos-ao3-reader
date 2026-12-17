package io.github.cidy02.kudos.works

import io.github.cidy02.kudos.files.ImportedFileFormat
import java.time.Instant
import kotlinx.serialization.Required
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json

/** iOS WorkConversionRecord's sidecar; converter versions are independent for each app. */
@Serializable
data class WorkConversionRecord(
    @Required val converterVersion: Int = CURRENT_VERSION,
    val format: String,
    val originalFileName: String,
    // Swift JSONEncoder's default Date: seconds since 2001-01-01, including fractions.
    @Required val convertedAt: Double = appleDate(Instant.now()),
    val converterPlatform: String? = null
) {
    // Each app judges only its own version scale; legacy and foreign stamps ask before rebuilding.
    // A stamp is stale only when this record's format changed its output after the stamp.
    val isStale: Boolean get() = converterPlatform == "android" && converterVersion < outputVersion(format)

    val originalPathExtension: String
        get() = originalFileName.substringAfterLast('/').drop(1).substringAfterLast('.', "").ifEmpty { format }

    fun encode(): ByteArray = json.encodeToString(this).encodeToByteArray()

    companion object {
        /**
         * The stamp written on every new conversion. Bump it whenever a converter's output
         * changes, and record in [OUTPUT_CHANGED_AT] which formats changed, so only those
         * works offer a rebuild.
         * 2: PDF text from PdfBox instead of MuPDF, iOS's header/footer rules (READ-1).
         * 3: HTML, plain text and ZIP build iOS's multi-chapter EPUB with title, language,
         *    subjects and word count (READ-3). PDF output is unchanged.
         */
        const val CURRENT_VERSION = 3

        /** The stamp at which each format's output last changed; a format not listed changed at [CURRENT_VERSION]. */
        private val OUTPUT_CHANGED_AT = mapOf(
            "pdf" to 2,
            "html" to 3,
            "plainText" to 3,
            "zip" to 3
        )

        /** The oldest Android stamp whose [format] output is still current. */
        fun outputVersion(format: String): Int = OUTPUT_CHANGED_AT[format] ?: CURRENT_VERSION
        private val json = Json { ignoreUnknownKeys = true; encodeDefaults = true }
        private const val APPLE_EPOCH_SECONDS = 978307200L

        fun appleDate(instant: Instant): Double =
            (instant.epochSecond - APPLE_EPOCH_SECONDS).toDouble() + instant.nano / 1_000_000_000.0

        fun decode(bytes: ByteArray?): WorkConversionRecord? = bytes?.let {
            runCatching { json.decodeFromString<WorkConversionRecord>(it.decodeToString()) }.getOrNull()
        }

        /** Without a readable Android stamp, there is no local version to judge. */
        fun isStale(record: WorkConversionRecord?): Boolean = record?.isStale ?: false

        fun formatName(format: ImportedFileFormat): String = when (format) {
            ImportedFileFormat.TEXT -> "plainText"
            else -> format.name.lowercase(java.util.Locale.ROOT)
        }
    }
}
