# READ-10: Page turning, edge taps, keys, turn style and chrome auto-hide

Branch `claude/android-parity-read-10`, cut from `claude/android-parity-wave2` at 78e647b8.

## What changed and why

Before this package every tap on the Android page toggled the chrome, pages turned only by
swiping, keys did nothing, there was no Page Turn setting, and the chrome slid in and out and
never hid by itself. iOS turns a page on an edge tap or an arrow/space key through Readium's
`DirectionalNavigationAdapter`, toggles the chrome only on a centre tap, offers None / Slide /
Fast Fade / Curl, fades every show and hide, and hides the controls after a turn the reader's own
input commits (T-561, T-562b/f/g). READ-10 ports that onto stock Readium Kotlin 3.3.0 (API checked
against the 3.3.0 navigator sources: `DirectionalNavigationAdapter`, `OverflowableNavigator`,
`InputListener`, `R2BasicWebView.scrollRight/onKey`, `EpubNavigatorFragment.goForward`).

iOS files followed: `Features/ReaderReadium/ReadiumPageTurn.swift` (`ReadiumPageTurnController`,
`DirectionalTurnTrackingNavigator`, `EdgeActivationObserver`), `Features/ReaderReadium/ReaderChromeAutoHide.swift`,
`Features/ReaderReadium/ReadiumBook.swift` (`bindPageTurns`, `beginExplicitUserTurn`,
`endExplicitUserTurn`, `jump`, `invalidatePendingTurnAttribution`, `reportUserTurn`, `goForward`,
`navigator(_:didTapAt:)`), `Features/ReaderReadium/ReadiumReaderView.swift` (`hideControlsAfterTurn`,
`hasChromeBlockingOverlay`), `Features/Reader/ReaderStyle.swift` (`ReaderPageTurnStyle`,
`ReaderPageTurnPolicy`), `Settings/SettingsView.swift` (`ReaderLayoutSection`, `readingSectionFooter`),
`Settings/SettingsReadingPages.swift` (`SettingsReaderPage`), `Services/KudosBackup.swift`
(`readerPageTurn` capture, decode, `malformedNamed`, `applyNamedByRecency`).

All under `android/app/src/main/java/io/github/cidy02/kudos/`:

- `reader/readium/ReadiumPageTurn.kt` (new): `ReadiumPageTurnBinding` registers Readium's own
  `DirectionalNavigationAdapter` with its defaults (horizontal edges, 30% of the width and at least
  80 px, no edge taps while scrolling, arrows and space), through `ReaderTurnTrackingNavigator`, the
  counterpart of iOS `DirectionalTurnTrackingNavigator` (Kotlin interface delegation, so Readium is
  not modified). The proxy reports each move's start and Readium's answer and picks the transition
  at the moment of the turn. `EdgeConsumingInput` is iOS `EdgeActivationObserver`: a tap that landed
  in an edge zone is consumed even when Readium refuses the move, so it never toggles the chrome.
  Keys that arrive on the web view's JavaScript bridge thread are handed to the main thread.
  `readerCanTurn` refuses a forward turn on the publication's last page and a backward turn on its
  first (see decision 3). `ReaderPageFade` draws Fast Fade.
- `reader/ReaderChromeAutoHide.kt` (new): `ReaderChromeAutoHide.hidesControls` and `FADE_MILLIS`
  (250 ms), and `ReaderTurnAutoHide`, the port of `ReadiumBook`'s turn attribution: attempt tokens,
  a generation that a jump or relayout bumps, jumps in flight, and the report guard (not while the
  close drag is under way, not while the slider is held, not during a jump).
- `reader/settings/ReaderPageTurnPolicy.kt` (new): iOS `animatedTransition` unchanged, plus
  `transition`, what Android draws: Slide is Readium's animated turn, Fast Fade the cross-dissolve,
  None instant; Slide under "Remove animations" becomes Fast Fade, as the iOS fork does under
  Reduce Motion.
