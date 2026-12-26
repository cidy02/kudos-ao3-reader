package io.github.cidy02.kudos.network.ao3

import java.io.IOException
import java.util.concurrent.TimeUnit
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.isActive
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import okhttp3.Call
import okhttp3.Callback
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response

interface AO3Client {
    /** Pull to refresh is the reader asking AO3 again: lifts a maintenance hold for one probe. */
    fun invalidateCachedResponses() {}

    /** Clients without a task fraction still work; the queue supplies its pacing creep. */
    suspend fun getBytesWithProgress(
        url: String,
        onProgress: (Double) -> Unit
    ): AO3Result<AO3BinaryResponse> = getBytes(url)

    suspend fun get(
        url: String,
        headers: Map<String, String> = emptyMap()
    ): AO3Result<AO3HttpResponse>

    suspend fun getBytes(
        url: String,
        headers: Map<String, String> = emptyMap()
    ): AO3Result<AO3BinaryResponse> {
        return when (val result = get(url, headers)) {
            is AO3Result.Failure -> result
            is AO3Result.Success -> AO3Result.Success(
                AO3BinaryResponse(
                    url = result.value.url,
                    statusCode = result.value.statusCode,
                    headers = result.value.headers,
                    body = result.value.body.toByteArray()
                )
            )
        }
    }

    companion object {
        private val MAINTENANCE_H2_REGEX = Regex(
            """<h2[^>]*>\s*the archive is down for maintenance""",
            RegexOption.IGNORE_CASE
        )

        /**
         * AO3's own maintenance page: `<h2>The archive is down for maintenance.</h2>`
         * under a generic "Request temporarily denied." title (captured 2026-11-03,
         * `ao3_maintenance.html`). Matched as the page's own `<h2>`: a rejected form
         * that echoes the reader's text back has it escaped, never as markup.
         */
        fun isMaintenancePage(body: String): Boolean {
            val prefix = if (body.length > 64 * 1024) body.substring(0, 64 * 1024) else body
            return MAINTENANCE_H2_REGEX.containsMatchIn(prefix)
        }

        fun isMaintenancePage(body: ByteArray): Boolean {
            val prefix = body.decodeToString(endIndex = minOf(body.size, 64 * 1024))
            return MAINTENANCE_H2_REGEX.containsMatchIn(prefix)
        }

        /**
         * AO3 has answered every request with 418 during maintenance (from 2026-10-31),
         * page or not — the iOS rule (`AO3Client.isWriteMaintenance`). Otherwise the page itself.
         */
        fun isMaintenance(statusCode: Int, body: String): Boolean =
            statusCode == 418 || (statusCode !in 200..299 && isMaintenancePage(body))

        fun isMaintenance(statusCode: Int, body: ByteArray): Boolean =
            statusCode == 418 || (statusCode !in 200..299 && isMaintenancePage(body))
    }
}

interface AO3FormPostClient {
    suspend fun postFormChecked(
        url: String,
        formFields: List<Pair<String, String>>,
        headers: Map<String, String>,
        beforeSend: () -> Unit
    ): AO3Result<AO3HttpResponse> {
        beforeSend()
        return postForm(url, formFields, headers)
    }

    suspend fun postForm(
        url: String,
        formFields: List<Pair<String, String>>,
        headers: Map<String, String> = emptyMap()
    ): AO3Result<AO3HttpResponse>
}

