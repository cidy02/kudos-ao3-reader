# FIND-3: Fandom-scoped tag autocomplete and 2-character gate

Branch `claude/android-parity-find-3`, based on `claude/android-parity-wave2` (5d550d20). Audit row A-048.

## What changed

The Search filter tag picker (Fandoms, Characters, Relationships, Additional Tags in Search,
Browse fandom/tag works, author works and account works filters) now asks AO3 the way iOS does
under policy row T-665.

- **Fandom scoping.** `AO3TagAutocompleteRepository.autocomplete` takes `fandoms`. With at least
  one chosen fandom, Characters ask `/autocomplete/character_in_fandom` and Relationships ask
  `/autocomplete/relationship_in_fandom`, with `fandom=<names joined by commas>`. Fandom,
  Additional Tags (`freeform`) and Tag keep `/autocomplete/<kind>`, as does any kind with no
  fandom chosen. Chosen fandoms are split on commas, trimmed, blanks dropped and de-duplicated
  ignoring case, first spelling kept (iOS `normalizedAutocompleteFandoms`). The address builder is
  now the pure `AO3TagAutocompleteRepository.autocompleteUrl(kind, term, fandoms)`, null for a
  blank term. OkHttp writes `+` as `%2B`, `&` as `%26`, space as `%20`; it also encodes `/` and `,`
  (iOS leaves those two bare), which Rails decodes to the same values.
- **Two characters, 300 ms, cancel.** New `search/FilterTagAutocomplete.kt` holds
  `FilterTagAutocompleteController`, a port of iOS `TagPickerAutocompleteController`: nothing is
  asked until the trimmed term has 2 characters (counted as grapheme clusters, like Swift's
  `String.count`), then it waits 300 ms; a new term, kind or fandom list, or closing the picker,
  cancels the waiting or in-flight request; a failed answer shows as no results. The picker used
  to ask at 1 character (`minimumTermLength = 1`). The repository's own default gate stays 2, so
  `autocomplete` with a 1-character term asks nothing either.
- **Requests stay on the shared client.** The fetch is still `client.get`, so the allow-list,
  coalescer, 600 ms pacer, 40-per-60 s budget and maintenance hold all apply (a test pins the
  pacer for two scoped calls). Tests use fakes only.
- **Free text kept, spelled as AO3 spells it** (see Decisions 1). Rows are built by
  `filterTagPickerRows`: a typed name, or a library suggestion, that matches (ignoring case) a
  name AO3 answered while this picker was open, a popular tag, a library tag or a chosen tag takes
  that spelling, AO3's first; each name appears once. A typed name nothing matches stays as typed.
- **Results header.** "Matching “term”" once a term is asked, "Results" before (iOS
  `TagPickerCopy.resultsSectionHeader`).
- **While a newer term is asked**, the previous answer is not drawn under the "Searching…"
  placeholder (iOS shows only the placeholder).
- **Demo network** answers the two scoped routes locally, as their unscoped kinds.
- **Writing's tag editor is unchanged**: `editorAutocomplete` stays unscoped with its 1-character
  gate, as iOS `AO3TagAutocomplete.suggest` (1bp/1bu).

Files: `network/ao3/search/AO3TagAutocompleteRepository.kt`, `search/FilterTagPicker.kt`, new
`search/FilterTagAutocomplete.kt`, `network/ao3/DemoNetwork.kt`.

## iOS files followed

- `kudos-ao3-reader/Services/AO3Client.swift` (`autocompleteTags(kind:term:fandoms:)`,
  `autocompleteURL(kind:term:fandoms:)`, `normalizedAutocompleteFandoms`, `parseAutocomplete`)
- `kudos-ao3-reader/Features/Search/TagSelectField.swift` (`TagPickerAutocompleteController`,
  `TagPickerView` wiring: `onChange(of: query)`, `onChange(of: fandomContext)`, `onDisappear`;
  `TagPickerCopy.resultsSectionHeader`)
- `kudos-ao3-reader/Features/Search/AO3FilterPanel.swift` (`selectedFandoms` is what scopes)
- `kudos-ao3-reader/Services/AO3TagAutocomplete.swift` (`accept`, `freeTypedTerm`: case-insensitive
  matching used for the free-text spelling)
- `docs/AO3_NETWORKING_POLICY.md` row "Tag autocomplete (T-665)"

## Tests

- `network/ao3/search/AO3TagAutocompleteScopeTest.kt`, mirroring iOS
  `KudosTests/TagAutocompleteTests.swift`: `everyTagKindHitsItsOwnAO3Endpoint`,
  `theSearchTermUsesAO3sOwnParameterName`, `aBlankTermMakesNoAddress`,
  `surroundingWhitespaceIsTrimmedRatherThanSent`, `tagNamesNeedingEscapingSurviveTheRoundTrip`,
  `singleFandomScopesCharacterAndRelationshipEndpoints`,
  `twoFandomsWithSpacesAmpersandSlashAndPlusEncodeSafely`,
  `unscopedFallbackWhenNoFandomChosenOrKindHasNoScopedRoute`,
  `clientScopedAutocompleteRequestsScopedEndpointPacesAndParsesJSON` (real `OkHttpAO3Client` with
  an interceptor that answers every call, fake clock: starts at 0 and 600 ms). Android-only:
  `chosenFandomsAreSplitTrimmedAndDeduplicatedIgnoringCase`,
  `termLengthCountsCharactersAsAReaderDoes`, `searchAsksScopedRouteAndWritingNeverIs`.
