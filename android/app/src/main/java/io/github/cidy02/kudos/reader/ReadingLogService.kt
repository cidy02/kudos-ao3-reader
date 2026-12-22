package io.github.cidy02.kudos.reader

import android.content.SharedPreferences
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.core.model.publicationProgress
import io.github.cidy02.kudos.core.model.readingProgress
import io.github.cidy02.kudos.data.local.dao.ReadingLogDao
import io.github.cidy02.kudos.data.local.entity.ReadingSessionEntity
import io.github.cidy02.kudos.data.local.entity.ReadingSessionMode
import io.github.cidy02.kudos.reader.settings.ReaderSpeechPreferences
import io.github.cidy02.kudos.works.WorkReadingPosition
import java.time.Duration
import java.time.Instant
import java.time.ZoneId
import java.util.UUID
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull

/** Records one reader visit using the same lifecycle and fields as iOS ReadingLogService. */
class ReadingLogService(
    private val dao: ReadingLogDao,
    private val clock: () -> Instant = { Instant.now() },
    private val uuidFactory: () -> String = { UUID.randomUUID().toString() },
    private val zoneIdProvider: () -> ZoneId = { ZoneId.systemDefault() },
    private val deviceIdProvider: (() -> String)? = null
) {
    private data class OpenSession(
        val recordId: String,
        val workId: String,
        val ao3WorkId: Int?,
        val sourceUrl: String,
        val workTitle: String,
        val startedAt: Instant,
        val lastResumedAt: Instant,
        val accumulatedSeconds: Double,
        val isPaused: Boolean,
        val tzOffsetSeconds: Int,
        val startProgress: Double?,
        val startSpineIndex: Int,
        val mode: ReadingSessionMode,
        val playbackRate: Double?,
        val activeSeconds: Double,
        val lastActivityAt: Instant,
        val deviceID: String,
        val wasFinishedAtStart: Boolean,
        val didFinish: Boolean = false,
        /** Posted chapters of the work, for the peek rule; refreshed at each checkpoint. */
        val postedChapterCount: Int = 0,
        /** D7: chapter timing gathered in memory; one tracker per visit, shared by its copies. */
        val chapters: ChapterTracker = ChapterTracker()
    )

    /**
     * Where the reader is, as the reader reports it: the spine item and, when the book's sections
     * say so, which AO3 story chapter it is (front and back matter have none). iOS
     * `ReadingLogService.ChapterPosition`.
     */
    data class ChapterPosition(val spineIndex: Int, val storyChapter: Int? = null)

    /**
     * iOS `OpenSession`'s D7 fields and `note(seconds:chapter:work:)`: active seconds credited to
     * each spine item, gathered from locator changes and written with the sitting. Only touched
     * under [mutex].
     */
    private class ChapterTracker {
        val chapterSeconds = HashMap<Int, Double>()
        /** The spine item the reader is in; null until the reader first reports one. */
        var currentSpine: Int? = null
        /** Active seconds before that first report, credited to it when it arrives. */
        var pendingSeconds = 0.0
        /** AO3 story chapter (1-based) of each spine item seen, for word counts and peeks. */
        val storyChapterBySpine = HashMap<Int, Int>()
        /** Spine items entered from the one before and left for the one after: read whole. */
        val enteredFromPrevious = HashSet<Int>()
        val leftForNext = HashSet<Int>()
        var peekedAtEnding = false
        var sawChapterSignal = false

        /**
         * Credits [seconds] to the chapter the reader has been in, then moves to [chapter]. The
         * first report only establishes where the reader is (the stored start spine can be
         * stale), so no move is counted before it and the seconds before it wait for it.
         */
        fun note(
            seconds: Double,
            chapter: ChapterPosition?,
            wasFinishedAtStart: Boolean,
            totalStoryChapters: Int,
            startProgress: Double?
        ) {
            val spine = currentSpine
            if (spine == null) {
                pendingSeconds += seconds
                if (chapter == null) return
                currentSpine = chapter.spineIndex
                chapter.storyChapter?.let { storyChapterBySpine[chapter.spineIndex] = it }
                if (pendingSeconds > 0) {
                    chapterSeconds[chapter.spineIndex] = (chapterSeconds[chapter.spineIndex] ?: 0.0) + pendingSeconds
                }
                pendingSeconds = 0.0
                sawChapterSignal = true
                return
            }
            if (seconds > 0) chapterSeconds[spine] = (chapterSeconds[spine] ?: 0.0) + seconds
            if (chapter == null) return
            chapter.storyChapter?.let { storyChapterBySpine[chapter.spineIndex] = it }
            if (chapter.spineIndex == spine) return
            if (chapter.spineIndex == spine + 1) {
                leftForNext += spine
                enteredFromPrevious += chapter.spineIndex
            }
            val to = chapter.storyChapter
            if (!wasFinishedAtStart && to != null &&
                ReadingChapterTiming.isPeek(
                    toStoryChapter = to,
                    fromStoryChapter = storyChapterBySpine[spine],
                    totalStoryChapters = totalStoryChapters,
                    startProgress = startProgress
                )
            ) {
                peekedAtEnding = true
            }
            currentSpine = chapter.spineIndex
        }
    }

    private val mutex = Mutex()
    private val openSessions = mutableMapOf<String, OpenSession>()
    private val fallbackDeviceId by lazy { uuidFactory() }

    private fun resolvedDeviceId(): String =
        deviceIdProvider?.invoke()?.takeIf { it.isNotEmpty() } ?: fallbackDeviceId

    suspend fun startSession(work: SavedWork): Unit = mutex.withLock {
        if (openSessions.containsKey(work.id)) return@withLock
        val now = clock()
        // A stored overall fraction is trustworthy; chapter-count fallbacks are not.
        val startProgress = work.publicationProgress?.takeIf { it.isFinite() }?.coerceIn(0.0, 1.0)
            ?: if (work.readiumLocator.isNullOrEmpty() &&
                work.lastSpineIndex == 0 &&
                work.lastScrollFraction == 0.0
            ) {
                0.0
            } else {
                null
            }
        openSessions[work.id] = OpenSession(
            recordId = uuidFactory(),
            workId = work.id,
            ao3WorkId = work.ao3WorkID,
            sourceUrl = work.sourceUrl,
            workTitle = work.title,
            startedAt = now,
            lastResumedAt = now,
            accumulatedSeconds = 0.0,
            isPaused = false,
            tzOffsetSeconds = zoneIdProvider().rules.getOffset(now).totalSeconds,
            startProgress = startProgress,
            startSpineIndex = work.lastSpineIndex,
            mode = ReadingSessionMode.READ,
            playbackRate = null,
            activeSeconds = 0.0,
            lastActivityAt = now,
            deviceID = resolvedDeviceId(),
            wasFinishedAtStart = work.isFinished,
            postedChapterCount = work.postedChapterCount
        )
    }

    suspend fun noteActivity(work: SavedWork, chapter: ChapterPosition? = null): Unit =
        noteActivity(work.id, chapter)

    /**
     * Marks activity (a page turn, a scroll, a spoken sentence). The gap since the last mark (at
     * most 5 minutes) counts as active time, credited to the chapter the reader was in *before*
     * this call; [chapter] is where they are now (iOS `noteActivity(for:chapter:now:)`, D7).
     */
    suspend fun noteActivity(workId: String, chapter: ChapterPosition? = null): Unit = mutex.withLock {
        noteActivityLocked(workId, clock(), chapter)
    }

    /**
     * Tells the open sitting which chapter the reader is in without marking activity, for the
     * reader's first settled position (Android counts activity only when the locator moves, so
     * iOS's first `noteActivity` has no Android twin). Ignored once the sitting knows a chapter:
     * a move is only ever counted with the activity that made it.
     */
    suspend fun locateChapter(workId: String, chapter: ChapterPosition): Unit = mutex.withLock {
        val current = openSessions[workId] ?: return@withLock
        if (current.isPaused || current.chapters.currentSpine != null) return@withLock
        current.chapters.note(
            seconds = 0.0,
            chapter = chapter,
            wasFinishedAtStart = current.wasFinishedAtStart,
            totalStoryChapters = current.postedChapterCount,
            startProgress = current.startProgress
        )
    }

    private fun noteActivityLocked(workId: String, now: Instant, chapter: ChapterPosition? = null) {
        val current = openSessions[workId] ?: return
        if (current.isPaused || now.isBefore(current.lastActivityAt)) return
        val gap = activeGap(current.lastActivityAt, now)
        current.chapters.note(
            seconds = gap,
            chapter = chapter,
            wasFinishedAtStart = current.wasFinishedAtStart,
            totalStoryChapters = current.postedChapterCount,
            startProgress = current.startProgress
        )
        openSessions[workId] = current.copy(
            activeSeconds = current.activeSeconds + gap,
            lastActivityAt = now
        )
    }

    suspend fun setMode(
        mode: ReadingSessionMode,
        workId: String,
        playbackRate: Double? = null
    ): Unit = mutex.withLock {
        val current = openSessions[workId] ?: return@withLock
        // One mode per sitting: any Read Aloud playback makes this a listening visit.
        if (current.mode == ReadingSessionMode.LISTEN && mode == ReadingSessionMode.READ) {
            return@withLock
        }
        val minRate = ReaderSpeechPreferences.RATE_RANGE.start.toDouble()
        val maxRate = ReaderSpeechPreferences.RATE_RANGE.endInclusive.toDouble()
        val clampedRate = if (mode == ReadingSessionMode.LISTEN) {
            playbackRate?.let {
                if (it.isFinite()) it.coerceIn(minRate, maxRate)
                else ReaderSpeechPreferences.DEFAULT_RATE.toDouble()
            }
        } else {
            null
        }
        openSessions[workId] = current.copy(
            mode = mode,
            playbackRate = clampedRate
        )
    }

    /** Banks foreground time and checkpoints the row before Android may reclaim the process. */
    suspend fun pauseSession(work: SavedWork): Unit = mutex.withLock {
        val now = clock()
        noteActivityLocked(work.id, now)
        val current = openSessions[work.id] ?: return@withLock
        if (current.isPaused) return@withLock
        val session = current.copy(
            lastResumedAt = now,
            accumulatedSeconds = current.accumulatedSeconds + elapsed(current.lastResumedAt, now),
            isPaused = true,
            didFinish = current.didFinish || didFinish(current, work),
            postedChapterCount = work.postedChapterCount
        )
        openSessions[work.id] = session
        persist(session, work, now)
    }

    suspend fun resumeSession(workId: String): Unit = mutex.withLock {
        val current = openSessions[workId] ?: return@withLock
        if (!current.isPaused) return@withLock
        val now = clock()
        openSessions[workId] = current.copy(
            lastResumedAt = now,
            lastActivityAt = if (current.lastActivityAt.isAfter(now)) current.lastActivityAt else now,
            isPaused = false
        )
    }

    suspend fun endSession(work: SavedWork): Unit = mutex.withLock {
        val now = clock()
        noteActivityLocked(work.id, now)
        val current = openSessions.remove(work.id) ?: return@withLock
        val session = current.copy(
            accumulatedSeconds = current.accumulatedSeconds + if (current.isPaused) {
                0.0
            } else {
                elapsed(current.lastResumedAt, now)
            },
            didFinish = current.didFinish || didFinish(current, work),
            postedChapterCount = work.postedChapterCount
        )
        persist(session, work, now)
    }

    /**
     * iOS `ReaderEndOfWorkFacts.readingLog(of:in:)`, read once when the reader reaches the end:
     * every logged sitting of [workId] plus the open one (`currentTotalDuration`), and the
     * 4:00-to-4:00 reading days they span (`readingDayCount`). The open sitting's day counts only
     * once it has run long enough to be logged, so a quick reopen at the end adds no evening.
     */
    suspend fun endOfWorkLog(workId: String): ReaderEndOfWorkFacts.ReadingLog {
        val rows = dao.getAllSessions().filter { it.workID == workId }
        val now = clock()
        val zone = zoneIdProvider()
        val open = mutex.withLock { openSessions[workId] }
        val openSeconds = open?.let { openSeconds(it, now) }
        val duration = rows.filter { it.id != open?.recordId }.sumOf { it.durationSeconds } + (openSeconds ?: 0.0)
        val days = rows.mapTo(mutableSetOf()) {
            ReaderEndOfWorkFacts.readingDay(it.startedAt, it.tzOffsetSeconds, zone)
        }
        if (open != null && openSeconds != null && openSeconds >= MINIMUM_PERSISTABLE_SECONDS) {
            days += ReaderEndOfWorkFacts.readingDay(open.startedAt, open.tzOffsetSeconds, zone)
        }
        return ReaderEndOfWorkFacts.ReadingLog(durationSeconds = duration, readingDays = days.size)
    }

    /** iOS `OpenSession.seconds(at:)`: banked time plus the running stretch, if not paused. */
    private fun openSeconds(session: OpenSession, now: Instant): Double =
        session.accumulatedSeconds + if (session.isPaused) 0.0 else elapsed(session.lastResumedAt, now)

    /**
     * Writes this visit's row, creating it on the first call and updating it on every later one
     * (iOS `persist`). The fields Android always wrote are rewritten as before; the metadata
     * snapshot is taken once (kept when the row already has one) and the D7 chapter timing is
     * applied on top of what the row holds, so a checkpoint never drops what an earlier one
     * recorded.
     */
    private suspend fun persist(session: OpenSession, work: SavedWork, now: Instant) {
        if (session.accumulatedSeconds < MINIMUM_PERSISTABLE_SECONDS) return
        val existing = dao.getSession(session.recordId)
        val base = existing ?: ReadingSessionEntity(
            id = session.recordId,
            workID = session.workId,
            startedAt = session.startedAt,
            endedAt = now,
            lastModifiedAt = now
        )
        var row = base.copy(
            id = session.recordId,
            workID = session.workId,
            ao3WorkID = work.ao3WorkID ?: session.ao3WorkId,
            sourceURL = work.sourceUrl.ifBlank { session.sourceUrl },
            workTitle = work.title.ifBlank { session.workTitle },
            startedAt = session.startedAt,
            endedAt = now,
            durationSeconds = session.accumulatedSeconds.coerceAtLeast(0.0),
            tzOffsetSeconds = session.tzOffsetSeconds,
            startProgress = session.startProgress,
            startSpineIndex = session.startSpineIndex,
            modeRaw = session.mode.rawValue,
            playbackRate = session.playbackRate,
            activeSeconds = session.activeSeconds,
            deviceID = session.deviceID,
            rulesVersion = CURRENT_RULES_VERSION,
            lastSpineIndex = work.lastSpineIndex,
            chapterTitle = locatorTitle(work.readiumLocator),
            endingProgress = (work.readingProgress ?: 0.0).coerceIn(0.0, 1.0),
            wordCount = work.wordCount,
            chapterCountAtVisit = work.postedChapterCount,
            // Never clears a finish already recorded on the row (iOS `existing.didFinish || didFinish`).
            didFinish = session.didFinish || existing?.didFinish == true,
            lastModifiedAt = now
        )
        if (existing == null || !ReadingSessionSnapshot.hasMetadataSnapshot(existing)) {
            row = with(ReadingSessionSnapshot) { row.withSnapshot(work) }
        }
        row = withChapterTiming(session, row, work)
        dao.upsertSession(row)
    }

    /**
     * iOS `applyChapterTiming` (D7): writes the sitting's chapter timing onto its row, every time
     * the row is saved. Only a sitting the reader reported chapters for writes anything, so other
     * rows keep null and export no keys.
     *
     * The skim judgement runs here, from the pace of the *other* read-mode sittings already
     * saved, and is stored: a later change of pace never re-judges a past sitting. It covers only
     * chapters the sitting read whole, and only a read sitting of a work counted in words.
     */
    private suspend fun withChapterTiming(
        session: OpenSession,
        row: ReadingSessionEntity,
        work: SavedWork
    ): ReadingSessionEntity {
        val timing = session.chapters
        if (!timing.sawChapterSignal) return row
        var result = row.copy(chapterSecondsJSON = ReadingChapterTiming.encodeSeconds(timing.chapterSeconds))
        val reached = timing.chapterSeconds.keys.mapNotNull { timing.storyChapterBySpine[it] }
        if (reached.isNotEmpty()) {
            val chapters = ReadingChapterTiming.decodeList(result.reachedStoryChaptersJSON).toSet() + reached
            result = result.copy(reachedStoryChaptersJSON = ReadingChapterTiming.encodeList(chapters))
        }
        result = result.copy(
            peekedAtEnding = (result.peekedAtEnding ?: false) || timing.peekedAtEnding,
            endedAtChapterEnd = ReadingChapterTiming.endedAtChapterEnd(finalChapterFraction(work))
        )
        if (session.mode != ReadingSessionMode.READ || !ReadingSessionSnapshot.countsWords(work)) return result

        // A chapter judged by an earlier save of this sitting (a pause, then a resume) keeps that
        // judgement: only chapters not yet judged are judged now, so a pace that moved in between
        // never rewrites it.
        val judgedBefore = ReadingChapterTiming.decodeWords(result.chapterWordsJSON)
        val counts = ReaderChapterEndFacts.chapterWordCounts(work.chapterWordCountsJSON)
        val wholeWords = HashMap(judgedBefore)
        for (spine in timing.enteredFromPrevious.intersect(timing.leftForNext)) {
            if (judgedBefore[spine] != null) continue
            val story = timing.storyChapterBySpine[spine] ?: continue
            val count = counts.getOrNull(story - 1) ?: continue
            if (count > 0) wholeWords[spine] = count
        }
        result = result.copy(chapterWordsJSON = ReadingChapterTiming.encodeWords(wholeWords))
        val fresh = wholeWords.filterKeys { judgedBefore[it] == null }
        val skimmed = ReadingChapterTiming.decodeList(result.skimmedChaptersJSON).toMutableSet()
        if (fresh.values.any { it >= ReadingChapterTiming.SKIM_MINIMUM_WORDS }) {
            skimmed += ReadingChapterTiming.skimmedChapters(
                seconds = timing.chapterSeconds,
                words = fresh,
                medianWordsPerSecond = chapterPace(excluding = result.id)
            )
        }
        result = result.copy(skimmedChaptersJSON = ReadingChapterTiming.encodeList(skimmed))
        val skimmedStory = ReadingChapterTiming.decodeList(result.skimmedStoryChaptersJSON).toMutableSet()
        for (spine in skimmed) timing.storyChapterBySpine[spine]?.let { skimmedStory += it }
        return result.copy(skimmedStoryChaptersJSON = ReadingChapterTiming.encodeList(skimmedStory))
    }

    /**
     * iOS `chapterPace(excluding:in:)`: the lifetime median across works. Rows without either
     * measurement contribute no samples, including visits from before chapter timing.
     */
    private suspend fun chapterPace(excluding ownId: String): Double? {
        val samples = dao.getChapterPaceSessions(ownId).flatMap {
            ReadingChapterTiming.paceSamples(
                seconds = ReadingChapterTiming.decodeSeconds(it.chapterSecondsJSON),
                words = ReadingChapterTiming.decodeWords(it.chapterWordsJSON),
                skimmed = ReadingChapterTiming.decodeList(it.skimmedChaptersJSON)
            )
        }
        return ReadingChapterTiming.medianWordsPerSecond(samples)
    }

    /**
     * iOS `finalChapterFraction(of:)`: how far through its chapter the work's saved position is,
     * from Readium's fraction of the current resource, or the legacy scroll fraction; null when
     * neither exists.
     */
    private fun finalChapterFraction(work: SavedWork): Double? {
        WorkReadingPosition.chapterProgress(work.readiumLocator)?.let { return it }
        if (!work.readiumLocator.isNullOrEmpty()) return null
        if (work.lastSpineIndex <= 0 && work.lastScrollFraction <= 0.0) return null
        return work.lastScrollFraction.coerceIn(0.0, 1.0)
    }

    private fun didFinish(session: OpenSession, work: SavedWork): Boolean =
        work.isFinished && !session.wasFinishedAtStart

    private fun elapsed(from: Instant, to: Instant): Double {
        val duration = Duration.between(from, to)
        if (duration.isNegative) return 0.0
        return duration.seconds.toDouble() + duration.nano / 1_000_000_000.0
    }

    private fun locatorTitle(locator: String?): String {
        if (locator.isNullOrBlank()) return ""
        val root = runCatching { json.parseToJsonElement(locator) }.getOrNull() as? JsonObject
            ?: return ""
        val inner = root["locator"] as? JsonObject ?: root
        val title = inner["title"] as? JsonPrimitive
        return title?.takeIf { it.isString }?.contentOrNull?.trim().orEmpty()
    }

    companion object {
        const val MINIMUM_PERSISTABLE_SECONDS = 15.0
        const val MAX_ACTIVE_GAP_SECONDS = 300.0
        const val CURRENT_RULES_VERSION = 1
        private const val DEVICE_ID_KEY = "readingLogDeviceID"
        private val json = Json { ignoreUnknownKeys = true }

        fun deviceId(
            preferences: SharedPreferences,
            uuidFactory: () -> String = { UUID.randomUUID().toString() }
        ): String {
            val existing = preferences.getString(DEVICE_ID_KEY, null)
            if (!existing.isNullOrEmpty()) return existing
            val value = uuidFactory()
            preferences.edit().putString(DEVICE_ID_KEY, value).apply()
            return value
        }

        fun activeGap(from: Instant, to: Instant): Double {
            val duration = Duration.between(from, to)
            if (duration.isNegative) return 0.0
            val seconds = duration.seconds.toDouble() + duration.nano / 1_000_000_000.0
            return seconds.coerceIn(0.0, MAX_ACTIVE_GAP_SECONDS)
        }
    }
}
