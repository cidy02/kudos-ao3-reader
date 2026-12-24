# READ-14: Honest reader fonts

Board row A-057. Branch `claude/android-parity-read-14`, cut from `claude/android-parity-wave2` at
`cabeab9f`.

## What changed and why

iOS offers eight built-in reader fonts (`ReaderFontOption.builtIns` in
`kudos-ao3-reader/Features/Reader/ReaderStyle.swift`): System, New York, Georgia, Palatino,
Times New Roman, Helvetica Neue, Avenir and Menlo. Android listed all eight by those names, but
none of the seven Apple fonts is on Android: the reader already drew each as its generic family
(`ReaderSettingsMapper.BUILT_IN_GENERIC_FAMILY`), so four rows looked the same as each other and
said they were fonts they weren't. "System" was worse: it sent no family at all, so the page
showed the book's own font (or Readium's old-style serif stack), while iOS always applies its
system UI font and the Customize Theme preview on Android already drew System as sans-serif.

The owner asked for permissive licences only and for no font file in this package, so this takes
the honest-names route. No font file is added.

- **Picker rows are Android's families.** `ReaderFontCatalog.builtIns` is now four rows: System,
  Serif, Sans Serif, Monospace. Each row covers the iOS ids Android draws with the same face
  (`ReaderFontOption.coversIds`): Serif covers `nyserif`, `georgia`, `palatino`, `times`; Sans
  Serif covers `helvetica`, `avenir`; Monospace covers `menlo`. All three lists use them: Settings ›
  Font and the reader's Display sheet (`ReaderFontSection`), the reader's own list when it has no
  font store, and Customize Theme › Font. Imported fonts are listed after them as before.
- **Stored ids stay as iOS writes them.** `ReaderFontCatalog.appleBuiltIns` keeps iOS's eight ids
  and names in iOS order; `builtInIds` (what `BackupValidator` keeps) is unchanged. A row shows as
  chosen when it covers the stored id, and a tap on that row stores the id that is already there
  (`ReaderFontOption.idToStore`), so an iPhone's Palatino reads as Serif on Android and is still
  Palatino on the iPhone after the reader taps Serif. Picked from another family, a row stores the
  first iOS id of its own family in iOS order (Serif → `nyserif`, Sans Serif → `helvetica`,
  Monospace → `menlo`, System → `system`). Nothing rewrites an id on its own.
- **One footnote says what Android shows.** Under each list (Android only; iOS lists the fonts
  themselves): "Android doesn't have Apple's fonts, so New York, Georgia, Palatino and Times New
  Roman show as Serif, Helvetica Neue and Avenir as Sans Serif, and Menlo as Monospace."
  (`ReaderFontCatalog.ANDROID_FONTS_FOOTNOTE`, `settings/ReaderFontsFootnote`). The Settings hub's
  Font value uses the row name ("Serif").
