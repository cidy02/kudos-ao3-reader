package io.github.cidy02.kudos.reader.readium

import android.content.Context
import io.github.cidy02.kudos.reader.ReaderError
import java.io.File
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.readium.r2.shared.ExperimentalReadiumApi
import org.readium.r2.shared.publication.Publication
import org.readium.r2.shared.publication.services.search.StringSearchService
import org.readium.r2.shared.publication.services.search.searchServiceFactory
import org.readium.r2.shared.util.asset.AssetRetriever
import org.readium.r2.shared.util.http.DefaultHttpClient
import org.readium.r2.streamer.PublicationOpener
import org.readium.r2.streamer.parser.DefaultPublicationParser
import io.github.cidy02.kudos.reader.ReaderChapterEndFacts
import io.github.cidy02.kudos.reader.ReaderSection
import java.nio.ByteBuffer
import java.nio.charset.CharacterCodingException
import java.nio.charset.CodingErrorAction
import org.readium.r2.shared.util.Try
import org.readium.r2.shared.util.resource.TransformingContainer
import org.readium.r2.shared.publication.Link
import org.readium.r2.shared.util.Url
import org.readium.r2.shared.util.resource.Resource
import org.readium.r2.shared.util.resource.map

/** Result of opening an EPUB with Readium, mapped onto app-owned errors. */
sealed interface ReadiumOpenResult {
    data class Success(val publication: Publication) : ReadiumOpenResult
    data class Failure(val error: ReaderError) : ReadiumOpenResult
}

/**
 * Thin wrapper around Readium's streamer that opens an app-private EPUB file off
 * the main thread and maps failures to [ReaderError]. This is the only place the
 * streamer API is touched.
 */
@OptIn(ExperimentalReadiumApi::class)
class ReadiumPublicationOpener(context: Context) {
    private val appContext = context.applicationContext
    private val httpClient by lazy { DefaultHttpClient() }
    private val assetRetriever by lazy { AssetRetriever(appContext.contentResolver, httpClient) }
    private val parser by lazy {
        DefaultPublicationParser(
            appContext,
            httpClient,
            assetRetriever,
            pdfFactory = null
        )
    }
    private val opener by lazy { opener(hideTrailingEndNotes = false) }
    private val hidingOpener by lazy { opener(hideTrailingEndNotes = true) }

    private fun opener(hideTrailingEndNotes: Boolean) = PublicationOpener(
        publicationParser = parser,
        // Register StringSearchService so Find-in-Work works on every open.
        // Receiver is Publication.Builder.
        onCreatePublication = {
            servicesBuilder.searchServiceFactory =
                StringSearchService.createDefaultFactory()
            if (hideTrailingEndNotes) hideTrailingEndNotes()
        }
    )

    /**
     * READ-18 (iOS `ReadiumPublicationLoader.openEPUB(at:hideTrailingEndNotes:)`): with the chapter
     * card on, each non-final story chapter is served with its trailing end note hidden, because
     * the card shows that same note. The note stays in the file, so Find and Read Aloud still read
     * it, and positions keep the archive entry's length ([TransformingResource] passes the
     * original resource's properties through). Off, every byte is the file's.
     */
    suspend fun open(file: File, hideTrailingEndNotes: Boolean): ReadiumOpenResult =
        open(file, if (hideTrailingEndNotes) hidingOpener else opener)

    suspend fun open(file: File): ReadiumOpenResult = open(file, opener)

    private suspend fun open(file: File, opener: PublicationOpener): ReadiumOpenResult = withContext(Dispatchers.IO) {
        if (!file.exists()) {
            return@withContext ReadiumOpenResult.Failure(ReaderError.FileMissing)
        }
        val asset = assetRetriever.retrieve(file).getOrNull()
            ?: return@withContext ReadiumOpenResult.Failure(
                ReaderError.OpenFailed("Could not read the EPUB container.")
            )
        val publication = opener.open(asset, allowUserInteraction = false).getOrNull()
            ?: return@withContext ReadiumOpenResult.Failure(
                ReaderError.OpenFailed("Could not open this EPUB.")
            )
        ReadiumOpenResult.Success(publication)
    }
}

/** Wraps the builder's container so the chapters that get a chapter card hide their end note. */
private fun org.readium.r2.shared.publication.Publication.Builder.hideTrailingEndNotes() {
    if (manifest.metadata.layout == org.readium.r2.shared.publication.Layout.FIXED) return
    val readingOrder = manifest.readingOrder
    val sections = ReadiumTocAdapter.sections(manifest.tableOfContents, readingOrder)
    val keys = ReaderEndNoteServing.hiddenNoteKeys(sections, readingOrder)
    if (keys.isEmpty()) return
    container = TransformingContainer(container, ReaderEndNoteServing.transformer(keys))
}

/** The pure half of the end-note hide (iOS `chapterEndResourceKeys`, `servedChapterXHTML`). */
internal object ReaderEndNoteServing {
    /**
     * Spine items that get a chapter card: a story chapter with another story chapter after it,
     * and an HTML item. The last chapter, the preface and the afterword keep their notes on the
     * page.
     */
    fun hiddenNoteSpineIndices(sections: List<ReaderSection>, isHtml: List<Boolean>): Set<Int> =
        sections.indices.filter { index ->
            isHtml.getOrElse(index) { false } &&
                ReaderChapterEndFacts.chapterEnd(index, sections) != null
        }.toSet()

    /**
     * iOS `chapterEndResourceKeys`: the resource keys of the spine items that hide their note.
     * Fix round 1: the whole normalized path, as iOS keys it, not the last path segment (two
     * chapters with one file name in different folders were both matched).
     */
    fun hiddenNoteKeys(sections: List<ReaderSection>, readingOrder: List<Link>): Set<String> =
        hiddenNoteSpineIndices(sections, readingOrder.map { it.mediaType?.isHtml != false })
            .mapNotNull { readingOrder.getOrNull(it)?.url()?.let { url -> resourceKey(url) } }
            .toSet()

    /**
     * iOS `normalizedResourceKey`: query and fragment dropped, the path normalized and decoded,
     * leading slashes trimmed, so the container's entry and the reading order's link agree however
     * either spells it.
     */
    fun resourceKey(url: Url): String =
        (url.removeQuery().removeFragment().normalize().path ?: url.toString()).trimStart('/')

    /** The container transform: only the keyed chapters are served with their note hidden. */
    fun transformer(keys: Set<String>): (Url, Resource) -> Resource = { url, resource ->
        if (resourceKey(url) !in keys) {
            resource
        } else {
            resource.map { bytes -> Try.success(servedBytes(bytes)) }
        }
    }

    /**
     * The chapter's bytes as served. Text that is not UTF-8, or too large to parse, is left as it
     * is: a re-encode must never change a byte the hide rule does not need.
     */
    fun servedBytes(bytes: ByteArray): ByteArray {
        if (bytes.size > ReaderChapterEndFacts.MAX_NOTE_SOURCE_BYTES) return bytes
        val text = try {
            Charsets.UTF_8.newDecoder()
                .onMalformedInput(CodingErrorAction.REPORT)
                .onUnmappableCharacter(CodingErrorAction.REPORT)
                .decode(ByteBuffer.wrap(bytes))
                .toString()
        } catch (_: CharacterCodingException) {
            return bytes
        }
        val served = ReaderChapterEndFacts.servedChapterXHTML(text, hideTrailingEndNote = true)
        return if (served == text) bytes else served.toByteArray(Charsets.UTF_8)
    }
}
