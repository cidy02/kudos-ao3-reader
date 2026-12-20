package io.github.cidy02.kudos.core.model

data class BackupSettings(
    val readerFontID: String = "system",
    val readerMode: String = ReaderMode.Scroll.storageValue,
    val readerTwoPage: Boolean = false,
    val readerCustomize: Boolean = false,
    val readerBoldText: Boolean = false,
    val readerFontPt: Double = 18.0,
    val readerLineHeight: Double = 1.65,
    val readerLetterSpacing: Double = 0.0,
    val readerWordSpacing: Double = 0.0,
    val readerMargin: Double = 28.0,
    val readerJustify: Boolean = false,
    val confirmBeforeDelete: Boolean = true,
    val hideMatureContent: Boolean = true,
    val matureContentMode: String = MatureContentMode.Obscure.storageValue,
    val requireBiometricToReveal: Boolean = false,
    val appTheme: String = AppThemeSetting.Light.storageValue,
    val readerTheme: String = ReaderThemeSetting.Light.storageValue,
    val matchAppReaderTheme: Boolean = true,
    val accentColorHex: String? = null,
    val workSymbolPlacement: String? = null,
    val autoPreserveSmallSeriesOnSaveForLater: Boolean = false,
    val autoPreserveSeriesWorkThreshold: Int = 5,
    /** Null when absent or malformed: a restore then leaves the local layout (iOS 557b0d18). */
    val libraryPageArrangement: LibraryPageArrangement? = null,
    /** Null when absent in older archives: a restore then leaves the local preference untouched. */
    val useEmbeddedCoverArt: Boolean? = null,
    /** iOS `readerPageTurn`: the raw stored string, null when never chosen (left out of a backup). */
    val readerPageTurn: String? = null,
    /**
     * iOS `modifiedAt` (T-541): this device's real edit time for each synced setting, filled by
     * a capture. Not read back from an archive here: a restore reads the manifest's own copy.
     */
    val modifiedAt: Map<String, java.time.Instant> = emptyMap(),
    /** iOS `extras` (T-541): the stored values of the extra keys this build holds, as iOS writes them. */
    val extras: Map<String, kotlinx.serialization.json.JsonElement> = emptyMap()
) {
    fun toSettings(): KudosSettings {
        return KudosSettings(
            reader = ReaderSettings(
                readerFontId = readerFontID,
                readerMode = ReaderMode.fromStorage(readerMode),
                readerTwoPage = readerTwoPage,
                readerCustomize = readerCustomize,
                readerBoldText = readerBoldText,
                readerFontPt = readerFontPt,
                readerLineHeight = readerLineHeight,
                readerLetterSpacing = readerLetterSpacing,
                readerWordSpacing = readerWordSpacing,
                readerMargin = readerMargin,
                readerJustify = readerJustify,
                readerTheme = ReaderThemeSetting.fromStorage(readerTheme),
                matchAppReaderTheme = matchAppReaderTheme,
                readerPageTurn = readerPageTurn
            ),
            app = AppSettings(
                confirmBeforeDelete = confirmBeforeDelete,
                appTheme = AppThemeSetting.fromStorage(appTheme),
                accentColorHex = readingAccentColorHex(accentColorHex),
                storedAccentColorHex = accentColorHex,
                workSymbolPlacement = WorkSymbolPlacement.fromStorage(workSymbolPlacement),
                storedWorkSymbolPlacement = workSymbolPlacement,
                autoPreserveSmallSeriesOnSaveForLater = autoPreserveSmallSeriesOnSaveForLater,
                autoPreserveSeriesWorkThreshold = autoPreserveSeriesWorkThreshold,
                libraryPageArrangement = libraryPageArrangement,
                useEmbeddedCoverArt = useEmbeddedCoverArt ?: true,
                storedUseEmbeddedCoverArt = useEmbeddedCoverArt
            ),
            privacy = PrivacySettings(
                hideMatureContent = hideMatureContent,
                matureContentMode = MatureContentMode.fromStorage(matureContentMode),
                requireBiometricToReveal = requireBiometricToReveal
            )
        )
    }

    companion object {
        fun fromSettings(settings: KudosSettings): BackupSettings {
            return BackupSettings(
                readerFontID = settings.reader.readerFontId,
                readerMode = settings.reader.readerMode.storageValue,
                readerTwoPage = settings.reader.readerTwoPage,
                readerCustomize = settings.reader.readerCustomize,
                readerBoldText = settings.reader.readerBoldText,
                readerFontPt = settings.reader.readerFontPt,
                readerLineHeight = settings.reader.readerLineHeight,
                readerLetterSpacing = settings.reader.readerLetterSpacing,
                readerWordSpacing = settings.reader.readerWordSpacing,
                readerMargin = settings.reader.readerMargin,
                readerJustify = settings.reader.readerJustify,
                confirmBeforeDelete = settings.app.confirmBeforeDelete,
                hideMatureContent = settings.privacy.hideMatureContent,
                matureContentMode = settings.privacy.matureContentMode.storageValue,
                requireBiometricToReveal = settings.privacy.requireBiometricToReveal,
                appTheme = settings.app.appTheme.storageValue,
                readerTheme = settings.reader.readerTheme.storageValue,
                matchAppReaderTheme = settings.reader.matchAppReaderTheme,
                // Omit when the device has no stored accent, matching KudosBackup.swift.
                accentColorHex = settings.app.chosenAccentColorHex,
                workSymbolPlacement = settings.app.backupWorkSymbolPlacement,
                autoPreserveSmallSeriesOnSaveForLater =
                    settings.app.autoPreserveSmallSeriesOnSaveForLater,
                autoPreserveSeriesWorkThreshold = settings.app.autoPreserveSeriesWorkThreshold,
                libraryPageArrangement = settings.app.libraryPageArrangement,
                useEmbeddedCoverArt = settings.app.backupUseEmbeddedCoverArt,
                readerPageTurn = settings.reader.readerPageTurn
            )
        }
    }
}
