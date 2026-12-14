package io.github.cidy02.kudos.network.ao3

data class AO3NetworkConfig(
    val maxConcurrentRequests: Int = 3,
    // Apple paces at 0.6s between starts (AO3RequestDefaults). Keep parity.
    val minDelayBetweenRequestsMillis: Long = 600,
    val maxRetries: Int = 2,
    val callTimeoutSeconds: Long = 30,
    // Apple `AO3Client.requestBudgetLimit` / `requestBudgetWindow`: on top of the 0.6 s gap,
    // at most 40 request starts in any 60 s (so at most 200 per 300 s, under otwarchive's
    // default rack_attack throttle of 300 per 300 s per IP). 0 turns the budget off.
    val requestBudgetLimit: Int = 40,
    val requestBudgetWindowMillis: Long = 60_000,
    // Apple `AO3Client.paceUpdateCheck()`: Home's update checks start at least 3 s apart.
    val updateCheckSpacingMillis: Long = 3_000
) {
    init {
        require(maxConcurrentRequests >= 1) { "maxConcurrentRequests must be at least 1." }
        require(minDelayBetweenRequestsMillis >= 0) {
            "minDelayBetweenRequestsMillis must not be negative."
        }
        require(maxRetries >= 0) { "maxRetries must not be negative." }
        require(callTimeoutSeconds > 0) { "callTimeoutSeconds must be positive." }
        require(requestBudgetLimit >= 0) { "requestBudgetLimit must not be negative." }
        require(requestBudgetWindowMillis >= 0) { "requestBudgetWindowMillis must not be negative." }
        require(updateCheckSpacingMillis >= 0) { "updateCheckSpacingMillis must not be negative." }
    }
}

fun interface AO3Delay {
    suspend fun delay(millis: Long)
}

fun interface AO3Clock {
    fun nowMillis(): Long
}

object CoroutineAO3Delay : AO3Delay {
    override suspend fun delay(millis: Long) {
        kotlinx.coroutines.delay(millis)
    }
}

object SystemAO3Clock : AO3Clock {
    override fun nowMillis(): Long = System.currentTimeMillis()
}
