# READ-4: Read Aloud follow-along

Branch `claude/android-parity-read-4`, cut from `claude/android-parity-wave2` at a7f82a66.

## What changed and why

Android spoke from the reader's place and showed the spoken text in the mini player,
but the page never moved, nothing on the page showed what was being read, and the
position saved was only wherever the reader had last turned to. iOS moves the page with
the voice, marks the stretch being heard, and saves the voice's place, and it does each
of these only when the engine reports audio for that stretch (`onAudible`), never when
text is queued. READ-4 ports that.

iOS files followed: `kudos-ao3-reader/Features/ReaderReadium/ReaderSpeechController.swift`
(`attachReader`, `handleAudible`, `commitPendingRequest`, `onAdvance` / `onStretch` /
`onSpokenRange` / `onSessionEnded` / `onChapterSkipCommitted`, `skipFollowsSpeechPosition`),
`ReadiumBook.swift` (`applySpeechDecoration`, `speechDecorationGroup`, `goForSpeech`,
`speechSkipTarget`), `ReadiumReaderView.swift` (the `attachReader` call,
`handleSpeechSkipForward/Back`, `goToSpineChapterStart`), `ReaderSpeechSkip.swift`
(`origin`, `targetChapter`), `ReaderSpeechSessionPolicy.swift`
(`ReaderSpeechPositionSaveThrottle`), `TTSService.swift` (`TTSSpeechUnit`, the
`onAudible` contract), `SystemTTSService.swift` (`handleUtteranceStarted`),
`SherpaKokoroTTSService.swift` (audible when the player has the clip).

All under `android/app/src/main/java/io/github/cidy02/kudos/reader/`:

- `ReaderSpeechSource.kt`: new `ReaderSpeechUnit(text, locator, startsParagraph)`, the
  counterpart of iOS `TTSSpeechUnit`. `ReaderSpeechSource.next()` returns units. The
  title fallback (`withFallback`) has no locator, so it never moves the page.
- `ReaderContentText.kt`: each unit carries Readium's `Content.Element.locator`. When a
  paragraph is split into several stretches, `chunkLocators` narrows each stretch's
  locator to its own `Locator.Text` (found in the element's text with whitespace ignored,
  after the stretch before it, with up to 50 characters of `before`/`after`), which is
  how iOS narrows a sentence's locator and how Readium's script finds a quote on the page.
  A stretch not found as written (a link spoken as its site) keeps the paragraph's locator.
  The text that is spoken, the filters and the chunking are unchanged.
- `speech/TTSService.kt`: `speak(text, onAudible)`, iOS's `onAudible` contract: called
  once, when the engine's audio for the text is first heard. The default (fakes, engines
  that cannot tell) reports it as the stretch starts.
- `speech/AutomaticTTSService.kt`: Automatic passes the callback to the engine that reads.
  `SystemTTSService` reports it from `UtteranceProgressListener.onStart` of the reading's
  first stretch (iOS `didStart`), once per reading; a stretch cut off by Pause before it
  started reports when it is read again, and a late `onStart` for the cut-off id counts
  nothing.
- `speech/KokoroTTSController.kt`, `speech/kokoro/KokoroV1TTSController.kt`: report once,
  just before the first samples are written to the `AudioTrack`. Nothing else in the
  engines changed: same sherpa-onnx engine, voices, chunking and audio path.
- `speech/ReaderSpeechController.kt`: the queue holds units. `attachReader(onAdvance,
  onStretch, onSpokenRange, onSessionEnded, onSavePosition, onChapterSkipCommitted)` and
  `detachReader()`. The private `audible()` is the commit point (iOS `handleAudible`): it
  notes reading activity (the `onUtteranceStart` hook, which used to run before the engine
  was even handed the text), sets `resumeLocator`, saves the place through the boundary
  throttle, moves the page (`onAdvance` for a paragraph's first stretch, `onStretch` for
  the rest), marks the stretch, and confirms a pending chapter skip. A `playback`
  generation, bumped whenever speech is cut off (seek, skip, stop, new reading,
  shutdown), makes a late audio report from replaced speech commit nothing, as iOS
  ignores output from a superseded request. Stop and the end of the work end the session
  (`onSessionEnded` clears the mark, `resumeLocator` is cleared); a seek or skip keeps it.
  `endSeeking(source, chapterSkip)` arms the skip confirmation. Attaching while a session
  is under way catches the page and the mark up at once, as iOS `attachReader`.
