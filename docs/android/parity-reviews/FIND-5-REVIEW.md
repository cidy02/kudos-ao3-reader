# Adversarial review: FIND-5 (row A-053), Privacy Blur in Search local matches and Browse

- Branch: `claude/android-parity-find-5`
- Head: `ade9d62f` (code head `274b57d7`; `ade9d62f` changes only `docs/android/parity-reviews/FIND-5.md`)
- Base: `2cbb1c51`
- Diff reviewed: `git diff 2cbb1c51 HEAD` (10 production files, 2 test files, 1 note)
- Method: `docs/ADVERSARIAL_REVIEW_TEMPLATE.md`, `docs/android/LESSONS.md`. The tree was read, not the
  builder's note. iOS source of truth read: `kudos-ao3-reader/Features/Privacy/MatureContent.swift`
  (`PrivacyGate`), `Features/Search/SearchView.swift`, `MediaBrowserView.swift`, `FandomListView.swift`,
  `KudosTests/BrowseAndWorkDetailRulesTests.swift`, `KudosTests/ConcealedWorkSweepTests.swift`.

## Verdict: LAND

No P1 or P2. A covered work (Hide or Blur, until revealed) no longer reaches any surface in scope, the
relock windows are closed on both screens, and every caller of the changed shared helper is a
"marks, counts or suggests" surface where iOS uses `worksExposingMetadata` too. Four P3s below,
fine as follow-ups.

## Findings

### P3-1. Search's local selection keeps a covered work's id after a relock

- `android/app/src/main/java/io/github/cidy02/kudos/search/SearchScreen.kt:214` (`localSelection`),
  `:276` (`selectedLocalCount`), `:411-415` (select-all), `:521` (bulk bar)
- Mechanism: the diff makes the title, select-all and bulk bar read only `localMatches.works`, but never
  prunes `localSelection`. iOS does: `.onChange(of: isSelectingLocal ? selectableLocalWorks.map(\.id) : [])
  { localSelection.formIntersection(ids) }` (`SearchView.swift:277`).
- Scenario: Blur on, Show mature on, type a query, select covered work X and open work Y. Leave the
  app (relock). X drops out, the title reads "1 Selected" and the bulk bar acts on Y alone (good). Then
  tap Show mature again, or reveal X: X comes back already selected, and Delete or Add to Queue now
  acts on X without the user choosing it again. Nothing is exposed while X is covered, so P3. The
  same was already true in Hide before this branch; FIND-5 extends it to Blur.
- Fix: a `LaunchedEffect(localSelecting, localMatches.works.map { it.id })` that intersects
  `localSelection` with those ids.

### P3-2. The screen wiring has no test, so the tests pass if the wiring breaks

- `android/app/src/test/java/io/github/cidy02/kudos/search/SearchLocalMatchesPrivacyFind5Test.kt:85-91`,
  `android/app/src/test/java/io/github/cidy02/kudos/browse/BrowsePrivacyBlurFind5Test.kt:50-59, 105-108`
- Mechanism: the VM test builds its own `concealedWorks` predicate from `LibraryPrivacy.isConcealed`.
  The Browse tests call `LibraryPrivacy.worksExposingMetadata` directly, not `rememberLibraryMetadata`
  or `rememberShownWorks`.
- Scenario: any of these regressions passes every FIND-5 test:
  - `SearchScreen.kt:170-175` goes back to `visibility(...) == Hidden`;
  - `ShownWorks.kt:57-58` goes back to `withoutHidden`;
  - `BrowseScreen.kt:197/223/228` reads `derived` again instead of `shown`;
  - `FandomListScreen.kt:149-152` drops the `displayed` recheck.

  The builder lists "no screen-level Compose test" under Not verified. Reading the code confirms the
  wiring is correct today (see Checked and holds), so this is a guard for later work, not a bug.
- Fix: one Robolectric test for each of Search and Browse, with a Blur-covered fixture. Use v2 rule and
  `IdlingRoomExecutor` per LESSONS. At minimum, route `rememberLibraryMetadata`'s filter through a named
  non-composable function and assert on that.

### P3-3. Blank-rating decision: right for this package, but the note misstates Android's rules

- `android/app/src/main/java/io/github/cidy02/kudos/library/LibraryPrivacy.kt:20, 90-96, 112`
- iOS confirmed: `PrivacyGate.needsReveal` = `isAdult || hasUndeterminedRating` (`MatureContent.swift:424-425`).
  `hasUndeterminedRating` = blank rating plus an AO3 id or AO3 source URL (`:438-441`). iOS's
  `isBlurred(SavedWork)` also blurs such a work in the Library in either mode (`isPrivacyUndetermined`).
  The T-630 test fixture `undetermined` (rating `"   "`, `ao3WorkID: 1002`) expects it out of Jump Back
  In. `sparseCoveredWorksDoNotTakeLocalSearchSlots` (`ConcealedWorkSweepTests.swift:1398`) is built
  entirely on such works.
- Android: `LibraryPrivacy.visibility` uses `isAdultRating("") == false`, so the Library, Home and
  readers draw such a work by name. Hiding it only in Search and Browse would hide from Search a work the
  Library names. Keeping Android's one SavedWork rule is consistent inside Android. This is a
  Library-wide parity gap to open as its own audit row, not a blocker here.
