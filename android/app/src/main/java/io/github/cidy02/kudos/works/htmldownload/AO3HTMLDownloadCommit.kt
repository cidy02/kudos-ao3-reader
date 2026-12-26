package io.github.cidy02.kudos.works.htmldownload

import java.security.MessageDigest

/**
 * iOS `AO3HTMLDownloadCommit` (T-676, `Services/AO3HTMLDownloadCommit.swift`): the post-sanitiser commit decision for
 * AO3 HTML downloads (`docs/html-library/DESIGN.md`, "Content guard" and "Storage").
 *
 * Requires at least one readable chapter (non-whitespace prose in `div.userstuff`, or a preserved meaningful image
 * `alt` in `span.kudos-missing-image`). When zero chapters are readable, nothing may be written, any previous file is
 * kept, and the stored download timestamp does not move.
 *
 * Only the pure half is ported. iOS's `commit` also installs the file durably (staged rename, rollback copy, backup
 * attribute check) into the library's `Works/` folder; that install belongs with the store and schema work iOS has not
 * done yet (T-677: the file's path, its backup and protection attributes, owner decision 3), so Android's port of it
 * waits for that lane. [prepare] does everything `commit` does before the first file operation and returns the bytes
 * that install would write.
 */
internal object AO3HTMLDownloadCommit {
    enum class RejectionReason { NO_READABLE_CHAPTERS }

    data class AcceptedDocument(
        val chapters: List<AO3HTMLDownloadParser.Chapter>,
        val chapterIndex: List<AO3HTMLDownloadParser.ChapterIndexEntry>,
        val chapterIndexJSON: String
    )

    sealed interface Decision {
        data class Commit(val document: AcceptedDocument) : Decision
        data class Reject(val reason: RejectionReason) : Decision
    }

    data class CommittedFile(
        val updatedAt: Long,
        val chapterIndex: List<AO3HTMLDownloadParser.ChapterIndexEntry>,
        val chapterIndexJSON: String,
        /** SHA-256 of the sanitised bytes, lower-case hex, as iOS `Storage.fileDigest` of the installed file. */
        val digest: String
    )

    /** iOS `CommitOutcome`, before the install: [Ready] carries the bytes iOS would install. */
    sealed interface Prepared {
        class Ready(val file: CommittedFile, val sanitizedBytes: ByteArray) : Prepared
        data class Rejected(val reason: RejectionReason, val preservedUpdatedAt: Long) : Prepared
    }

    /** Evaluates sanitised HTML and accepts only when at least one posted chapter is readable. */
    fun decide(sanitizedHTML: String): Decision = decide(sanitizedHTML.encodeToByteArray())

    fun decide(sanitizedData: ByteArray): Decision {
        val chapters = AO3HTMLDownloadParser.chapters(sanitizedData)
        if (chapters.none { it.isReadable }) return Decision.Reject(RejectionReason.NO_READABLE_CHAPTERS)
        val index = chapters.map { it.indexEntry }
        return Decision.Commit(
            AcceptedDocument(
                chapters = chapters,
                chapterIndex = index,
                chapterIndexJSON = AO3HTMLDownloadParser.encodeChapterIndex(index)
            )
        )
    }

    /**
     * Sanitises [rawHTMLData] and runs [decide]. Rejected: [previousUpdatedAt] is returned unchanged and nothing is to
     * be written. Ready: the sanitised bytes, the index, and [updatedAt] to store once they are installed. Sanitiser
     * failures throw, as iOS's `commit` does.
     */
    fun prepare(rawHTMLData: ByteArray, updatedAt: Long, previousUpdatedAt: Long = 0): Prepared {
        val sanitizedData = AO3HTMLDownloadSanitizer.sanitize(rawHTMLData)
        return when (val decision = decide(sanitizedData)) {
            is Decision.Reject -> Prepared.Rejected(decision.reason, previousUpdatedAt)
            is Decision.Commit -> Prepared.Ready(
                CommittedFile(
                    updatedAt = updatedAt,
                    chapterIndex = decision.document.chapterIndex,
                    chapterIndexJSON = decision.document.chapterIndexJSON,
                    digest = MessageDigest.getInstance("SHA-256").digest(sanitizedData)
                        .joinToString("") { "%02x".format(it.toInt() and 0xFF) }
                ),
                sanitizedData
            )
        }
    }
}
