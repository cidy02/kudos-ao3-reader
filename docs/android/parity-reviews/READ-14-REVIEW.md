# Adversarial review: READ-14 (A-057) honest reader fonts

Branch `claude/android-parity-read-14`, head `f4ce48b3`, base `cabeab9f`. Reviewed `git diff cabeab9f HEAD`
(15 files) against the tree, iOS sources and the Readium 3.3.0 navigator sources. The builder's note
(`docs/android/parity-reviews/READ-14.md`) was treated as a claim. Nothing was compiled or run (no Android SDK).

## Verdict: LAND

No P1 or P2. Stored ids are not rewritten on any automatic path. A tap on the row that covers the stored id keeps it
in all three pickers. iOS really does force its system font, so the new System default matches iOS. The P3s below
are a one-frame window, test gaps and doc slips. They can go in a follow-up.

## Findings

### P3-1: the Display sheet uses the page's family as the font id for its first frame

`android/app/src/main/java/io/github/cidy02/kudos/reader/ReaderScreen.kt:1380-1381`

- **Mechanism:** `storedSettings` comes from `settingsRepository.settings.collectAsState(initial = null)`. That is a cold
  `dataStore.data.map` (`SettingsRepository.kt:102`), so every time the sheet opens, the first composition has `null`.
  `currentFontId` then falls back to `preferences.fontFamily`. After READ-14 that value is always a mapped family
  (`"serif"`, `"sans-serif"`, `"monospace"`), never an iOS id.
- **Failure scenario:** the stored font is `palatino` (chosen on an iPhone). The user opens Display & Themes. On the
  first frame no row has a check mark. A tap on Serif before the DataStore value arrives calls `idToStore("serif")`.
  No row covers `"serif"`, so the tap stores `"nyserif"`, and the iPhone switches to New York although the user tapped
  the row that was already theirs.
- **Severity:** low. The window is about one frame while the sheet animates in. It does make the "never rewritten
  unless the user taps a different row" claim not quite true, and the check mark flickers on open.
- **Fix:** pass the stored `readerFontId` down from the view model's state, or `stateIn` the settings flow. At the
  least, don't use the page family as the fallback id: fall back to `"system"` and ignore taps until the value is there.

### P3-2: tests that stay green with parts of the feature reverted

- `android/app/src/main/java/io/github/cidy02/kudos/reader/CustomizeThemeSheet.kt:160`: no test covers Customize
  Theme › Font with an iOS id stored. Changing `option.idToStore(reader.readerFontId)` back to `option.id` (so a
  Serif tap turns palatino into nyserif) breaks nothing: `CustomizeThemeSheetTest` and `Brief3hbContentTest` only
  open the list.
- `android/app/src/main/java/io/github/cidy02/kudos/reader/ReaderViewModel.kt:936-945`: `setFontFamily` has no test.
  `ReaderFontSectionTest` replaces `onFontFamilyChange` with its own lambda. If the view model stored `shown`
  (`"serif"`) instead of `id`, the stored value would be one that `BackupValidator` normalises to `"system"`, and CI
  would stay green.
- `android/app/src/test/java/io/github/cidy02/kudos/reader/ReaderFontSectionTest.kt:192,204`: the check-mark
  assertions only run with a font store. The list without a store shows its check as an `Icon` and is never asserted.
  The id path there is still covered, because a broken `currentFontId` would store `nyserif` first. This branch isn't
  reached in production (`AppNavHost` always passes `container.customFontRepository`), so the risk is low.
- `android/app/src/test/java/io/github/cidy02/kudos/settings/SettingsSet1ParityTest.kt:122,132` still passes the
  literal `"Menlo"` as the hub's font name, a value `ReaderFontCatalog.name` can no longer return. The test is
  harmless but out of date.

### P3-3: a KDoc left behind by the new composable

`android/app/src/main/java/io/github/cidy02/kudos/settings/SettingsPages2.kt:604-614`

The old `/** Same platform family the reader uses for each existing portable font ID. */` now sits above
`ReaderFontsFootnote`'s own KDoc. `settingsBuiltInFontFamily` lost its doc, and the orphaned comment describes the
wrong function. Docs only.

### P3-4: the wrong iOS test is named as the source for the round trip

`android/app/src/test/java/io/github/cidy02/kudos/backup/ReaderFontIdRoundTripTest.kt:17-19`, and the builder's note under
Tests.

iOS `KudosTests/CustomFontBackupCompatibilityTests.swift` only checks font file import: a real font is accepted; a
wrong container, an oversized file, bytes that aren't a font and a path in the name are refused, each with an
explanation. It says nothing about reader font ids surviving a backup. The behaviour tested holds, but the citation
is wrong. Better sources are `KudosBackup.swift`'s normalisation and `ReaderFontOption.builtIns`.

## Checked and holds

