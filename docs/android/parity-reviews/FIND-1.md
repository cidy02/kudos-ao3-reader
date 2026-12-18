# FIND-1: Loaded-works ranking maths to T-520

Branch `claude/android-parity-find-1`, based on `claude/android-parity-wave2` (7ae664ee).

## What changed

Android's "Then Rank Loaded Works By" now uses the same maths as iOS after T-520a–d.

- **(a) Unusual stats.** "More kudos than hits" now needs at least 20 hits and kudos at least 20 above them (`kudosExceedHits`, guarded so it cannot overflow). It used to be any `kudos > hits`. The bookmarks test ("thousands of kudos and almost no bookmarks") is unchanged. Sort By's "Set Aside Unusual Stats" subtitle now names the margin, word for word as iOS `ReaderResponseCopy.unusualStatsSubtitle`.
- **(b) Kudos per 1,000 words.** The word count is floored at 1,000, so a 999-word work scores 10 for 10 kudos rather than just over 10, and a 0-word full blurb scores its kudos count instead of being unranked. An unknown word count (sparse row) is still unranked.
- **(c) Momentum.** Ranks by growth relative to the earlier kudos, `gain / max(previous, 20)`, instead of the absolute gain. The row line still states the gain ("+20 kudos since you last saw it"). The gain is computed as iOS `momentumGain` (negative earlier count counts as zero, never negative) and is formatted as a Double, so it never goes back through `Int`. Search now shows iOS's caption above ranked results, "Ranked N loaded works by …", which for Momentum ends with ". N of M seen before" (works with known kudos and an earlier sighting).
- **(d) Rank Cautiously.** Saves per Kudos and Comments per Kudos shrink by the work's kudos; Kudos per Hit, Adjusted still shrinks by hits.
- **Subtitles.** Comments per Kudos: "Comments, replies included, ÷ kudos". Kudos per 1,000 Words: "Kudos ÷ max(words, 1,000) × 1,000; favours short works".
- **Saved-filter keys** (`storageKey` values and the JSON fields in `SearchFiltersCodec`) are untouched, so older saved searches decode as before.

Files: `network/ao3/search/LoadedWorksRanking.kt`, `search/SearchRanking.kt` (new `rankSearchResults` and `RankedWorksCaptionCopy`; `rankSearchWorks` kept as a wrapper), `search/SearchScreen.kt` (the caption row), `search/SearchSortByScreen.kt` (subtitle).

## iOS files followed

- `kudos-ao3-reader/Features/Search/LoadedWorksRanking.swift` (constants, `isUnusual`, `kudosExceedHits`, `rawFigure`, `momentumGain`, `momentum`, `seenBeforeLine`, `shrink`, evidence switch in `partition`, subtitles)
- `kudos-ao3-reader/Features/Search/WorkSignal.swift` (`ReaderResponseCopy.rankedWorksLine`, `unusualStatsSubtitle`)
- `kudos-ao3-reader/Features/Search/QualitySignalViews.swift` (`RankedWorksCaption` style: footnote, secondary ink, gutter)
- `kudos-ao3-reader/Features/Search/SearchView.swift` (where the caption sits)
- `kudos-ao3-reader/Features/Search/SearchWaysToFind.swift` (checked; Android already matches)

## Tests

In `android/app/src/test/java/io/github/cidy02/kudos/search/LoadedWorksRankingTest.kt`. Figures are invented, as in the iOS tests they mirror.

Updated to the T-520 rules (iOS `LoadedWorksRankingTests`): `zeroHitsIsUnrankedNotDividedBy` (4 kudos / 0 hits is no longer set aside), `wordsAndMissingFiguresNeverDivideByZero` (0 words scores 100; unknown words stays null), `cautiousShrinksLowHitWorksTowardTheMedian` (weighs 50 kudos, not 60 hits).

Added, mirroring iOS `QualitySignalsTests` "T-520 review fixes" (ranking parts only; the tone chip is FIND-2):
- `unusualStatsNeedAMarginOf20`
- `kudosPerThousandWordsFloorsTheDenominatorAt1000`
- `momentumRanksGrowthAgainstEarlierKudosFlooredAt20` (including "1 of 40 seen before" and the Search caption)
- `extremeCountsDoNotTrap` (Int.MAX_VALUE extremes; plus an Android-only check that a huge bookmark count does not wrap)
- `cautiousPerKudosSignalsWeighByKudos`
- `rankedWorksLineNamesTheOrder`
- `savedRankKeysAreUnchanged` (Android only: the saved-filter keys)

## Decisions (and how to reverse each)

1. **Caption added to Search.** The audit asks for "N of 40 seen before"; iOS only shows it inside the ranked-works caption, so the caption is ported too (for every rank, as iOS does) as a row above the results in `SearchResultsList`. Reverse: drop the `ranked.caption` item in `SearchScreen.kt` and go back to `rankSearchWorks`.
2. **Caption copy lives in `RankedWorksCaptionCopy` (search package)**, not a `ReaderResponseCopy` object, to avoid a name clash if FIND-2 ports `ReaderResponseCopy`. FIND-2 can fold it in. Reverse: move `line()` into that object.
3. **Browse is not changed.** Android's fandom-works ranking only runs for Rank Top 100 and passes no Momentum record, so it gets the new maths but no caption. iOS shows the caption in Browse too. Left for the Browse ranking work.
4. **The seen-before count uses the works Search shows** (hidden works already removed before ranking on Android). Reverse: pass the unfiltered list to `seenBeforeLine`.
5. **`bookmarks * 100` is done in Long** so a count past Int.MAX_VALUE / 100 cannot wrap negative and mark a work unusual. Same result as iOS for every real count. Reverse: drop `.toLong()`.
6. **Sort By titles left as they are** ("Rank Cautiously" vs iOS "Rank cautiously", etc.) and the iOS selected-rank meta line (`topLoadedResultLine`) is not ported: both are outside T-520.

## Possible iOS issues (not fixed)

- `LoadedWorksRanker.isUnusual` computes `bookmarks * 100` in `Int`; a bookmark count above `Int.max / 100` would trap. Not reachable with real AO3 figures, but `extremeCountsDoNotTrap` guards the other two operations and not this one.
- The Momentum subtitle still reads "Kudos gained since you last saw each work" although the rank now orders by relative growth (the caption says "by kudos growth"). Android copies the iOS subtitle as it is.
- The seen-before count includes set-aside works, while "Ranked N" excludes them, so the two numbers can disagree in a way that may read oddly ("Ranked 10 … 12 of 40 seen before").
- `cautiousPseudoHits` now also counts kudos; only the name is misleading.

## Not checked / device only

- No local Android SDK; compile, unit tests and lint ran only in GitHub Actions.
- On a phone: how the caption row looks above the results at large font sizes, and that TalkBack reads it once.
- The REGRESSION_TEST_MATRIX "Search/index" row is about the iOS search index, not ranking, and lives outside `android/`; not edited.

## CI

Final run: GitHub Actions "Android" run 50216757083 on 76b25ba5, success on the first attempt (both jobs, "Build and unit tests" and "Kokoro v1.0 variant", `./gradlew build` passed: compile, unit tests, lint). No reruns were needed. The docs-only commit that adds this note does not touch `android/**`, so it starts no new Android run.
