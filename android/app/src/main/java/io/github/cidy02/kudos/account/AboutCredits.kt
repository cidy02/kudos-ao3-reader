package io.github.cidy02.kudos.account

/**
 * Copy shown on About (iOS `AboutBoardCopy`, `AboutView.components`,
 * `SystemLegalNoticesOverview`). Kept apart from the screen so tests can hold it to the bundled
 * notices (`res/raw/third_party_notices.txt`) and to iOS's wording.
 */
internal object AboutBoardCopy {
    /**
     * The What's New card's bullets (iOS `AboutBoardCopy.whatsNewItems`). iOS adds its iPhone
     * lines only on iOS; Android has on-device Read Aloud voices but no Duo layout, so it keeps
     * the Read Aloud line, said of a phone, and the line every platform shows.
     */
    val whatsNewItems: List<String> = listOf(
        "Read Aloud with natural voices that run on your phone.",
        "Reading Queues remember where you left off in every work."
    )

    /** The footnote under About's rows (iOS `AboutView`). */
    const val DISCLAIMER: String = "Kudos is a fan-made, open-source app. It is not affiliated with the Organization " +
        "for Transformative Works or Archive of Our Own."

    const val REPOSITORY: String = "https://github.com/cidy02/kudos-ao3-reader"
    const val ISSUES: String = "$REPOSITORY/issues"

    /** Why missing notices text shows, as iOS `LegalNoticesView.load` (a packaging bug). */
    const val MISSING_DOCUMENT: String = "This notice file is missing from the app bundle. Please report this as a bug."

    /**
     * Legal Notices › the Rich Text editor's own notices (WRITE-3): `editor-core/NOTICE` and the bundle's
     * `THIRD-PARTY-NOTICES.txt`, which iOS ships but does not show (audit 07-writing, possible iOS gap 3).
     */
    const val EDITOR_NOTICES_TITLE: String = "Rich Text Editor Notices"