- **Stored ids are never rewritten automatically.** `builtInIds` is still iOS's eight
  (`ReaderFontOption.kt:42`), so `BackupValidator.normalizeReaderFontId` (`BackupValidator.kt:360-372`) behaves as
  before. `SyncedSettingsPayload.kt:26` applies `readerFontID` only when normalisation left it unchanged. There are
  five writers of `ReaderFontId`:
  - user taps (`SettingsPages2.kt:425`, `CustomizeThemeSheet.kt:161`, `ReaderViewModel.kt:944`);
  - an import selecting the new font (`CustomFontRepository.kt:101`);
  - deleting the selected font, which writes `"system"` (`CustomFontRepository.kt:118`);
  - `resetReaderTheme`, which writes `"system"`, as iOS's reset does (`SettingsRepository.kt:412`).

  No save, sync merge, restore or migration rewrites palatino, avenir, georgia or times.
- **A tap on the covering row keeps the id.** `isChosen` and `idToStore` (`ReaderFontOption.kt:18-21`) are used by
  every picker: `ReaderFontSection` (Settings › Font and the reader with a store), the reader's own list and Customize
  Theme. Each iOS id is covered by exactly one row. A pick from another family stores that family's first iOS id.
- **Custom fonts.** Imported rows cover only their own `selectionId`. `name()` and `isChosen` match it exactly.
  Nothing automatic overwrites a custom id; System is written only when that font is deleted or the theme is reset.
  An unknown or missing id shows no check mark and is named System. iOS does the same
  (`Settings/SettingsView.swift:590`, where the check mark is `option.id == fontID`).
- **iOS System forces the system font.** `ReadiumReaderView.swift` `readiumFontFamily` always passes
  `ReadiumReaderStyleMapper.fontFamily(for: ReaderFontOption.current(...))`. System's family is `"-apple-system"`,
  with fallbacks `system-ui, sans-serif` (`KudosTests/ReadiumReaderTests.swift:230-233`).
  `ReadiumReaderStyleMapper.swift:59-60` always sets `publisherStyles: false`, and the iOS comment says System is
  explicit because Readium's default family is serif. Android's old `null` showed the book's font or Readium's
  default, which was the divergence. The new `"sans-serif"` is parity.
- **Readium keys.** In Readium 3.3.0 `EpubSettings.update`, `fontOverride = (fontFamily != null || textNormalization)`,
  so a family other than `null` is required to override the book's fonts. The mapper always sends
  `publisherStyles = false`, and the adapter passes it through (`ReadiumSettingsAdapter.kt:55,58`).
- **The navigator isn't rebuilt.** Font declarations stay the same across built-in picks, and
  `ReadiumNavigatorHost.kt:169` keys the fragment factory on them. Readium's "Check failed." crash on a family with no
  face can't happen, because only fonts with a file are declared.
- **Preview and page agree.** `ReaderThemePreview.kt:14` and the mapper share `builtInFamily`. Settings row faces:
  `settingsBuiltInFontFamily("system")` is now `SansSerif` (it was `Default`).
- **Case.** `builtInFamily` lowercases but `isChosen` and `name` don't. A mixed-case id can't reach the store, because
  backup and sync normalise to the exact ids, so this is unreachable.
- **Other callers.** Every caller of `ReaderFontCatalog.builtIns`, `name`, `options`, `BUILT_IN_GENERIC_FAMILY` and
  `setFontFamily` was found with grep and read. No main code assumed the eight rows or a `null` family
  (`ReaderSpeechController` and `SettingsListeningPage` use `ReaderPreferences()` only for speech).
- **Per-work overrides.** There is no per-work font or theme override in the reader. The Display sheet, Customize
  Theme and Settings all read and write the one `readerFontId`.

## Owner calls (not defects)

- **The default page changes for every Android reader.** Books with System chosen now open in the system sans-serif
  instead of their own CSS font. iOS supports this as parity (see above), but readers will notice it.
- **System and Sans Serif draw the same face** (Roboto on most phones). A tap between them changes nothing on screen,
  but it changes what the iPhone shows (`helvetica` there is Helvetica Neue).

## Caveats (not verified)

- **Readium quotes the family.** In Readium 3.3.0, `Properties.kt` `String.toCss` wraps every family in quotes, so
  the page gets `--USER__fontFamily: "sans-serif"`. In CSS a quoted generic name is a family name, not the generic
  keyword. On Android it should still resolve, because `fonts.xml` has families literally named `sans-serif`, `serif`
  and `monospace`. Serif and Monospace already worked this way before READ-14, but now every reader on the default
  setting depends on it. It needs a device check, including a Samsung phone with a custom system font. If the name
  doesn't match, the WebView's standard font would be used.
- Runtime timing of the P3-1 window (how many frames until the DataStore value arrives) was not measured.
- CI result (run 51648651805, green) is from the builder's note and wasn't checked from here.