- `search/FilterTagAutocompleteControllerTest.kt`, mirroring iOS `TagAutocompleteBehaviorTests`
  with virtual time instead of the sleep gate: `pickerEnforcesTwoCharacterFloor`,
  `pickerDebouncesAndCancelsSupersededTermBeforeFetching`,
  `pickerCancelsInFlightRequestWhenTermChanges`, `pickerCancelStopsPendingSearch`; plus
  `changedFandomsAskAgainForTheSameTerm`, `aFailedAnswerShowsNoResults`,
  `eligibleTermTrimsAndNeedsTwoCharacters`, `resultsHeaderNamesTheAskedTerm`.
  `FilterTagPickerRowsTest` in the same file mirrors iOS `AO3TagAutocompleteTests`
  (`aTermNoSuggestionMatchesIsOfferedOnItsOwnRow`, `aTermASuggestionAlreadyIsNeverDuplicated`,
  `aTermAlreadyChosenIsNotOfferedAgain`, `aTermWithNoSuggestionsAtAllStillPosts`) for the picker's
  free text.
- `search/FilterTagPickerPopularTest.kt`: `oneCharacterSearchReachesTheAutocompleteClient` pinned
  the old 1-character behaviour and is replaced by
  `oneCharacterAsksNothingAndTwoReachTheAutocompleteClient`; new
  `charactersAskTheChosenFandomAndTypedNamesTakeAO3sSpelling` (Compose: scoped address, and a
  typed "james t. kirk" is added as "James T. Kirk").
- `network/ao3/DemoTagAutocompleteTest.kt`: `fandomScopedRoutesAnswerLocallyWithoutSockets`.

REGRESSION_TEST_MATRIX "Networking politeness" is an iOS document; it is not edited here.

## Decisions (and how to reverse each)

1. **Free-text entry stays (owner decision still open).** The audit leaves keeping it to the
   owner; until they decide, the Android extra is kept and its casing is normalised against what
   AO3 answered, as the package asks. iOS has no free text, because a wrongly cased name makes
   otwarchive apply two filters. A typed name AO3 never answered (for example a tag typed whole
   and tapped before the 300 ms answer arrives) is still added as typed, so the risk is smaller,
   not gone. Reverse (match iOS): in `FilterTagPicker.kt` pass `typed = emptyList()` (and
   `library = emptyList()` to drop library suggestions too) to `filterTagPickerRows`.
2. **The gate applies to the comma token being typed**, not to the whole field, because Android's
   picker accepts comma lists ("Time Travel, fl" asks for "fl"). Reverse: pass `query` instead of
   `currentToken` to `autocomplete.update`.
3. **Characters are counted as grapheme clusters** (`java.text.BreakIterator`), as Swift's
   `String.count`, so one emoji does not pass the 2-character gate. This also applies to the
   repository's gate (writing's 1-character gate is unaffected, since any nonblank term is at
   least one cluster). Reverse: use `trimmed.length` in `autocompleteTermLength`.
4. **Library suggestions still show from one character.** They are local, ask nothing, and the
   package is about requests. Reverse: filter `library` by `activeTerm != null`.
5. **"Matching “term”" header ported** with this package, since it is the same section and the
   same term. Reverse: make `filterTagResultsHeader` return "Results".
6. **A chosen tag that was stored with the wrong casing is not rewritten.** Nothing stored
   changes; AO3's spelling is offered as its own row next to it. Reverse: not applicable.
7. **Browse fandom works pages scope with the page's fandom(s)** (`FandomWorksScreen` already
   passes them as the picker's fandom context; iOS `FandomWorksView` also feeds the filter panel's
   fandoms). Unchanged call sites.

## Possible iOS issues (not fixed)

- None found that is clearly a bug. Two observations: the "Popular in …" list reads only the
  first chosen fandom while autocomplete is scoped to all of them (Android does the same); and
  `AO3Client.parseAutocomplete` requires both `id` and `name` as strings, so one odd row fails the
  whole answer, where Android's parser keeps the other rows (pre-existing difference).

## Not checked / device only

- No local Android SDK: compile, unit tests and lint ran only in GitHub Actions.
- Nothing contacted AO3. That `character_in_fandom` / `relationship_in_fandom` answer the same
  JSON shape is taken from iOS's notes and otwarchive source, not checked live from Android.
- The Compose test's "one character asks nothing" half waits 1.5 s under Robolectric's clock; the
  strict timing is pinned by the virtual-time controller tests.
- `search/TagSuggestField.kt` has no callers; it already gates at 2 characters and 300 ms but is
  never scoped. Left as it is.
- On a phone: typing speed against the 300 ms wait on a slow phone; that a fandom-scoped
  Characters search in a real filter shows that fandom's characters; TalkBack reading of the
  "Matching “…”" header.

## CI

Final run **50879123179** on 07893844 (the last commit touching `android/`; this note's commit is
docs-only and starts no run): **success**, both jobs green on attempt 3.

- Attempt 1: "Build and unit tests" failed in 28 s resolving the Kotlin Compose Gradle plugin from
  the plugin portal (infrastructure); the Kokoro v1.0 variant job passed (assemble and all unit
  tests).
- Attempt 2: 5,419 tests, 1 failed: `QueueSectionsScreenTest > sortOpensSortNewAndKeepSortsTheWork`
  (Compose wait timeout in Sort New; on the LESSONS.md flaky list, area not touched here).
- Attempt 3: success (`./gradlew build`: compile, unit tests, lint).

Earlier run 50875110710 (84619057) found four of this package's controller tests failing: they ran
the controller in `backgroundScope`, which `advanceUntilIdle` does not wait for. Fixed in 07893844
by running it in the test scope.
