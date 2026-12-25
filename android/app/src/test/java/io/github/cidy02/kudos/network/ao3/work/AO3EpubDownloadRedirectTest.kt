package io.github.cidy02.kudos.network.ao3.work

import io.github.cidy02.kudos.network.ao3.AO3Error
import io.github.cidy02.kudos.network.ao3.AO3NetworkConfig
import io.github.cidy02.kudos.network.ao3.AO3RedirectCookieRelayInterceptor
import io.github.cidy02.kudos.network.ao3.AO3RequestCoalescer
import io.github.cidy02.kudos.network.ao3.AO3RequestCoordinator
import io.github.cidy02.kudos.network.ao3.AO3Result
import io.github.cidy02.kudos.network.ao3.AO3RetryPolicy
import io.github.cidy02.kudos.network.ao3.OkHttpAO3Client
import kotlinx.coroutines.test.runTest
import mockwebserver3.MockResponse
import mockwebserver3.MockWebServer
import okhttp3.OkHttpClient
import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * T-684: how AO3's switched-off EPUB download reaches the app. otwarchive answers
 * `/downloads/<id>/<name>.epub` with a redirect to `/404` (`spec/controllers/downloads_controller_spec.rb`
 * @212662125, lines 9-22), and `/404` answers 404. The client follows the redirect through
 * [AO3RedirectCookieRelayInterceptor] and maps the status it lands on, so the download reads as
 * [AO3Error.NotFound], the same error a deleted work's page gives. That is why preservation must
 * ask the work page before marking anything gone. A local server with invented bodies; nothing
 * reaches AO3.
 */
class AO3EpubDownloadRedirectTest {
    @Test fun aDownloadRedirectedTo404IsNotFoundAndIsNotRetried() = runTest {
        val server = MockWebServer()
        server.start()
        try {
            server.enqueue(MockResponse.Builder().code(302).addHeader("Location", "/404").build())
            server.enqueue(MockResponse.Builder().code(404).addHeader("Content-Type", "text/html")
                .body("<html><body><h2>Error 404</h2><p>The page you were looking for doesn't exist.</p></body></html>")
                .build())
            val config = AO3NetworkConfig(minDelayBetweenRequestsMillis = 0)
            val client = OkHttpAO3Client(
                okHttpClient = OkHttpClient.Builder()
                    .followRedirects(false)
                    .followSslRedirects(false)
                    .addInterceptor(AO3RedirectCookieRelayInterceptor(isTrusted = { true }))
                    .build(),
                config = config,
                coordinator = AO3RequestCoordinator(config),
                coalescer = AO3RequestCoalescer(),
                retryPolicy = AO3RetryPolicy(config),
                isAllowedUrl = { true }
            )

            val result = client.getBytesWithProgress(server.url("/downloads/1/work.epub").toString()) {}

            assertEquals(AO3Result.Failure(AO3Error.NotFound), result)
            assertEquals("/downloads/1/work.epub", server.takeRequest().target)
            assertEquals("/404", server.takeRequest().target)
            assertEquals(2, server.requestCount)
        } finally {
            server.close()
        }
    }
}
