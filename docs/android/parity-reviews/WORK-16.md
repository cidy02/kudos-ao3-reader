# WORK-16: Skeleton handoff on Work Detail (iOS T-SKEL, T-689)

Branch `claude/android-parity-work-16`, cut from `claude/android-parity-wave2` at `89216267`.
Board row A-064. Not in `PARITY_AUDIT.md`; the spec is iOS merges `49935f66` (T-SKEL) and
`b231f230` (T-689) on `claude/kudos-iphone-redesign-74f213`, listed in
`docs/android/IOS_DELTA_2026-12-25.md`. iOS: "Not to be widened without the owner", so this
stays on Work Detail; only the shared skeleton pieces iOS changed for every screen (bar colours)
reach other screens.

## What changed and why

**The handoff clock** (`ui/subject/SkeletonHandoffState.kt`, iOS `UIComponents/SkeletonHandoff.swift`).
A line-for-line port of the pure parts: `SkeletonHandoffTiming` (150 ms show delay, 180 ms
ease-out cross-fade, 150 ms with Reduce Motion, 1.1 s pulse 100 %→55 %), `LoadingHandoffPhase`,
`LoadingHandoffPage`, `LoadingHandoffState.visual` (pass-through before the show delay, no
minimum hold, a failure always reaches the error through the fade, the painted-skeleton guard,
the stale-clock guard, `waitingForVisual` from T-689 so the line stays steady through the fade),
`loadingLabel` ("Loading Work" / "Loading Work. Waiting on AO3."), `loadedAnnouncement`
("Work loaded"), `voiceOverArrival`, `tick`, `advancesClock`, `LoadingHandoffFocus` and
`SkeletonPulse`. Times are seconds on one monotonic clock, with iOS's one-microsecond boundary
slack.

**The handoff composable** (`ui/subject/SkeletonHandoff.kt`, iOS `LoadingHandoff`). Stores the
instants on the Compose frame clock and draws what the state says: the page directly when it is
ready before 150 ms; otherwise the skeleton, then both layers crossing on one curve, the page
staying in one place in the tree through the settle. Opacities are read at draw time, so the
fade and the pulse redraw without recomposing the page. The skeleton layer is clipped and does
not scroll (T-689), takes no taps, and is one TalkBack element labelled "Loading Work" (plus
". Waiting on AO3." while the line shows) until the page can take focus; the page stays out of
TalkBack at opacity 0. Android's "Remove animations" (animator duration scale 0, the existing
`systemAnimationsEnabled()`) is iOS Reduce Motion: a resting skeleton, the 150 ms fade, and the
clock only polls the waiting line every 100 ms.

**The waiting line** (`SkeletonWaitingSlot`, iOS `SkeletonWaitingSlot`). "Waiting on AO3…" in the
skeleton's first placeholder (the fandom kicker), drawn over it so no row moves, at 13 sp in the
secondary ink, one line, shrinking to 60 % on a narrow screen at the largest text size; it fades
in and out over the handoff's duration while loading and holds through the fade.

**The pacing signal** (`network/ao3/AO3PacingWait.kt`, iOS `Services/AO3PacingWait.swift`).
Read-only. A screen scopes its read with `AO3PacingWaitToken.scoped`; `AO3RequestCoordinator`
marks the token as waiting only around its existing spacing wait; the screen copies the hub on
its own tick (`refresh`). Pacing itself is unchanged: the same mutex, the same computed wait,
the same delay call, the same maintenance checks (docs/AO3_NETWORKING_POLICY.md). Unscoped
requests (every background fetch) light nothing. Two Android differences, both forced by its
design:

- `OkHttpAO3Client.get` runs the shared fetch in the coalescer's own scope, so no caller's token
  reaches the pacer. Every scoped caller (the first one included) *watches* the request key, and
  the fetch carries that key (`AO3PacingFetchKey`) for the pacer to mark. The key holds the
  headers, so an anonymous read of an address cannot light a signed-in screen (iOS's
  `authCoalescer` note). iOS hands holds to joiners at the start of a sleep; the Android hub
  derives the answer instead (waiting = a wait scoped to the token, or to a key it watches, is in
  progress), which gives the same results for late joiners and early leavers without
  double-release bookkeeping.
- Android takes the spacing turn one request at a time under a mutex; iOS books every
  reservation at once and sleeps through them all with its line lit. So a scoped request that is
  queued behind another request's spacing wait counts as waiting too (the mutex is taken with
  `tryLock` first, and only a failed `tryLock` marks it). The order and lengths of the waits are
  unchanged (`aRequestQueuedBehindAnotherWaitLightsWhileItIsQueued` checks both).

