package io.github.cidy02.kudos.core.model

enum class ReaderMode(val storageValue: String) {
    Scroll("scroll"),
    Paged("paged");

    companion object {
        fun fromStorage(value: String?): ReaderMode {
            return entries.firstOrNull { it.storageValue == value } ?: Scroll
        }
    }
}

enum class ReaderThemeSetting(val storageValue: String) {
    Light("light"),
    Sepia("sepia"),
    Dark("dark"),
    /** True-black page chrome for AMOLED; matches app OLED / iOS ReaderTheme.oled. */
    Oled("oled");

    companion object {
        fun fromStorage(value: String?): ReaderThemeSetting {
            return entries.firstOrNull { it.storageValue == value } ?: Light
        }
    }
}

enum class AppThemeSetting(val storageValue: String) {
    Light("light"),
    Sepia("sepia"),
    Dark("dark"),
    Oled("oled"),
    System("system");

    companion object {
        fun fromStorage(value: String?): AppThemeSetting {
            return entries.firstOrNull { it.storageValue == value } ?: Light
        }
    }
}

enum class MatureContentMode(val storageValue: String) {
    Obscure("obscure"),
    Hide("hide");

    companion object {
        fun fromStorage(value: String?): MatureContentMode {
            return entries.firstOrNull { it.storageValue == value } ?: Obscure
        }
    }
}

enum class WorkSymbolPlacement(val storageValue: String, val title: String) {
    Beside("beside", "Beside the Title"),
    UnderTitle("underTitle", "Under the Title");

    companion object {
        val Default: WorkSymbolPlacement = UnderTitle

        fun fromStorage(value: String?): WorkSymbolPlacement =
            entries.firstOrNull { it.storageValue == value } ?: Default

        fun knownStorage(value: String?): String? =
            entries.firstOrNull { it.storageValue == value }?.storageValue
    }
}

data class ReaderSettings(
    val readerFontId: String = "system",
    val readerMode: ReaderMode = ReaderMode.Scroll,
    val readerTwoPage: Boolean = false,
    val readerCustomize: Boolean = false,
    val readerBoldText: Boolean = false,
    val readerFontPt: Double = 18.0,
    val readerLineHeight: Double = 1.65,
    val readerLetterSpacing: Double = 0.0,
    val readerWordSpacing: Double = 0.0,
    val readerMargin: Double = 28.0,
    val readerJustify: Boolean = false,
    val readerTheme: ReaderThemeSetting = ReaderThemeSetting.Light,
    val matchAppReaderTheme: Boolean = true,
    /** Exact reader paper colour from the custom well; device-local like iOS. */
    val readerCustomPaperHex: String? = null,
    /** iOS "keepScreenAwake" (KeepScreenAwake.swift): device-local, not in backups. */
    val keepScreenAwake: Boolean = false,
    /**
     * READ-18: iOS "Card at chapter ends" (`ReaderEndState.preferenceKey`,
     * `readerCardAtChapterEnds`), default on. Backed up and synced as an iOS extra.
     */
    val cardAtChapterEnds: Boolean = true,
    /**
     * iOS `readerPageTurn` (`ReaderPageTurnStyle.storageKey`), the raw stored string: null when
     * never chosen, so a backup omits it, and an unknown string is kept for the round trip.
     * Read the style through [pageTurnStyle].
     */
    val readerPageTurn: String? = null
) {
    /** The style the reader acts on: an absent or unknown string is Slide (iOS `stored(in:)`). */
    val pageTurnStyle: ReaderPageTurnStyle
        get() = ReaderPageTurnStyle.fromStorage(readerPageTurn)
}

/**
 * iOS `ReaderPageTurnStyle` (Features/Reader/ReaderStyle.swift): how a paged turn moves. Raw values
 * match iOS's, Curl included, so a choice made on iOS survives a sync and a backup here.
 */
enum class ReaderPageTurnStyle(val storageValue: String, val title: String) {
    None("none", "None"),
    Slide("slide", "Slide"),
    Fade("fade", "Fast Fade"),
    Curl("curl", "Curl");

