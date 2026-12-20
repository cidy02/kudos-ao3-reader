package io.github.cidy02.kudos.backup

import io.github.cidy02.kudos.core.model.BackupSettings as CoreBackupSettings
import io.github.cidy02.kudos.core.model.WorkSymbolPlacement
import io.github.cidy02.kudos.core.model.isLegacyUnchosenAccentColorHex
import io.github.cidy02.kudos.data.preferences.SyncedSettings
import java.time.Instant
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject

/**
 * DATA-5: a manifest's `settings` read the way iOS's `KudosBackupSettings.init(from:)` reads
 * them, for [SyncedSettings.apply].
 *
 * [raw] is the manifest's own payload (what was present, the stamps, the extras); [normalized]
 * is the same payload after [BackupValidator.normalizeSettings], whose values are the ones this
 * build writes. A present value this build cannot use (an unknown font, an unreadable accent,
 * layout or symbol placement) is neither written nor taken as a reset, as on iOS.
 */
internal object SyncedSettingsPayload {
    fun incoming(raw: BackupSettingsPayload, normalized: CoreBackupSettings, now: Instant): SyncedSettings.Incoming {
        val named = linkedMapOf<String, Any>()
        val absent = mutableSetOf<String>()
        // iOS `skipsReaderFont`: a built-in this build does not know, or a custom font whose
        // file is not here, leaves this device's font as it is.
        if (raw.readerFontID == normalized.readerFontID) named["readerFontID"] = normalized.readerFontID
        named["readerMode"] = normalized.readerMode
        named["readerTwoPage"] = normalized.readerTwoPage
        named["readerCustomize"] = normalized.readerCustomize
        named["readerBoldText"] = normalized.readerBoldText
        named["readerFontPt"] = normalized.readerFontPt
        named["readerLineHeight"] = normalized.readerLineHeight
        named["readerLetterSpacing"] = normalized.readerLetterSpacing
        named["readerWordSpacing"] = normalized.readerWordSpacing
        named["readerMargin"] = normalized.readerMargin
        named["readerJustify"] = normalized.readerJustify
        named["appTheme"] = normalized.appTheme
        named["readerTheme"] = normalized.readerTheme
        named["matchAppReaderTheme"] = normalized.matchAppReaderTheme
        named["autoPreserveSmallSeriesOnSaveForLater"] = normalized.autoPreserveSmallSeriesOnSaveForLater
        named["autoPreserveSeriesWorkThreshold"] = normalized.autoPreserveSeriesWorkThreshold
        // `#990000` in any case is the pre-2026-10-29 default, not a choice.
        when (val accent = raw.accentColorHex) {
            null -> absent += "accentColorHex"
            else -> if (!isLegacyUnchosenAccentColorHex(accent)) {
                normalized.accentColorHex?.let { named["accentColorHex"] = it }
            }
        }
        when (raw.libraryPageArrangement) {
            null, JsonNull -> absent += SyncedSettings.LIBRARY_PAGE_ARRANGEMENT
            else -> normalized.libraryPageArrangement?.let {
                named[SyncedSettings.LIBRARY_PAGE_ARRANGEMENT] = it.toJson().toString()
            }
        }
        when (val placement = raw.workSymbolPlacement) {
            null -> absent += "workSymbolPlacement"
            else -> WorkSymbolPlacement.knownStorage(placement)?.let { named["workSymbolPlacement"] = it }
        }
        when (val embedded = raw.useEmbeddedCoverArt) {
            null -> absent += "useEmbeddedCoverArt"
            else -> named["useEmbeddedCoverArt"] = embedded
        }
        // READ-10, iOS `applyNamedByRecency`: absent or null leaves the page turn (a reset only on
        // the sender's own stamp); a string this build does not know stays in the archive but is
        // not written; a present value that is not a string is unreadable, never a reset.
        when (val turn = raw.readerPageTurn) {
            null, JsonNull -> absent += SyncedSettings.READER_PAGE_TURN
            else -> io.github.cidy02.kudos.core.model.ReaderPageTurnStyle
                .knownStyle(pageTurnText(turn))
                ?.let { named[SyncedSettings.READER_PAGE_TURN] = it.storageValue }
        }
        val (extras, extrasFailed) = SyncedSettings.decodeExtras(raw.extras?.takeIf { it != JsonNull })
        return SyncedSettings.Incoming(
            named = named,
            absentOptional = absent,
            confirmBeforeDelete = normalized.confirmBeforeDelete,
            hideMatureContent = normalized.hideMatureContent,
            requireBiometricToReveal = normalized.requireBiometricToReveal,
            matureContentMode = normalized.matureContentMode,
            modifiedAt = SyncedSettings.decodeStamps(raw.modifiedAt as? JsonObject, now),
            extras = extras,
            // iOS `extrasIncomplete`: present but `null`, not an object, or with an unreadable entry.
            extrasIncomplete = extrasFailed || raw.extras == JsonNull
        )
    }

    /** iOS `archiveDate`: the copy's export time, which dates every value with no stamp of its own. */
    fun archiveDate(manifest: KudosBackupManifest): Instant? = SyncedSettings.parseDate(manifest.exportedAt)
}