**Work Detail** (`works/WorkDetailScreen.kt`, `works/detail/WorkDetailSkeleton.kt`, iOS
`WorkDetailView`, `LinkedWorkLandingView`, `WorkDetailSkeleton`). Android has one screen for
both iOS views. The "Opening work…" / "Loading work details" spinner card is replaced by the
handoff: `WorkDetailHandoff.phase` (iOS `LinkedWorkLandingLoad.phase`) maps loading → Loading,
the landing (Log In to AO3 / Work Not Found / Couldn't Open Work) → Failed, else Loaded. The
work-by-id read (`hydrateFromAo3WorkId`) is scoped to the screen's token, as iOS scopes
`remoteMetadata`. The state now starts loading on the first frame, so the clock starts with the
screen; a saved work resolves before 150 ms and is drawn as before. `WorkDetailSkeleton` is the
page's shape (kicker and rule, two-line heading, the four 22 dp symbol tiles, the Resume card of
an unopened work, the 3×3 stats card or its stacked rows at large text sizes, the summary header
and three lines), each block in the line box of the text it stands for, one column at the 720 dp
readable width, centred, starting under the shell bar where the page's heading starts.

**TalkBack keeps its place** (iOS VoiceOver focus). When the skeleton was shown and TalkBack's
focus was on it, focus moves to the page's heading or, on failure, to the error view
(`loadingHandoffArrival`); otherwise a loaded page is announced once ("Work loaded") and a
failure says nothing. Compose has no public accessibility-focus state, so "focus was on the
skeleton" is read from the view's accessibility node provider (`findFocus(FOCUS_ACCESSIBILITY)`,
label compared), while loading and on the resolving edge. The move uses a focus request on the
marked element, which becomes focusable and speaks as one element from then until the next load.

**Skeleton bar colours** (`ui/subject/SkeletonFill.kt`, iOS `ReaderTheme.skeletonFillHex`,
`ReaderPageColors.skeletonFill`, `SkeletonBlock.fill`). Every `SubjectSkeletonBlock` (all list
skeletons, as iOS's `SkeletonBlock` change covers every screen) now uses the theme's step instead
of the ink at 12 %: Light #E9E9EE, Sepia #E4D0B0, Dark #2C2C2E, OLED #3A3A3C, and with increased
contrast #D1D1D6, #CDB892, #3A3A3C, #48484A. The reader's opening skeleton bars follow the page:
a preset's own step, or for a custom paper the paper stepped off itself to 1.3:1 (1.6:1 with
increased contrast) using the existing `legibleOn` (iOS `legible(on:minimum:)`). The reader
skeleton's pulse is now the shared one (0.5–0.9, resting 0.85 with animations off) instead of its
own 0.55–0.95 that ignored "Remove animations".

## Tests added (all fakes, nothing reaches AO3 or any site)

- `ui/subject/SkeletonHandoffStateTest` mirrors every clock test in iOS
  `KudosTests/SkeletonHandoffTests.swift`: `timingsMatchTheSignedOffDuetNumbers`,
  `crossFadeKeepsSkeletonAndContentOnOneCurve`, `openingAlreadyResolvedDoesNotGrowASkeletonLater`,
  `dataAt50msNeverShowsASkeleton`, `dataAt240msHoldsTheSkeletonFromTheShowDelayThenFades`,
  `dataAt600msHandsOffAt600msWithNoMinimumHold`, `pacingHoldShowsTheWaitingLineAndASlowLocalLoadDoesNot`,
  `failureAtAnyPointReachesTheErrorThroughTheFade`, `reduceMotionUsesTheShortFadeAndNoPulse`,
  `emptyFollowsTheSameFastPathAndFadeAsLoadedContent`,
  `voiceOverWaitsUntilThePageIsVisibleAndKeepsFocusAcrossTeardown` (with T-689's
  `waitingForVisual` lines), `unpaintedSkeletonDoesNotAppearWhenTheTimerWakesLate`,
  `resolvingEdgeRemembersFocusBeforeTheInstantIsStored`,
  `reduceMotionSkeletonDoesNotAdvanceTheFrameClock`, `voiceOverStaysQuietWhenTheSkeletonNeverAppeared`,
  `voiceOverAnnouncesOnceOrMovesFocusAfterASkeleton`, `pulseIsOnePhaseAndFreezesWhenAsked`.
- `network/ao3/AO3PacingWaitTest` mirrors the "AO3 pacing signal (no network)" tests:
  `scopedPaceHoldIsVisibleOnlyWhileThatRequestSleeps`, `paceWithoutAWaitDoesNotHoldTheToken`,
  `joinedFetchLightsTheWaitingLineWhileThatRequestSleeps`, `backgroundPaceDoesNotHoldAnotherScreensToken`,
  `cancelledPaceClearsTheHold`, `refreshCopiesTheHubTheScreenReads`; plus Android's queued-behind
  case, a coalesced `OkHttpAO3Client.get` (first caller, joiner, and a signed-in read of the same
  address; the HTTP stack answers from an interceptor), and the anonymous/signed-in key split.
