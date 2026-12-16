# LIB-2: Empty Library state and toolbar gating

Branch `claude/android-parity-lib-2`, built on `claude/android-parity-wave2`.

## What changed and why

With no works, Android drew the normal dashboard with empty shelves, always showed Filter, and
its ••• always listed Reading Queues and Recently Deleted. Android now follows iOS
`LibraryView`.

- **Empty state** (new `library/LibraryEmptyState.kt`, shown from `LibraryScreen.kt`): iOS
  `emptyLibraryView`. Icon, "Your library is empty", "Works you download from AO3 or import from
  Files appear here, ready to read offline.", a primary **Browse AO3** button that switches to
  the Browse tab (iOS `router.selection = .browse`; `AppNavHost` uses `navigateShellRoot`), and
  an accent **Import Files** button. While an import runs the button shows a spinner and iOS's
  progress copy ("Checking download dates…", "Checking 2 of 5…", "Importing 2 of 5…"), is
  disabled, and keeps the TalkBack label "Import Files", as iOS does.
- **When it shows** (`LibraryEmptyState.shows`, iOS `showsEmptyLibraryState` plus
  `hasRecentlyDeletedRows`): no live work that passes privacy (queue-only works count), no
  collection, no user queue, and nothing in Recently Deleted that passes privacy (works hidden by
  Hide mode do not count; deleted collections and queues do). So a Library holding only hidden
  mature works looks exactly like an empty one. `LibraryViewModel` computes it as
  `LibraryUiState.showsEmptyLibrary`, and waits for the first queue read so a Library with only
  a queue does not flash the empty view.
- **Toolbar** (`LibraryShellChrome.kt`):
  - Filter shows only when a work passes privacy (iOS `showsFilters`).
  - Reading Insights shows when there is any live work or any recorded sitting
    (`showsReadingInsightsMenuEntry`), or always in Hide mode so its presence reveals nothing.
  - Select shows only when a visible, non-queue-only work exists (iOS `showsSelect`; Android
    counted hidden works).
  - While the empty state shows, ••• adds "Open Queues" and an "On AO3" section with Marked for
    Later, Bookmarks, Subscriptions and AO3 History (iOS `emptyLibraryMoreMenuDestinations`).
  - The always-on Reading Queues and Recently Deleted items are removed, as on iOS (see the
    owner question below). Both stay reachable as on iOS: the Queues shelf or shelf button,
    Home's queues, the empty-state "Open Queues", and the dashboard's Recently Deleted row.
- **Import progress** (`works/ExternalFileImport.kt`, `works/DocumentImportPreparation.kt`,
  `app/KudosApp.kt`): the app's one import path now publishes `ExternalFileImport.progress`,
  which Library reads. Import Files hands picked files to that same path as Settings › Import,
  so the download-date confirmation and the summary notice are unchanged (iOS shares
  `workFileImporter` the same way).
- **Sessions on the dashboard** (`app/AppNavHost.kt`): the Library dashboard now gets the
  reading-log DAO (the section pages already did), which the Insights rule needs. This also
  turns on the dashboard's session-derived figures that were built for it (Favourites' reread
  counts and reading summaries), as on iOS. To reverse, drop `readingLogDao =` from the
  dashboard's `LibraryScreen` call; the Insights entry then follows works and Hide mode only.

iOS files followed: `Features/Library/LibraryView.swift` (`emptyLibraryView`,
`showsEmptyLibraryState`, `showsEmptyLibrary`, `visibleRecentlyDeletedCount`,
`hasRecentlyDeletedRows`, `emptyLibraryMoreMenuDestinations`, toolbar, `libraryMoreMenu`,
`LibraryAO3Route` titles), `Features/Library/ReadingStatistics.swift`
(`showsReadingInsightsMenuEntry`), `Settings/SettingsImportPage.swift` (`workFileImporter`
progress copy).

## Tests added

- `library/LibraryEmptyStateTest.kt` (JVM), mirroring `KudosTests/T604StatesAndReaderSettingsTests.swift`:
  `emptyLibraryStateShowsOnlyWhenEverythingIsEmpty`,
  `hiddenWorksLeaveTheSameEmptyLibraryAndMoreDestinations`,
  `emptyLibraryMoreMenuKeepsQueuesAndAO3DestinationsOnlyWhileEmpty`; the menu-entry rule from
  `InsightsHiddenScopeTests.swift` (`showsReadingInsightsMenuEntry`); Hide mode keeping Insights;
  On AO3 titles and order; import progress copy.
- `library/LibraryEmptyStateScreenTest.kt` (Robolectric, Room in memory): the empty view and its
  copy, Browse AO3, Import Files' label; no Filter, Select, Insights or Recently Deleted when
  empty; Open Queues and On AO3 entries open their destinations; a new work replaces the empty
  view and brings back Filter, Select and Insights; a hidden Explicit work in Hide mode keeps the
  empty view but shows Insights; import progress shows on the button and disables it.

## Decisions and owner questions

- **Owner question: Reading Queues and Recently Deleted in Library's •••.** The audit asks
  whether Android keeps these always-on items (an Android-only feature). Not decided here: the
  menu follows iOS. To restore them, add back the two `DropdownMenuItem`s in
  `LibraryToolbarActions` (after Select and after Reading Insights; the
  `onOpenReadingQueues` and `onOpenRecentlyDeleted` actions are still wired).
- **Toolbar order.** iOS puts Filter before + and •••; Android keeps + before Filter. Order is
  not part of this package; only the gating changed.
- **Section header.** Material menus have no section headers; "On AO3" is a small heading row
  between dividers.

## Not checked here (device only)

- A fresh install shows the empty view; importing an EPUB from it switches to the dashboard.
- The empty view in all four themes and at large text sizes.
- The Files picker opens and the progress text appears on the button during a real import.
- Browse AO3 switches tabs with the tab bar's selection following.

## CI

Final run: pending
