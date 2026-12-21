package io.github.cidy02.kudos.reader

/** Pure port of iOS ReaderSearchGrouping: current section first, then ascending spine order. */
object ReaderSearchGrouping {
    data class Group<Result>(
        val spineIndex: Int,
        val title: String,
        val results: List<Result>
    )

    fun <Result> grouped(
        results: List<Result>,
        hrefKey: (Result) -> String,
        sections: List<ReaderSection>,
        currentSpineIndex: Int?
    ): List<Group<Result>> {
        if (results.isEmpty()) return emptyList()
        val sectionByKey = sections.associateBy { ReaderSectionBuilder.hrefKey(it.href) }
        val buckets = results.groupBy { sectionByKey[hrefKey(it)]?.spineIndex ?: -1 }
        return buckets.keys.sortedWith(
            compareBy<Int> { if (it == currentSpineIndex) 0 else 1 }.thenBy { it }
        ).map { index ->
            val section = sectionByKey[hrefKey(buckets.getValue(index).first())]
            val title = if (index == currentSpineIndex) {
                "This Chapter" + (section?.let(::placeSuffix) ?: "")
            } else {
                section?.title ?: "This Work"
            }
            Group(index, title, buckets.getValue(index))
        }
    }

    /**
     * iOS `ReaderSearchView.isCurrentChapterGroupPending`: still paging toward the current
     * chapter, and its group hasn't landed first yet.
     */
    fun <Result> isCurrentChapterPending(
        groups: List<Group<Result>>,
        isSearchingCurrentChapter: Boolean,
        currentSpineIndex: Int?
    ): Boolean = isSearchingCurrentChapter && groups.firstOrNull()?.spineIndex != currentSpineIndex

    /** iOS `ReaderSearchView.visibleGroups`: This Chapter keeps only the current chapter's group. */
    fun <Result> visibleGroups(
        groups: List<Group<Result>>,
        scope: ReaderSearchCopy.Scope,
        currentSpineIndex: Int?
    ): List<Group<Result>> =
        if (scope != ReaderSearchCopy.Scope.ThisChapter || currentSpineIndex == null) groups
        else groups.filter { it.spineIndex == currentSpineIndex }

    /** iOS `resultList`: "No Matches in This Chapter" once nothing more is on the way. */
    fun <Result> showsEmptyThisChapter(
        scope: ReaderSearchCopy.Scope,
        isCurrentChapterPending: Boolean,
        visibleGroups: List<Group<Result>>
    ): Boolean = scope == ReaderSearchCopy.Scope.ThisChapter && !isCurrentChapterPending && visibleGroups.isEmpty()

    private fun placeSuffix(section: ReaderSection): String = when (section.kind) {
        ReaderSectionKind.CHAPTER -> section.storyChapterIndex?.let { " (Ch. $it)" } ?: ""
        ReaderSectionKind.PREFACE -> " (Preface)"
        ReaderSectionKind.SUMMARY -> " (Summary)"
        ReaderSectionKind.AFTERWORD -> " (Afterword)"
        ReaderSectionKind.OTHER -> ""
    }
}
