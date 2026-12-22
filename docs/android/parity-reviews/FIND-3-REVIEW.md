# FIND-3 adversarial review: fandom-scoped tag autocomplete and the 2-character gate

Row A-048. Branch `claude/android-parity-find-3` at dd4d6793, base 5d550d20. Reviewed the tree
(`git diff 5d550d20 HEAD` plus the files it touches and their callers), not the builder's note.
Nothing was changed or pushed, and no website was contacted.

## Verdict: LAND

There are no P1 or P2 findings. The networking behaviour matches iOS `TagPickerAutocompleteController`
and `AO3Client.autocompleteURL` and meets the T-665 row in `docs/AO3_NETWORKING_POLICY.md`. The four
P3s are a doc overstatement, the documented free-text risk (the owner decides it), a small counting
difference from Swift, and test gaps.

## Claims checked

| Claim | Result | Evidence |
|---|---|---|
| No request below 2 trimmed characters | CONFIRMED | `FilterTagAutocompleteController.eligibleTerm` gates before launch (FilterTagAutocomplete.kt:35-41, 63-67); the repository gates again with default 2 (AO3TagAutocompleteRepository.kt:92-93). The only caller that passed `minimumTermLength = 1` (the old picker) is gone; `TagSuggestField` has no callers and uses 2; Writing's `editorAutocomplete` keeps 1 and unscoped, as iOS `AO3TagAutocomplete.suggest`. |
| 300 ms debounce, one request per settled term | CONFIRMED | `delay(300)` inside the launched job; every `update` cancels the previous job first (FilterTagAutocomplete.kt:59-71). The LaunchedEffect is keyed on the comma token, kind and fandom list (FilterTagPicker.kt:133-135), so edits to earlier tokens ask nothing new. This is stricter than iOS, which calls update on every query change. |
| Cancels pending and in-flight on term, kind or fandom change and on close | CONFIRMED | `active?.cancel()` + generation check; `DisposableEffect(autocomplete){ onDispose { cancel() } }` plus the `rememberCoroutineScope` inside `if (picking)`. At the network layer, `AO3RequestCoalescer` cancels the shared job when its last waiter leaves, so the OkHttp call and any pacer wait are cancelled too. |
| Shared client: allow-list, coalescer, pacer, budget, maintenance hold | CONFIRMED | The fetch is still `client.get`. The allow-list is host-based (`AO3RedirectCookieRelay.isTrustedUrl`: https and archiveofourown.org or a subdomain), so both new routes pass without a list change and nothing new is opened. `clientScopedAutocompleteRequestsScopedEndpointPacesAndParsesJSON` pins the 600 ms pacer on the real `OkHttpAO3Client`. |
| Scoped routes only for character and relationship, with at least one fandom | CONFIRMED | `fandomScopedRoutes` map; fandom, freeform and tag stay unscoped, as do blank or comma-only fandom lists (unit-tested). |
| Fandom list normalisation as iOS | CONFIRMED | Split on `,`, trim, drop blanks, de-duplicate on `lowercase(Locale.ROOT)` with the first spelling kept; this matches Swift `lowercased()` and `split(separator:)`. Splitting on commas is safe because AO3 tag names cannot contain commas. Call sites pass `commaSeparatedValues(filters.fandom)` (included fandoms only, as iOS `selectedFandoms`), or the page's fandom on Browse fandom pages. |
| URL encoding | CONFIRMED | OkHttp `addQueryParameter` percent-encodes space, `&`, `+` (as `%2B`), `,`, `/`, `|` and non-ASCII (as UTF-8). Rack decodes all of these to the same values, so `&` never splits `fandom` and `+` never becomes a space. iOS leaves `,` and `/` bare; the server sees the same value either way. |
| Counting characters like Swift | MOSTLY CONFIRMED | `BreakIterator.getCharacterInstance` (ICU on device, JDK 21 in CI). Checked on JDK 21: 😀, e + U+0301, the family ZWJ emoji, a flag, a skin-tone emoji, CRLF and a Hangul jamo syllable each count as 1, which matches Swift. One difference: see P3-3. |
| Demo mode | CONFIRMED | `DemoNetworkInterceptor` adds both routes and answers them as their unscoped kinds (`removeSuffix("_in_fandom")`); a test shows no socket is opened. |
| Free text kept, casing taken from AO3 | CONFIRMED, residual risk documented | See "Free text" below. |

## Free text: can taking AO3's casing pick the wrong tag?

No wrong-tag case was found. `filterTagPickerRows` rewrites a typed or library name only when it
equals a known name ignoring case (AO3's current answer, then names AO3 answered earlier while the
picker was open, then popular tags, library tags and chosen tags). AO3 treats tag names that differ
only in case as the same tag, so a match ignoring case is the same AO3 tag, never a different one.
Kotlin's per-character `equals(ignoreCase = true)` is narrower than AO3's case- and accent-insensitive
collation, so it can fail to rewrite a name, but it cannot merge two distinct AO3 tags. The known
names all belong to the picker's own kind. The order puts AO3's spelling ahead of a library spelling
that may be stale. Rows are de-duplicated ignoring case, so LazyColumn keys stay unique. The ten
row tests cover this, and so does the Compose test where a typed "james t. kirk" is added as
"James T. Kirk".

