# WRITE-7: Writing Studio shell, Overview, goal, Start Writing and tab rule

Package: WRITE-7 (`docs/android/PARITY_AUDIT.md`, branch `claude/android-parity-audit`).
Branch: `claude/android-parity-write-7`, cut from `claude/android-parity-wave2` (78e647b8), which holds WRITE-1
(manuscript store), WRITE-4 (DraftSession), WRITE-5 (whole-chapter editor at `Routes.localDocument`) and DATA-6.

This is a **first part** of an L package: the shell, Overview, the day log and goal, Start Writing from every place iOS
offers it, Settings › Writing and the tab rule, all wired and tested. The Documents, Comments and Stats sections are
interim screens until WRITE-8, WRITE-10 and WRITE-11 build them. What is left is under "Not done".

## What changed and why

iOS files followed (under `kudos-ao3-reader/`):

- `Features/Writing/Studio/WritingStudioView.swift` (`StudioAO3Load`, the shell, its loading rules and toolbar).
- `Studio/StudioSection.swift` (`StudioSection`, `StudioSectionStore`, `StudioHTMLText`, `StudioLocalDocumentSummary`,
  `StudioContinueItem`, `StudioRecentEntry`, `StudioLocalLibraryLoader`).
- `Studio/StudioShellChrome.swift` (section bar, signed-out section panel, pseud menu).
- `Studio/StudioOverviewView.swift` and `Studio/StudioOverviewCards.swift` (Today card, Continue card, comment row,
  stats glance, Recent paper cards, New Document tile, Manage, "Ready to share it?").
- `Studio/StudioWritingDayLog.swift` (day log, math, tracker, `StudioWritingGoal`, the goal sheet).
- `Studio/StudioStartWriting.swift` (`StudioStartWritingAction`, the signed-out card).
- `Studio/StudioBoardPresentation.swift` (`StudioDateCopy`, `StudioTonePalette`).
- `Studio/StudioCommentsBoard.swift` (the needs-reply and unread counts the glance uses).
- `App/AppRouter.swift` (`WritingTabRule`, `noteLocalDocumentCreated`, `hasLiveLocalDocuments`,
  `localDocumentsChanged`).
- `Settings/SettingsHubView.swift` (Writing section: Start Writing, Daily Writing Goal, footer).
- `Features/Account/AccountView.swift` (`signedOutStartWritingSection`, footnote, `startWritingLocally`).
- `Editor/ChapterEditorScreen.swift` (`writingDayLogHost`, `loggedWordsToday`, `statusSummary`).

New package `android/app/src/main/java/io/github/cidy02/kudos/writing/studio/`:

| File | What it holds |
|---|---|
| `StudioSection.kt` | `StudioSection`, `StudioSectionStore`, `StudioAO3Load` (15-minute rule), `StudioHTMLText`, the document summary, Continue and Recent models, `StudioLocalLibraryLoader`. |
| `StudioWritingDayLog.kt` | `StudioWritingDayLogMath`, `StudioWritingDayLog` (`filesDir/Writing/day-log.json`, iOS's `{"days": {...}}`), `StudioWritingGoal`, `StudioWritingDayLogTracker`, `StudioWritingGoalDraft` (the sheet's state). |
| `StudioBoardCopy.kt` | `StudioDateCopy`, `StudioTodayCopy`, `StudioContinueCopy`, `StudioOverviewCopy`, `StudioCommentsGlance`, `StudioWordCount`, `StudioContinueCardText`. |
| `StudioStartWriting.kt` | `StudioStartWritingAction` (one create per store folder, so a double tap makes one manuscript). |
| `WritingStudioModel.kt` | The shell's state and loading rules (iOS `WritingStudioView`'s `@State` and `.task(id:)` bodies), behind a `StudioDataSource` so tests use a fake AO3. |
| `StudioShellChrome.kt` | `StudioTonePalette`, `StudioSectionBar` (segmented control; 2×2 grid with the lock and unread dot at large text), `StudioSignedOutSectionPanel`, `StudioPseudMenu`, the offline line. |
| `StudioOverview.kt` | Overview: Today ring and seven-day bars, Continue (or loading, error, Start writing), Comments and Stats glances, Recent strip with paper cards and the New Document tile, Manage or "Ready to share it?". |
| `StudioWritingGoalSheet.kt` | The goal sheet (toggle, presets 250–2,000, custom words up to 100,000, Cancel / Save). |
| `StudioStartWritingCard.kt` | The signed-out "Write without an account" card and the Start Writing copy. |

