# LIB-3: Library filter Authors facet

Branch `claude/android-parity-lib-3`, built on `claude/android-parity-wave2` (a7f82a66). No schema
change, no stored data changes: the filter state lives in memory only, as on iOS.

## What changed and why

iOS's Library filter has an Authors facet (`LibraryFilters.authors`, `LibraryFilterFacet.authors`);
Android had none. Android now has it, with iOS's matching, panel row, chips and privacy pruning.

- **Filter state** (`library/LibraryFilter.kt`): `LibraryFilterState.authors: Set<String>`. It counts
  toward `activeCount` (the badge and Reset), and `activeMembers` lists one member per author,
  after excluded tags and before the rating, as iOS `activeMembers` does. So each author chip
  removes only itself, and the empty state's drop counts and collision copy
  (`droppingEachActiveFilter`, `collidingFilterLabels`) name authors too. Two members that read
  the same get the facet in brackets ("Angst (author)").
- **Author names** (`LibraryAuthorNames` in `LibraryFilter.kt`, iOS `LibraryFilters.authorNames(on:)`
  and `authorNames(in:)`): verified AO3 identities win (each `displayName`, trimmed, blanks
  dropped). Without them, a work with an AO3 id (`ao3WorkID`, or a `works/<number>` path in its
  source address, iOS `WorkTags.ao3WorkID(from:)`) has its byline split on commas; any other work
  is one name, so an imported "Le Guin, Ursula K." stays one author. The picker lists the
  distinct names, sorted.
- **Identity decoding** (`network/ao3/author/AO3AuthorIdentities.displayNames`): iOS decodes the
  stored `authorIdentitiesJSON` as one array (`AO3AuthorIdentityCodec.decode`), so one bad entry
  gives no identities at all and the byline is used. Android now reads it the same way: every
  entry needs a text `displayName` and a known `kind` (registered, orphaned, anonymous, deleted),
  and `username`, `pseud`, the three URLs and `userID` must have the right type when present.
- **Matching** (`library/LibraryQuery.kt` `matchesFilters`): a work matches when every selected
  author is one of its names, exactly (iOS `authors.isSubset(of:)`).
- **Filter panel** (`library/LibraryFilterPanel.kt`): an "Authors" group with an "Authors" row,
  directly under the Sort and Rating panel and above Categories, as in iOS
  `LibraryFilterPanel.form`. The row opens the same searchable picker the tag rows use ("Filter
  Authors", "Your Library has no authors yet."), offered from uncovered works only. Selected
  authors show as included pills on the row and as included chips in the Active block.
- **Pruning covered works** (`keepingWorkFacets`, `keepingUncoveredWorkFacets`, iOS
  `keepingWorkFacets(from:)` and `keepingUncoveredWorkFacets(in:gate:hideMature:)`): with Hide
  Mature on, a work-derived selection that only covered works supply is dropped. "Covered" is
  Android's `LibraryPrivacyVisibility` other than Visible (Hide mode drops those works before
  the filter sees them). This is applied where iOS applies it: the Library (`LibraryQuery.buildState`,
  so its shelves, rail, badge, empty state and panel all read the pruned set), collection pages
  (`CollectionDetailScreen.kt`), queue pages (`QueuePageScreen.kt`) and Home section pages
  (`home/HomeSectionListScreen.kt`). A relock therefore removes a covered-only author at once.
- **Home summary chips** (`home/HomeSectionListScreen.kt` `homeFilterSummaryLabels`): authors follow
  the user's own tags, as in iOS `summaryLabels`. The chips are now keyed by position as well as
  text, because an author, a user tag and a language can read the same and a duplicate key would
  crash the row.

