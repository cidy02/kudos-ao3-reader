package io.github.cidy02.kudos.reader.speech.kokoro

import io.github.cidy02.kudos.BuildConfig
import io.github.cidy02.kudos.reader.speech.TTSDownloadWorker
import org.junit.Assert.assertEquals
import org.junit.Assume.assumeFalse
import org.junit.Assume.assumeTrue
import org.junit.Test

/** The v1.0 engine is off unless the app is built with `-Pkudos.kokoroV1=true`; CI builds both. */
class KokoroEngineSwitchTest {
    @Test fun theDefaultBuildKeepsTheSherpaEngine() {
        assumeFalse(BuildConfig.KOKORO_V1)
        assertEquals(false, KokoroEngineSwitch.v1Enabled)
        assertEquals(TTSDownloadWorker.WORK_NAME, KokoroEngineSwitch.downloadWorkName)
    }

    /** Runs in CI's `-Pkudos.kokoroV1=true` step (KOKORO-JOIN). */
    @Test fun theV1BuildUsesTheOnnxEngineAndItsPack() {
        assumeTrue(BuildConfig.KOKORO_V1)
        assertEquals(true, KokoroEngineSwitch.v1Enabled)
        assertEquals(KokoroV1PackWorker.WORK_NAME, KokoroEngineSwitch.downloadWorkName)
    }
}