Changed files:

- `writing/WritingScreen.kt`: rewritten as the Studio shell (the old launchpad, its "This Week: Unavailable" rows and
  "Log in to write" are gone). Header: "Posting as" pseud menu or "Not signed in · your writing stays on this device";
  section bar (selection stored under `writingStudioSelectedSection`); the section. Toolbar: New Document and More
  (Writing Goal…, New Work on AO3, Your Works, AO3 Drafts, Series, Collections & Challenges, AO3 Inbox, or Sign In to
  AO3; then Settings). Pull to refresh reads everything again. The state lives in a `ViewModel` on the tab's back stack
  entry, so going to a pushed screen and back does not read AO3 again. The day log's revision is collected without
  its current value, so opening the tab reads local state once (iOS reacts only to `didChangeNotification`).
- `app/WritingTabVisibility.kt`: the rule's local signal comes first, so a live manuscript shows the tab signed out;
  `noteLocalDocumentCreated()`; `hasLiveLocalDocuments(root)` (a UUID folder with `work.json` and no `deletion.json`);
  the `LocalDocumentsChanged` event; signed out, only manuscripts count.
- `app/KudosAppContainer.kt`: the tab controller gets the manuscript folder; new `writingDayLog`.
- `app/AppNavHost.kt`: Studio's routes (editor, Settings, work detail); `startWritingLocally` for Account and Settings;
  the editor gets the day log and the goal; `leaveAccount` also reads the live tab answer.
- `app/MainScaffold.kt`: room for two toolbar buttons beside the Writing title.
- `data/preferences/SettingsRepository.kt`: `writingStudioDailyWordGoal` (iOS key and default) and
  `writingStudioSelectedSection`, device-local, outside `KudosSettings`, backups and sync, as iOS's `UserDefaults`.
- `settings/SettingsHubScreen.kt`, `settings/SettingsScreen.kt`: Settings › Writing gets Start Writing ("Starting…"),
  Daily Writing Goal (value "1,000 words" / "Off", opens the sheet) and iOS's footer, above WRITE-4's Rich Text toggle.
- `account/AccountScreen.kt`: signed out with the tab hidden, the "Write without an account" card under the profile
  card and iOS's footnote under the Kudos section.
- `writing/editor/ChapterEditorController.kt`, `LocalChapterEditorScreen.kt` (WRITE-5): positive word changes go to the
  day log (the tracker seeds on open, so a chapter's existing words are never today's); "today" is the larger of the
  day log and the words since opening; the goal is the stored one.

Behaviour carried over from iOS:

- AO3 is read only when the 15-minute window has passed, the account or session changed, a retry or a write bumped the
  reload token, or the writer pulled to refresh. Showing the tab, a section or a card is not a reason. Becoming active
  past the window reloads drafts and stats; the inbox is refreshed (rows kept) only when the drafts window passed for
  the same account, otherwise `activate` reads it only while idle. A failed read is stamped too.
- Continue picks the newer of the newest manuscript and the newest AO3 draft (a tie keeps the manuscript); Recent
  merges manuscripts, then up to five drafts and five posted works not already shown, newest first, eight at most.
- Today: words today, "of your N-word goal · N-day streak" or "Daily goal off", the 72 dp ring with the percent or
  "Off", seven bars against the larger of the goal and the busiest day, today in the accent. A streak survives until
  midnight while today is still at 0.
- The day log records only increases, buckets by the local calendar day, and refuses to overwrite a corrupt file.

## Tests added

Under `android/app/src/test/java/io/github/cidy02/kudos/`:

- `writing/studio/StudioShellTests.kt` (JVM): iOS `StudioShellTests` — `dayLogRecordsOnlyPositiveChangesAndPersists`,
  `dayLogBucketsPositiveChangesAcrossLocalMidnight`, `dayLogStreakIncludesAndExcludesToday`, both tracker tests,
  `dailyGoalDefaultsToOneThousandAndSupportsOff`, `shellSectionStoreRemembersSelectionAndAccountRequirements`,
  `startWritingDoubleTapCreatesOneDocument`, `ao3LoadSkipsAFreshSnapshotUntilRefreshSignInOrTheWindow`,
  `htmlExcerptStripsMarkupAndDecodesEntities`; iOS `WritingTabReloadTests.draftsAndStatsLoadOnceThenOnlyWhenStale`
  restated for `StudioAO3Load`; plus the day log's file shape and corrupt-file refusal, and the goal sheet's draft.
