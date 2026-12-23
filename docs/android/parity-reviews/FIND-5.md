# FIND-5: Privacy Blur in Search local matches and Browse (row A-053)

Branch `claude/android-parity-find-5`, cut from `origin/claude/android-parity-wave2` at 2cbb1c51.
iOS rows ported: T-634 (Search's local list probed a covered title in Blur), T-630 (Browse named a
covered work in Blur), and the parts of T-624 that touch these screens (Search's local fandom
chips, filter suggestions). The rule ported is iOS's current one: a covered work (Hide or Blur,
until revealed) exposes nothing, in painted text or anything TalkBack reads, and matches by no
field at all.

## What changed and why

| Surface | Android before | Android now | iOS followed |
| --- | --- | --- | --- |
| Search, on-device works | only Hide-mode works were dropped; in Blur a covered work matched by title, author, summary or tags and drew its "Hidden mature work" row, so typing spelled out a covered title | a covered work (Hide or Blur, until revealed) is not matched at all | `SearchView.swift` `computeLocalMatches` + `canExposeLocalMatch` (`!gate.isConcealed`) |
| Search, "Fandoms in Your Library" | fandoms of every non-hidden work, so a Blur-covered work's fandom was listed | only fandoms of works that are not covered | `computeLocalMatches` (`gate.worksExposingMetadata`), `localChips` |
| Search, after a relock | the debounced snapshot could still list a work revealed a moment ago | the snapshot is rechecked against the gate on screen (`SearchLocalMatches.exposableNow`): a now-covered work drops out and a fandom stays only while an uncovered work carries it; select-all and the selection count read the rechecked list | `SearchView.localWorks`, `localChips` ("recheck against the live gate") |
| Search, filter sheet tag suggestions | from non-hidden works | from uncovered works | T-622/T-624 rule (`worksExposingMetadata`); iOS has no such list in the AO3 filter (see Decisions) |
| Browse root (Jump Back In, category cards) | `rememberShownWorks` dropped Hide only: a Blur-covered read work put its fandom in Jump Back In, marked a chip familiar and counted as downloaded | only uncovered works feed them | `MediaBrowserView.library` / `librarySnapshots` |
| Browse root, after a relock | the off-main pass kept drawing the old Jump Back In and counts until it finished | a pass made from a work that is now covered is withheld (`BrowseDerived.drawable`): no Jump Back In, no downloaded count, no familiar chips, AO3's own counts stay, until the next pass lands | `MediaBrowserView.visibleStats` / `CategoryStats.withoutLibraryMetadata` |
| Browse fandom list (category) | a Blur-covered work starred its fandom and counted its download | only uncovered works | `FandomListView.library` / `libraryIndex(for:gate:hideMature:)` |
| Browse fandom list, after a relock | "Favourited" / "Downloads" filters kept a family from the old pass | library-backed filters recheck the live index before drawing | `FandomListView.displayedFamilies` |
| Fandom / tag works page, filter suggestions | from non-hidden works | from uncovered works | as Search |
| Author works page, local badge ("Downloaded / Favorite / Finished") | shown above a blurred listing when the saved copy was Blur-covered | nothing for a covered copy, and nothing over a listing drawn blurred (its AO3 rating is adult while the copy is not) | `worksExposingMetadata` (T-630's rule; iOS has no such badge, see Decisions) |

Shared helpers (separate hunks, nothing removed):
- `LibraryPrivacy.isConcealed` and `LibraryPrivacy.worksExposingMetadata` (iOS
  `PrivacyGate.isConcealed(_:enabled:)`, `worksExposingMetadata(in:enabled:)`). Covered means
  `LibraryPrivacy.visibility != Visible`, the rule the Library already uses.
- `rememberShownWorks` now returns works exposing metadata (it had four callers, all of them
  "marks, counts or suggests": Browse root, fandom list, fandom/tag works, author works);
  `rememberLibraryMetadata` returns the same list with the setting and reveals it was taken under.
- `SearchViewModel`'s `hiddenWorks` parameter is renamed `concealedWorks`; a defaulted
  `savedWorksSource` parameter lets a test give the works to match.

Files: `library/LibraryPrivacy.kt`, `library/ShownWorks.kt`, `search/SearchLocalMatches.kt`,
`search/SearchViewModel.kt`, `search/SearchScreen.kt`, `browse/BrowseScreen.kt`,
`browse/FandomListScreen.kt`, `browse/FandomWorksScreen.kt` (comment only),
`browse/BrowseLocalIndicators.kt`, `author/AuthorWorksScreen.kt`.

iOS files read: `Features/Search/SearchView.swift`, `SearchLocalResultsList.swift`,
`SearchCombinedResultsLogic.swift` (no privacy logic; its layout is FIND-6),
`MediaBrowserView.swift`, `MediaBrowserJumpBackIn.swift`, `FandomListView.swift`,
`Features/Privacy/MatureContent.swift`, `Features/Browse/NativeBrowseView.swift`;
tests `KudosTests/BrowseAndWorkDetailRulesTests.swift`, `KudosTests/ConcealedWorkSweepTests.swift`.

## Tests added

- `search/SearchLocalMatchesPrivacyFind5Test` (JVM, no Robolectric):
  - `blurMatchesACoveredWorkByNoFieldWhileTyping`: every prefix of a covered title, its summary,
    its tag and its author match nothing in Blur, and its fandom is not offered; the uncovered work
    still matches by its own fields. Mirrors `ConcealedWorkSweepTests` `.localSearch` (T-634).
  - `revealRestoresTheMatchAndRelockOrHideDropsItAgain`: reveal restores the work and its fandom,
    a relock drops them without a new keystroke, Hide drops them, privacy off matches.
  - `aSnapshotTakenWhileRevealedIsRecheckedAfterRelock`: `exposableNow` drops a now-covered work
    and a fandom only it carries, keeps a fandom an uncovered work shares, and returns the same
    object when nothing changed. Mirrors `localFandomChipsUseOnlyUncoveredWorks` (T-624).
  - `theMetadataRuleCoversBothModesUntilRevealed`: `worksExposingMetadata` in Blur, Hide, off,
    with one reveal and with reveal-all.
- `browse/BrowsePrivacyBlurFind5Test` (JVM):
  - `blurExcludesCoveredWorksFromJumpBackInFavouritesAndCounts` and
    `hideModeKeepsGeneralAndExcludesCoveredWorks`: mirror the two iOS T-630 tests in
    `BrowseAndWorkDetailRulesTests` case by case (Explicit, Not Rated, General, local unrated;
    reveal, relock, privacy off), except the AO3-backed blank rating (see Decisions).
  - `categoryStatsCountOnlyUncoveredWorks`: the category card's downloaded count and familiar
    chips.
  - `aPassMadeFromANowCoveredWorkWithholdsItsLibraryFigures`: the relock window
    (`BrowseDerived.drawable`); a library that only grew does not withhold.
  - `favouritedOnlyFamiliesAreRecheckedAgainstTheLiveIndex`: `displayedFamilies`' recheck for the
    Favourited and Downloads filters.
  - `localIndicatorsShowNothingForACoveredWorkOrABlurredListing`: the author page's badge.

All content is invented; nothing contacts AO3.

## Decisions (and how to reverse them)

1. **An AO3-backed local work with a blank rating is not treated as covered.** iOS conceals it
   ("undetermined rating", `PrivacyGate.hasUndeterminedRating`) and its T-630 test expects it out
   of Jump Back In. Android has no undetermined-rating rule anywhere: `LibraryPrivacy.isAdultRating("")`
   is false, so the Library draws such a work openly. Adding the rule only to these screens would
   drop from Search a work the Library shows by name, so this package keeps Android's one rule
   (`visibility != Visible`). This is a separate parity gap for the Library as a whole (Library,
   Home, reader rows, Search, Browse together); I recommend an audit row for it. Reverse (here
   only): in `LibraryPrivacy.isConcealed`, also return true when `privacy.hideMatureContent`,
   the rating is blank, `WorkIdentityIndex.ao3WorkId(work) != null` and the work is not revealed.
2. **Covered works leave the list instead of drawing a blurred row.** That is iOS's current
   behaviour (T-634); the old Android comment "audit A18-4: the Library's blur applies" described
   the blurred row. The blur path in `LocalMatchesList` is kept as a second line of defence but no
   longer receives covered works. Reverse: pass `LibraryPrivacy.visibility(...) == Hidden` as
   `concealedWorks` in `SearchScreen` and drop the `exposableNow` recheck.
3. **Android-only surfaces follow the same rule.** The filter sheets' local tag suggestions
   (Search, fandom/tag works) and the author page's local badge have no iOS counterpart; they read
   covered works' tags and states, so they use `worksExposingMetadata` too. Reverse: call
   `LibraryPrivacy.withoutHidden` in `SearchScreen.localTagSuggestions`, and use the two-argument
   `BrowseLocalIndicators.forWork` over `rememberShownWorks` output built with `withoutHidden`.
4. **The badge is also withheld over a listing drawn blurred** (AO3 rates it adult, the saved copy
   is not covered): the card names nothing, so neither does its badge. Reverse: drop the
   `remoteRowVisibility` check in `BrowseLocalIndicators.forWork(…, privacy, reveal)`.
5. **The Browse relock check compares work ids, not a privacy key.** iOS withholds when the
   privacy key changed (`hideMature|revealGeneration`). Android withholds when the pass used a work
   that is not in the uncovered list now, which is the same on a relock or Hide Mature turned on,
   and avoids blanking Jump Back In for a frame on a reveal or a newly saved work. A deleted work
   also withholds for one pass. Reverse: store `(privacy, reveal)` in `BrowseDerived` and compare.
6. **Clusters stay during the withheld frame.** iOS's `withoutLibraryMetadata` also empties
   `clusterFandoms`; Android's cluster chips are AO3's twelve biggest families with no library
   input, so they stay. Familiar marking comes from `recentFandoms`, which is emptied.
7. **Jump Back In still lists Browse visits after a relock**, as iOS does (visits are not filtered
   by privacy on either platform).

## Possible iOS bugs (not fixed; iOS code untouched)

- Search's local tag and collection chips count covered works: `SearchView.localChips` counts
  `tag.works` / `col.works` with no privacy filter, so in Blur a chip such as "Comfort 3" can count
  a covered work, while the fandom chips beside it count uncovered works only. T-624 made the
  Library's Blur counts uncovered-only. Android shows no counts here today; FIND-6 (chips with
  counts) should decide with the owner.