- `speech/ReaderSpeechPositionSaveThrottle.kt` (new): port of iOS
  `ReaderSpeechPositionSaveThrottle`: save at an utterance boundary, never for a spoken
  range, and the same boundary once. Its checkpoint events (pause, stop, session end,
  background) are ported but only matter for detached Read Aloud (READ-5).
- `speech/ReaderSpeechSkip.kt`: `origin(followsSpeech, speechSpineIndex,
  visibleSpineIndex, visiblePage)`, iOS's one rule for ⏭ and ⏮: while the voice plays,
  count from the voice's chapter (page 1 when it differs from the visible one); paused or
  stopped, count from the visible page. `target(positions, origin, forward)` overload.
- `speech/ReaderSpeechSeek.kt`: `ReaderSpeechSeekSession.isHolding`, so page-follow stands
  aside during hold-to-seek.
- `readium/ReadiumNavigatorController.kt`: `goForSpeech(locator)` (one unanimated seek, as
  iOS) and `applySpeechDecoration(locator?)`: one decoration `tts-current` in group
  `kudos-tts`, separate from the saved highlights, style `Highlight(tint = #FFCC00 at
  0.55, isActive = true)` as iOS (Readium applies its own highlight opacity on both
  platforms). Null clears the group.
- `ReaderScreen.kt`: attaches the reader. `onAdvance` seeks the page unless the reader's
  hand is on it (the slider, a hold-to-seek, the close drag), as iOS's
  `isLocatorIngestionBlocked` / `speechSeekHolding`. `onStretch` seeks only in paged mode;
  scrolled, the rest of a paragraph is already on screen. `onSpokenRange` /
  `onSessionEnded` draw and clear the mark. `onSavePosition` hands the voice's locator,
  given the nearest Readium position, to `ReaderViewModel.onProgress`, the same path the
  navigator's own locations take (so the two-second window and flushes on close/ON_STOP
  apply), except while the slider is being dragged. The chapter skip now uses `origin`,
  re-anchors speech and no longer moves the page or plays the haptic itself: the voice
  moves the page and the haptic plays when the new chapter is heard (iOS
  `goToSpineChapterStart`, `onChapterSkipCommitted`), so a skip onto a chapter with
  nothing to read never jumps the page there.

`ReaderViewModel.kt` needed no change: the voice's place goes through `onProgress`.

## Tests added

- `ReaderSpeechControllerTest`:
  `thePageFollowsAndThePlaceIsSavedOnlyOnceTheEngineIsHeard` (nothing moves, saves or is
  marked while a stretch is queued; advance vs stretch; end of the work clears the mark),
  `audioFromSpeechThatWasCutOffMovesNothingAndASkipIsConfirmedWhenHeard`,
  `theSameBoundaryIsSavedOnceAndAReattachedReaderCatchesUp`. These mirror the iOS
  REGRESSION_TEST_MATRIX "Reader TTS (iOS)" page-follow clause (`resumeLocator` /
  `onAdvance` / manual chapter haptics commit only once the engine produces output;
  `InsightsReadAloudReview4Tests`, `ReadAloudRacesAndInsightsDigestTests`). Existing tests
  updated for units; the fake engine can now hold its audio report.
- `ReaderSpeechSkipTest`: `pausedAfterBrowsingBothSkipsCountFromTheVisiblePage`,
  `playingSkipsCountFromTheSpeechPosition`, `skipBoundsAndMissingPositions`, from iOS
  `InsightsReadAloudReview4Tests` (iOS chapters are 1-based, Android spine indexes 0-based;
  same cases shifted by one). The `ReaderSpeechSkipTests` rules were already covered.
- `ReaderSpeechPositionSaveThrottleTest`: iOS `ReaderSpeechSessionPolicyTests`
  `checkpointsRequireSuccessfullySavedDetachedProgress`, plus empty locators and reset.
