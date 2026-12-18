# WORK-4: linked chapter landing (Android)

Package: WORK-4 in `docs/android/PARITY_AUDIT.md` (branch `claude/android-parity-audit`).
Branch: `claude/android-parity-work-4`, cut from `claude/android-parity-wave2` at `a7f82a66`.

Links reach Work Detail only through the app's existing in-app link router (`AO3LinkRouter`).
No Android VIEW intent filter for AO3 links was added: whether Kudos should claim AO3 links from
other apps is an open owner question. No test contacts AO3; every network read is a fake.

## What changed

All under `android/app/src/main/java/io/github/cidy02/kudos/`.

- `app/AO3LinkRouter.kt`, `app/Routes.kt`, `app/AppNavHost.kt`: a `/works/N/chapters/M` link
  now carries `M` to Work Detail as an optional route argument
  (`work-detail/{workSource}?chapter={linkedChapter}`). Before, the router parsed the chapter and
  dropped it. A work link without a chapter keeps the old route string.
- `works/LinkedChapterTarget.kt` (new): `LinkedChapterTarget.spineIndex(chapterId, chapters,
  sections)` ports iOS `LinkedChapterTarget.spineIndex`: chapter id → its story position in
  AO3's chapter index → the first reader section whose story chapter is that position. Raw spine
  order is never used, so a summary page or split chapter halves do not shift the target.
  `LinkedWorkLanding` holds the landing copy and iOS's `canFetchRemote` / `requiresLogin` rules.
- `reader/ReaderSection.kt`: `List<ReaderSection>.spineIndexForStoryChapter(position)`, iOS
  `[ReaderSection].spineIndex(forStoryChapter:)`.
- `works/WorkDetailScreen.kt`: when Work Detail was opened with a linked chapter, Read (and Read
  from the contents) first reads AO3's chapter index (`AO3ChapterIndexRepository`, in the session
  when signed in, as iOS `openLinkedChapter`), drops the result if the sign-in changed meanwhile,
  and shows "This chapter is not in the downloaded work." when the chapter is not in the copy on
  the device. Otherwise the story position goes to the reader with the launch request. Every Read
  from that screen goes to the linked chapter, as on iOS, where `linkedChapterID` is fixed for the
  view.
- `app/ReaderLaunchRequest.kt`: the one-shot launch request carries `storyChapter`.
- `reader/ReaderViewModel.kt`, `reader/ReaderUiState.kt`, `reader/ReaderScreen.kt`: the reader
  opens at the spine index of that story chapter in its own sections, falling back to the saved
  place if it cannot be mapped. `reader/ReaderProgressGate.kt` adds
  `ReaderOpeningPositionGate`, iOS `ReadiumInitialPositionPersistenceGate`: after a chapter-targeted
  open, the saved place is not overwritten until the reader moves off the landing position. An
  ordinary open is never gated.
- Landing state. `works/detail/LinkedWorkLandingView.kt` (new), iOS `LinkedWorkLandingView`:
  - while the work page loads: "Opening work…";
  - when the page needs an account: "Log In to AO3" with the restricted-work message and a
    "Log In to AO3" button that opens the existing login screen;
  - any other failure: "Work Not Found" (404) or "Couldn't Open Work", the error message and
    "Retry";
  - a "Close" toolbar button in every state.
  It waits while the saved sign-in is being restored, as iOS does, and reloads by itself when a
  sign-in completes while it shows the login state.
- `network/ao3/work/AO3WorkMetadataRepository.kt`: `fetchSignedIn(workId, session)` reads the work
  page in the AO3 session when signed in (iOS `remoteMetadata` does), so a signed-in reader opening
  a restricted work by link gets the work, not the login landing. `fetch` is unchanged. This is an
  authenticated read of a page the user opened by explicit navigation, which the networking policy
  allows.

`works/WorkDetailSource.kt` did not need to change (see decision 1).

## iOS files followed

- `kudos-ao3-reader/Features/WorkDetail/LinkedWorkLandingView.swift` (states, copy, `canFetchRemote`,
  `requiresLogin`).
- `kudos-ao3-reader/Features/WorkDetail/WorkDetailView.swift` (`LinkedChapterTarget`,
  `openLinkedChapter`, the Read paths that call it, `remoteMetadata`).
- `kudos-ao3-reader/Reading/ReaderSection.swift` (`spineIndex(forStoryChapter:)`).
- `kudos-ao3-reader/Features/ReaderReadium/ReadiumProgressPersistence.swift` and
  `ReadiumReaderView.swift` (`initialSpineIndex`, the opening-position gate).
- `kudos-ao3-reader/App/AppRouter.swift` (linked work routing), `Features/Browse/BrowseBoardCopy.swift`
  (`restrictedWorkMessage`).

## Tests added