- **System reads as the system sans-serif.** `ReaderSettingsMapper` now gives every id a family,
  as iOS does: `system` (and `default`, blank or any id Android doesn't know) is `sans-serif`,
  following iOS `cssFamily: "-apple-system, system-ui, sans-serif"` and iOS
  `ReadiumReaderStyleMapper.fontFamily(for:)`, which always returns a family. An imported font
  whose file is gone also reads as System, as iOS `ReaderFontOption.current` falls back to System
  (it used to send no family). `ReaderThemePreview` uses the same mapping, so the preview and the
  page agree.
- **The Display sheet's check mark follows the stored id.** It used to compare rows with the
  page's preferences, which hold the mapped family ("serif") once the settings flow has run, so
  no row was checked after a built-in pick. It now reads `readerFontId` from the settings
  repository. `ReaderViewModel.setFontFamily` shows Android's family for a built-in at once
  instead of the raw id.

Files: `core/model/ReaderFontOption.kt`, `reader/settings/ReaderSettingsMapper.kt`,
`settings/SettingsPages2.kt` (`ReaderFontSection`, `ReaderFontsFootnote`),
`reader/ReaderScreen.kt` (`ReaderDisplaySheet`), `reader/CustomizeThemeSheet.kt`,
`reader/ReaderThemePreview.kt`, `reader/ReaderViewModel.kt`.

## Tests

- `ReaderFontSectionTest` (moved to the v2 Compose rule with `IdlingRoomExecutor`, per LESSONS):
  two new tests, one for the font-store list and one for the reader's built-in list. With
  `palatino` stored and the page's mapped preferences, each shows System, Serif, Sans Serif and
  Monospace, no Apple font name, and the footnote; Serif is the chosen row; a tap on Serif keeps
  `palatino`; then Sans Serif → `helvetica`, Serif → `nyserif`, Monospace → `menlo`, System →
  `system`.
- `ReaderFontHonestNamesTest` (new, JVM): the stored ids are iOS's eight in iOS order (iOS
  `ReaderFontOption.builtIns`); no row is named for an Apple font; each iOS id is covered by
  exactly one row and each row is one face; a tap keeps a covered id and otherwise stores the
  family's first id; imported fonts keep their own id and name; the footnote names every Apple
  font and row.
- `ReaderFontIdRoundTripTest` (new, JVM): every iOS built-in id survives
  `BackupValidator.normalizeSettings`, is taken by sync (`SyncedSettingsPayload.incoming`, iOS
  `skipsReaderFont` false), survives the backup mappers and `SettingsRepository`, and a tap on its
  own row stores it unchanged. This is the "ids unchanged" side of iOS
  `CustomFontBackupCompatibilityTests` (that suite's file checks are already mirrored by the
  existing font import tests and are unchanged here).
- `ReaderSettingsMapperTest`: new `systemAndUnknownIdsReadAsTheSystemSansSerif` (iOS
  `ReadiumReaderTests.builtInFontsKeepFallbacksAndImportedFontsInjectFontFace`, `system` →
  `-apple-system`) and `everyStoredIdReadsAsTheFamilyOfTheRowThatCoversIt`; the two built-in
  tests now loop over all eight stored ids; `fontDeclarationsStayStableAcrossEveryBuiltInChoice`
  expects `sans-serif` for System.
- Updated for the new names or System's family: `ReaderFontNameTest` ("Serif" for `georgia`),
  `SettingsSet1ParityTest.fontRowsHaveTheReaderFaceAndWriteTheExistingFontId` and
  `importedFontPreviewUsesTheInstalledTypeface` (row order and faces; on the flaky list, read its
  message if it fails), `ReaderHighlightEditorTest.sharedThemeSettingsApplyToTheOpenBookAndReset…`
  (System after a reset is `sans-serif`).

## Decisions (each reversible)

1. **Four rows, not eight relabelled ones.** Eight rows with four called "Serif" would be honest
   but useless. Reverse: list `appleBuiltIns` in the pickers with labels such as "Serif (Palatino
   on iPhone)".
2. **System is the system sans-serif, not the book's font.** iOS always applies its system font;
   Android's "System" showed the book's or Readium's serif. This changes what a default Android
   reader sees: books now open in the system sans-serif (as on iOS) instead of their own font.
   Reverse: in `ReaderSettingsMapper.fontFamily` return `null` for `system`/blank/`default`, and
   restore the null expectations in the mapper and highlight-editor tests.