iOS files followed: `Features/Library/LibraryFilters.swift`, `Features/Library/LibraryFilterPanel.swift`,
`Features/Privacy/MatureContent.swift` (`worksExposingMetadata`), `Models/AO3AuthorModels.swift`
(`AO3AuthorIdentity`, `AO3AuthorIdentityCodec`), `Services/WorkTags.swift` (`ao3WorkID(from:)`),
and the call sites of `keepingUncoveredWorkFacets` in `LibraryView.swift`, `Collections.swift`,
`ReadingQueueBrowser.swift` and `HomeSectionListView.swift`.

## Tests added

`android/app/src/test/java/io/github/cidy02/kudos/library/LibraryFiltersAuthorsTest.kt`:

- `authorsAndRatingsMatchAndDropWhenTheWorkIsCovered`: iOS `LibraryFiltersTests.authorsAndRatingsMatchAndDropWhenTheWorkIsCovered`.
- `authorNamesPreferVerifiedIdentitiesAndSeveralAuthorsMustAllMatch`: iOS `authorNamesPreferVerifiedIdentitiesAndRatingsMatchAnySelected`
  (the author half, and chip removal keeping the other filter; Android's rating is one choice).
- `importedCreatorWithACommaMatchesOneAuthor`: iOS test of the same name, plus the `works/<id>` path rule.
- `identitiesDecodeWholeOrFallBackToTheByline`: iOS `AO3AuthorIdentityCodec.decode` behaviour.
- `authorMembersSitAfterExcludedTagsAndCollisionsNameThem`: iOS `activeMembers` order and the
  repeated-label rule; collision labels and drops with two authors.
- `everyWorkFacetIsKeptOnlyWhileAnUncoveredWorkSuppliesIt`: iOS `keepingWorkFacets(from:)` per facet.
- `relockUnderHideMatureDropsACoveredOnlyAuthorFromTheLibraryState`: `LibraryQuery.buildState`
  revealed, relocked and with Hide Mature off.

`LibraryFilterPanelParityTest.authorsGroupOffersOnlyUncoveredBylinesAndStagesTheSelection`
(Robolectric): the group's place, the picker offering only uncovered bylines, and the staged
selection applied by "Show 1 Work".

One existing fixture changed: `LibraryFilterCollisionTest.sectionCountsAreBeforeFiltersButAfterPrivacyAndMembership`
gave its Teen work the rating "Teen And Up", which both apps treat as an unknown, adult rating,
so Hide mode hid it and the new pruning dropped the Teen filter that only it supplied (iOS does
the same). The fixture now uses AO3's full "Teen And Up Audiences", which keeps the test's point.

`KudosTests/FilterSummaryLabelTests.swift` covers the AO3 Search filter labels, not the Library's,
so it has no authors case to port. REGRESSION_TEST_MATRIX row: "Library filters".

## Decisions

1. **Placement follows the iOS code, not the audit block.** The block says "an Authors row in
   Tags and creators (between Your Tags and Fandoms)". iOS's form has its own "Authors" section
   right after Sort and Rating; only its Active-filters list and summary chips put authors
   between your tags and fandoms. Android does the same. To reverse: move the
   `LibraryMultiSelectRow("Authors", …)` call into the `LibraryFilterGroup("Tags and creators")`
   block after Your Tags and delete the `LibraryFilterGroup("Authors")` wrapper.
2. **Pruning covers every work facet, as iOS's does**, not only authors: fandoms (with bare
   family names), characters, relationships, additional and excluded tags, language and rating.
   Android also prunes its text `ratings` set and its single `rating` (iOS has a rating set).
   User tags, collections and Android's status toggles are not work metadata and are kept. To
   reverse for the other facets: make `keepingWorkFacets` touch `authors` only.
3. **Pruned on read, not written back at relock.** Every page uses the pruned set for results,
   badge, chips and the panel, and the panel commits it when it is applied. iOS also writes the
   pruned set back when the reveal state changes (`pruneCoveredLibraryFacets`), so on iOS a
   covered-only author stays gone if the work is later revealed again; on Android it comes back
   with the reveal, until the filters are next edited. Nothing covered is ever shown or
   matched either way. To reverse: on a reveal-state or Hide Mature change, write
   `keepingUncoveredWorkFacets` back into `LibraryViewModel.filters` and each page's state.
   Android's Library section pages share the dashboard's filters (iOS gives each section page
   its own), so there the selection is pruned against the whole Library rather than the
   section; it is still only ever kept by an uncovered work.