Caveat: that AO3 tag names are unique ignoring case rests on otwarchive's database collation and on
the iOS notes. It was not checked here.

## Findings

### P3-1: The builder's note overstates where AO3 is asked
- **Where:** docs/android/parity-reviews/FIND-3.md:7-9; callers in author/AuthorProfileScreen.kt:767
  and account/AccountWorksListScreen.kt:515.
- **Summary:** The note says the change covers the "author works and account works filters". Both of
  those `SearchFilterSheet` calls pass no `autocompleteRepository`, which defaults to null, so their
  pickers ask AO3 nothing and offer only local and typed rows. Their header still changes to
  "Matching “ki”" once the term reaches two characters, even though no AO3 request is made.
- **Failure scenario:** On a phone, the owner opens an author's Works › Refine › Characters with a
  fandom chosen and expects AO3's fandom-scoped characters, as the note implies. None appear. No
  traffic or data is wrong. This is a doc and expectation issue, and the gap existed before this
  package.

### P3-2: A typed name tapped before AO3 answers keeps the reader's casing (documented; the owner decides)
- **Where:** search/FilterTagPicker.kt:139, 144-153; search/FilterTagAutocomplete.kt:105-121.
- **Summary:** While `isSearching` is true (at least 300 ms plus any pacer wait), the remote rows are
  hidden and the typed row shows exactly as typed. The same goes for a stale-cased library row, or
  for an accented or NFD variant, which a case-insensitive match never rewrites.
- **Failure scenario:** The reader types "fluff" and taps the row at once. "fluff" is stored as an
  included Additional Tag, and otwarchive applies two filters for it, the behaviour iOS avoids by
  having no free text. Once AO3 answers, "Fluff" appears as a separate clear row, and the wrong one
  is not rewritten (Decision 6). This is better than the base branch, which never rewrote a name.
  The builder states this risk in Decision 1, and keeping free text is the owner's call. A possible
  narrowing for later is to rewrite the name at tap time against the answer once it arrives, or to
  hide the typed row while its own token is being asked.

### P3-3: A small difference from Swift's character count for Indic conjuncts (PLAUSIBLE)
- **Where:** network/ao3/search/AO3TagAutocompleteRepository.kt:151-157.
- **Summary:** JDK 21's `BreakIterator` counts "क्ष" (ka, virama, ssa) as 2 characters. Unicode 15.1
  rule GB9c, which Swift's grapheme breaking is understood to follow in recent releases, makes it 1.
  On device the count depends on the ICU version that ships with the API level.
- **Failure scenario:** On Android, a reader who types one Devanagari conjunct sends one paced
  autocomplete request; iOS would send none. The effect on traffic is negligible. Swift's exact rule
  set was not checked here.

### P3-4: Test gaps
- **Where:** search/FilterTagAutocompleteControllerTest.kt, network/ao3/search/AO3TagAutocompleteScopeTest.kt,
  search/FilterTagPickerPopularTest.kt.
- **Summary:**
  - Nothing tests, at the Compose level, that closing the sheet cancels a pending or in-flight request.
    Only `controller.cancel()` is unit-tested, so the `DisposableEffect` wiring is not covered.
  - Nothing tests a non-ASCII term or fandom round trip (for example "Pokémon" or a Japanese fandom
    name), though the package names it.
  - `termLengthCountsCharactersAsAReaderDoes` has no ZWJ-sequence or flag case. Both count 1 on JDK 21.
  - The Compose "one character asks nothing" half uses a 1.5 s real-time wait. This is acceptable
    because the virtual-time controller tests pin the strict timing.
- **Failure scenario:** A later refactor moves the controller out of the sheet's scope, or drops the
  `DisposableEffect`. A request then keeps running after the picker closes, against the T-665
  "cancels when the picker closes" rule, and no test fails.

## Not refuted, and noted only

- Old results are not shown while a newer term is asked, which matches iOS. Typed and library rows
  still draw under the "Searching…" placeholder, which is an Android extra.
- The trim set (`trimWritingTag`) is wider than Swift's `.whitespacesAndNewlines` because it includes
  U+200B, so Android asks AO3 less often than iOS, never more.
- The test list mirrors iOS `TagAutocompleteTests`, `TagAutocompleteBehaviorTests` and the free-text
  cases of `AO3TagAutocompleteTests`. The iOS parse tests (name rather than id, empty, malformed) are
  outside this package.

## What could not be checked

- Compile, unit tests and lint: no Android SDK here. The builder reports CI run 50879123179 green on
  07893844 (attempt 3; attempt 2 failed one test on the known flaky list). This was not checked,
  because checking it would mean contacting GitHub.
- Live AO3 behaviour of `character_in_fandom` and `relationship_in_fandom`: the JSON shape, whether
  `fandom` is read ignoring case, and the fallback when a scoped list is empty. This rests on the iOS
  notes and the otwarchive pin.
- That AO3 tag names are unique ignoring case (see the caveat above).
- Device-only: debounce feel on a slow phone, ICU grapheme behaviour per API level, and TalkBack
  reading the "Matching “…”" header.