3. **System and Sans Serif draw the same face on Android.** Both are `sans-serif` (Roboto on most
   phones). Sans Serif stays so that an Android reader can still choose the Helvetica family for
   their iPhone, and because the audit named the three generic families. Reverse: drop the Sans
   Serif row; `helvetica`/`avenir` would then show no chosen row (or map them to System's row).
4. **Which id a row stores from another family:** the first iOS id of that family in iOS order.
   Reverse: change `ReaderFontOption.id` of that row in `ReaderFontCatalog.builtIns`.
5. **An unknown id and a missing imported font read as System**, as iOS. They used to send the
   raw id (unknown built-in) or no family (missing import). Reverse: the two lines in
   `ReaderSettingsMapper.fontFamily`.
6. **Android-only footnote.** iOS has none because its rows are the real fonts. Reverse: remove
   the three `ReaderFontsFootnote()` / footnote uses.
7. **No other Android system faces.** Android also ships Roboto Condensed, Cutive Mono, Coming
   Soon and others, but none stands in for an Apple font and OEMs differ, so none is used.

## Apple fonts with no Android equivalent, and candidates for the owner

None of the seven Apple fonts has an equivalent on Android; each reads as a generic family. These
are possible stand-ins if the owner wants to bundle fonts later. **All unverified**: names and
licences are from memory, not from the font files, and need checking against each font's own
licence file before anything is bundled. The owner asked for permissive licences only; SIL OFL
fonts need the owner's decision.

| iOS font | Candidate | Licence (unverified) |
|---|---|---|
| New York | Source Serif 4; Literata | SIL OFL 1.1 |
| New York / Georgia | Charter (Bitstream Charter, or XCharter) | Bitstream Charter licence, permissive (check) |
| Georgia | Gelasio (metric-compatible with Georgia) | SIL OFL 1.1 |
| Palatino | TeX Gyre Pagella | GUST Font License (LPPL-based; check it fits "permissive") |
| Palatino | URW P052 (base 35) | AGPL-3.0 with font exception in some releases: likely copyleft, avoid unless confirmed otherwise |
| Times New Roman | Tinos (metric-compatible) | Apache-2.0 (Google's release; check the current one) |
| Times New Roman | Liberation Serif | SIL OFL 1.1 (2.x; older 1.x was GPL with exception) |
| Helvetica Neue | Arimo (metric-compatible with Arial) | Apache-2.0 (check as Tinos) |
| Helvetica Neue | Liberation Sans | SIL OFL 1.1 |
| Avenir | Nunito Sans; Mulish | SIL OFL 1.1 |
| Menlo | DejaVu Sans Mono (Menlo is derived from it) | Bitstream Vera licence plus public-domain changes, permissive (check) |
| Menlo | Cousine | Apache-2.0 (check as Tinos) |

For the owner's licence decision, a fact found while reading the repo: the APK already ships SIL
OFL fonts through dependencies (Readium's AccessibleDfA and iA Writer Duospace, and Liberation Sans
inside PdfBox-Android; see `docs/android/parity-reviews/NOTICES.md` and `READ-1.md`).

## Not checked here, and device-only checks

- No Android SDK in the session: nothing was compiled or run locally. CI is the only build.
- **Each choice on a phone:** System, Serif, Sans Serif and Monospace each render as named in the
  reader, and Serif looks different from Sans Serif and Monospace. Readium writes the family
  quoted (`--USER__fontFamily: "serif"`), which matches Android's `fonts.xml` family of that name
  through the WebView's font lookup; this was already how built-ins worked before this package,
  but was not checked on a device here.
- **The default change:** a book opened with System now shows the system sans-serif instead of
  its own font, on Pixel and on a Samsung (whose system font may differ from the WebView's
  sans-serif).
- Sync with an iPhone: choose Palatino on iOS, see Serif chosen on Android, tap Serif, and check
  the iPhone still shows Palatino; choose Sans Serif on Android and see Helvetica Neue on iOS.
- Footnote wrapping at large font scales in all three lists, and in the Customize Theme sheet.

## CI

Android workflow run 51648651805 on `84aa7e06` (the last commit touching `android/`): **success**.
Both jobs passed: "Build and unit tests" (`./gradlew build`: compile, unit tests, lint; BUILD
SUCCESSFUL in 21m 20s) and "Kokoro v1.0 variant". No test failed, flaky-listed ones included. The log
prints failures only, so per-test counts are not visible. Later commits change only this note.
