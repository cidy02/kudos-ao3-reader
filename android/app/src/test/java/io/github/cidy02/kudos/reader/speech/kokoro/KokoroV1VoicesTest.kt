package io.github.cidy02.kudos.reader.speech.kokoro

import io.github.cidy02.kudos.reader.speech.TTSVoice
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class KokoroV1VoicesTest {
    @Test fun the28EnglishVoicesInIOSPickerOrder() {
        // iOS Scripts/pack-kokoro-ane-github-release.sh's VOICES, listed sorted (`installedVoices`).
        assertEquals(28, KokoroV1Voices.identifiers.size)
        assertEquals(KokoroV1Voices.identifiers.sorted(), KokoroV1Voices.identifiers)
        assertEquals(KokoroV1Voices.identifiers, KokoroV1Voices.installed(KokoroV1Voices.identifiers.reversed()).map { it.id })
        assertEquals(11, KokoroV1Voices.identifiers.count { it.startsWith("af_") })
        assertEquals(TTSVoice("af_heart", "Heart"), KokoroV1Voices.voice("af_heart"))
        assertEquals(TTSVoice("bm_george", "George"), KokoroV1Voices.voice("bm_george"))
    }

    /**
     * iOS `KokoroVoiceBlendTests.blendNamesSurviveFluidAudioAndStayOutOfThePicker` and
     * `thePickerListsShippedVoicesOnlyEvenWithBlendsOnDisk`: only a locale/gender pair parses.
     */
    @Test fun namesThatAreNotALocaleAndGenderPairStayOutOfThePicker() {
        listOf("af", "zf_xiaobei", "ax_heart", "af_", "afheart", "blend_af_bella_2").forEach {
            assertNull(it, KokoroV1Voices.voice(it))
        }
        assertEquals(listOf("af_bella", "af_heart"), KokoroV1Voices.installed(listOf("af_heart", "ef_dora", "af_bella")).map { it.id })
    }

    @Test fun defaultIsHeartWhenThePackHasItElseTheFirstVoice() {
        assertEquals("af_heart", KokoroV1Voices.defaultIdentifier(KokoroV1Voices.installed(KokoroV1Voices.identifiers)))
        assertEquals("bf_emma", KokoroV1Voices.defaultIdentifier(listOf(TTSVoice("bf_emma", "Emma"))))
        assertEquals("af_heart", KokoroV1Voices.defaultIdentifier(emptyList()))
    }

    /** READ-15's mapping from the sherpa v0.19 speaker index Android stored. */
    @Test fun storedSherpaIndexesBecomeV1Names() {
        val expected = listOf(
            "af_heart", "af_bella", "af_nicole", "af_sarah", "af_sky", "am_adam", "am_michael",
            "bf_emma", "bf_isabella", "bm_george", "bm_lewis"
        )
        assertEquals(expected, (0..10).map { KokoroV1Voices.migrate(it.toString()) })
        assertEquals("af_bella", KokoroV1Voices.migrate("af_bella"))
        assertNull(KokoroV1Voices.migrate("11"))
        assertNull(KokoroV1Voices.migrate("-1"))
        assertNull(KokoroV1Voices.migrate(""))
        assertNull(KokoroV1Voices.migrate(null))
        assertNull(KokoroV1Voices.migrate("Voice 3"))
    }
}