- `ui/subject/SkeletonFillTest` mirrors `skeletonBlocksUseTheThemeFillAndStepForContrast` and
  `skeletonBarsStandOffAnyCustomPaper` (the same sixteen papers, every reader preset).
- `works/WorkDetailSkeletonHandoffTest` (Robolectric, v2 Compose rule): a paced link read is
  heard as "Loading Work. Waiting on AO3." and was scoped to the screen's token, the error
  arrives through the fade and the skeleton leaves; an unpaced slow read shows the skeleton
  without the line; `linkedLandingPhaseMatchesWhatTheScreenPasses` for `WorkDetailHandoff.phase`.
- `works/WorkDetailLinkedLandingTest.theLandingWaitsForARestoringSessionAndReadsInIt` now waits
  for the skeleton's "Loading Work" instead of the old "Opening work…" card.

Not mirrored: iOS `SkeletonHandoffLayoutTests` (pixel and frame measurements of SwiftUI views
in a `UIWindow`) and the Debug-only `WorkDetailDebugDelay` tests, since that launch argument was
not ported (below).

## Decisions (and how to reverse them)

1. **Increase Contrast** is the Android 14+ system "Contrast" level at medium or high
   (`UiModeManager.getContrast() >= 0.5`), followed live; off below Android 14. Reverse: make
   `systemIncreasedContrast()` return false.
2. **Local works may show the skeleton.** iOS opens a saved work already loaded; Android reads it
   from the database first. Under 150 ms (the usual case) it passes straight through; a slower
   read shows the skeleton and fades, where it used to show the spinner card. Reverse: pass
   `Loaded` for `WorkDetailSource.LocalWork` in `WorkDetailHandoff.phase`'s caller.
3. **Queued-behind counts as waiting** (see the pacing section). Reverse: drop the `tryLock`
   branch in `AO3RequestCoordinator.awaitSpacingTurn` (go back to `lock()` with no marks).
4. **Screen-reader focus** is read from the node provider and moved with a focus request (above).
   If a phone shows TalkBack does not follow it, the fallback is to announce on failure too.
5. **Chrome while loading** stays the page's own (favourite and menu), as before this change;
   the landing's Close appears with the error. iOS's landing shows Close throughout.
6. **No Debug delay.** iOS's `-KudosDebugWorkDetailDelay` (a reviewer aid on the demo library)
   was not ported; on Android a slow-link read or a breakpoint in `hydrateFromAo3WorkId` shows
   the skeleton.
7. **Reader position-card skeleton**: iOS also pins `ReaderPositionCardSkeleton` to the page;
   Android has no such card skeleton, so only the opening skeleton changed. The reader's very
   first "Opening…" frame (before its preferences load) keeps the app background, with the app
   theme's bars, so a dark theme does not flash a light default page.

## What I could not check, and what needs a phone

No local Android SDK: everything above is checked by CI only (compile, unit tests, lint). Not
verified anywhere:

- That TalkBack moves to the heading or the error when it was on the skeleton, and announces
  "Work loaded" otherwise; that `findFocus(FOCUS_ACCESSIBILITY)` returns Compose's focused node
  on a real device.
- How the skeleton lines up with the real page at default and largest text sizes, in two-pane
  widths (iOS: "Wide layouts not looked at"), and that the heading does not jump at the handoff.
- The waiting line on a real paced read (open a work link right after browsing, so the read
  waits its 0.6 s turn), and that it stays steady through the fade.
- "Remove animations" on: resting skeleton, short fade, no pulse.
- Reader opening bars on custom papers, including white on a Dark preset and black on Light.
- Android 14+ Contrast set to medium/high: darker bars on paper, lighter on dark pages.

## CI

Run `51998606128` on `0fc3917b` (the last change under `android/`; this note follows it):
Kokoro v1.0 variant passed (5,730 tests); Build and unit tests ran 5,730 tests with one
failure, `CoverArtBackupTest.aCoverEditLeavesTheWorkClockAloneMarksSyncDirtyAndHealsAFarFutureStamp`
("Sync was not marked dirty within 5 s", a Room refresh timing), which is on the flaky list and
outside this package; lint 0 errors. Earlier runs on this branch failed on this package's own
first drafts (a name clash, then UI tests that never went idle) and are superseded.

One thing a reviewer should know from those runs: while the skeleton is up and the load is still
running, the clock takes its frames through `withInfiniteAnimationFrameNanos`, as any open-ended
animation does. Compose UI tests cancel such animations, so in a test the pulse and the waiting
line freeze at their state when the skeleton first shows; the show delay and the fade use plain
frames and run as on a phone. On a phone nothing is cancelled.