- Jump Back In keeps a fandom opened from a revealed covered work's card: while revealed the card
  exists only because of the covered work, tapping it records a Browse visit
  (`NativeBrowseView.openFandom` → `ReadingLogService.markVisited`), and visits are not filtered, so
  after a relock the fandom stays in Jump Back In. Low confidence that this is unwanted: it is a
  real visit. Android matches iOS.

## Not verified

- No local Android build: compile, tests and lint ran only in CI (below).
- No screen-level Compose test for the relock window: the rules are pure functions tested on the
  JVM; that the screens call them in the right place was checked by reading the code only.
- TalkBack reading: covered works no longer reach these lists at all, so nothing of theirs is
  composed; not checked with TalkBack.

## Device-only checks

- Blur on: in Search, type a covered work's title letter by letter, then a word from its summary
  and one of its tags: no "In Your Library" row and no library fandom; reveal it (or Show mature)
  and it appears; leave the app (relock) and come back: it is gone without retyping.
- Blur on, a covered Explicit work read recently: Browse's Jump Back In does not name its fandom,
  the category card does not count it as downloaded; the fandom list does not star its fandom or
  count it under Downloads, and the Favourited filter does not list it.
- Author page with a covered saved work: no Downloaded/Favorite badge above its blurred listing.

## CI

- Run 51142955361 (9aa8b563): the two view-model tests in `SearchLocalMatchesPrivacyFind5Test`
  failed: the test reset `Dispatchers.Main` inside `runTest`, and the view model's sharing resumed
  on the missing Main when its collector left. In the Kokoro job that leaked exception also failed
  `AO3ResultsParityComposeTest` ("uncaught exceptions before the test started"); the main job
  passed it. Fixed in 274b57d7 (Main set and reset around `runTest`), plus
  `WritingWorkActionsScreenTest` (flaky list) in the Kokoro job.
- **Final run 51149897340 (274b57d7): success, both jobs** ("Build and unit tests" and the Kokoro
  v1.0 variant), with no test failing, flaky ones included. The first attempt of the main job
  failed 104 Robolectric classes on "Failed to fetch maven artifact
  org.robolectric:android-all-instrumented" (infrastructure); one rerun of the failed job passed.
  The later commits on the branch touch only this note.