class OkHttpAO3Client(
    private val okHttpClient: OkHttpClient,
    private val config: AO3NetworkConfig = AO3NetworkConfig(),
    private val coordinator: AO3RequestCoordinator = AO3RequestCoordinator(config),
    private val coalescer: AO3RequestCoalescer<AO3RequestKey, AO3Result<AO3HttpResponse>> =
        AO3RequestCoalescer(),
    private val retryPolicy: AO3RetryPolicy = AO3RetryPolicy(config),
    private val delay: AO3Delay = CoroutineAO3Delay,
    private val isAllowedUrl: (HttpUrl) -> Boolean = { AO3RedirectCookieRelay.isTrustedUrl(it) },
    private val pacingWait: AO3PacingWaitHub = AO3PacingWaitHub.shared
) : AO3Client, AO3FormPostClient {
    constructor(
        config: AO3NetworkConfig = AO3NetworkConfig()
    ) : this(
        okHttpClient = defaultOkHttpClient(config),
        config = config
    )

    companion object {
        /**
         * Default OkHttp stack: redirects are followed by
         * [AO3RedirectCookieRelayInterceptor] so an explicit Cookie header is
         * refreshed from Set-Cookie on same-host AO3 redirects and stripped
         * when the redirect leaves trusted AO3 hosts.
         */
        fun defaultOkHttpClient(config: AO3NetworkConfig = AO3NetworkConfig()): OkHttpClient {
            return OkHttpClient.Builder()
                .installDemoNetworkBlock()
                // OkHttp sends a request again on its own (a 408, a dropped pooled connection),
                // a POST included, outside the pacing and the session check: a write could reach
                // AO3 twice for one tap (A50 F1). Only `AO3RetryPolicy` retries, and only a GET.
                .retryOnConnectionFailure(false)
                // A 503 saying "Retry-After: 0" is sent again by OkHttp itself whatever the line
                // above says, outside the pacing (A51 F1). As 1 second it is left to
                // AO3RetryPolicy, which paces it and never retries a write.
                .addNetworkInterceptor { chain ->
                    val response = chain.proceed(chain.request())
                    if (response.code == 503 && response.header("Retry-After")?.trim() == "0")
                        response.newBuilder().header("Retry-After", "1").build() else response
                }
                .callTimeout(config.callTimeoutSeconds, TimeUnit.SECONDS)
                .followRedirects(false)
                .followSslRedirects(false)
                .addInterceptor(AO3RedirectCookieRelayInterceptor())
                .build()
        }

        fun isMaintenancePage(body: String): Boolean = AO3Client.isMaintenancePage(body)
        fun isMaintenancePage(body: ByteArray): Boolean = AO3Client.isMaintenancePage(body)
    }

    override fun invalidateCachedResponses() {
        coordinator.liftMaintenanceHold()
    }

    fun holdForMaintenance(durationMillis: Long = AO3RequestCoordinator.MAINTENANCE_HOLD_MILLIS) {
        coordinator.holdForMaintenance(durationMillis)
    }

    fun liftMaintenanceHold() {
        coordinator.liftMaintenanceHold()
    }

    fun isHeldForMaintenance(): Boolean = coordinator.isHeldForMaintenance()

    override suspend fun get(
        url: String,
        headers: Map<String, String>
    ): AO3Result<AO3HttpResponse> {
        rejectedUrl(url)?.let { return it }
        val key = try {
            AO3RequestKey.get(url, headers)
        } catch (error: IllegalArgumentException) {
            return AO3Result.Failure(AO3Error.Validation("Invalid AO3 URL: $url"))
        }

        // Read in the caller's coroutine: the coalesced fetch runs in the coalescer's scope.
        // As on iOS, a read that joins one already in flight shares its User-Agent.
        val feature = currentAO3Feature()
        // WORK-16 (iOS T-SKEL): the shared fetch runs in the coalescer's scope, so the caller's
        // pacing token is not on it. A scoped caller watches the fetch's key instead, which the
        // pacer reads inside the fetch. The key holds the headers, so an anonymous read of a URL
        // cannot light a signed-in screen reading the same URL. Read only: pacing is unchanged.
        val pacingToken = currentCoroutineContext()[AO3PacingWaitScope]?.token
        if (pacingToken != null) pacingWait.watch(key, pacingToken)
        try {
            return coalescer.coalesce(key) {
                withContext(AO3PacingFetchKey(key)) {
                    executeWithRetry(
                        method = AO3HttpMethod.GET,
                        url = key.canonicalUrl,
                        headers = headers,
                        feature = feature
                    )
                }
            }
        } finally {
            if (pacingToken != null) pacingWait.unwatch(key, pacingToken)
        }
    }

    override suspend fun getBytes(
        url: String,
        headers: Map<String, String>
    ): AO3Result<AO3BinaryResponse> {
        return getBytes(url, headers, onProgress = {})
    }

    override suspend fun getBytesWithProgress(
        url: String,
        onProgress: (Double) -> Unit
    ): AO3Result<AO3BinaryResponse> = getBytes(url, emptyMap(), onProgress)

    private suspend fun getBytes(
        url: String,
        headers: Map<String, String>,
        onProgress: (Double) -> Unit
    ): AO3Result<AO3BinaryResponse> {
        rejectedUrl(url)?.let { return it }
        val key = try {
            AO3RequestKey.get(url, headers)
        } catch (error: IllegalArgumentException) {
            return AO3Result.Failure(AO3Error.Validation("Invalid AO3 URL: $url"))
        }

        return executeBinaryWithRetry(
            method = AO3HttpMethod.GET,
            url = key.canonicalUrl,
            headers = headers,
            onProgress = onProgress,
            feature = currentAO3Feature()
        )
    }

    override suspend fun postForm(
        url: String,
        formFields: List<Pair<String, String>>,
        headers: Map<String, String>
    ): AO3Result<AO3HttpResponse> {
        rejectedUrl(url)?.let { return it }
        val canonicalUrl = try {
            url.toHttpUrl().toString()
        } catch (error: IllegalArgumentException) {
            return AO3Result.Failure(AO3Error.Validation("Invalid AO3 URL: $url"))
        }

        return executeWithRetry(
            method = AO3HttpMethod.POST,
            url = canonicalUrl,
            headers = headers,
            formBody = AO3FormEncoding.encode(formFields)
        )
    }

    override suspend fun postFormChecked(
        url: String,
        formFields: List<Pair<String, String>>,
        headers: Map<String, String>,
        beforeSend: () -> Unit
    ): AO3Result<AO3HttpResponse> {
        rejectedUrl(url)?.let { return it }
        return executeWithRetry(
            AO3HttpMethod.POST, url.toHttpUrl().toString(), headers,
            AO3FormEncoding.encode(formFields), beforeSend
        )
    }

    // Check before coalescing, pacing, or constructing a call (including checked writes).
    private fun rejectedUrl(url: String): AO3Result.Failure? {
        val parsed = url.toHttpUrlOrNull()
            ?: return AO3Result.Failure(AO3Error.Validation("Invalid AO3 URL: $url"))
        return if (isAllowedUrl(parsed)) null
        else AO3Result.Failure(AO3Error.Validation("Only HTTPS AO3 URLs are allowed."))
    }

    private suspend fun executeWithRetry(
        method: AO3HttpMethod,
        url: String,
        headers: Map<String, String>,
        formBody: String? = null,
        beforeSend: () -> Unit = {},
        feature: AO3AutomatedFeature? = null
    ): AO3Result<AO3HttpResponse> {
        var retryNumber = 0
        while (true) {
            currentCoroutineContext().ensureActive()
            if (currentCoroutineContext()[AO3UncoalescedRead] != null) {
                coordinator.liftMaintenanceHold()
            }
            val result = try {
                // Feature gap first, then the global slot, each attempt (iOS `performFetch`).
                if (feature?.usesUpdateCheckSpacing == true) coordinator.awaitUpdateCheckTurn()
                coordinator.coordinate {
                    currentCoroutineContext().ensureActive()
                    beforeSend()
                    performOnce(method, url, headers, formBody, feature)
                }
            } catch (e: AO3MaintenanceException) {
                return AO3Result.Failure(AO3Error.Maintenance)
            }
            if (result is AO3Result.Success) return result

            val error = (result as AO3Result.Failure).error
            retryNumber += 1
            if (!retryPolicy.shouldRetry(method, error, retryNumber)) return result

            delay.delay(retryPolicy.retryDelayMillis(error, retryNumber))
        }
    }

    private suspend fun performOnce(
        method: AO3HttpMethod,
        url: String,
        headers: Map<String, String>,
        formBody: String? = null,
        feature: AO3AutomatedFeature? = null
    ): AO3Result<AO3HttpResponse> {
        val request = buildRequest(method, url, headers, formBody, feature)
        return try {
            val response = okHttpClient.newCall(request).await()
            withContext(Dispatchers.IO) {
                response.use {
                    if (method == AO3HttpMethod.POST) {
                        mapWriteResponse(it, originalUrl = url)
                    } else {
                        mapResponse(it, originalUrl = url)
                    }
                }
            }
        } catch (error: CancellationException) {
            throw error
        } catch (error: IOException) {
            AO3Result.Failure(AO3Error.networkFromTransport(error))
        }
    }

    private suspend fun executeBinaryWithRetry(
        method: AO3HttpMethod,
        url: String,
        headers: Map<String, String>,
        onProgress: (Double) -> Unit,
        feature: AO3AutomatedFeature? = null
    ): AO3Result<AO3BinaryResponse> {
        var retryNumber = 0
        while (true) {
            currentCoroutineContext().ensureActive()
            if (currentCoroutineContext()[AO3UncoalescedRead] != null) {
                coordinator.liftMaintenanceHold()
            }
            val result = try {
                if (feature?.usesUpdateCheckSpacing == true) coordinator.awaitUpdateCheckTurn()
                coordinator.coordinate {
                    currentCoroutineContext().ensureActive()
                    performBinaryOnce(method, url, headers, onProgress, feature)
                }
            } catch (e: AO3MaintenanceException) {
                return AO3Result.Failure(AO3Error.Maintenance)
            }
            if (result is AO3Result.Success) return result

            val error = (result as AO3Result.Failure).error
            retryNumber += 1
            if (!retryPolicy.shouldRetry(method, error, retryNumber)) return result

            delay.delay(retryPolicy.retryDelayMillis(error, retryNumber))
        }
    }

    private suspend fun performBinaryOnce(
        method: AO3HttpMethod,
        url: String,
        headers: Map<String, String>,
        onProgress: (Double) -> Unit,
        feature: AO3AutomatedFeature?
    ): AO3Result<AO3BinaryResponse> {
        val request = buildRequest(method, url, headers, feature = feature)
        return try {
            val response = okHttpClient.newCall(request).await()
            withContext(Dispatchers.IO) {
                response.use { mapBinaryResponse(it, originalUrl = url, onProgress = onProgress) }
            }
        } catch (error: CancellationException) {
            throw error
        } catch (error: IOException) {
            AO3Result.Failure(AO3Error.networkFromTransport(error))
        }
    }

    private fun buildRequest(
        method: AO3HttpMethod,
        url: String,
        headers: Map<String, String>,
        formBody: String? = null,
        feature: AO3AutomatedFeature? = null
    ): Request {
        val builder = Request.Builder().url(url)
        headers.forEach { (name, value) ->
            builder.header(name, value)
        }
        // Set last, so no caller's header can fork the app's identity.
        builder.header("User-Agent", AO3UserAgent.value(feature))

        return when (method) {
            AO3HttpMethod.GET -> builder.get().build()
            AO3HttpMethod.POST -> {
                val mediaType = "application/x-www-form-urlencoded; charset=UTF-8".toMediaType()
                builder.post(oneShot((formBody ?: "").toRequestBody(mediaType))).build()
            }
            AO3HttpMethod.PUT,
            AO3HttpMethod.PATCH,
            AO3HttpMethod.DELETE -> error("$method is not implemented in Phase 4.")
        }
    }

    private fun mapWriteResponse(
        response: Response,
        originalUrl: String
    ): AO3Result<AO3HttpResponse> {
        val body = response.body.string()
        val statusCode = response.code
        val retryAfterMillis = AO3RetryAfter.parseMillis(response.header("Retry-After"))
        val finalUrl = response.request.url.toString()

        if (
            AO3Constants.isLoginUrl(finalUrl) &&
            !AO3Constants.isLoginUrl(originalUrl)
        ) {
            return AO3Result.Failure(AO3Error.AuthenticationRequired)
        }

        // The maintenance page answers at the edge: the write never reached AO3.
        // Before 429, as in check.
        if (AO3Client.isMaintenance(statusCode, body)) {
            holdForMaintenance()
            return AO3Result.Failure(AO3Error.Maintenance)
        }

        if (AO3OverloadDetector.isOverloadPage(body)) {
            return AO3Result.Failure(AO3Error.Overloaded(statusCode, retryAfterMillis))
        }

        return when (statusCode) {
            401 -> AO3Result.Failure(AO3Error.AuthenticationRequired)
            403 -> AO3Result.Failure(AO3Error.Forbidden)
            429 -> AO3Result.Failure(AO3Error.RateLimited(retryAfterMillis))
            in 500..599 -> AO3Result.Failure(AO3Error.Server(statusCode))
            // AO3 asked for the write to be sent again elsewhere; it was not (see the relay).
            307, 308 -> AO3Result.Failure(AO3Error.Validation(
                "AO3 asked for this to be sent again, and it wasn't. Check on AO3 before trying again."))
            else -> AO3Result.Success(
                AO3HttpResponse(
                    url = finalUrl,
                    statusCode = statusCode,
                    headers = response.headers.toMultimap(),
                    body = body
                )
            )
        }
    }

    private fun mapResponse(
        response: Response,
        originalUrl: String
    ): AO3Result<AO3HttpResponse> {
        val body = response.body.string()
        val statusCode = response.code
        val retryAfterMillis = AO3RetryAfter.parseMillis(response.header("Retry-After"))
        val finalUrl = response.request.url.toString()

        if (
            AO3Constants.isLoginUrl(finalUrl) &&
            !AO3Constants.isLoginUrl(originalUrl)
        ) {
            return AO3Result.Failure(AO3Error.AuthenticationRequired)
        }

        // The maintenance page answers at the edge: the write never reached AO3.
        // Before 429, as in check.
        if (AO3Client.isMaintenance(statusCode, body)) {
            holdForMaintenance()
            return AO3Result.Failure(AO3Error.Maintenance)
        }

        if (AO3OverloadDetector.isOverloadPage(body)) {
            return AO3Result.Failure(AO3Error.Overloaded(statusCode, retryAfterMillis))
        }

        return when (statusCode) {
            in 200..299 -> AO3Result.Success(
                AO3HttpResponse(
                    url = finalUrl,
                    statusCode = statusCode,
                    headers = response.headers.toMultimap(),
                    body = body
                )
            )
            400 -> AO3Result.Failure(AO3Error.BadRequest)
            401 -> AO3Result.Failure(AO3Error.AuthenticationRequired)
            403 -> AO3Result.Failure(AO3Error.Forbidden)
            404 -> AO3Result.Failure(AO3Error.NotFound)
            429 -> AO3Result.Failure(AO3Error.RateLimited(retryAfterMillis))
            in 500..599 -> AO3Result.Failure(AO3Error.Server(statusCode))
            else -> AO3Result.Failure(AO3Error.Http(statusCode))
        }
    }

    private fun mapBinaryResponse(
        response: Response,
        originalUrl: String,
        onProgress: (Double) -> Unit
    ): AO3Result<AO3BinaryResponse> {
        val body = response.body
        val length = body.contentLength()
        val output = java.io.ByteArrayOutputStream()
        body.byteStream().use { input ->
            val buffer = ByteArray(DEFAULT_BUFFER_SIZE)
            while (true) {
                val count = input.read(buffer)
                if (count < 0) break
                output.write(buffer, 0, count)
                if (response.isSuccessful && length > 0) {
                    onProgress((output.size().toDouble() / length).coerceIn(0.0, 1.0))
                }
            }
        }
        val bytes = output.toByteArray()
        val statusCode = response.code
        val retryAfterMillis = AO3RetryAfter.parseMillis(response.header("Retry-After"))
        val finalUrl = response.request.url.toString()

        if (
            AO3Constants.isLoginUrl(finalUrl) &&
            !AO3Constants.isLoginUrl(originalUrl)
        ) {
            return AO3Result.Failure(AO3Error.AuthenticationRequired)
        }

        // Only a failed answer is read: a work's own text may say the words.
        if (AO3Client.isMaintenance(statusCode, bytes)) {
            holdForMaintenance()
            return AO3Result.Failure(AO3Error.Maintenance)
        }

        val textPreview = bytes.decodeToString(endIndex = minOf(bytes.size, 8192))
        if (AO3OverloadDetector.isOverloadPage(textPreview)) {
            return AO3Result.Failure(AO3Error.Overloaded(statusCode, retryAfterMillis))
        }

        return when (statusCode) {
            in 200..299 -> AO3Result.Success(
                AO3BinaryResponse(
                    url = finalUrl,
                    statusCode = statusCode,
                    headers = response.headers.toMultimap(),
                    body = bytes
                )
            )
            400 -> AO3Result.Failure(AO3Error.BadRequest)
            401 -> AO3Result.Failure(AO3Error.AuthenticationRequired)
            403 -> AO3Result.Failure(AO3Error.Forbidden)
            404 -> AO3Result.Failure(AO3Error.NotFound)
            429 -> AO3Result.Failure(AO3Error.RateLimited(retryAfterMillis))
            in 500..599 -> AO3Result.Failure(AO3Error.Server(statusCode))
            else -> AO3Result.Failure(AO3Error.Http(statusCode))
        }
    }

    private suspend fun Call.await(): Response {
        return suspendCancellableCoroutine { continuation ->
            continuation.invokeOnCancellation { cancel() }
            enqueue(object : Callback {
                override fun onFailure(call: Call, e: IOException) {
                    if (continuation.isActive) continuation.resumeWithException(e)
                }

                override fun onResponse(call: Call, response: Response) {
                    if (continuation.isActive) {
                        continuation.resume(response)
                    } else {
                        response.close()
                    }
                }
            })
        }
    }
}