- `writing/studio/StudioBoardCopyTests.kt` (JVM): iOS `StudioOverviewBoardCopyTests` (all four) and the Continue card's
  lines.
- `writing/studio/WritingStudioModelTests.kt` (JVM): the shell's loading rules (fresh stamp, window, retry, pull to
  refresh, failure, sign-out and account switch, stats only while Writing is selected) and Continue / Recent.
- `writing/studio/StudioOverviewScreenTest.kt` (Robolectric Compose, from iOS's `Studio-Overview`, `Studio-Offline` and
  `Studio-Start-Writing` cases): signed-out Overview (the Today card's one spoken label and its tap to the goal,
  Continue, "Documents" with the New Document tile, "Ready to share it?", no AO3 glances); signed-in Overview (the
  needs-a-reply subtitle, the comment row's spoken label, the Stats glance, Manage without Requests and Gifts, the
  headers' Open actions); the section bar at large text with the lock labels and both signed-out panels; the Start
  Writing card; the goal sheet saving a preset.
- `app/WritingTabVisibilityTest.kt`: the signed-out rule now shows the tab for a local manuscript; iOS
  `startWritingCreatesFirstDocumentAndFlipsHasLocalDraftsAtOnce` (start, relaunch, delete); live manuscripts versus
  recovery copies signed in and out; the `LocalDocumentsChanged` event; the Account card's visibility.
- `writing/WritingScreenTest.kt`: the More menu's order signed in and out (the old launchpad's tests are gone with it).
- `writing/editor/ChapterEditorControllerTests.kt`: the editor's day log deltas and today's total.

