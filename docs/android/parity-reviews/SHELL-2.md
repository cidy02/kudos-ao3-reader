# SHELL-2 — Shared components: shape and space (T-484), Kudos button (T-485), type roles

Branch `claude/android-parity-shell-2`, based on `claude/android-parity-wave0` at 5ff19405.

## What changed and why

iOS files followed (values from code): `UIComponents/SubjectSurface.swift` (`SubjectMetrics`,
`SubjectChip`, `SubjectKicker`, `SubjectPanelBackground`, `SubjectWash`, `SubjectPageHeading`,
`SubjectPageFact`, `SubjectHeadingScrollCollapse`), `CapsuleButtonStyle.swift` (`KudosButtonStyle`),
`SubjectStateBadge.swift`, `SubjectScreen.swift` / `AppThemeSurface.swift` (screen roles and
grounds), `MinimumHitTarget.swift`, `AccessibilitySoftBreak.swift`, `FlowLayout.swift` and
`MediaBrowserView.swift` (`CappedFlowLayout`), `GlassFieldBar.swift`, `SubjectForm.swift`,
`CancellableRefresh.swift`, and REDESIGN_DECISIONS rows T-481, T-483, T-484, T-485, T-545, T-641.

- **Shape and space (T-484).** `SubjectMetrics` is now iOS's: gutter 16 everywhere, corner 16 for
  every card, tile, panel and hero, section spacing 26, chrome button 34. Chips and buttons are
  capsules (`capsuleShape`) and take the card corner at accessibility text sizes
  (`controlShape(isAccessibilitySize)`, `subjectControlShape()`), where their label can wrap.
  The old names stay as aliases of the one number (`headerGutter` and `panelGutter` were 26 and
  22, `heroRadius` 18, `panelRadius` 14, `chipRadius` 8), so every screen using them moves to
  T-484 now without a call-site change. `chipRadius` = 16 draws a capsule on a one-line chip,
  because Compose clamps a corner to half the shorter side as SwiftUI does.
- **Chips.** `SubjectChip`: neutral, tinted and dashed chips are capsules, card corner at
  accessibility sizes; the pill is always a capsule (iOS). A tag's label takes three lines at
  accessibility sizes (iOS `lineLimit(3)`; was unlimited). The tinted fallback (no palette) uses
  iOS's 16 %/40 % on light themes, 24 %/50 % on dark. `MetadataChip` uses the control shape.
  `SubjectStateBadge` and the kicker rule are capsules.
