package io.github.cidy02.kudos.reader

/**
 * Which end card takes the bottom chrome's position-card slot (READ-9). iOS draws the
 * end-of-work card in `bottomChromeLayer` and the chapter-end card in the chapter HTML; Android
 * draws both in the bottom chrome so no saved position ever moves.
 */
sealed interface ReaderEndChrome {
    /** The reader shows the work's last page (iOS `ReadiumReaderView.isAtPublicationEnd`). */
    data object WorkEnd : ReaderEndChrome

    /** A story chapter's last page, with a further chapter to go (iOS `chapterEnd`). */
    data class ChapterEnd(val facts: ReaderChapterEndFacts.ChapterEnd) : ReaderEndChrome
}

/**
 * The end card for this viewport, or null. The end of the work wins over the end of its last
 * chapter, as on iOS, where the chapter card has no next chapter there.
 */
fun readerEndChrome(
    viewport: ReaderViewport?,
    spineCount: Int,
    sections: List<ReaderSection>
): ReaderEndChrome? {
    if (EndOfWorkActions.isAtEndOfPublication(viewport, spineCount)) return ReaderEndChrome.WorkEnd
    val facts = ReaderChapterEndFacts.chapterEnd(EndOfWorkActions.endingSpineIndex(viewport), sections)
        ?: return null
    return ReaderEndChrome.ChapterEnd(facts)
}
