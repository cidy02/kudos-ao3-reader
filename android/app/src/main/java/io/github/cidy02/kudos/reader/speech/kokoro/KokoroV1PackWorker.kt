package io.github.cidy02.kudos.reader.speech.kokoro

import android.content.Context
import androidx.work.CoroutineWorker
import androidx.work.ExistingWorkPolicy
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.Operation
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import androidx.work.workDataOf
import io.github.cidy02.kudos.network.ao3.installDemoNetworkBlock
import io.github.cidy02.kudos.reader.speech.TTSDownloadWorker
import java.io.File
import java.io.IOException
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import okhttp3.OkHttpClient
import okhttp3.Request

/**
 * Downloads and installs [KokoroV1Pack] from GitHub Releases, verified by SHA-256 and then file by
 * file against its manifest. The v1.0 twin of [TTSDownloadWorker], which keeps the sherpa v0.19
 * pack's download untouched. It reports with [TTSDownloadWorker]'s progress keys, so
 * [io.github.cidy02.kudos.reader.speech.VoicePackState] and the reader read either worker the same
 * way; [KokoroEngineSwitch] says which one the app watches.
 */
class KokoroV1PackWorker(
    appContext: Context,
    workerParams: WorkerParameters
) : CoroutineWorker(appContext, workerParams) {

    companion object {
        const val WORK_NAME = "KokoroV1PackWorker"

        fun enqueue(context: Context): Operation =
            WorkManager.getInstance(context).enqueueUniqueWork(
                WORK_NAME,
                ExistingWorkPolicy.KEEP,
                OneTimeWorkRequestBuilder<KokoroV1PackWorker>().build()
            )

        /** Stops a download under way; the worker removes what it had written. */
        fun cancel(context: Context): Operation = WorkManager.getInstance(context).cancelUniqueWork(WORK_NAME)
    }

    override suspend fun doWork(): Result = withContext(Dispatchers.IO) {
        val filesDir = applicationContext.filesDir
        if (KokoroV1Pack.isInstalled(applicationContext)) return@withContext Result.success()
        if (filesDir.usableSpace in 1 until KokoroV1Pack.REQUIRED_FREE_BYTES) {
            return@withContext Result.failure(workDataOf(TTSDownloadWorker.KEY_ERROR to
                "Not enough free space. The voice pack needs about 300 MB while it installs."))
        }
        val client = OkHttpClient.Builder()
            .installDemoNetworkBlock()
            .callTimeout(15, TimeUnit.MINUTES)
            .readTimeout(5, TimeUnit.MINUTES)
            .build()
        setProgressAsync(workDataOf(TTSDownloadWorker.KEY_PHASE to "downloading", TTSDownloadWorker.KEY_PROGRESS to 0f))

        var zip: File? = null
        try {
            zip = File.createTempFile("kokoro-v1-pack-", ".zip", applicationContext.cacheDir)
            client.newCall(Request.Builder().url(KokoroV1Pack.DOWNLOAD_URL).build()).execute().use { response ->
                if (!response.isSuccessful) throw IOException("HTTP error ${response.code} downloading the voice pack.")
                val body = response.body
                val expected = body.contentLength().takeIf { it > 0 } ?: KokoroV1Pack.EXPECTED_BYTES
                body.byteStream().use { input ->
                    zip.outputStream().use { output ->
                        val buffer = ByteArray(64 * 1024)
                        var total = 0L
                        while (true) {
                            coroutineContext.ensureActive()
                            val read = input.read(buffer)
                            if (read == -1) break
                            total += read
                            // A pinned archive is never larger than its pin: stop early, not at the hash.
                            if (total > KokoroV1Pack.EXPECTED_BYTES) throw IOException("The voice pack is larger than expected.")
                            output.write(buffer, 0, read)
                            setProgressAsync(workDataOf(
                                TTSDownloadWorker.KEY_PHASE to "downloading",
                                TTSDownloadWorker.KEY_PROGRESS to (total.toFloat() / expected).coerceIn(0f, 1f)
                            ))
                        }
                    }
                }
            }
            setProgressAsync(workDataOf(TTSDownloadWorker.KEY_PHASE to "extracting", TTSDownloadWorker.KEY_PROGRESS to 1f))
            val context = coroutineContext
            KokoroV1Pack.installZip(zip, filesDir, checkCancelled = { context.ensureActive() })
            Result.success()
        } catch (cancelled: kotlinx.coroutines.CancellationException) {
            throw cancelled
        } catch (e: Exception) {
            Result.failure(workDataOf(TTSDownloadWorker.KEY_ERROR to (e.message ?: "Could not download the voice pack.")))
        } finally {
            zip?.delete()
        }
    }
}
