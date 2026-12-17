package io.github.cidy02.kudos.network.ao3.work

import io.github.cidy02.kudos.auth.AO3AuthRepository
import io.github.cidy02.kudos.network.ao3.AO3Client
import io.github.cidy02.kudos.network.ao3.AO3Error
import io.github.cidy02.kudos.network.ao3.AO3Result
import io.github.cidy02.kudos.network.ao3.AO3AutomatedFeature
import io.github.cidy02.kudos.network.ao3.OkHttpAO3Client
import io.github.cidy02.kudos.network.ao3.search.AO3SearchPage
import io.github.cidy02.kudos.network.ao3.search.AO3SearchParseException
import io.github.cidy02.kudos.network.ao3.search.AO3SearchParser
import io.github.cidy02.kudos.network.ao3.search.AO3WorkUpdateSearch
import io.github.cidy02.kudos.network.ao3.withAO3Feature
import io.github.cidy02.kudos.network.ao3.writes.AO3AuthenticatedClient
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

open class AO3WorkMetadataRepository(
    private val client: AO3Client = OkHttpAO3Client(),
    private val urlBuilder: AO3DownloadUrlBuilder = AO3DownloadUrlBuilder(),
    private val parser: AO3WorkMetadataParser = AO3WorkMetadataParser(),
    private val authRepository: AO3AuthRepository? = null
) {
    open suspend fun fetch(workId: Long): AO3Result<AO3WorkMetadata> {
        val username = authRepository?.username()
        return parsed(client.get(urlBuilder.workMetadataUrl(workId)), username)
    }

    /**
     * iOS `WorkMetadataRefresh.remoteMetadata(workID:auth:)` for a work the reader opened
     * themselves (a work link's page): the same work page, read **in [session]** when it is
     * signed in, so a work only registered users may see reads as it does for them. Signed
     * out, this is [fetch]. One read for one page the user opened; never a background read.
     */
    open suspend fun fetchSignedIn(workId: Long, session: AO3AuthenticatedClient?): AO3Result<AO3WorkMetadata> {
        val username = session?.username() ?: return fetch(workId)
        return parsed(session.getAuthenticated(urlBuilder.workMetadataUrl(workId)), username)
    }

    private suspend fun parsed(
        result: AO3Result<io.github.cidy02.kudos.network.ao3.AO3HttpResponse>,
        username: String?
    ): AO3Result<AO3WorkMetadata> = when (result) {
        is AO3Result.Failure -> result
        is AO3Result.Success -> {
            try {
                AO3Result.Success(withContext(Dispatchers.Default) { parser.parse(result.value.body, username) })
            } catch (error: AO3WorkMetadataParseException.Overloaded) {
                AO3Result.Failure(AO3Error.Overloaded(result.value.statusCode, null))
            } catch (error: Exception) {
                AO3Result.Failure(AO3Error.Parse(error.message ?: "AO3 work metadata could not be parsed."))
            }
        }
    }

    /**
     * Apple `AO3Client.updateSearchPage` (Home, anonymous): one batched `/works/search`
     * page for Home's update check, tagged `feature=update-search` and so spaced at least
     * 3 s from the previous update-check read. Validated with
     * [AO3SearchParser.parseUpdateSearchPage], so a refused or unrecognised page fails and
     * the caller falls back to per-work reads instead of reading it as "nothing changed".
     */
    open suspend fun updateSearchPage(
        batch: AO3WorkUpdateSearch.Batch,
        page: Int = 1
    ): AO3Result<AO3SearchPage> {
        val url = AO3WorkUpdateSearch.searchUrl(batch, page)
            ?: return AO3Result.Failure(AO3Error.Validation("Bad update search URL."))
        return when (val result = withAO3Feature(AO3AutomatedFeature.UpdateSearch) { client.get(url) }) {
            is AO3Result.Failure -> result
            is AO3Result.Success -> try {
                AO3Result.Success(withContext(Dispatchers.Default) {
                    AO3SearchParser().parseUpdateSearchPage(result.value.body, page)
                })
            } catch (error: AO3SearchParseException.Overloaded) {
                AO3Result.Failure(AO3Error.Overloaded(result.value.statusCode, null))
            } catch (error: AO3SearchParseException) {
                AO3Result.Failure(AO3Error.Parse(error.message ?: "AO3 update search could not be parsed."))
            }
        }
    }
}