- **Wash over the content ground (SHELL-1 / WAVE0 follow-up).** `Modifier.subjectWash` now draws
  over `contentBackdrop` (white on Light, the canvas elsewhere), as iOS `SubjectWash` does; it drew
  `cardBackdrop` (#F2F2F7 on Light). Two sheet tests that pinned the old ground now expect
  `contentBackdrop` (`Parity3hfSheetsTest.checkWash`, `Parity3heSheetsTest` queue wash).
- **Panels.** `Modifier.subjectPanel` fills with `subjectPanelFill` (the card tone on Sepia, Dark
  and OLED; Light's 9 % glass, unchanged) under the 13 % hairline, as iOS `SubjectPanelBackground`;
  it was 9 % glass on every theme. New `showsHairline` parameter (default on). Default corner 16.
- **Kicker ink.** `SubjectKicker` text and rule use `palette.kickerInk` (SHELL-1's legible text tone
  of the hue on Sepia, Dark and OLED; the accent on Light), not the fill accent.
- **KudosButton (T-485, I-9; new `ui/components/KudosButton.kt`).** One button with `Primary`
  (accent fill, black-or-white label), `Secondary` (neutral grey, iOS `tertiarySystemFill`,
  primary ink; T-545 keeps the accent for one action), `SecondaryCircle` (icon-only neutral
  circle) and `OnGradient` (white, accent label); sizes `Regular` 44 and `Confirm` 50 minimum
  heights; `dense` (subheadline, side padding 10); `destructive` (system red role); disabled fades
  the whole button (0.45, 0.7 on Sepia). Drawn as Material buttons (owner decision: tonal accented
  Material buttons), so ripple, focus and touch target are Android's. `EmptyStateCard` /
  `ErrorStateCard` actions use it (primary + secondary), in a flow row so two wide labels wrap.
- **Type roles (new `KudosType` in `ui/theme/Type.kt`).** iOS text styles at their default sizes,
  in sp: largeTitle 34/41, title1 28/34, title2 22/28, title3 20/25, headline 17/22 semibold, body
  17/22, callout 16/21, subheadline 15/20, footnote 13/18, caption1 12/16, caption2 11/13; helpers
  `bold()`, `weight()`, `monospacedDigit()`. Material's `KudosTypography` is unchanged.
- **Page heading (T-481; new `ui/subject/SubjectPageHeading.kt`).** `SubjectPageHeading` (optional
  fandom kicker or overline, a large bold heading, a subtitle that keeps a trailing view on its line
  only when both fit, else stacks), `SubjectPageFact` (the fact line under a bar title),
  `SubjectHeadingScrollCollapse` (44/28 hysteresis, 0.92 scale, 12..50 fade; no scale with
  animations off) with `LocalSubjectHeadingScrollOffset` and `Modifier.subjectOwnHeadingScrollEffect()`,
  `SubjectScreenRole` / `AppScreenSurfaceRole` / `ReaderTheme.screenBackdrop(role)`, and
  `AccessibilitySoftBreak.opportunities()`. `SubjectHeaderBlock` is marked retired in its KDoc.
- **CappedFlowRow (new `ui/components/CappedFlowRow.kt`).** Port of iOS `CappedFlowLayout`: chips
  flow up to `maxRows`, those that do not fit are not placed, a trailing "+N"/"more" view takes
  the last row's end (or a row of its own), `onFit` reports how many fit. `AccessibilityChipRail`:
  a wrapping flow at accessibility sizes, a horizontal scroller otherwise.
- **GlassFieldBar.** Capsule, 17sp body text, accent cursor, no capitalisation or autocorrect, 120
  to 680 wide, 6 vertical padding, new `focusOnOpen`.

## Public API for wave 1 (keep stable)

- `SubjectMetrics.{gutter, sectionSpacing, cornerRadius, capsuleShape, cardShape, controlShape(), chromeButton}`;
  `subjectControlShape()`; `isAccessibilityFontScale(fontScale)` and `isAccessibilityFontScale()`.
- `KudosButton(onClick, modifier, variant, size, dense, destructive, enabled, accessibilityLabel) { … }`
  and `KudosButton(text, onClick, …)`; `KudosButtonVariant`, `KudosButtonSize`, `KudosButtonDefaults`.
- `KudosType.<role>`, `TextStyle.bold()/weight()/monospacedDigit()`.
- `SubjectPageHeading(title, …, subtitle, trailing)`, `SubjectPageFact(text, …)`,
  `LocalSubjectHeadingScrollOffset`, `rememberSubjectHeadingScrollOffset(LazyListState | ScrollState)`,
  `Modifier.subjectOwnHeadingScrollEffect()`, `SubjectScreenRole`, `ReaderTheme.screenBackdrop()`.
- `CappedFlowRow(maxRows, …, onFit, trailing) { … }`, `CappedFlow.arrange(...)`, `AccessibilityChipRail`.
- `subjectChipShape(style, isAccessibilitySize)`, `SubjectChipAccessibilityLines`,
  `Modifier.subjectPanel(cornerRadius, isFilled, showsHairline)`, `GlassFieldBar(…, focusOnOpen)`.

## Tests added (iOS tests mirrored)

- `ui/subject/SubjectMetricsTest.kt` (JVM): `ShapeAndSpaceTokensTests`, `SubjectScreenRoleTests`,
  `SubjectHeadingScrollCollapseTests`, the soft-break case of `HomeAccessibilityLayoutTests`, chip
  shape by style and size, one-word title minimum, type role sizes.
- `ui/components/CappedFlowRowTest.kt`: `CappedFlowLayoutTests` plus a composed row (three of five
  chips fit, "more" on the last row's end).
- `ui/components/KudosButtonTest.kt`: `KudosButtonStyleTests` (sizes, variants, colours, disabled
  opacity, padding, label) plus composed buttons (50/44 minimum heights, circle square with its
  TalkBack label, disabled not clickable).
- `ui/subject/SubjectComponentsShell2Test.kt` (Robolectric pixels): chips use the card corner at
  font scale 1.8 and stay capsules at 1.3, the pill stays a capsule; the wash ends on the content
  ground (white on Light); panels use the card tone on Sepia/Dark/OLED; the page heading's
  subtitle and trailing view share a line when they fit and stack when narrow, at the 16 edge.

## Decisions (and how to reverse)

1. **Legacy metric names kept as aliases**, not `@Deprecated` (the codebase has no deprecation
   convention, and it would add a warning at every call site). Reverse: delete each alias once its
   callers use `gutter` / `cornerRadius` / `controlShape`.
2. **`SubjectHeaderBlock` is not removed.** About 60 call sites in other areas use it; T-481's
   scope says "once callers move". Replacements are in place. Reverse: none needed; delete it when
   the last caller moves.
3. **Section headers (T-483) not changed.** iOS's `SectionRuleHeader` is now title3 bold, sentence
   case, with a "See All" text link, stacking at accessibility sizes. Android's is uppercase with a
   collapse toggle, and many feature tests pin the uppercase titles. Left for the owner / SHELL-3:
   change `SectionRuleHeader` and those tests together.
4. **Segmented control not changed.** iOS stacks it at accessibility sizes; Android's A72 tests
   require one row at scale 2 and the audit lists it as matching.
5. **Secondary button is neutral grey**, not a tonal accent: T-545 keeps the accent for the one main
   action, and iOS draws `tertiarySystemFill`. Reverse: `KudosButtonDefaults.colors` Secondary branch.
6. **Pressed state is Material's ripple**, not iOS's 0.78 fade; disabled fades the whole button.
7. **Accessibility threshold stays at font scale > 1.3** (1.5, 1.8, 2.0 qualify), so the audit's
   "≥ 1.8" is met and 1.5 also switches, closest to iOS AX1. Reverse: `isAccessibilityFontScale`.
8. **No SF tracking in `KudosType`**; Roboto at iOS sizes and leadings.
9. **Chrome buttons stay Material** (`ToolbarCircleButton`, owner decision 2026-10-04/05);
   `chromeButton = 34` is recorded for parity only.

## Expected visible changes app-wide

Gutters 26/22 become 16; hero and panel corners 18/14 become 16; non-pill chips become capsules;
Light subject pages' ground under the wash is white; filled panels are the solid card tone on
Sepia, Dark and OLED; kickers use the legible kicker ink; the search/address bar text is 17sp;
state cards' buttons are the Kudos button styles.

## Not done / follow-ups

- Feature screens' raw `Button` calls (~20) and hard-coded `fontSize` move to `KudosButton` /
  `KudosType` in their own areas' packages.
- Wiring `SubjectHeadingScrollCollapse` into the pushed-screen bar title (SHELL-3/4 and screens).
- `minimumHitTarget` / `layoutFreeHitTarget`: Android's `minimumInteractiveComponentSize` already
  does this for Material controls; not ported.
- iOS's fading-edge chip viewport for the scrolling chip rail.

## Could not check here (device only)

- Largest font scale (2.0) on a small phone: chip and button wrapping, the page heading stacking.
- TalkBack on `SecondaryCircle` buttons (label read once, as a button).
- Ripple and focus look of the Kudos buttons in each theme.

## CI

First run (2438d260, run 49643584237/49643584244): two real failures, fixed in the follow-up commit.

- `KudosButtonTest.secondaryIsTheSystemGreyWithPrimaryInkNeverTheAccent`: Compose stores an sRGB
  alpha in 8 bits, so 0.12 reads back as 31/255 = 0.1216; tolerance 0.001 → 0.003, as the
  neighbouring `neutralFill` checks already use.
- `Brief3hcContentTest.collectionEditorGroupsNameDescriptionAndSwatchesInOneCardAndWrapsColourOnDetails`:
  its last check pinned the old 9 % glass panel on Sepia. The creation panel is a subject panel, so
  it now expects the card tone (iOS `subjectPanelFill`). The New Collection sheet's own layout
  still differs from iOS `NewCollectionSheet` (separate name, description and appearance panels on
  the card surface); that belongs to the library screens package, not SHELL-2.

Other failures in those runs were known timing flakes (WritingWorkActionsScreenTest,
ReadingLogServiceTest, SettingsSet1ParityTest storage legend).
