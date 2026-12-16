# LIB-1: Home weekly stats line

Branch `claude/android-parity-lib-1`, built on `claude/android-parity-wave2`.

## What changed and why

Home had no stats line. iOS shows "4 h 10 m this week · 2 finished · 9-day streak" above
Resume, opening Reading Insights. Android now does the same.

- **New `home/HomeReadingStats.kt`**, a port of iOS `HomeReadingStats`:
  `formattedDuration` ("4 h 10 m", "35 m", "2 h", "0 m"), `spokenDuration` ("4 hours 10
  minutes", "0 minutes"), `formattedStreak` ("9-day") and `accessibilityLabel` ("4 hours 10
  minutes this week, 2 finished, 9-day streak"). `calculate(facts, now, zone, weekFields)`
  matches `calculate(facts:now:calendar:)`: seconds and distinct finished works for sittings
  that started in the locale's week containing now (iOS `dateInterval(of: .weekOfYear)`, end
  included as `DateInterval.contains` and `weeklySessionDescriptor` include it), and the streak
  through today from the existing `ReadingHistoryTimeline.streak` (yesterday's streak stays
  alive until today ends). Like iOS's Home, it counts every sitting, with no privacy filter.
  `fromSessions` reads stored rows (iOS `calculate(in:)`). `revisionKey` is ported for parity.
- **Live updates** (`HomeReadingStats.observe`, used by `HomeViewModel.readingStats`): the line
  recomputes whenever `ReadingLogDao.observeSessions()` emits (iOS reacts to
  `ModelContext.didSave` touching sessions), at the next midnight while Home is observed (iOS
  `.task(id: startOfDay)`), and on resume (iOS `scenePhase == .active`), since a sleeping device
  can miss the midnight timer. The midnight ticker lives inside the flow, so it only runs while
  Home is subscribed.
- **New `home/HomeStatsLine.kt`**, iOS `statsLine` and `statsText`: figures semibold in primary
  ink, words in secondary ink, subheadline size, a small chevron in tertiary ink, 16 dp side
  padding. One TalkBack element whose label is iOS's `accessibilityLabel`; iOS's hint "Opens
  reading insights" is the click label, which TalkBack reads as "Double-tap to open reading
  insights" (same convention as other ported hints).
- `home/HomeScreen.kt`: the line is the first item, above Continue Reading; new parameters
  `readingLogDao` and `onOpenReadingInsights`. `app/AppNavHost.kt` passes the DAO and the
  existing `Routes.ReadingStatistics`.

iOS files followed: `Features/Home/HomeView.swift` (`statsLine`, `statsText`,
`updateReadingStats`, its `.task(id:)`, `didSave` and `scenePhase` triggers),
`Features/Library/ReadingStatistics.swift` (`HomeReadingStats`),
`Services/ReadingLogService.swift` (`weeklySessionDescriptor`, `streak`).

## Tests added

- `home/HomeReadingStatsTest.kt` (JVM), mirroring `KudosTests/HomeReadingStatsTests.swift`:
  `defaultStatsProduceCleanZeroStrings`, `formattedDurationRoundsToMinutesAndFormatsHours`,
  `formattedStreakAddsDaySuffix`, `accessibilityLabelCombinesSpokenFacts`,
  `calculateSumsWeekDurationAndDeduplicatesFinishedWorks`,
  `statsRevisionKeyChangesAcrossDayBoundary`; and from `ReadingLogTests.swift`,
  `homeStatsMatchFullLogAfterSessionSaves` (edit and delete of stored rows). Android extras:
  singular minute and half-up rounding, the week's first day by locale and its inclusive end,
  and the live flow updating on a saved sitting and after midnight (virtual time).
- `home/HomeStatsLineComposeTest.kt` (Robolectric): the line's text and emphasised runs, one
  button node with iOS's label, the click label, and that tapping opens Insights.
- Not ported: `insightsFilterExcludesUnrevealedAdultWorkAndIncludesRevealed` tests
  `HomeReadingStats.insightsWorks`, the Insights screen's work filter, not the Home line; it
  belongs with the Insights packages.

## Decisions

- **Spacing.** iOS pulls the line up under the large title (`.padding(.top, -20)`). Android keeps
  the Home list's own 22 dp item spacing and top padding. To change, give the item a negative
  offset in `HomeScreen.kt`.
- **Day change.** Android re-reads the date on every resume rather than only at a scene change;
  to remove, drop the `LifecycleEventEffect` in `HomeScreen.kt`.
- **Regression matrix.** The "Local reading log" row in `docs/REGRESSION_TEST_MATRIX.md` is
  outside `android/`, so it was not edited. Suggested addition: "Home stats line: week window,
  distinct finishes, streak, midnight refresh (`HomeReadingStatsTest`)".

## Not checked here (device only)

- The line wraps cleanly at 200% font and in all four themes.
- TalkBack reads the one combined label and the hint.
- The line updates after a reading session ends and after midnight on a real device, including
  one that slept through midnight.

## CI

Final run: see the report (run id and result are recorded in the final commit's push).
