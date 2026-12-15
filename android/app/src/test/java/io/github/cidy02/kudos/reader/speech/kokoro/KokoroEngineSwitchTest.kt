package io.github.cidy02.kudos.reader.speech.kokoro

import io.github.cidy02.kudos.BuildConfig
import io.github.cidy02.kudos.reader.speech.TTSDownloadWorker
import org.junit.Assert.assertEquals
import org.junit.Assume.assumeFalse
import org.junit.Test

/** The v1.0 engine is off unless the app is built with `-Pkudos.kokoroV1=true`. */
class KokoroEngineSwitchTest {
    @Test fun theDefaultBuildKeepsTheSherpaEngine() {
        assumeFalse(BuildConfig.KOKORO_V1)
        assertEquals(false, KokoroEngineSwitch.v1Enabled)
        assertEquals(TTSDownloadWorker.WORK_NAME, KokoroEngineSwitch.downloadWorkName)
    }
}
