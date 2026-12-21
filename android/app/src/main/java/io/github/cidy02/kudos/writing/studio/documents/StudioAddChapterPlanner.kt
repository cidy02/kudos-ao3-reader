package io.github.cidy02.kudos.writing.studio.documents

import io.github.cidy02.kudos.writing.store.WritingDocumentStore
import io.github.cidy02.kudos.writing.store.WritingWork
import io.github.cidy02.kudos.writing.store.uuidString
import java.util.UUID

/** iOS `StudioAddChapterTarget`: where Add Chapter lands. */
sealed interface StudioAddChapterTarget {
    data class LocalChapter(val workID: UUID) : StudioAddChapterTarget
    data class AO3NewChapter(val workID: Long) : StudioAddChapterTarget
    data class CreateLocal(val ao3WorkID: Long?, val title: String) : StudioAddChapterTarget
}

/** iOS `StudioAddChapterOutcome`. */
sealed interface StudioAddChapterOutcome {
    data class OpenedLocal(val workID: UUID, val chapterID: UUID, val workTitle: String) : StudioAddChapterOutcome
    data class OpenAO3(val workID: Long, val workTitle: String, val chapterCount: Int?) : StudioAddChapterOutcome
}

/**
 * iOS `StudioAddChapterPlanner`: Add Chapter looks for a manuscript already linked to the work before it makes
 * another folder for the same AO3 id.
 */
object StudioAddChapterPlanner {
    fun target(work: StudioWorkItem, isSignedIn: Boolean, existingLocalWorkID: UUID?): StudioAddChapterTarget {
        work.localWork?.id?.let { return StudioAddChapterTarget.LocalChapter(it) }
        existingLocalWorkID?.let { return StudioAddChapterTarget.LocalChapter(it) }
        val ao3WorkID = work.ao3WorkID
        if (ao3WorkID != null && work.isPostedOnAO3 && isSignedIn) return StudioAddChapterTarget.AO3NewChapter(ao3WorkID)
        return StudioAddChapterTarget.CreateLocal(ao3WorkID, work.title)
    }

    /** The newest local folder already linked to this AO3 work, if there is one. */
    fun existingLocalWorkID(ao3WorkID: Long?, works: List<WritingWork>): UUID? {
        if (ao3WorkID == null) return null
        return works.filter { it.ao3WorkID?.toLong() == ao3WorkID }
            .maxWithOrNull(compareBy<WritingWork> { it.updatedAt }.thenByDescending { it.id.uuidString })
            ?.id
    }

    suspend fun perform(
        work: StudioWorkItem,
        isSignedIn: Boolean,
        store: WritingDocumentStore,
        ao3ChapterCount: Int?,
    ): StudioAddChapterOutcome {
        val existing = if (work.localWork == null && work.ao3WorkID != null) {
            existingLocalWorkID(work.ao3WorkID, store.listWorks())
        } else {
            null
        }
        return when (val target = target(work, isSignedIn, existing)) {
            is StudioAddChapterTarget.LocalChapter -> {
                val chapter = store.addChapter(target.workID, "")
                StudioAddChapterOutcome.OpenedLocal(target.workID, chapter.id, work.localWork?.title ?: work.title)
            }
            is StudioAddChapterTarget.AO3NewChapter -> StudioAddChapterOutcome.OpenAO3(
                target.workID, work.title, ao3ChapterCount ?: work.chapterCountForDisplay,
            )
            is StudioAddChapterTarget.CreateLocal -> {
                // A manuscript links to an AO3 id that fits in iOS's `Int`; AO3's ids do.
                val created = store.createWork(target.title, target.ao3WorkID?.toInt())
                val chapter = store.addChapter(created.id, "")
                StudioAddChapterOutcome.OpenedLocal(created.id, chapter.id, created.title)
            }
        }
    }
}
