package io.github.cidy02.kudos.reader.speech.kokoro

import android.content.Context
import androidx.work.Operation
import io.github.cidy02.kudos.BuildConfig
import io.github.cidy02.kudos.reader.speech.KokoroTTSController
import io.github.cidy02.kudos.reader.speech.TTSDownloadWorker
import io.github.cidy02.kudos.reader.speech.TTSService

/**
 * Which Kokoro the app runs: the shipping sherpa-onnx v0.19 engine and its pack (the default), or
 * Kokoro v1.0 on ONNX Runtime with [KokoroV1Pack] (KOKORO-ENGINE).
 *
 * The switch is the Gradle property `kudos.kokoroV1` (`./gradlew assembleDebug -Pkudos.kokoroV1=true`),
 * not a setting, because the two engines cannot share one APK: sherpa-onnx's AAR and
 * onnxruntime-android both ship `lib/<abi>/libonnxruntime.so`, and each library's JNI binds to its
 * own ONNX Runtime by versioned symbol (`OrtGetApiBase@VERS_1.27.1` against `@VERS_1.32.0`), so
 * whichever copy the packager kept, the other engine could not load. A v1 build therefore leaves
 * sherpa-onnx's native code out entirely (app/build.gradle.kts).
 *
 * Every place that watched or started [TTSDownloadWorker] asks here instead, so both builds keep
 * one code path; with the switch off each call is exactly the call it replaced.
 */
object KokoroEngineSwitch {
    val v1Enabled: Boolean get() = BuildConfig.KOKORO_V1

    val downloadWorkName: String
        get() = if (v1Enabled) KokoroV1PackWorker.WORK_NAME else TTSDownloadWorker.WORK_NAME

    fun isPackInstalled(context: Context): Boolean =
        if (v1Enabled) KokoroV1Pack.isInstalled(context) else TTSDownloadWorker.isModelDownloaded(context)

    fun enqueueDownload(context: Context): Operation =
        if (v1Enabled) KokoroV1PackWorker.enqueue(context) else TTSDownloadWorker.enqueue(context)

    fun cancelDownload(context: Context): Operation =
        if (v1Enabled) KokoroV1PackWorker.cancel(context) else TTSDownloadWorker.cancel(context)

    /** The Kokoro engine [io.github.cidy02.kudos.reader.speech.AutomaticTTSService] reads with. */
    fun newEngine(context: Context): TTSService =
        if (v1Enabled) KokoroV1TTSController(context) else KokoroTTSController(context)
}