- Inaccuracy in the note (Decision 1): "Android has no undetermined-rating rule anywhere" is not quite
  true. `remoteVisibility` already blurs a blank-rated remote listing in both modes (`LibraryPrivacy.kt:112`,
  iOS `isBlurred(remoteID:)`), and `remoteRowVisibility` keeps that blur when the local copy is blank
  too. So today the same AO3-backed blank-rated work can be named in Search's "In Your Library" list
  and blurred in AO3 results below it. That split predates FIND-5 and FIND-5 doesn't widen it (on the
  author page, the badge goes through `remoteRowVisibility` and stays consistent with the card). The
  follow-up row should cite it.

### P3-4. Revealing an AO3 listing doesn't reveal the saved copy (pre-existing, safe direction)

- `android/app/src/main/java/io/github/cidy02/kudos/app/PrivacyGate.kt:18` (`isRevealed(workId)`), used by
  `LibraryPrivacy.visibility:27`, therefore by `isConcealed`
- iOS `isRevealed(SavedWork)` also matches `revealedRemoteIDs` by the work's AO3 id (`MatureContent.swift:279-283`).
  Android matches only the local id. So a Blur-covered saved work whose AO3 card was revealed by its
  remote id alone stays out of Search's local list and out of Browse's figures on Android, while iOS
  lists it. This is not a leak; it predates FIND-5 and applies across the Library. Note it for the same
  audit row as P3-3.

## Checked and holds

- **Every caller of `rememberShownWorks` / `rememberLibraryMetadata`** (grep of `android/app/src/main`):
  Browse root, fandom list, fandom/tag works filter suggestions, author works badge. All four are
  summaries, and iOS uses `worksExposingMetadata` for each counterpart. Library, Home, work detail and
  reader don't call it, so the stricter Blur rule hides nothing iOS shows.
- **`withoutHidden` is correctly left alone** in `ui/components/WorkRowActions.kt:75` (identity index for
  remote rows). A Blur-covered local copy must stay in that index so `remoteRowVisibility` blurs its AO3
  listing.
- **Semantics match iOS `isConcealed` / `worksExposingMetadata`**: independent of mode, off returns all,
  a single reveal or reveal-all restores, and `includingRevealed` defaults to true (no caller in scope
  passes false on iOS). There is no Hide Explicit privacy setting on Android; `hideExplicit` is a
  tag-follow filter and doesn't apply.
- **Search matching filters before the 20-work and 12-fandom caps** (`SearchViewModel.kt:110`, then
  `computeSearchLocalMatches`). A covered work matches by no field, can't take a slot (the property
  behind iOS's `sparseCoveredWorksDoNotTakeLocalSearchSlots`) and names no library fandom. Library
  fandoms are taken from uncovered works only, so a covered fandom isn't filtered out of "Fandoms on
  AO3" either, as on iOS.
- **Relock and debounce windows in Search**:
  - The VM recomputes as soon as works or the privacy predicate change; only the query is debounced.
  - The screen's `exposableNow` recheck (`SearchScreen.kt:273-275`) covers the frame where the screen's
    `reveal` collector runs before the VM's. It also covers the stale value that
    `stateIn(WhileSubscribed(5000))` replays when you come back to Search after a background relock.
  - The screen's `privacy` starts at `PrivacySettings()` (hide on), so it fails closed.
  - A reveal or a newly saved work only adds; it never exposes early.
- **Search UI**: covered works aren't composed at all, so painted text, TalkBack and the obscured-row
  path don't apply. The selection title, select-all and bulk bar read the rechecked list. The empty or
  More state reads `localMatches.works`. Tag and collection rows carry no counts on Android.
- **Browse relock**:
  - `BrowseDerived.drawable` withholds unless the pass's work ids are a subset of the currently exposed
    ids. That is sufficient: nothing derived can name a work that is covered now, whether the cause is
    a relock, Hide Mature turned on, or a rating change to adult.
  - All three draw sites use `shown` (`BrowseScreen.kt:197, 223, 228`); no read of `derived.` remains.
  - Cluster chips are AO3-only (`CategoryStats.kt:108-120`), and "N downloaded" is drawn only when
    `savedCount > 0`.
  - `rememberLibraryMetadata` starts at `UNREAD_SETTING` (Hide).
- **Fandom list**:
  - The `displayed` recheck is idempotent over the already-filtered `shown`.
  - Row stars and download counts, plus the filter sheet's tallies, read the live index.
  - The tally and the letter sections read `displayed`.
- **Author badge**:
  - It is built from uncovered works only, so its `isConcealed` check is redundant but harmless.
  - The `remoteRowVisibility` gate is the same function the card uses, so a badge never sits over a
    blurred card.
  - Privacy and reveal come from the same `LibraryMetadataWorks` snapshot as the index.
- **Test-only parameter**: `savedWorksSource` defaults to null, and `SearchViewModel.factory` doesn't
  pass it. The rename `hiddenWorks` to `concealedWorks` has no other callers (grep).
- **Main dispatcher, per LESSONS**: it is set in `@Before` and reset in `@After`, outside `runTest`.
- **CI**: `gh run view 51149897340` reports success for both jobs at `274b57d7`. The only later commit
  changes the note.
- **Nothing committed** has a machine path or personal data. The only path-like string is the branch name.

## Caveats

- No Android SDK here, so nothing was built or run. Composition order, `collectAsState` timing and the
  one-frame windows were judged from the code, not observed.
- TalkBack wasn't exercised. The claim that nothing is read rests on covered works never reaching
  composition on these screens.
- The Recents thumbnail taken before a background relock is out of scope; it affects the Library too.
- The "Possible iOS bugs" in the note were spot-checked: `localChips` does count `tag.works` and
  `col.works` with no privacy filter (`SearchView.swift:926-938`). The Jump Back In visit claim wasn't
  verified.
