package io.github.cidy02.kudos.network.ao3

import io.github.cidy02.kudos.BuildConfig
import kotlin.coroutines.AbstractCoroutineContextElement
import kotlin.coroutines.CoroutineContext
import kotlinx.coroutines.cancel
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.withContext

/**
 * Single source of the AO3 User-Agent string.
 *
 * Must match Apple `AO3RequestDefaults.userAgent`: a Safari-shaped base plus an
 * identifiable `KudosReader/<version> (+repo)` token so AO3 operators can
 * distinguish polite Kudos traffic from generic scraping.
 *
 * Version comes from [BuildConfig.VERSION_NAME] (gradle `versionName`) so the
 * UA cannot drift from the shipped app version.
 *
 * Invariant: do not construct a second UA string elsewhere — see
 * `Scripts/check-invariants.sh`.
 */
object AO3UserAgent {
    val APP_VERSION: String = BuildConfig.VERSION_NAME

    val VALUE: String =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) " +
            "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15 " +
            "KudosReader/$APP_VERSION (+https://github.com/cidy02/kudos-ao3-reader)"

    /**
     * Apple `AO3RequestDefaults.userAgent(feature:)`: a stable purpose tag inside the
     * existing KudosReader comment, so AO3 can tell which automated feature made a
     * request. Null is exactly [VALUE].
     */
    fun value(feature: AO3AutomatedFeature?): String {
        if (feature == null) return VALUE
        return VALUE.dropLast(1) + "; ${feature.token}; ${feature.phrase})"
    }
}

/**
 * Apple `AO3AutomatedFeature`: requests the app makes on its own rather than on a
 * reader's tap. Tokens and phrases are copied from iOS and must stay identical, so
 * both apps name the same feature the same way to AO3. Android today makes only the
 * update-check reads; the other cases exist so a later port uses the same names.
 */
enum class AO3AutomatedFeature(val token: String, val phrase: String) {
    RankTop100("feature=rank-top-100", "reader-requested pages 2-5"),
    QueueSourceCounts("feature=queue-source-counts", "queue-open first-page counts"),
    FollowedTagFeeds("feature=followed-tag-feeds", "followed-tag foreground feed checks"),
    SavedSeriesChecks("feature=saved-series-checks", "weekly saved-series first-page checks"),
    UpdateChecks("feature=update-checks", "home foreground work update checks"),
    UpdateSearch("feature=update-search", "batched work update search"),
    HitCounts("feature=hit-counts", "work-open hit counts"),
    FavoriteAuthorsSearch("feature=favorite-authors-search", "batched favorite-author newest-work search");

    /** iOS paces these through `AO3Client.paceUpdateCheck()` (at least 3 s between starts). */
    val usesUpdateCheckSpacing: Boolean
        get() = this == UpdateChecks || this == UpdateSearch
}

/**
 * Marks the AO3 reads made inside [withAO3Feature] as one automated feature's. The
 * client reads it from the caller's coroutine (before coalescing, which runs the
 * fetch elsewhere) and sends [AO3UserAgent.value] for it. This is Android's form of
 * iOS's `getHTML(_:feature:)` parameter: it reaches the signed-in client too without
 * widening every client interface.
 */
class AO3FeatureTag(val feature: AO3AutomatedFeature) : AbstractCoroutineContextElement(Key) {
    companion object Key : CoroutineContext.Key<AO3FeatureTag>
}

/**
 * Runs [block] tagged as [feature]. Behaves like calling [block] directly: a block that
 * finished is answered even if its caller was cancelled meanwhile (`withContext` alone
 * would drop that answer on the way out), so a read that reached AO3 is never lost, and
 * a block that cancels its current job cancels the caller's.
 */
suspend fun <T> withAO3Feature(feature: AO3AutomatedFeature, block: suspend () -> T): T {
    var finished = false
    var value: T? = null
    try {
        withContext(AO3FeatureTag(feature)) {
            value = block()
            finished = true
        }
    } catch (cancelled: kotlinx.coroutines.CancellationException) {
        if (!finished) throw cancelled
        // withContext gave the block a job of its own: a block that cancelled its current
        // job cancelled only that one. Carry it to the caller, as a direct call would.
        currentCoroutineContext().cancel(cancelled)
    }
    @Suppress("UNCHECKED_CAST")
    return value as T
}

internal suspend fun currentAO3Feature(): AO3AutomatedFeature? =
    currentCoroutineContext()[AO3FeatureTag]?.feature