- `ReaderSpeechSourceTest` (now Robolectric, for `Locator.fromJSON`): extended for
  locators (`proseKeepsItsPlaceAndTheTitleFallbackHasNone`).
- `ReaderContentTextTest`: `eachStretchCarriesItsParagraphsPlaceAndALongParagraphIsNarrowedToEachStretch`,
  `aStretchNotFoundAsWrittenKeepsItsParagraphsPlace`.
- `SystemTTSServiceTest`: `theDeviceVoiceIsHeardWhenItsFirstStretchStartsAndOnlyOnce`.

## Decisions (and how to reverse each)

1. **Mark granularity.** iOS marks a sentence (Sherpa) or a word (Apple voice). Android
   marks the stretch it already speaks: a paragraph, or a part of up to 350 characters
   of a long paragraph. Sentence packing and the speech-text pipeline are READ-7's; word
   ranges would need `UtteranceProgressListener.onRangeStart` mapped back through
   `TextChunker`. To reverse: split units by sentence in `ReaderContentText.source` (the
   `chunkLocators` narrowing already handles any split).
2. **Kokoro's audible moment** is just before the first samples are written to the
   `AudioTrack`, not a playback-head callback. With the streaming track that is when
   audio starts. To reverse: report from `AudioTrack.setNotificationMarkerPosition(1)`.
3. **Saving the voice's place** goes through `ReaderViewModel.onProgress` (the
   navigator's path). After a page-follow seek the navigator reports the page's own
   locator, which then becomes the saved place, as on iOS once the navigator settles. It
   is skipped while the slider is dragged. To reverse: remove the `onSavePosition`
   argument in `ReaderScreen` (the page-follow alone still saves the page).
4. **Chapter skip no longer moves the page or buzzes at once**; both wait for the new
   chapter's audio (iOS). A paused skip therefore moves nothing until Play, as on iOS. To
   reverse: restore `navigatorController.go(target)` and the haptic in `skipChapter`.
5. **No catch-up seek** for a page-follow seek that Readium dropped while another was
   running (iOS `missedSpeechTarget`). Readium Kotlin's `go()` takes the newest seek; the
   next paragraph moves the page anyway. To add: retry in `goForSpeech` when `go` returns
   false.
6. **No top-inset nudge in scroll mode** (iOS `clearTopOfScroll`): Readium scrolls the
   spoken paragraph to the top edge, which can sit under the top bar when the chrome is
   shown. Chrome is usually hidden while listening. To add: evaluate iOS's script after
   `goForSpeech` in scroll mode.

## Possible iOS bugs (not fixed)

None found in the parts followed.

## Not checked, device-only

There is no local Android SDK; the code is checked only by CI's compile, unit tests and
lint. On a real phone:

- The page turns with the voice in paged mode (including the rest of a long paragraph on
  the next page) and scrolls with it in scroll mode; it does not fight the slider,
  hold-to-seek or the close drag.
- The yellow mark is visible and readable in all four themes (Light, Sepia, Dark, OLED),
  and stays off saved highlights.
- Close the reader mid-chapter while listening, reopen: it opens at the spoken passage.
- ⏭/⏮ while playing and while paused: the page moves and the haptic plays only when the
  new chapter is heard; two quick ⏭ taps go two chapters.
- Device voice and Kokoro both move the page only once sound starts (Kokoro's first
  stretch can take a second to synthesise).
- Readium's text-quote match for narrowed stretches on real AO3 markup (entities, inline
  tags, `<br>`): a missed match keeps the whole paragraph marked, never another place.

## CI

Final code commit `25e98170`: Android workflow run 49997110035 passed on attempt 3 (both
jobs, Build and unit tests and the Kokoro v1.0 variant); the CI workflow run 49997110906
passed first time.

- Attempt 1: Build and unit tests failed only on `LibraryHistoryScreenTest` (known flaky).
- Attempt 2: failed only on `CommentsViewModelDraftTest` and `ActionParityFormsTest`
  (known flaky).
- Attempt 3: success.

Earlier runs on this branch caught two of this package's own bugs, both fixed: a compile
error (`nextParagraph` still typed as a string) and a fresh start reporting a session end
that never began. This docs-only commit does not change the code CI checked.