The JVM tests (64, with WRITE-5's controller, bridge and chrome tests) were also run locally on JDK 21 with Compose
state stubbed; the Compose and Robolectric tests run only on CI.

Not ported: `WritingScreensPresentationTests` covers the AO3 work, chapter and series forms (other packages), not the
Studio. The comments, documents and stats board cases of `StudioBoardCopyTests` belong to WRITE-8, WRITE-10, WRITE-11.

## Decisions, and how to reverse each

1. **Recovery copies still count while signed in.** The audit says to drop them as the signal, but iOS's router still
   adds `recoveryStore.hasLocalDrafts(for: username)` signed in; signed out it counts manuscripts only. Android now
   does exactly that. To drop them signed in too, remove the `recoveryStore?.hasLocalDrafts(...)` terms in
   `WritingTabController` (and in iOS's `AppRouter` to stay equal).
2. **Interim sections.** Documents lists the manuscripts on this device (rows that open the editor) with New Document;
   signed-in Comments is a panel with "Open AO3 Inbox"; signed-in Stats lists the account totals AO3's stats page gives
   (read under the same 15-minute rule). WRITE-8, WRITE-10 and WRITE-11 replace them in `WritingScreen`'s `when`.
3. **Menu and Manage items with no Android screen are hidden**, never shown disabled: Import from a URL, Requests,
   Gifts, Stats by Work (menu) and Requests, Gifts (Manage). `WritingShellActions` and `StudioOverviewActions` take
   them as nullable actions; pass one when the screen exists.
4. **Stats glance without history.** Android keeps no stats snapshots yet (WRITE-11), so the glance reads "All Years"
   and shows totals with no sparkline, which is what iOS shows before its first snapshot.
5. **AO3 draft and posted titles follow the privacy rule** (`writingDraftTitle`: a hidden mature title stays hidden in
   Continue and Recent), as Android's launchpad did. iOS shows the title. To match iOS, pass `{ it.title }` as
   `draftTitle`.
6. **"This device".** iOS names the model ("this iPhone"); Android says "device" (`EditorThisDeviceName`), as WRITE-5.
7. **Start Writing from Account leaves the sheet** for the Writing tab and opens the editor there; iOS pushes the editor
   inside the Account sheet. From Settings on the main graph it pushes in place. To push inside the sheet, register
   `Routes.LocalDocument` as an Account sheet route and navigate instead of `leaveAccount`.
8. **The section bar** is the shared `SubjectSegmentedControl` at ordinary sizes (plain titles, as iOS's native control)
   and a 2×2 grid above font scale 1.3 (`isAccessibilityFontScale`), which carries the unread dot and the lock.
9. **Dates** use fixed `MMM d` / `MMM d, yyyy` patterns in the device locale and the short localized time, where iOS
   uses `Date.FormatStyle` skeletons; English output is the same. Weekday initials use `TextStyle.NARROW` (iOS
   `veryShortStandaloneWeekdaySymbols`), because `NARROW_STANDALONE` is unreliable on some Android versions.
10. **The goal and section stay on this device** (DataStore keys outside `KudosSettings`), as iOS keeps them in
    `UserDefaults.standard`; the day log stays out of backups and Folder Sync, as on iOS.
11. **The tab's own state** lives in a `ViewModel` (`WritingStudioHolder`) on the Writing back stack entry, so a pushed
    screen and back keep the stamps; iOS keeps it in the view's `@State`.
12. **The editor gets no AO3 rating.** iOS's `localTarget(for:isSignedIn:)` passes a linked AO3 work's rating (posted,
    else draft) to the editor for its AO3 actions; WRITE-5's `Routes.localDocument` takes no rating and its editor has
    no AO3 actions yet, so Android's target leaves it out. To carry it, add a rating argument to the route and fill it
    in `WritingStudioModel.recentEntries` and `continueTarget` from the drafts page and the cached posted works.
13. **The tab rule records "has writing" for a local manuscript while signed in**, as iOS's `evaluateWritingTab` does
    (`resolvedHasLocalDrafts` sets `lastKnownWrites`). So an account that only ever had a manuscript keeps the tab
    offline after the manuscript is deleted, until AO3 answers with zero. To change it, drop `hasLocalDrafts` from the
    `setLastKnownWrites(true, ...)` condition in `evaluateWritingTabLocked` (and in iOS's `AppRouter`).

## Possible iOS bugs (not fixed)

- `LocalDataFootprint` leaves out `Writing/day-log.json` with the rest of `Writing/` (the audit's iOS bug 4); Android
  matches.
- The daily goal ignores the AO3 forms with the Rich Text beta off (the audit's writing-area iOS bug 4): the day log is
  attached only in `ChapterEditorScreen`. Android has the same gap (its AO3 forms use the field editor).
- `StudioAO3Load.shouldLoad` treats a clock set back (a stamp in the future) as fresh until the clock passes it again,
  where iOS's older `WritingView.isStale` (and its test) treat it as stale. A writer who moves the clock back sees AO3
  data up to that gap old. Android follows the Studio rule.

## Device-only checks (not run; no device or emulator here)

- Day rollover at midnight and a time-zone change while Writing is open (the date-changed broadcast redraws Today).
- The tab appearing at once after Start Writing signed out, from Account, from Settings and from Studio.
- The section bar and Overview at the largest font size; the goal sheet with the keyboard up.
- Today's words rising in the editor's status line and on Overview while typing; a corrupt `day-log.json` left alone.
- TalkBack on the Today card, the section bar's spoken labels, the comment rows and the paper cards.

## Not done

- Documents (Pages, Files, Work Files, import, Recently Deleted): WRITE-8. The interim list stands in.
- Studio Comments (WRITE-10) and Studio Stats with history and sparklines (WRITE-11); interim panels stand in.
- Requests, Gifts, Import from a URL and Stats by Work have no Android screens yet, so their items are hidden.
- The pseud menu lists the pseuds of the cached profile header only; Studio does not load the profile itself (iOS
  activates `AO3AuthorProfileModel`). Recent's posted works come from the same cache.
- The Lock Screen "what you're writing" note and sprints.
- The linked AO3 work's rating for the editor (decision 12).

## CI

Final code commit `81a2985e`, Android workflow run 50610389841 (the plain CI workflow, run 50610389808, passed).
Each attempt runs 5,218 tests in two jobs (standard and Kokoro variant), 10 skipped; WRITE-7's tests passed in every job.

- Attempt 3 (final): fails only on the known-flaky list: OwnWorksScreenTest, CommentsViewModelDraftTest,
  ActionParityFormsTest in one job; CoverArtBackupTest in the other. Everything outside that list passes.
- Attempt 2: ActionParityFormsTest; SettingsSet1ParityTest and `PrivacyDataScreenTest` ("LayoutNode should be attached
  to an owner", a Compose placement race in the Privacy & Data screen, which this package does not touch; it passed in the other
  three jobs).
- Attempt 1: CoverArtBackupTest; `WorkDetailSaveForLaterTest` ("the connection pool has been closed", a Room teardown
  race in work detail; it passed in the other three jobs).
- The first push (`c3916cf1`, run 50585062875) failed only on CommentsViewModelDraftTest and ActionParityFormsTest.

This last commit changes only this note, so it starts no Android run.
