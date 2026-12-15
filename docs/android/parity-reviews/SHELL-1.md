# SHELL-1 — Design tokens foundation (T-641, T-419, accents, washes, semantic colours)

Branch `claude/android-parity-shell-1`, based on `claude/android-parity-merge` at 81812d76.

## What changed and why

iOS files followed (values taken from code, not docs): `AppThemeSurface.swift`
(T-641 canvas, card, separator and ink tokens), `AccentInk.swift` (`legible(on:)`, `readable(on:)`),
the `AppAccent` model (seven accents with dark and sepia ink steps), `ThemeManager`
(`readingAccentHex`, `defaultAccentHex`, `accentInk(for:)`), `SubjectWashGeometry`,
`SubjectPalette` (kicker ink, Sepia accent), `CoverArt.hsl`, `SemanticThemeColors.swift`, and the
REDESIGN_DECISIONS rows T-641, T-419 and T-459.

- **Theme canvas and cards (T-641).** `ReaderTheme.cardBackdrop` / `cardSurface` now match iOS
  `appBaseBackground` / `appElevatedBackground`: Light #F2F2F7 / white, Sepia #FBF0D9 / #F1E3C5,
  Dark #16161B / #222228 (was #0B0B0D canvas), OLED black / #1C1C1E. `SurfaceDark` is now #16161B
  and `SurfaceDarkElevated` #222228, so the reader's Dark page and the app canvas share one token,
  as on iOS. New `contentBackdrop` (white on Light, else canvas), `subjectPanelFill`
  (elevated surface, glass fallback) and `accessibleSegmentFill` (accent ink lifted to 3:1 on the card).
- **Inks and separators.** `primaryInk` Sepia #2E241B / Dark-OLED #F2F2F7, `secondaryInk`
  Sepia #6B645A / Dark-OLED #AEAEB2, separator Sepia #3C280A at 14 %, Dark/OLED white at 10 %.
  The Sepia and Dark Material schemes are built from these tokens (`sepiaScheme`, `darkFamilyScheme`).
- **Seven accents (T-419).** `AppAccents` adds Sepia Brown (#9A6732) and carries each accent's dark
  ink and sepia ink step: AO3 Red dark ink #FF7A70 (was wrong), Deep Teal sepia #0F656E,
  Ochre sepia #854E00, Sepia Brown dark #D4A16A / sepia #7D5328. Stored values are unchanged
  fill hexes, so `accentColorHex` backups round-trip with iOS.
- **Sepia honours the chosen accent; legacy default kept.** As on iOS `readingAccentHex`, an unset
  accent or the legacy #990000 resolves to #990000 on Sepia and #821019 elsewhere; any other stored
  accent is used on every theme, Sepia included (Sepia used to force brown). `accentInk` follows iOS:
  Dark/OLED use the named accent's dark ink (legacy red takes AO3 Red's), Sepia the sepia step,
  custom colours are lifted with `readable(on:)`. Malformed hexes fall back to the theme default.
- **Screen wash.** `SubjectWashGeometry` ports iOS: stops at 0, .35, .65, 1 with per-theme opacities
  (Light .20/.12/.05/0, Sepia .14/.10/.05/0, Dark .36/.24/.12/0, OLED .40/.28/.14/0) applied to a
  single colour (picked colour, or hsb(hue, .72, .52)), ending transparent. The old multi-colour stops
  and theme-independent strength are gone.
- **Kicker ink.** New `SubjectPalette.kickerInk`: Light = accent; Sepia hsl(hue, .43, .30) and
  Dark/OLED hsl(hue, .60, .65), each made legible on the card. Sepia subject accent is now made
  legible on the card too (yellow hues used to fail). Added `hsl()` and `Color.legibleOn()` ports.
- **Semantic colours.** New `ui/theme/SemanticColors.kt` (`SemanticColors.of(theme)`, also
  `KudosTokens.semantic`) with iOS error, favorite and success per theme; exclude = error,
  include = success.

## Tests added (iOS tests mirrored)

- `ui/theme/ThemeTest.kt` — rewritten: canvas/card/ink/separator per theme pinned to iOS hexes and
  4.5:1 text contrast on canvas and card (`ReaderThemeTests.darkAppBackgroundReusesReaderBackgroundToken`,
  `appCanvasCardsAndInkMatchTheThemesBoard`, `lightHasNoCustomAppSurfaces`,
  `appTextClearsFourPointFiveToOneOnCanvasAndCards`); per-theme default and legacy #990000 on Sepia,
  seven accents with fill/dark/sepia steps and their contrast, custom colour lift on the new Dark
  canvas, picker for malformed hexes (`AccentInkTests.unchosenAccentUsesTheThemesBoardRedInk`,
  `sepiaDefaultAccentUsesBoardRedInkOnIndependentDarkPaper`, `eachNamedAccentKeepsItsFillAndDarkAndSepiaSteps`,
  `everyNamedAccentClearsContrastOnSepiaDarkAndFill`, `readableWhiteMixRoundsToTheFirstLegibleByteStep`,
  `aMalformedStoredHexSelectsThemeDefaultInThePicker`); semantic colours per theme
  (`ReaderThemeTests.includeColorDiffersFromExcludeColorOnEveryTheme` plus `SemanticThemeColors` values);
  segment fill 3:1.