- `reader/readium/ReadiumNavigatorHost.kt`: registers the binding before the chrome-toggle tap
  listener (Readium's `CompositeInputListener` stops at the first listener that handles a tap),
  removes both on teardown, and drops a turn under way on a preference change (iOS relayout).
- `reader/readium/ReadiumNavigatorController.kt`: `go(locator)`, `go(link)`, `goForSpeech` and the
  slider's `scrubTo` run as jumps, so Contents, search, the chapter card's Next chapter, the slider
  and Read Aloud's page-follow can never hide the chrome. `goForward` / `goBackward` are explicit
  user turns, as iOS `ReadiumBook.goForward`.
- `reader/ReaderScreen.kt`: `hideControlsAfterTurn` (only while the chrome shows, never with a sheet,
  the fan menu, the note editor, the voice-pack or pronunciation dialog, the rebuild dialog or the
  end card's bookmark form open, never while TalkBack runs; rechecked on the next frame, as iOS
  dispatches to the next main turn). The top bar, fan menu, end cards and position card now fade in
  and out over 0.25 s ease-in-out (iOS `ReaderChromeAutoHide.fade`) instead of sliding. The Themes &
  Settings sheet gains the Page Turn row under Layout and the footer sentence "Page Turn applies in
  Paged mode."
- `settings/ReaderPageTurnRow.kt` (new) and `settings/SettingsPages.kt`: the Page Turn menu (None,
  Slide, Fast Fade), disabled outside Paged with the stored choice kept, TalkBack state "Applies in
  Paged layout" (iOS's hint), in Settings › Reader and in the reader sheet; same footer sentence.
- Settings and backup: `ReaderPageTurnStyle` and `ReaderSettings.readerPageTurn` (the raw stored
  string, null when never chosen) in `core/model/SettingsModels.kt`; DataStore key `readerPageTurn`
  in `data/preferences/SettingsRepository.kt`; `readerPageTurn` is now an owned, optional named key
  in `data/preferences/SyncedSettings.kt` (stamped by the T-541 clock, written by recency on a sync,
  reset only on the sender's own stamp); `BackupSettingsPayload.readerPageTurn` (raw JSON, because
  iOS decodes it with `try?`), `core/model/BackupSettings.kt`, `backup/BackupMappers.kt`
  (`pageTurnText`) and `backup/SyncedSettingsPayload.kt` follow iOS: absent or null is absent; an
  unknown string is captured and travels on but is never written; a non-string value is unreadable
  and never a reset. Before this package Android only echoed iOS's value through the sync overlay.
- `reader/settings/ReaderPreferences.kt`, `ReaderSettingsMapper.kt`, `reader/ReaderViewModel.kt`
  (`setPageTurn`): the reader follows the stored style live.

READ-4 and READ-9 are kept. Read Aloud moves the page with `goForSpeech`, which is a jump, so the
voice never hides the chrome; the mini player still shows with the chrome down. The end cards still
show only while the chrome is up. An edge tap forward on the publication's last page is refused, so
it neither turns nor hides the end card; a turn onto a chapter's last page hides the chrome as any
turn does, so the chapter card then needs a centre tap, as before when the chrome was down.

## Tests added (`android/app/src/test/java/io/github/cidy02/kudos/`)

- `reader/ReaderPageTurnTest`: mirrors iOS `ReaderPageTurnTests` case by case:
  `defaultIsSlideAndTheKeyIsReaderPageTurn`, `storedStyleFollowsTheDefaultsKey` (through the real
  DataStore), `pickerOffersNoneSlideAndFastFadeAndKeepsCurl` (iOS `pickerOffersNoneSlideFastFadeAndCurl`,
  Curl kept but not offered), `animatedTransitionIsSlideFadeOrCurlInPagedModeAndSlideSurvivesReduceMotion`
  (the same matrix), `backupOmitsAnUnsetPageTurnAndLeavesTheLocalChoice` and
  `backupRoundTripsAChosenPageTurnAndSkipsAnUnknownValue` (repository capture, manifest JSON and the
  restore's own decoding and apply, including curl, "zigzag" and `{"readerPageTurn":3}`). Plus
  `androidDrawsSlideFadeOrNothing` and `theReaderFollowsTheStoredStyle`.
- `reader/ReaderChromeAutoHideTest` (Robolectric, Readium's real `DirectionalNavigationAdapter` over
  a fake navigator, as iOS `DirectionalAutoHideTestNavigator`): `aPanelOrSheetOpenKeepsTheControls`,
  `talkBackKeepsTheControls` (iOS `voiceOverKeepsTheControls`), `jumpsAndSettlesAloneNeverHide`
  (`settlesAloneNeverHide`), `anAcceptedKeyReportsOnceAndARejectedOneNever`,
  `aJumpOrRelayoutBeginningMidTurnDropsTheTurn`, `aTurnWhileScrubbingOrClosingNeverHides`,
  `edgeTapsTurnRefusedOnesAreConsumedAndOnlyTheCentreTogglesTheChrome`
  (`openWiresProductionDirectionalInputPathForAcceptedAndRejectedTurns`, without a real web view),
  `scrollModeTogglesTheChromeOnEdgeTapsAndLeavesKeysAlone`, `eachTurnUsesTheTransitionChosenAtThatMoment`,
  `turnsStopAtThePublicationsFirstAndLastPage`, `anExplicitTurnReportsAndASeekNever`.
- `backup/streaming/ManifestRound5Test`: the streamed settings shape leaves out the new raw JSON
  field, as it leaves out `libraryPageArrangement`.

Not ported: iOS `ReadiumPageTurnTeardownTests` (Kotlin's turn is synchronous, so no observer outlives
the binding mid-turn), and the iOS tests that need the fork's `didCommitUserPageTurn` (decision 1).

## Decisions, and how to reverse each

1. **Swipes do not hide the chrome.** iOS hides it after a Slide or Curl drag because its Readium
   fork reports a committed drag (`didCommitUserPageTurn`, T-562g). Readium Kotlin reports no such
   thing, and iOS deliberately infers nothing from locator changes. To add: report a committed swipe
   from Readium (a fork, or upstream), then call `ReaderTurnAutoHide` from it.
2. **Keys are left alone in scroll mode.** Readium Kotlin's `goForward` in scroll mode jumps to the
   next chapter (`R2BasicWebView.scrollRight` with `jump = true`), which would lose the reader's place
   in the chapter; iOS says "keys still move" there, on Readium Swift, whose scroll-mode behaviour
   could not be checked here (no Swift sources offline). Edge taps are ignored in scroll mode on both.
   To reverse: drop the `scrolling()` check in `EdgeConsumingInput.onKey`.
3. **Turns off the publication's ends are refused before Readium is asked.** Readium Kotlin answers
   true for a reflowable turn even on the last page (the web view handles it asynchronously), where
   Readium Swift answers false; without the check, an edge tap or key past the end would count as a
   turn and hide the chrome and the end card. `readerCanTurn` reads the navigator's own last
   viewport; an unknown viewport lets the turn through. To reverse: pass `canTurn = { true }`.
4. **No Curl.** Readium Kotlin has no curl and this package draws none, so the picker offers None,
   Slide and Fast Fade (the audit: "show it only if built"). A Curl chosen on iOS is kept, synced and
   backed up unchanged, shown as the row's value, and turns as Slide (instantly under "Remove
   animations", as iOS's Curl under Reduce Motion). To offer it later: add `Curl` to
   `ReaderPageTurnStyle.pickerCases` and give `ReaderPageTransition` a curl renderer.
5. **Fast Fade is drawn by the host**: a bitmap of the page laid over the navigator, an unanimated
   turn underneath, and a 180 ms fade once the navigator reports the new location (300 ms at most,
   plus two frames). iOS's fork does a true cross-dissolve whose length is not in this repository.
   To change the length: `ReaderPageFade.FADE_MILLIS`. To drop the fade: map `Fade` to `None` in
   `ReaderPageTurnPolicy.transition`.
6. **"Remove animations" stands in for Reduce Motion**, as elsewhere in the app
   (`systemAnimationsEnabled`). Android scales every animator to zero under it, so Fast Fade (and the
   Slide that becomes Fast Fade) is instant there, where iOS still fades. To reverse: animate the fade
   outside the animator scale.
7. **Swipes keep Readium's own slide whatever the style.** The style applies to edge taps, keys and
   explicit turns, which is what iOS's `ReaderPageTurnPolicy` governs; iOS's drag-following curl and
   slide come from its fork. Nothing to reverse without a fork.
8. **Hardware volume keys do not turn pages.** iOS has no such setting (an iOS app cannot take the
   volume buttons for this), so it would be an Android-only feature; the audit made it the owner's
   call. To add: handle `KEYCODE_VOLUME_UP/DOWN` in the reader's activity while the reader shows,
   behind a new setting.
9. **Readium's 80 px minimum edge**, where iOS's is 80 pt. Both keep their Readium's default; on
   phones the 30% share is larger either way.
10. **The chrome fades, no slide.** The top bar and position card used to slide in; iOS fades every
    show and hide (T-562b). To reverse: restore `slideInVertically` / `slideOutVertically` in
    `ReaderScreen`.

## Possible iOS issues (not fixed)

- Wording: the Page Turn picker's accessibility hint says "Applies in Paged layout" while the
  section footer says "Page Turn applies in Paged mode." Android copies both as written.

Nothing else found in the parts followed.

## Not checked, device-only

There is no local Android SDK; CI compiles, runs the unit tests and lint. On a real phone:

- Paged mode: a tap in the left or right 30% turns the page, a centre tap toggles the chrome, and a
  tap on a link or a highlight in an edge zone still opens it. On the first page a left-edge tap and
  on the last page a right-edge tap do nothing at all (no turn, no chrome change).
- Scroll mode: every tap toggles the chrome; keys do nothing.
- A hardware keyboard (or a Chromebook): arrows and space turn pages in paged mode, also in RTL works.
- Chrome up: an edge tap or key hides it with a fade; Contents, search, the slider, the chapter
  card's Next chapter and Read Aloud never hide it; nothing hides it while a sheet or the fan menu is
  open; with TalkBack on it stays.
- Page Turn: None turns at once, Slide slides, Fast Fade dissolves without a white or blank flash in
  all four themes (the page bitmap is drawn from the web view in software; some WebView builds may
  draw it blank). With "Remove animations" on, all three are instant.
- TalkBack still reaches every control, and the Page Turn row reads as disabled with "Applies in
  Paged layout" in Scrolled mode.
- Settings › Reader and Themes & Settings show the same choice; a choice made on iOS (including
  Curl) arrives through folder sync.

## CI

Run 50584117105 on eb45821b: both jobs compiled and ran 5,206 tests; each failed on one test only,
`CoverArtBackupTest` in one job and `CommentsViewModelDraftTest` in the other, both on the known
flaky list (the second is fixed on `claude/android-parity-test-flakes`). Every READ-10 test passed.
The builder was stopped by a usage limit before committing this note; the session that started it
committed it.