4. **The byline split uses iOS's path rule** (`LibraryAuthorNames.ao3WorkIdFromPath`): the path
   component after the first `works`, as a whole number, on any host. Android's
   `WorkTags.ao3WorkIdFromUrl` also accepts leading digits ("12abc") and was not used. To
   reverse: call `WorkTags.ao3WorkIdFromUrl` instead.
5. **Identity decoding is strict like iOS's Codable**, but does not check that a URL field is a
   valid URL or that a `userID` written as `5.0` is whole. To reverse (lenient): drop the type
   checks in `AO3AuthorIdentities.displayNames`.
6. **`LibraryFilterRequest` is unchanged.** The block lists it, but iOS has no route that opens
   the Library filtered to an author (`pendingLibraryTag` covers your tags, fandoms, characters,
   relationships and additional tags), and Android's fandom and tag requests already start from
   an empty filter, which clears authors.

## Possible iOS issues (not changed)

- iOS counts a saved work whose rating is blank but has an AO3 id as covered
  (`PrivacyGate.hasUndeterminedRating`), using `WorkTags.ao3WorkID(from:)`, which accepts any
  host. A file imported from another site whose address has a `/works/<number>` path is
  treated as an AO3 work: it is blurred while its rating is blank, and its creator name is
  split on commas by `authorNames(on:)`. Low confidence; it may be intended.
- iOS orders authors differently in two lists that describe the same filters: after your tags
  in the summary chips and the panel's Active block, but after excluded tags in `activeMembers`
  (the empty state's drop rows and collision copy). Android copies both orders.
- `authorNames(on:)` returns verified identities of every kind, so an anonymous or deleted
  creator's display text (for example "Anonymous") can be offered as an author. Probably intended.

## Android gaps seen, outside this package

- `LibraryPrivacy.visibility` treats a blank rating as not adult, so Android does not cover an
  AO3 work whose rating is still unknown, where iOS does (`hasUndeterminedRating`). Such a
  work's author is offered in the picker on Android.
- Once a filter is set, iOS matches only uncovered works (`matchingPopulation`); Android's
  `LibraryQuery.filterOnly` still matches covered works, shown as placeholders.
- Android's panel offers every rating; iOS offers only the ratings an uncovered work carries,
  and lets several be chosen.

## What only a person on a real phone can check

- A long author list in the picker at 200% font: the rows wrap and the picker scrolls.
- With Hide Mature on, select an author whose only works are mature, reveal, then relock: the
  author leaves the chips, the badge and the results at once (Library, a collection, a queue and
  a Home section page).
- TalkBack reads the Authors row and its pills, and the Active block's author chips as included.

## CI

Final Android commit 052b9f07, run 49995931689. Later commits touch only this note, which
does not start the Android workflow.

- Attempt 1: both jobs failed only on known flaky tests (OwnWorksScreenTest,
  CommentsViewModelDraftTest, LibraryHistoryScreenTest, SettingsSet1ParityTest). Every LIB-3
  test passed.
- Attempt 2: "Build and unit tests" passed in full (4904 tests). The Kokoro variant failed only
  LibraryHistoryScreenTest.historyAndFavoritesFilterHelpAndScopeControlSelection (4904 tests,
  1 failed, 10 skipped).
- Attempt 3 (Kokoro only): failed before tests ran, on a Robolectric jar download from Maven
  Central (HTTP 429).

Result: the main job is green; the Kokoro variant is red only on the known flaky list and an
infrastructure download error. Reruns stopped after three such attempts, as the brief says.
The earlier run 49992674844 (commit b17f5741) found two real failures in LIB-3's own tests,
fixed in 052b9f07.