    /**
     * Open-Source Components: everything Android ships or downloads, one row per entry in the
     * bundled notices (same names, in the same order), then ao3_api, which iOS also credits as a
     * reference rather than a shipped part.
     */
    val components: List<OpenSourceCredit> = listOf(
        OpenSourceCredit(
            "Readium Kotlin Toolkit", "BSD-3-Clause",
            "Displays downloaded works in the reader.",
            "https://github.com/readium/kotlin-toolkit"
        ),
        OpenSourceCredit(
            "AccessibleDfA and iA Writer Duospace fonts", "SIL Open Font License 1.1",
            "Reading fonts that come with Readium.",
            "https://github.com/readium/readium-css"
        ),
        OpenSourceCredit(
            "OpenDyslexic font", "Bitstream Vera License and CC BY 3.0",
            "A reading font that comes with Readium.",
            "https://opendyslexic.org"
        ),
        OpenSourceCredit(
            "Jsoup", "MIT",
            "Reads AO3 pages so Kudos can show works.",
            "https://github.com/jhy/jsoup"
        ),
        OpenSourceCredit(
            "OkHttp", "Apache-2.0",
            "Fetches pages, covers and downloads.",
            "https://github.com/square/okhttp"
        ),
        OpenSourceCredit(
            "Okio", "Apache-2.0",
            "Reads and writes data for OkHttp, Coil and DataStore.",
            "https://github.com/square/okio"
        ),
        OpenSourceCredit(
            "Coil", "Apache-2.0",
            "Loads and caches cover images.",
            "https://github.com/coil-kt/coil"
        ),
        OpenSourceCredit(
            "Kotlin Standard Library and kotlinx.coroutines", "Apache-2.0",
            "The language runtime and background work.",
            "https://github.com/JetBrains/kotlin"
        ),
        OpenSourceCredit(
            "kotlinx.serialization", "Apache-2.0",
            "Reads and writes backups and settings as JSON.",
            "https://github.com/Kotlin/kotlinx.serialization"
        ),
        OpenSourceCredit(
            "AndroidX Jetpack Compose and Material", "Apache-2.0",
            "Draws every screen, with Material icons.",
            "https://developer.android.com/jetpack/androidx"
        ),
        OpenSourceCredit(
            "AndroidX Room", "Apache-2.0",
            "Stores your library on the device.",
            "https://developer.android.com/jetpack/androidx/releases/room"
        ),
        OpenSourceCredit(
            "AndroidX DataStore", "Apache-2.0",
            "Stores your settings.",
            "https://developer.android.com/jetpack/androidx/releases/datastore"
        ),
        OpenSourceCredit(
            "Protocol Buffers", "BSD-3-Clause",
            "The storage format DataStore uses for settings.",
            "https://github.com/protocolbuffers/protobuf"
        ),
        OpenSourceCredit(
            "AndroidX WorkManager", "Apache-2.0",
            "Runs downloads and checks in the background.",
            "https://developer.android.com/jetpack/androidx/releases/work"
        ),
        OpenSourceCredit(
            "Other AndroidX libraries", "Apache-2.0",
            "Biometric, Security, DocumentFile, Fragment, Lifecycle, Navigation, WebKit and the libraries they use.",
            "https://developer.android.com/jetpack/androidx"
        ),
        OpenSourceCredit(
            "Tink", "Apache-2.0",
            "Signs deletion records so your other devices can trust them.",
            "https://github.com/tink-crypto/tink-java"
        ),
        OpenSourceCredit(
            "ZXing", "Apache-2.0",
            "Draws the pairing QR code.",
            "https://github.com/zxing/zxing"
        ),
        OpenSourceCredit(
            "Apache Commons Compress, IO, Codec and Lang", "Apache-2.0",
            "Unpacks the downloaded voice pack.",
            "https://commons.apache.org"
        ),
        OpenSourceCredit(
            "Other supporting libraries", "Apache-2.0",
            "Gson, Guava, Timber and other small libraries the parts above use. Third-Party Notices lists each.",
            null
        ),
        OpenSourceCredit(
            "sherpa-onnx", "Apache-2.0",
            "Runs Read Aloud's natural voices on your phone.",
            "https://github.com/k2-fsa/sherpa-onnx"
        ),
        OpenSourceCredit(
            "ONNX Runtime", "MIT",
            "Runs the voice model, inside sherpa-onnx or, in the Kokoro v1.0 build, on its own.",
            "https://github.com/microsoft/onnxruntime"
        ),
        OpenSourceCredit(
            "eSpeak NG", "GPL-3.0-or-later",
            "Turns text into speech sounds for the natural voices. Its data comes with the voice download.",
            "https://github.com/espeak-ng/espeak-ng"
        ),
        OpenSourceCredit(
            "Kokoro TTS voices", "Apache-2.0",
            "The natural voices, downloaded when you ask for them.",
            "https://huggingface.co/hexgrad/Kokoro-82M"
        ),
        OpenSourceCredit(
            "kokoro-onnx", "MIT",
            "The Kokoro v1.0 voice model export, downloaded when you ask for the v1.0 voices.",
            "https://github.com/thewh1teagle/kokoro-onnx"
        ),
        OpenSourceCredit(
            "Misaki", "Apache-2.0",
            "The pronunciation dictionaries for the Kokoro v1.0 voices, downloaded with them.",
            "https://github.com/hexgrad/misaki"
        ),
        OpenSourceCredit(
            "FluidAudio", "Apache-2.0",
            "The Kokoro v1.0 voices' English pronunciation rules are ported from it.",
            "https://github.com/FluidInference/FluidAudio"
        ),
        OpenSourceCredit(
            "PdfBox-Android", "Apache-2.0",
            "Reads the text of imported PDFs.",
            "https://github.com/TomRoush/PdfBox-Android"
        ),
        OpenSourceCredit(
            "Desugared Java library", "GPL-2.0 with Classpath Exception",
            "Lets newer Java features run on older Android versions.",
            "https://github.com/google/desugar_jdk_libs"
        ),
        OpenSourceCredit(
            "Rich Text editor: ProseMirror, parse5 and entities", "MIT and BSD-2-Clause",
            "The Rich Text editor page, built with Kudos's own editor-core. Rich Text Editor Notices lists each part.",
            "https://prosemirror.net"
        ),
        OpenSourceCredit(
            "ao3_api", "Reference",
            "Helped guide how Kudos reads AO3 pages.",
            "https://github.com/ArmindoFlores/ao3_api"
        )
    )

    /** Legal Notices › Open-source parts (iOS `SystemLegalNoticesOverview`): name and licence. */
    val legalNoticeParts: List<Pair<String, String>> = listOf(
        "Readium Kotlin Toolkit" to "BSD-3-Clause",
        "Jsoup" to "MIT",
        "sherpa-onnx" to "Apache-2.0",
        "Kokoro TTS voices" to "Apache-2.0",
        "eSpeak NG" to "GPL-3.0-or-later",
        "PdfBox-Android" to "Apache-2.0"
    )
}

internal data class OpenSourceCredit(
    val name: String,
    val license: String,
    val detail: String,
    /** Null for a group of libraries with no one home page. */
    val url: String?
)

/**
 * Splits a document at its blank lines. Each paragraph ends with a newline, which draws the one
 * blank line that separated it from the next; a run of blank lines reads as one.
 */
internal fun aboutDocumentParagraphs(text: String): List<String> {
    val paragraphs = mutableListOf<String>()
    val current = StringBuilder()
    fun close() {
        if (current.isNotEmpty()) {
            paragraphs += current.toString() + "\n"
            current.setLength(0)
        }
    }
    text.replace("\r\n", "\n").split('\n').forEach { line ->
        if (line.isBlank()) {
            close()
        } else {
            if (current.isNotEmpty()) current.append('\n')
            current.append(line)
        }
    }
    close()
    return paragraphs
}