- `ui/subject/SubjectPaletteTest.kt` — wash stop positions, per-theme opacities and transparent end
  (`SubjectPaletteTests.bothPathsUseTheSameStopPositions`, `theWashEndsTransparentOnBothPaths`,
  `pickedAndDerivedWashesReachTheBoardStops`), kicker ink and legibility
  (`boardKickerTonesKeepTheSubjectHue`, `yellowOnSepiaAndBlueOnDarkKeepSmallLabelsLegible`,
  `sepiaSubjectAccentTextClearsContrastForYellowHues`), `hsl` / `legibleOn` against iOS values,
  controls use the chosen accent on every theme including Sepia
  (`AccentInkTests.sepiaFollowsStoredPlumAO3RedAndSepiaBrown`), seven named accents.
- `app/Parity3hkThemeTest.kt` — (`AccentInkTests.unchosenAccentUsesTheThemesBoardRedInk` through the theme) Sepia applies the chosen accent and keeps #990000 when unchosen,
  through `KudosTheme` (primary, palette tint, `ActiveAppAccent`, canvas and ink).
- Adjusted existing expectations: `reader/CustomizeThemeSheetTest.kt` (Sepia now uses the chosen
  accent), `reader/readium/ReadiumSettingsAdapterTest.kt` (Dark page #16161B).

## Decisions (and how to reverse them)

1. **`KudosTheme` takes the raw stored choice.** `accentColorHex` is now nullable and is resolved per
   theme inside `KudosTheme`; a new `ActiveAccentChoice` global lets `SubjectPalette` resolve it for the
   current theme. `app/KudosApp.kt` (not owned by this package) still passes the resolved
   `settings.app.accentColorHex`, so until it passes `settings.app.chosenAccentColorHex` an unchosen
   user on Sepia sees AO3 Red #821019 instead of iOS's #990000. One-line follow-up; to reverse the
   design, pass the resolved hex and drop `ActiveAccentChoice`.
2. **Removed `Ao3RedDark`, `SepiaTint`, `SuccessGreen`, `ColorTokens`** (no remaining callers;
   `SuccessGreen` replaced by `SemanticColors.success`). Restore from 81812d76 if needed.
3. **`KudosTokens.panelFill` = `subjectPanelFill`** (elevated surface) and `formSheetGround` = canvas,
   matching iOS form sheets. Reverse in `KudosTokens.of`.
4. **Tertiary ink on Sepia/Dark/OLED = secondary ink**, as iOS uses `appSecondaryInk` there.
5. **Light Material scheme and Dark/OLED `surfaceContainer*` left as they were** (Material defaults),
   to keep this package to tokens; SHELL-2 or the screens can map them if a screenshot shows a gap.
6. **`favoriteGold` (#FFC107) kept** for existing call sites; new code should use `semantic.favorite`.
7. **`AppAccents.pickerHex` takes the theme** (defaults to Light) so the picker can show #990000 on Sepia.

## Follow-ups outside this package

- `app/KudosApp.kt:206` — pass `settings.app.chosenAccentColorHex` (decision 1).
- `web/BrowserThemeStyle.kt:182` (and `BrowserThemeStyleTest`) and `settings/SettingsPages.kt:259`
  still hard-code Dark #16161A; iOS is #16161B (use `SurfaceDark`).
- Settings accent picker has no Sepia "Default accent colour" swatch (iOS `AccentColourPicker.Selection`).
- `reader/ReaderScreen.kt` (`readerChromeTokens`) and `reader/CustomizeThemeSheet.kt` parse the stored
  hex directly, so a stored legacy #990000 reads as AO3 Red there; use `accentColorFor(stored, theme)`.
- `ui/subject/SubjectComponents.kt` (SHELL-2) draws the wash over `cardBackdrop`; iOS draws it over
  `contentBackdrop` (white on Light).
- Call sites using `favoriteGold` or raw red/green should move to `KudosTokens.semantic`.

## Not checked here / device-only

- No local Android SDK: nothing was built or run locally; `sh android/Scripts/check-invariants.sh` passes.
- Side-by-side screenshots against iOS for all four themes, accent ink contrast on real panels, and a
  restored backup with legacy #990000 on Sepia need a device.

## CI

Android run 49203260866 at 89c73d25: **failed with the base failures only** — the test source
compile error in `backup/streaming/ManifestStagingTest.kt:66–67` (also on the base run 49199914550)
and the `lintDebug` errors starting at `support/ShakeDetector.kt` (19 errors, same count as base).
Main sources compile and no compiler error points at this package's files, but because the unit-test
compile step fails on the base file, no unit tests (including this package's) ran in CI.
CI workflow run 49203260904: success.