object AO3FormEncoding {
    fun encode(fields: List<Pair<String, String>>): String {
        return fields.joinToString("&") { (key, value) ->
            "${percentEncode(key)}=${percentEncode(value)}"
        }
    }

    private fun percentEncode(value: String): String {
        val bytes = value.encodeToByteArray()
        val builder = StringBuilder()
        for (byte in bytes) {
            val unsigned = byte.toInt() and 0xff
            val char = unsigned.toChar()
            if (
                char in 'A'..'Z' ||
                char in 'a'..'z' ||
                char in '0'..'9' ||
                char == '-' ||
                char == '.' ||
                char == '_' ||
                char == '~'
            ) {
                builder.append(char)
            } else {
                builder.append('%')
                builder.append(unsigned.toString(16).uppercase().padStart(2, '0'))
            }
        }
        return builder.toString()
    }
}

/**
 * A write's body, which OkHttp may send only once: it never repeats a one-shot body, for any
 * follow-up (a 503, a 421 on a shared connection, a redirect). A write reaches AO3 at most
 * once per tap (A50 F1, A51 F1).
 */
private fun oneShot(body: okhttp3.RequestBody) = object : okhttp3.RequestBody() {
    override fun contentType() = body.contentType()
    override fun contentLength() = body.contentLength()
    override fun isOneShot() = true
    override fun writeTo(sink: okio.BufferedSink) = body.writeTo(sink)
}