    companion object {
        /** iOS `storageKey`. */
        const val STORAGE_KEY = "readerPageTurn"

        /** iOS `defaultStyle`: used when the key is absent or the stored string is not a case. */
        val Default: ReaderPageTurnStyle = Slide

        /**
         * iOS offers None, Slide, Fast Fade and Curl. Readium Kotlin has no curl renderer and this
         * build draws none, so Android's picker leaves Curl out (READ-10); a Curl chosen on iOS is
         * kept and shown, and reads as Slide here ([io.github.cidy02.kudos.reader.settings.ReaderPageTurnPolicy]).
         */
        val pickerCases: List<ReaderPageTurnStyle> = listOf(None, Slide, Fade)

        fun fromStorage(value: String?): ReaderPageTurnStyle = knownStyle(value) ?: Default

        /** The case [value] names, or null for an absent, empty or unknown string. */
        fun knownStyle(value: String?): ReaderPageTurnStyle? = entries.firstOrNull { it.storageValue == value }
    }
}

const val DefaultAccentColorHex = "#821019"
const val LegacyUnchosenAccentColorHex = "#990000"

fun isLegacyUnchosenAccentColorHex(hex: String?): Boolean =
    hex != null && hex.trim().equals(LegacyUnchosenAccentColorHex, ignoreCase = true)

/** Maps null, empty, and the pre-2026-10-29 #990000 default to AO3 Red #821019 on read. */
fun readingAccentColorHex(stored: String?): String {
    val trimmed = stored?.trim()
    return if (trimmed.isNullOrEmpty() || isLegacyUnchosenAccentColorHex(trimmed)) {
        DefaultAccentColorHex
    } else {
        trimmed
    }
}

data class AppSettings(
    val confirmBeforeDelete: Boolean = true,
    val showsZeroStats: Boolean = true,
    val keepsWorksYouRead: Boolean = false,
    /** iOS "downloadOnSubscribe": subscribing to a Library work without a copy downloads it. */
    val downloadOnSubscribe: Boolean = false,
    val appTheme: AppThemeSetting = AppThemeSetting.Light,
    val accentColorHex: String = DefaultAccentColorHex,
    /** Raw stored preference (or decoded backup key) so unchosen devices omit accentColorHex on export. */
    val storedAccentColorHex: String? = null,
    val workSymbolPlacement: WorkSymbolPlacement = WorkSymbolPlacement.Default,
    /** Raw stored choice; null means the default was never explicitly chosen. */
    val storedWorkSymbolPlacement: String? = null,
    /** Shared Reading queues setting; Work Detail uses it after Save for Later. */
    val autoPreserveSmallSeriesOnSaveForLater: Boolean = false,
    val autoPreserveSeriesWorkThreshold: Int = 5,
    /** The reader's Library shelf layout; null until chosen (or restored), which shows the default. */
    val libraryPageArrangement: LibraryPageArrangement? = null,
    /** iOS `useEmbeddedCoverArt`: show author-embedded EPUB art on covers when present (default true). */
    val useEmbeddedCoverArt: Boolean = true,
    /** Raw stored preference; null when never explicitly written (omitted on backup export). */
    val storedUseEmbeddedCoverArt: Boolean? = null
) {
    val chosenAccentColorHex: String?
        get() = storedAccentColorHex ?: accentColorHex.takeIf {
            !it.equals(DefaultAccentColorHex, ignoreCase = true)
        }

    val backupWorkSymbolPlacement: String?
        get() = storedWorkSymbolPlacement

    val restorableWorkSymbolPlacement: String?
        get() = WorkSymbolPlacement.knownStorage(storedWorkSymbolPlacement)

    val backupUseEmbeddedCoverArt: Boolean?
        get() = storedUseEmbeddedCoverArt ?: if (!useEmbeddedCoverArt) false else null
}

data class PrivacySettings(
    val hideMatureContent: Boolean = true,
    val matureContentMode: MatureContentMode = MatureContentMode.Obscure,
    val requireBiometricToReveal: Boolean = false
)

data class SyncSettings(
    val folderUri: String? = null,
    val isEnabled: Boolean = false,
    val lastSyncAt: java.time.Instant? = null,
    /** Device-local sync failure; excluded from backup settings. */
    val lastError: String? = null,
    /** Digest of the manifest this device last wrote to the folder with nothing outstanding. */
    val lastManifestDigest: String? = null,
    val hasPendingChanges: Boolean = false
)

data class KudosSettings(
    val reader: ReaderSettings = ReaderSettings(),
    val app: AppSettings = AppSettings(),
    val privacy: PrivacySettings = PrivacySettings(),
    val sync: SyncSettings = SyncSettings()
) {
    companion object {
        val Defaults = KudosSettings()
    }
}