Under `android/app/src/test/java/io/github/cidy02/kudos/`:

- `works/LinkedChapterTargetTest.kt`: mirrors iOS `AO3LinkTests`
  `linkedChapterMapsThroughStoryPositionNotRawSpine` and
  `landingWaitsForRestoreAndOnlyLoginFailuresPrompt`; also split halves, a leading summary page,
  the download pre-check and the landing copy.
- `reader/ReaderOpeningPositionGateTest.kt`: mirrors iOS `ReadiumProgressPersistenceTests`
  `chapterTargetedOpenWaitsForMovementBeforePersisting` and
  `ordinaryOpenNeverGatesPersistence`; the launch request carrying only a story chapter.
- `reader/ReaderLinkedChapterOpenTest.kt` (Robolectric): a real `ReaderViewModel` opened with a
  story chapter reports it, keeps the stored place while the reader sits on the landing position,
  and stores the place once it moves; an ordinary open stores its first new place.
- `works/WorkDetailLinkedLandingTest.kt` (Robolectric, fake metadata repository): signed-out
  restricted work shows the login landing and its button and Close work; not found shows
  "Work Not Found" and Retry reads again; a restoring sign-in waits, then reads in the session;
  a sign-in completed from the landing reloads in the session.
- `app/AO3LinkRouterTest.kt`: a chapter link carries its chapter to Work Detail (also through the
  account sheet's leave action).
- `app/RoutesNavigationTest.kt`: the graph declares the optional chapter argument and the route
  carries it only when given.

## Decisions (and how to reverse each)

1. The chapter travels as an optional route argument, not inside `WorkDetailSource`, so it
   survives the remote-summary cache swap and process death. Reverse: drop `?chapter=` from
   `Routes.WorkDetail` and the `linkedChapterId` parameters.
2. Mapping is split. Work Detail turns the chapter id into a story position (AO3's chapter index)
   and pre-checks it against the downloaded copy's story-chapter count from `ChapterLengthCache`
   (built by the same `ReaderSectionBuilder`). The reader maps the position to a spine index with
   its own sections. iOS opens the EPUB in Work Detail and maps there. Same result, without
   unpacking the EPUB twice. If the count is unknown, the reader decides, and a position it cannot
   map opens at the saved place. Reverse: build sections in Work Detail and pass a spine index.
3. The login landing does not open the login screen by itself. iOS presents its login sheet
   automatically with a "Restricted work" context; Android's login screen has no context line, so
   a bare login screen appearing over a link seemed worse. The user taps "Log In to AO3". Reverse:
   call `onLogin` once when the landing first becomes `NeedsLogin`.
4. The landing covers every Work Detail opened by id only (a link, or a cached summary lost after
   process death), not only links. It replaces the old "Couldn't load AO3 work #…" line. Reverse:
   key the landing on `linkedChapterId != null` or a link flag.
5. Reloads: Retry, a completed sign-in while the login landing shows, and the wait through
   restoring. iOS reloads on every auth status change (`.task(id: auth.status)`); the extra
   reloads add nothing on Android. Reverse: key the reload effect on the whole auth state.
6. A reader reload after the EPUB is rebuilt drops the linked chapter and opens at the saved place
   (iOS drops the initial spine index on relock). Reverse: keep `linkedStoryChapter` across
   `load()`.

## Possibly an iOS bug (not fixed)

- `openLinkedChapter` turns a sign-in change during the chapter-index read into a silent
  `CancellationError`: Read does nothing and shows nothing. Android matches this; the user taps
  Read again.

## Device-only checks

- In-app, open a `/works/N/chapters/M` link (from a comment, a work's notes or a pasted link):
  Read opens the reader on chapter M, not chapter 1 or the saved place.
- Close the reader without moving: the work's saved place is what it was before.
- Move a page, close, reopen normally: the new place is kept.
- Signed out, open a link to a work restricted to logged-in readers: the login landing shows;
  log in; the work loads.
- A link to a deleted work: "Work Not Found"; Close returns.
- Opening such a link from another app is not possible yet (no VIEW intent filter; owner
  question).

## CI

Final Android run: 49993163978 on `8cff427a` (the code commit; this doc-only commit does not
start the Android workflow).

- "Build and unit tests" (`./gradlew build`, all unit tests including the ones above, lint):
  success on the first attempt.
- "Kokoro v1.0 variant": failed on all three attempts, only on known flaky tests or infra, never
  on a WORK-4 test:
  - attempt 1: `CoverArtBackupTest`, `CommentsViewModelDraftTest`, `LibraryHistoryScreenTest`;
  - attempt 2: `LibraryHistoryScreenTest`;
  - attempt 3: Robolectric `nativeruntime-dist-compat` download refused by Maven Central (429).
  Reruns stopped after three list-only failures, as the brief says.
