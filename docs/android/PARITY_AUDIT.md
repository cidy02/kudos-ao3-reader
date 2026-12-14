# Android ↔ iOS parity audit and redesign port plan

Status: Step 1 of the Android parity task. Written 2026-12-14. No code changed. For owner review, then for review by other models before any building starts.

iOS is the source of truth: `claude/kudos-iphone-redesign-74f213` at `152fe51a` (2026-12-12). Android was read at `android/redesign-parity` `9ad98d26` (2026-11-29), not at the integration branch's `android/` folder. The reason is the next section.

## 1. Which Android code this audit is about

The owner's brief said the integration branch's `android/` holds the newest Android work. It does not.

- `android/redesign-parity` split from the integration branch at `a4436bb6` (2026-10-02). Since then it has 900 commits, 630 of them in `android/`. The integration branch has 11 `android/` commits in the same time (cross-platform goldens, T-459, T-465).
- `android/redesign-parity` has 575 Kotlin source files and 527 test files. The integration branch's `android/` has 297 and 125.
- It already carries the Android redesign tasks A-HOME-1/2, A-LIB-1/2, A-COM-1, A-SET-1, A-511, A-512a, A-563, A-ORIG, A-541a, A-573 (rows in its own `TASKS.md`).
- Branches with Android commits that are not on `android/redesign-parity`: `android/rd-a567p2` (22), `android/rd-a541` (27), `android/ios-parity-port-2` (18, 13 in `android/`), `android/tasklist-15-reports` (3), `android/fix-savedforlater-race` (1). `rd-a511`, `rd-abug13`, `rd-a524` and `rd-wave1` are fully contained.

Consequences:

1. The Home resume-card port on `claude/android-parity-consolidate` (commit `0c021a91`) is superseded by A-HOME-1 on `android/redesign-parity`. It should not land. The docs commit (`6348da20`) and the CI workflow (`647c8d7d`) on that branch are still useful.
2. The CI failure on the integration copy (`BackupTombstoneTrustPhase1MergeTest.clampsLastModifiedAtToExportedAtAndRejectsFarFuture`) is a date bug that `android/redesign-parity` already fixed: the integration copy's `BackupMergeService.merge` calls `BackupValidator.validateManifest(backup.manifest)` with the real clock, so its forged "far future" date of 2026-08-20 stopped being in the future. `android/redesign-parity` passes the injected `now` (BackupMergeService.kt line 62).
3. The lint error (`ShakeDetector.kt`, VIBRATE permission) is still present on `android/redesign-parity`. There the buzz never plays: the SecurityException is swallowed. DATA-15 fixes it.
4. **Owner decision needed (D-1):** how `android/redesign-parity` and the five branches above reach `android/` on the integration branch. Every package below assumes they land first, because building on the older copy would redo about 600 commits of work.

## 2. Summary by area

116 work packages, in seven areas. The area sections (§6 onward) hold the full feature tables and each package's files, tests and device checks.

| Area | Android state in one line | Packages |
|---|---|---|
| Shell and design system (SHELL) | Screens are restyled, but the tokens predate iOS T-641/T-484/T-485: dark canvas, Sepia, accents, radii and type roles drift. No undo toasts, app-wide link router, widgets or wide-screen layouts. | 14 |
| Home and Library (LIB) | Close to iOS. Dashboard, shelves, queues (colour, pin, tags, keep offline), collections and Recently Deleted match. Gaps: queue membership states, queue sources, smart queues, What Fits, and most of Reading Insights (1 page vs 4 tabs). | 14 |
| Reader (READ) | Reading works. Read Aloud doesn't follow along or play in the background, no end-of-chapter cards, imports become one chapter, page turning is limited. PDF import uses MuPDF (AGPL). | 17 |
| Work detail, comments, people (WORK) | Work Detail (A-511) and comments (A-COM-1) landed. The iOS Subscriptions destination is missing. Three AO3 write paths are less careful than iOS (bookmark overwrite, subscribe toggle, double kudos). | 15 |
| Search, Browse, Challenges (FIND) | A-512a matches. Ranking maths, Reader Response, Blur privacy, autocomplete scoping and the Browse board are behind iOS. All nine challenge screens exist but predate the T-507 restyle. | 23 |
| Account, settings, data, sync (DATA) | Same manifest version (v8) and byte-identical goldens. Android drops five iOS tombstone kinds when it writes, only passes through many iOS fields, and doesn't sync settings. Networking lacks the 40-per-60 s budget and feature tags. | 15 |
| Writing (WRITE) | Android has the AO3 posting forms. It has none of Writing Studio: local manuscripts, the Rich Text editor, Documents, Stats, beta reading, sprints. | 18 |

## 3. Licences

The owner's rule: permissive dependencies only on Android.

| Item | Where | Licence | Action |
|---|---|---|---|
| MuPDF | Android PDF import today (`works/converters/KudosMuPDF.kt`, `app/src/main/cpp/kudos_mupdf.c`, `Scripts/build-mupdf.sh`); iOS PDF import | AGPL-3.0 | **Must go on Android (READ-1).** Best fit: PdfBox-Android (Apache-2.0) for text, styles and outline. PdfRenderer (platform) for page images and OCR input. Tesseract via an Apache-2.0 wrapper for scanned PDFs. Not ML Kit (not open source). iOS can follow with PDFKit plus a permissive extractor. |
| espeak-ng data | `espeak-ng-data` used by sherpa-onnx Kokoro on both platforms | GPL-3.0+ (if bundled) | **Unconfirmed.** The sherpa-onnx AAR is fetched at build time and was not inspected. READ-15 checks what it bundles. If espeak-ng is linked, a permissive phonemizer is needed on both platforms. |
| kudos-mail-core | Rust crate used by iOS for mail-led updates; WORK-13 needs it on Android | Kudos's own code, AGPL-3.0 | Own code, not a third-party dependency. Its crate dependencies' licences could not be checked offline; WORK-13 checks them first. |
| editor-core | Writing Rich Text bundle (ProseMirror, parse5, entities) | Own code AGPL-3.0-only; bundled libraries MIT, `entities` BSD-2 | Permissive. Notices must be shown on Android (WRITE-3). |
| Readium Kotlin 3.3.0, sherpa-onnx 1.13.6, ONNX Runtime, Jsoup, OkHttp, Coil, Tink, ZXing, Commons Compress, kotlinx.serialization, AndroidX | Android | BSD-3 / Apache-2.0 / MIT | Fine. About credits only Jsoup, Readium and ao3_api, and there is no notices file: SHELL-8 adds one. |

Permissive Android equivalents proposed for later work: PdfBox-Android, Tesseract (Apache wrapper), Vico (Apache-2.0) if Insights charts outgrow hand-drawn Compose, `androidx.webkit` (Apache-2.0) for the editor WebView, `SpeechRecognizer` (platform) for dictation, Glance (Apache-2.0) for widgets.

## 4. For the owner: possible iOS bugs, Android-only features, decisions

### Possible iOS bugs (flagged, not copied)

1. `Legal/ThirdPartyNotices.txt` (around line 561) says "Kudos is GPL-3.0"; `LICENSE` and About say AGPL-3.0. It also omits ProseMirror, parse5 and entities from the editor bundle, the kudos-mail-core crates, and possibly espeak-ng.
2. `Features/Challenges/ChallengeSignUpsView.swift` fetches every page of the Complete, Open and Defaults assignment lists on every load and refresh, even while sign-ups are open and on owner-only pages the reader can't see. Android limits this to closed gift exchanges. The iOS networking policy has no row for this traffic.
3. Draft lifetime reads 30 days in `WritingDraftsView.swift:160` but 29 in `EditorMoreMenu.swift:228`, `StudioPostNewWorkSections.swift:380` and `StudioPostChapterSections.swift:247`, which use AO3's notice offset instead of the lifetime.
4. `LocalDataFootprint` leaves out Writing manuscripts, versions, Recently Deleted, day log, Ideas and Sprints.
5. Writing keeps manuscript versions, but the Version History menu item is always hidden.
6. `KudosBackup.swift` `dedupeSamePassageAnnotations` groups annotations with empty locators, against SYNC_OPERATION_MATRIX DEC-21.
7. The Library tile and Edit Shelves say "Favourites"; the page they open says "Favorites".
8. Lower confidence: the queue "Unread" quick filter counts half-read works whose copy was freed (Android copied it); Documents search ignores case but not accents; the daily writing goal counts only words typed in the chapter editor.
9. Docs drift: `docs/PDF_ENGINE_MUPDF.md` says MuPDF isn't wired in; `REDESIGN_PLAN.md` lists pre-T-484 radii; `KUDOSBACKUP_FORMAT.md` contradicts itself on ZIP64 and streaming; the invariants doc describes the old Android accent and list defaults. The iOS `onOpenURL` AO3 branch can't be reached from outside the app (no URL types or associated domains).

### Android-only features (keep, port to iOS, or drop?)

- Library filter "Status" group (Favorites, Finished, Download, Collections, text search).
- Reading Queues and Recently Deleted always in the Library ••• menu.
- Work Detail "Delete EPUB" item. It goes against the iOS rule that only Delete removes an EPUB (T-346).
- Comment pages kept on disk for offline reading. The iOS policy says memory only (WORK-7).
- Other Android-only items are listed per area in each section's "Android-only features".

### Owner decisions the plan waits on

| ID | Decision | Blocks |
|---|---|---|
| D-1 | Land `android/redesign-parity` (and the five branches in §1) into `android/` on the integration branch, and how | everything |
| D-2 | Tab bar on pushed screens: follow iOS T-482 (keep the bar) | SHELL-4 |
| D-3 | Wide-screen and foldable layouts on Android: which screens, and whether they follow the iPhone Duo design | SHELL-9, LIB-14, READ-17, FIND-17, WRITE-18 |
| D-4 | Comment pages on disk (Android) vs memory only (iOS) | WORK-7 |
| D-5 | Keep or drop Work Detail "Delete EPUB" | WORK-3 |
| D-6 | Rank Top 100 lookahead fetching (open on iOS too) | FIND-14 |
| D-7 | Mail-led updates on Android (needs kudos-mail-core on Android) | WORK-13, LIB-13 |
| D-8 | Reader WebView hardening (§31 of the Android port plan) | READ-16 |

## 5. Build plan: waves and lanes

Each package is built on its own branch `claude/android-parity-<area>-<n>` (for example `claude/android-parity-read-4`), cut from the newest integration commit after D-1 lands. Every branch runs `./gradlew build` and the tests before it is pushed, and the CI workflow runs them again.

### Merged and renamed packages

The area audits overlap in a few places. These are built once:

- **NET** = DATA-10 + WORK-15: the 40-requests-per-60-s budget, `feature=` User-Agent tags and the update checker's caps. FIND-14 depends on it.
- **NOTICES** = SHELL-8 + FIND-23 + the notices part of READ-15: one third-party notices file and About credits. WRITE-3 adds the editor bundle's entries to it.
- **HAPTICS** = DATA-15 + the haptics part of SHELL-12.
- WRITE-17 is the same work as DATA-6 (writing data in backups). Build it as DATA-6.
- Followed tags: DATA-3 stores them, WORK-11 builds the screens on top.

### Shared files and who owns them

Two packages that edit the same file in parallel will conflict. These files have one owner lane each:

| Files | Owner | Rule for everyone else |
|---|---|---|
| `ui/theme/Color.kt`, `Theme.kt`, `Type.kt`, `ui/subject/*` token and component files, `ui/components/KudosUi.kt`, `GlassFieldBar.kt`, `KudosRefreshBox.kt` (full list in SHELL-1 and SHELL-2) | SHELL-1, SHELL-2 | Use tokens; don't edit. Ask the lane for a new token. |
| `data/` Room entities, `KudosDatabase.kt`, `KudosDatabaseMigrations.kt`, schema JSON | **Schema lane**, one package at a time | Any package that needs a column waits for the schema lane, or is built after it. Migrations land in this order: DATA-1 → DATA-2 (includes LIB-9's work fields) → DATA-3 → DATA-4 (includes LIB-5 membership state, LIB-6 sources, LIB-7 smart rules, READ-12 session metadata). Version numbers are assigned when each lands, not in advance. |
| `backup/` manifest, exporter, merge, `SyncManifestPassthrough.kt` | Schema lane (same as above), plus DATA-5, DATA-7, DATA-8 in sequence | Areas never edit backup files directly. |
| `network/` client, rate limiter, User-Agent | NET | Areas call it. |
| `app/Routes.kt`, `app/AppNavHost.kt`, `app/MainScaffold.kt` | Shared, additive | Add routes only; no reordering or renaming. SHELL-4 and SHELL-5 are the only packages that restructure them, and they land early. |
| `settings/SettingsRepository.kt`, `gradle/libs.versions.toml`, `AndroidManifest.xml` | Shared, additive | Append keys, libraries or permissions only. |

### Waves

Packages in the same wave can be built in parallel. A wave starts when the packages it depends on have landed, not when the whole previous wave is done.

**Wave 0, before any feature work (after D-1):**
DATA-1 (tombstones, S), NET, SHELL-1 (tokens), SHELL-5 (link router), SHELL-6 (privacy), NOTICES, HAPTICS, READ-1 (MuPDF out), READ-15 (espeak-ng check), WRITE-2 (word counter), WRITE-3 (editor assets), DATA-9 (shared fixtures), WORK-1 (AO3 write hardening).
Why first: DATA-1 stops Android from bringing back items iOS deleted; WORK-1 stops three unsafe AO3 writes; READ-1 and READ-15 resolve the licence rule; SHELL-1 and NET are what other areas build on.

**Wave 1, foundations and independent screens:**
- Foundations: SHELL-2 (components), DATA-2 (schema), SHELL-4 (after D-2), SHELL-3 (toasts, after SHELL-2), DATA-5 (settings sync), DATA-8 (archive size), WRITE-1 (manuscript store, files not Room).
- Independent screens (no schema change): LIB-1, LIB-2, LIB-3, LIB-4, LIB-8 (without smart queues), READ-3, READ-4, READ-6, READ-9, READ-10, READ-11, READ-13, READ-14, WORK-4, WORK-6, WORK-8, WORK-14, FIND-1, FIND-3, FIND-4, FIND-5, FIND-7, FIND-8, FIND-10, FIND-16, FIND-18, DATA-11, DATA-12, DATA-14, SHELL-7, SHELL-10, SHELL-13, SHELL-14, WRITE-13.

**Wave 2, built on wave-1 foundations:**
DATA-3, DATA-4, DATA-6, DATA-7 (schema lane, in order); READ-2, READ-5, READ-7, READ-12; LIB-5, LIB-7, LIB-9, LIB-10; WORK-2, WORK-5, WORK-9, WORK-10; FIND-2, FIND-6, FIND-9, FIND-11, FIND-15, FIND-19 to FIND-22; WRITE-4, WRITE-5, WRITE-7; DATA-13.

**Wave 3, the large dependent features:**
LIB-6 (queue sources), LIB-11, LIB-12, LIB-8 smart-queue part; READ-8; WORK-3, WORK-11, WORK-12; FIND-12, FIND-13, FIND-14 (after D-6); WRITE-6, WRITE-8, WRITE-9, WRITE-10, WRITE-11, WRITE-15, WRITE-16; SHELL-11 (widgets, after WRITE-15); SHELL-12.

**Wave 4, waiting on owner decisions:**
WORK-7 (D-4), WORK-13 and LIB-13 (D-7), READ-16 (D-8), WRITE-12 and WRITE-14, and the wide-screen set SHELL-9, LIB-14, READ-17, FIND-17, WRITE-18 (D-3).

### Size and parallelism

About 15 packages can run at once in wave 1 without touching each other's files. The critical path is the schema lane (DATA-1 → DATA-2 → DATA-3 → DATA-4) feeding queues and Insights, and the editor chain (WRITE-3 → WRITE-4 → WRITE-5) feeding Writing Studio. Those two chains should start first and stay staffed.

### How each package is recorded for review

Each package branch carries, in its final commit:
- the package ID and its row from this audit in the commit message;
- a short self-review note in `docs/android/parity-reviews/<ID>.md`: what changed, which iOS files it follows, tests added (by iOS test name where one exists), what was not checked, and what only a device can show;
- `./gradlew build` and test output summarised in the report to the owner.

## 6. Area sections

The sections below are the full audits, one per area. Each was written by a separate helper working read-only from the two checkouts, using the brief in Appendix A. Spot checks of their claims are listed in Appendix B.


### Shell, design system and small screens

Scope: iOS `App/`, `UIComponents/`, `Features/Onboarding`, `Features/Privacy`, `Features/Support`, `Features/Settings/AboutView.swift`, `KudosWidgets/`, launcher icon, against Android `app/`, `ui/`, `core/`, `onboarding/`, `support/`, `update/`, `account/AboutScreen.kt`, `account/BugReportScreen.kt`, `AndroidManifest.xml`.

Design-system rules used as the yardstick (iOS docs, newest wins): T-484 metrics (gutter 16, one 16 corner radius for cards/panels/heroes, capsule chips and buttons, control shape falls back to the card corner at accessibility sizes), T-485 / rule I-9 shared button styles, T-641 app surface tokens, T-419 accent ink, T-481 (no in-content subject header block), T-482 floating tab bar policy, T-572 system tab bar, T-611 Duo/wide layouts. REDESIGN_PLAN §1/§1a token tables are older than T-484/T-641 and are superseded where they differ.

Expected Android-native deviations (not gaps): Material `ShortNavigationBar` and Material icon buttons instead of the iOS system tab bar and glass toolbar buttons (Android DECISIONS 2026-10-04/05; reader controls stay glass, owner question 12 still open); system and predictive back instead of `EdgeSwipeBack`; `enableEdgeToEdge` with window insets instead of safe areas; Android share sheet (`ACTION_SEND` / chooser) instead of `ShareLink`; SAF document and tree pickers instead of `fileImporter` / folder bookmarks (onboarding copy must name the Android picker); runtime `POST_NOTIFICATIONS` permission for any notification; ripple instead of `CardPressStyle` scale; `BiometricPrompt` (strong or device credential) instead of Face ID; Material Symbols instead of SF Symbols; `ModalBottomSheet` drag handle and full-screen `Dialog` for the Account sheet; an extra "System" theme mode; nav-bar label scale capped at 1.3x.

#### Feature and screen table

| iOS feature / screen | iOS files | Android files | State | What differs |
|---|---|---|---|---|
| Tab set and order (Home, Library, Writing when enabled, Browse, Search role tab) | App/AppRouter.swift, App/ContentView.swift (IOSTabShell) | app/Routes.kt, app/MainScaffold.kt (ShellNavigationBar), app/WritingTabVisibility.kt | Matches | Same destinations and Writing visibility rule. Android draws a Material nav bar (expected). |
| Account as sheet from Home avatar (inspector on Duo, form sheet on wide) | App/ContentView.swift, App/AppRouter.swift (AccountSheetRoute) | app/MainScaffold.kt (AccountSheetModal), app/Routes.kt | Partial | Android uses a full-screen Dialog (expected). No inspector/side-panel form on wide screens (see adaptive row). Route list (dashboard, profile, inbox, preferences, more on AO3, settings, backup, about) present via Routes. |
| Tab bar visibility on pushed screens (T-482: bar stays on pushed screens; hidden only under modals, reader, selection, editors) | UIComponents/FloatingChrome.swift (FloatingTabBarPolicy) | app/Routes.kt (tabBarHiddenBases) | Partial | Android hides the bar on WorkDetail, AuthorProfile, Comments, Settings, account lists, Browse lists, Collections, QueueDetail, ReadingStatistics and more. Comment cites an iOS `hidesFloatingTabBar()` that no longer exists. Stale versus T-482 unless the owner wants Android to differ. |
| Tab bar minimise while speech plays; bottom accessory (speech mini player, download progress) | App/ContentView.swift (tabBarMinimizeBehavior, tabViewBottomAccessory) | app/MainScaffold.kt (DownloadQueueBanner) | Partial | Download banner exists. No speech mini player slot in the shell. |
| Restore last tab on cold launch | App/ContentView.swift (@AppStorage selectedAppTab), App/AppRouter.swift (restoredSelection) | app/Routes.kt, app/AppNavHost.kt | Missing | Android restores back stack only within a process; no persisted tab across cold launch. |
| Shell titles, washes, toolbar actions per tab | App/ContentView.swift, UIComponents/TabDashboardShell.swift, UIComponents/ToolbarActionCluster.swift | app/MainScaffold.kt, app/PushedShellChrome.kt, app/PushedBarTitle.kt | Matches | Android 34sp bold shell titles and per-tab action clusters mirror iOS. |
| Scroll-away top chrome (owner 2026-10-01) | UIComponents/ScrollAwayChrome.swift | app/ScrollAwayTopChrome.kt | Matches | Tests exist on both sides. |
| Subject heading collapse on scroll | UIComponents/SubjectScreen.swift (SubjectHeadingScrollCollapse) | app/PushedShellChrome.kt (TopChromeFade) | Partial | Android fades chrome; no collapsing large heading behaviour with the iOS thresholds. |
| Card zoom transition | UIComponents/WorkCardZoomTransition.swift | ui/components/KudosUi.kt (workCardZoomSource/Destination), app/AppNavHost.kt (SharedTransitionLayout) | Matches | sharedBounds on Android. |
| Deep links: AO3 link parser (work with chapter, series, user/pseud, tag, search, collection, other AO3; ao3.org and subdomains; tag unmunging) | App/AO3Link.swift | reader/ReaderLinkHandler.kt | Partial | Android classifier only knows archiveofourown.org (+subdomains), not ao3.org; drops chapter IDs; no series, collection or search kinds; no port check; no tag unmunging. |
| App-wide AO3 router (openAO3Link: native work/author/tag, else in-app web; non-AO3 to system browser; refuse non-http(s)) | App/AppRouter.swift (open, openAO3Link, canonicalAO3URL) | app/AppNavHost.kt (reader-only call site) | Partial | Only the reader routes links. Comments, summaries, notes, inbox and About links do not go through one router. |
| External open URL (onOpenURL) | App/ContentView.swift | MainActivity.kt, AndroidManifest.xml | Partial | iOS has no URL types or associated domains, so the AO3 branch is unreachable from outside. Android has no AO3 URL intent filter either. Matching state; an Android VIEW filter for AO3 hosts would be an optional native extra (owner). |
| External file import (EPUB, PDF, others) with confirmation and result view (Read Now / Done) | App/ContentView.swift (ExternalImportResultView), UIComponents/DownloadDateImportConfirmation.swift | MainActivity.kt (ExternalFileImport.offer), app/KudosApp.kt, AndroidManifest.xml | Partial | Android intent filters cover only application/epub+zip and application/pdf (iOS: epub, html, txt, md, zip, pdf, docx, rtf, .kudosbackup). Result is an AlertDialog with "Show in Library" / OK; no Read Now. Backups route to BackupScreen import-only (matches intent). |
| Launch task (restore session, normalise queues, migrations, sweep, search index) | App/ContentView.swift, App/MyApp.swift | app/KudosApp.kt, KudosApplication.kt, app/KudosAppContainer.kt | Partial (names only for migrations/sweep) | Session restore with a 2 s wait exists. Migration and sweep parity belongs to data areas. |
| Folder sync observer (dirty change token, 1 s debounce upload, 60 s foreground throttle) | App/FolderSyncObserver.swift | KudosApplication.kt (maybeRunFolderSync, DatabaseChangeTracker) | Partial | Android runs sync on foreground and marks pending changes, but no debounced upload after edits. Cross-ref sync area. |
| Demo library (DEBUG seed: ~63 titles, reading history, recently deleted, held copy, debug shots; network block) | App/DemoLibrary.swift | app/DemoLibrary.kt, app/DebugShots.kt, ui/subject/DebugRoutes.kt | Partial | Android lacks reading-history seeding. Debug-only. |
| Mature content snapshot cover (window covered on resign/background when reveals are active) | App/MatureContentSnapshotCover.swift | none | Missing | No FLAG_SECURE or `setRecentsScreenshotEnabled(false)` while reveals are active; recents thumbnail can show revealed mature content. |
| Privacy gate: blur/hide modes, ratings, reveal sets, unlock | Features/Privacy/MatureContent.swift | app/PrivacyGate.kt | Partial | Modes, rating rule and reveal sets match. Android clears reveals only on session change (app/KudosAppContainer.kt), not on background. Unlock uses BiometricPrompt (expected). |
| Onboarding welcome | Features/Onboarding/WelcomeView.swift, OnboardingComponents.swift | onboarding/WelcomeScreen.kt, onboarding/OnboardingComponents.kt | Partial | Copy drift: Android third point says "No tracking, and mature works can hide behind device unlock." iOS: "...stay on your <device>. Mature works can hide behind Face ID." Android puts "Free to use • Ad-free • Built by fans" under the title; iOS puts it in the footer with "Kudos is open source and not affiliated with the OTW or AO3." (missing on Android welcome). Icon art differs (see launcher row). |
| Sync folder onboarding | Features/Onboarding/SyncFolderOnboardingView.swift | onboarding/SyncFolderOnboardingScreen.kt | Partial | Older copy on Android ("Choose a Folder", "Works Fully Offline", "Changes May Take Time", "Using More Than One Device?" vs iOS sentence-case "Choose a folder", "Works fully offline", "Changes take a moment", "More than one device?"; "anytime" vs "any time"). Android uses a checkbox for Don't remind me; iOS a third button. Picker wording must stay Android SAF (expected). |
| First-run gating order (Welcome → sync onboarding → What's New) | App/ContentView.swift | app/KudosApp.kt, onboarding/FirstRunState.kt | Matches | |
| What's New / changelog (fresh install stores current version, shows nothing) | Features/Support/WhatsNew.swift | support/WhatsNew.kt | Matches | Entries differ by platform version ("1.0" vs "0.2.1"), expected. |
| Shake to report, screenshot capture, bug report form | Features/Support/ShakeDetector.swift, ScreenshotCapture.swift, BugReportView.swift, AppLinks.swift | support/ShakeDetector.kt, support/ScreenshotCapture.kt, account/BugReportScreen.kt | Matches | Android shares or saves the screenshot through the share sheet (expected). |
| About: version, What's New row, help, report a bug, source, licence | Features/Settings/AboutView.swift | account/AboutScreen.kt | Partial | No What's New row on Android (names only check of row list). |
| Open-source credits and third-party notices | Features/Settings/AboutView.swift, Legal/ThirdPartyNotices.txt | account/AboutScreen.kt | Partial | Android lists only Jsoup, Readium Kotlin Toolkit and ao3_api (reference). Missing OkHttp, Coil, Tink, ZXing, Apache Commons Compress, sherpa-onnx and ONNX Runtime, AndroidX/Compose/Kotlin libraries. No bundled notices file. Licence-compliance gap. |
| Theme modes (Light, Sepia, Dark, OLED) | App/ThemeManager.swift | ui/theme/Theme.kt | Matches | Android adds System (Android-only). |
| App surface tokens T-641 (cardBackdrop, cardSurface, separator, primary/secondary ink per theme) | Features/Reader/ReaderStyle.swift, UIComponents/AppThemeSurface.swift | ui/subject/KudosTokens.kt | Partial | Dark canvas rgb(11,11,13) vs iOS #16161B; Sepia backdrop is a darker tan and Sepia cardSurface is #FBF0D9 (iOS uses #FBF0D9 as backdrop and #F1E3C5 as surface); inks are pure white/black and iOS-system secondaries instead of Sepia #2E241B/#6B645A and Dark/OLED #F2F2F7/#AEAEB2; separators differ. |
| Accents (7 named, custom, legacy default) | App/ThemeManager.swift, UIComponents/SubjectSurface.swift | ui/theme/Color.kt, ui/theme/Theme.kt | Partial | Android has 6 accents (no Sepia Brown). Legacy unchosen #990000 maps to #821019 on every theme; iOS keeps #990000 on Sepia. Sepia ignores the chosen accent on Android ("Sepia refuses the chosen accent"); iOS controlColor applies the accent on Sepia too. |
| Accent ink (darkInk, sepiaInk, custom mixes clearing 4.5:1) | UIComponents/AccentInk.swift | ui/subject/KudosTokens.kt, ui/theme/Color.kt | Partial | AO3 Red darkInk #EE8A93 vs iOS #FF7A70; no sepiaInk steps (Deep Teal, Ochre, Sepia Brown); custom mixes use #0B0B0D canvas (iOS comment notes the split). |
| Semantic colours (error, exclude, include, favourite, success per theme) | UIComponents/SemanticThemeColors.swift | ui/subject/KudosTokens.kt, scattered | Partial | Android uses system red for destructive and one favouriteGold #FFC107; no per-theme set. |
| Subject palette, washes, kicker ink | UIComponents/SubjectSurface.swift (SubjectPalette, SubjectWashGeometry, kickerInk) | ui/subject/SubjectPalette.kt, SubjectColor.kt, SubjectPaletteTheme.kt, SubjectComponents.kt (subjectScreenWash, ShellWashes) | Partial | Card/row/panel washes match. Screen wash uses the old per-theme HSB stops at 0/.26/.52/.74 ending in the backdrop; iOS uses one wash colour (picked ?? hsb(hue,.72,.52)) at stops 0/.35/.65/1 with per-theme opacities (Light .20/.12/.05/0, Sepia .14/.10/.05/0, Dark .36/.24/.12/0, OLED .40/.28/.14/0) ending transparent. No kickerInk and no `.legible` step on Sepia/Dark. |
| Metrics T-484 (gutter 16, radius 16 everywhere, capsule chips/buttons, accessibility control shape, section spacing 26, chrome button 34, kicker rule, ring 68/5) | UIComponents/SubjectSurface.swift (SubjectMetrics) | ui/subject/SubjectComponents.kt (SubjectMetrics) | Partial | Android still pre-T-484: chip radius 8, panel 14, hero 18, header gutter 26, panel gutter 22. Chips are rounded rectangles, not capsules. No accessibility-size shape fallback. |
| Shared components: kicker, section rule header, field label, stat strip, progress ring, chip, glass circle button, state badge | UIComponents/SubjectSurface.swift, SubjectStateBadge.swift, SubjectForm.swift | ui/subject/SubjectComponents.kt, SubjectForm.kt, WorkReadingRing.kt | Partial | All present. Android still has SubjectHeaderBlock (removed on iOS by T-481); chip shape per metrics row. |
| Hue swatches, custom colour well, HSV dialog | UIComponents/SubjectHueSwatches.swift, CustomColorWell.swift, SubjectForm.swift | ui/subject/SubjectForm.kt | Matches | |
| Button styles (primary, secondary, secondaryCircle, onGradient; 44/50 pt min height) T-485 / I-9 | UIComponents/CapsuleButtonStyle.swift | none (about 20 raw Material Button calls) | Missing | No shared Kudos button. Android decision allows tonal accented Material buttons, but a single shared component is still needed for consistency. |
| Segmented control, toggle | system Picker/Toggle tinted | ui/subject/SubjectSegmentedControl.kt, SubjectToggle.kt | Matches | Android custom equivalents. |
| Typography scale | system Dynamic Type text styles throughout | ui/theme/Type.kt (`Typography()` default), about 650 hard-coded `fontSize` values | Partial | No Kudos type roles mapped to iOS text styles; hard-coded sp sizes bypass the theme. Font scaling still applies via sp. |
| Skeleton loading (respects reduce motion) | UIComponents/SkeletonLoading.swift | ui/subject/SubjectSkeletons.kt, ui/components/ReaderPageSkeleton.kt | Matches | Android honours animator duration scale. |
| Reduce motion helpers | UIComponents/ReduceMotion.swift | none (Compose follows animator scale) | Partial | Expected platform behaviour; custom infinite animations need checking per screen. |
| Undo toasts (app-scoped, 5 s / 12 s with screen reader, announcement) | UIComponents/ActionToastCenter.swift, ScopedRemovalBulkActionBar.swift | none | Missing | No undo toast infrastructure anywhere on Android; bulk removes, download deletes and local data clears have no Undo. |
| "Added to <queue>" toast with Undo / Change | UIComponents/QueueAddedToast.swift | none | Missing | |
| Haptics (about 44 call sites) and card press | UIComponents/TactileFeedback.swift | reader only (about 12 call sites) | Partial | Ripple replaces press scale (expected). Haptic confirmation on toggles, swipes and selection missing outside the reader. |
| Edge swipe back (reader, focused Search) | UIComponents/EdgeSwipeBack.swift | system back, BackHandler | Matches (expected deviation) | Predictive back enabled in manifest. |
| Flow layout and accessibility chip rail | UIComponents/FlowLayout.swift (CappedFlowLayout, AccessibilityChipRail) | FlowRow at call sites | Partial (names only) | No shared capped flow or chip-rail switch at large text sizes. |
| Masonry layout | UIComponents/MasonryLayout.swift | none | Missing (names only) | Used by iOS skeletons and media browser. |
| Horizontal scroll viewport with fading edges, carousels | UIComponents/HorizontalScrollViewport.swift, WorkCarouselSection.swift, CarouselCardStyle.swift | ui/components/WorkCoverCard.kt, ui/subject/SubjectWorkCoverCard.kt (LazyRow) | Partial (names only) | No fading-edge viewport helper. |
| Accessibility soft break, minimum hit target | UIComponents/AccessibilitySoftBreak.swift, MinimumHitTarget.swift | minimumInteractiveComponentSize in a few files | Partial (names only) | |
| Menu top row (icon row at top of context menus) | UIComponents/MenuTopRow.swift | DropdownMenu call sites | Missing (names only) | Material menus have no top icon row; may be an accepted deviation. |
| List swipe lift | UIComponents/ListSwipeLift.swift | search/SearchScreen.kt, settings/QueueStorageScreen.kt (SwipeToDismiss) | Partial (names only) | |
| Reorder handle | UIComponents/ReorderHandle.swift | ui/components/WorkRowActions.kt, library/CollectionReorderSheet.kt | Partial (names only) | |
| Filter sheet components and presentation | UIComponents/FilterSheetComponents.swift, FilterPanelPresentation.swift | search/SearchFilterSheet.kt, library/LibraryFilterPanel.kt | Partial (names only) | Owned by Search/Library areas; shared pieces not extracted into ui/. |
| Glass field bar | UIComponents/GlassFieldBar.swift | ui/components/GlassFieldBar.kt | Matches | |
| Generated cover art (recipe, view, loader), stacked covers, cover preference, embedded cover image | UIComponents/GeneratedCoverRecipe.swift, GeneratedCoverView.swift, GeneratedCoverArtLoader.swift, StackedWorkCover.swift, CoverArtPreference.swift, EmbeddedWorkCoverImage.swift | ui/components/GeneratedCoverRecipe.kt, GeneratedCoverView.kt, CoverStackLayout.kt, core/model (CoverArtPreference) | Matches | Palette, parents, source hues, kinds and id-year rules match; tests exist on both sides. |
| Chapter bars, work stats, symbol tile, compact count, remote selection, bulk action bar, delete confirmation, pagination | UIComponents/ChapterBars.swift, WorkStatLabel.swift, WorkSymbolTile.swift, CompactCount.swift, RemoteWorkSelection.swift, WorkBulkActionBar.swift, DeleteConfirmation.swift | ui/components/ChapterBars.kt, WorkStats.kt, WorkSymbolTile.kt, RemoteWorkSelection.kt, WorkBulkActionBar.kt, DeleteConfirmation.kt, KudosPaginationBar.kt | Matches (names only for internals) | |
| Work card sizing, list controls, surface layout, download button, URL text field, bulk tag sheet | UIComponents/WorkCardSizing.swift, WorkCardListControls.swift, WorkSurfaceLayout.swift, WorkDownloadButton.swift, URLTextField.swift, WorkBulkTagSheet.swift | none found by name | Missing (names only) | Card clamp and list controls may live inline in library/ screens; verify in Library area. |
| Duo / fold / wide layouts (space-driven, not device-driven) | UIComponents/DuoLayoutSignal.swift, DuoFoldSplitView.swift, AdaptiveContentRegions.swift, WideLayout.swift | none (ad-hoc screenWidthDp in reader and cards) | Missing | No WindowSizeClass, FoldingFeature, NavigationRail or list-detail panes. Android-native equivalent: material3-adaptive and window libraries. |
| Launcher icon | Assets / Icon Composer art | AndroidManifest.xml, res drawable ic_kudos_mark | Partial | Android uses a plain vector in legacy #990000, not adaptive, no monochrome layer; no SplashScreen API theme. |
| Widgets: Lock Screen New Idea, Control Center / Action button control, Sprint Live Activity and Dynamic Island; Writing widget excluded pending App Group | KudosWidgets/ (KudosWidgetsBundle, NewIdeaWidget, NewIdeaControl, SprintLiveActivity, WritingWidget) | none | Missing | Android-native equivalents: Glance app widget (New Idea, Writing), Quick Settings TileService (New Idea), ongoing notification / live update for sprints. Depends on Writing area having ideas and sprints. |
| Sideload self-update (GitHub releases, notification, installer) | none | update/ (all files) | Android-only | |

#### Possible iOS bugs

- Legal/ThirdPartyNotices.txt says Kudos is released under GPL-3.0 (header and the MuPDF note), while the repository LICENSE and Features/Settings/AboutView.swift say AGPL-3.0. One of them is wrong; AGPL-3.0 is the likely intent given MuPDF.
- App/ContentView.swift `onOpenURL` has an AO3-link branch that nothing can reach from outside: the iOS Info.plist declares no URL types and the app has no associated domains. Either dead code or a missing entitlement.
- KudosWidgets/WritingWidget is defined but left out of the bundle pending an App Group entitlement; harmless but dead until then.
- REDESIGN_PLAN §1/§1a still lists chip radius 8 and hero radius 18, contradicting T-484 in UIComponents/SubjectSurface.swift. Docs drift, not code; it is the likely source of the Android metric drift.

#### Android-only features

- System theme mode (follows device dark setting) in ui/theme/Theme.kt.
- Sideload self-update from GitHub releases with notification and installer (update/, REQUEST_INSTALL_PACKAGES, POST_NOTIFICATIONS).
- adb launch extras for theme, demo and onboarding skips in MainActivity.kt (debug).
- Android DocumentsProvider for safety copies (KudosSafetyDocumentsProvider; backup area).
- Nav-bar label font scale cap 1.3x (owner decision).

#### Dependencies and licenses

iOS (from Legal/ThirdPartyNotices.txt and AboutView): Readium Swift Toolkit BSD-3-Clause, SwiftSoup MIT, FluidAudio Apache-2.0, Kokoro voices Apache-2.0, sherpa-onnx Apache-2.0, ONNX Runtime MIT, CryptoSwift Zlib, DifferenceKit Apache-2.0, Fuzi MIT, GCDWebServer BSD-3-Clause, SQLite.swift MIT, Zip MIT, ZIPFoundation MIT, SWCompression MIT, BitByteData MIT, MuPDF AGPL-3.0-or-later (vendored, copyleft).

Android (gradle/libs.versions.toml): AndroidX and Jetpack Compose (BOM 2026.06.00), Navigation Compose, Lifecycle, Room, DataStore, WorkManager, Biometric, Fragment, DocumentFile, Security Crypto: Apache-2.0. Kotlin stdlib, coroutines, serialization: Apache-2.0. OkHttp 5.4.0 Apache-2.0. Coil 3.5.0 Apache-2.0. Tink 1.16.0 Apache-2.0. ZXing core 3.5.4 Apache-2.0. Apache Commons Compress 1.28.0 Apache-2.0. Jsoup 1.22.2 MIT. Readium Kotlin Toolkit 3.3.0 BSD-3-Clause. sherpa-onnx 1.13.6 AAR (local file) Apache-2.0, bundling ONNX Runtime MIT. All permissive; none need notices beyond attribution, but Apache-2.0 NOTICE text and MIT/BSD copyright lines must ship, and currently only three are credited.

Copyleft on iOS: MuPDF (AGPL-3.0). Android has no MuPDF; permissive options for the PDF area are the platform `PdfRenderer` (framework) or AndroidX `pdf-viewer` (Apache-2.0), or PdfiumAndroid forks (Apache-2.0/BSD). Kudos itself is AGPL-3.0 on both platforms, so MuPDF would be licence-compatible, but not needed.

No widget or adaptive libraries are present on Android yet. Adding them: Glance (`androidx.glance:glance-appwidget`, Apache-2.0), `androidx.window` and `material3-adaptive` (Apache-2.0), `androidx.core:core-splashscreen` (Apache-2.0).

#### Work packages

Ownership rule: SHELL-1 and SHELL-2 own the design-system files listed below. Other areas consume them and must not edit them; they request changes through these packages. Other areas may still add call sites.

- **ID:** SHELL-1
- **Title:** Design tokens foundation (T-641, T-419, accents, washes, semantic colours)
- **Scope:** Bring Android colour tokens to the current iOS values: T-641 cardBackdrop, cardSurface, separator and inks for Light, Sepia, Dark (#16161B canvas) and OLED; seven accents including Sepia Brown with darkInk and sepiaInk steps, AO3 Red darkInk #FF7A70; Sepia applies the chosen accent and keeps the legacy #990000 default; custom-accent ink mixes on the new Dark canvas. Replace the screen wash with the single-colour SubjectWashGeometry (stops 0/.35/.65/1, per-theme opacities, transparent end), add kickerInk and the Sepia/Dark legible step, and add a per-theme SemanticColors set (error, exclude, include, favourite, success). Keep the Android-only System mode.
- **iOS reference files:** Features/Reader/ReaderStyle.swift, UIComponents/AppThemeSurface.swift, UIComponents/AccentInk.swift, UIComponents/SemanticThemeColors.swift, UIComponents/SubjectSurface.swift (SubjectPalette, SubjectWashGeometry), App/ThemeManager.swift
- **Android files it changes (owned):** ui/theme/Color.kt, ui/theme/Theme.kt, ui/subject/KudosTokens.kt, ui/subject/SubjectPalette.kt, ui/subject/SubjectColor.kt, ui/subject/SubjectPaletteTheme.kt; new ui/theme/SemanticColors.kt
- **Shared files (touched by other areas too):** none edited; call sites of `favoriteGold`, raw `Color.Red` destructive colours in feature screens are migrated by their areas after this lands
- **Depends on:** none
- **Size:** M
- **Tests to add:** port KudosTests/ReaderThemeTests, SubjectPaletteTests, AccentInkTests, BrowserThemeTests (theme token parts); extend Android ui/theme/ThemeTest, ui/subject/SubjectPaletteTest, app/Parity3hkThemeTest, Brief3hdPaletteTest; REGRESSION_TEST_MATRIX row "Theme tokens and accent fills (T-419, T-641)"
- **Device-only checks:** side-by-side screenshots of Home, Library and a work detail on all four themes against iOS; contrast of accent ink on Dark/OLED/Sepia; legacy users who never picked an accent see #990000 on Sepia

- **ID:** SHELL-2
- **Title:** Shared components, metrics (T-484), button style (T-485) and type roles
- **Scope:** Update SubjectMetrics to T-484 (radius 16 for cards, panels and heroes; capsule chips and buttons; card-corner fallback at accessibility font sizes; section spacing 26; chrome button 34). Add one KudosButton component with primary, secondary, secondaryCircle and onGradient styles and 44/50 dp minimum heights, as tonal accented Material buttons per the Android decision. Define Kudos type roles mapped to iOS text styles in Type.kt so screens stop hard-coding sp. Remove SubjectHeaderBlock (T-481) once callers move.
- **iOS reference files:** UIComponents/SubjectSurface.swift (SubjectMetrics, SubjectChip, SubjectKicker, SectionRuleHeader, SubjectStatStrip, WorkProgressRing, GlassCircleButton), UIComponents/CapsuleButtonStyle.swift, UIComponents/SubjectStateBadge.swift, UIComponents/SubjectForm.swift, UIComponents/MinimumHitTarget.swift, UIComponents/AccessibilitySoftBreak.swift, UIComponents/FlowLayout.swift
- **Android files it changes (owned):** ui/theme/Type.kt, ui/subject/SubjectComponents.kt, ui/subject/SubjectForm.kt, ui/subject/SubjectSegmentedControl.kt, ui/subject/SubjectToggle.kt, ui/subject/SubjectSkeletons.kt, ui/subject/WorkFandomKicker.kt, ui/subject/WorkReadingRing.kt, ui/components/KudosUi.kt, ui/components/GlassFieldBar.kt, ui/components/KudosRefreshBox.kt; new ui/components/KudosButton.kt, ui/components/CappedFlowRow.kt
- **Shared files (touched by other areas too):** the roughly 20 raw Button call sites and the hard-coded fontSize call sites live in feature screens; each area migrates its own screens after this package
- **Depends on:** SHELL-1
- **Size:** L
- **Tests to add:** port KudosTests/SubjectScreenRoleTests, CappedFlowLayoutTests, SubjectHeadingScrollCollapseTests; Compose tests that chips use capsule shape and switch to card corner at fontScale ≥ 1.8; REGRESSION_TEST_MATRIX "Theme tokens and accent fills" (metrics part)
- **Device-only checks:** largest font scale on a small phone (no clipped chips or buttons); TalkBack labels on circle buttons

- **ID:** SHELL-3
- **Title:** App-scoped Undo toast centre and "Added to queue" toast
- **Scope:** Add a shell-level toast host (5 s, 12 s when TalkBack is on, announced) with an Undo action, and the "Added to <queue>" toast with Undo and Change. Expose an API that feature areas call for bulk removal, download deletion, local data clears and queue adds. Snackbar-based is fine on Android.
- **iOS reference files:** UIComponents/ActionToastCenter.swift, UIComponents/QueueAddedToast.swift, UIComponents/ScopedRemovalBulkActionBar.swift
- **Android files it changes:** new ui/components/ActionToastHost.kt, app/MainScaffold.kt (host placement)
- **Shared files (touched by other areas too):** app/MainScaffold.kt (also SHELL-4); call sites in library/, downloads, settings belong to their areas
- **Depends on:** SHELL-2
- **Size:** M
- **Tests to add:** unit tests for timeout selection and undo dispatch; REGRESSION_TEST_MATRIX "Multi-select batch actions" (undo part)
- **Device-only checks:** toast above nav bar and IME with edge-to-edge; TalkBack announcement and longer timeout

- **ID:** SHELL-4
- **Title:** Shell navigation behaviour: tab bar policy, persisted tab, bottom accessory slot
- **Scope:** Ask the owner whether Android follows T-482 (tab bar stays on pushed screens) and update `tabBarHiddenBases` accordingly, keeping it hidden for reader, editors, selection and modals. Persist the selected tab and restore it on cold launch. Add a bottom accessory slot above the nav bar that hosts the download banner and a speech mini player when the reader speech area provides one.
- **iOS reference files:** UIComponents/FloatingChrome.swift, App/ContentView.swift (IOSTabShell, storedTab, tabViewBottomAccessory), App/AppRouter.swift (restoredSelection)
- **Android files it changes:** app/Routes.kt, app/MainScaffold.kt, app/AppNavHost.kt, app/NavArgCodecs.kt
- **Shared files (touched by other areas too):** app/MainScaffold.kt (SHELL-3), app/AppNavHost.kt (every area adds destinations)
- **Depends on:** SHELL-2; owner decision on T-482
- **Size:** M
- **Tests to add:** port KudosTests/FloatingTabBarPolicyTests, AppRouterTests (restoredSelection); extend app/NavigationRoutesTest, RoutesNavigationTest, PushedShellChromeTest
- **Device-only checks:** process death and cold launch restore the tab; predictive back from pushed screens with the bar visible

- **ID:** SHELL-5
- **Title:** AO3 link parser and app-wide router
- **Scope:** Port AO3Link (ao3.org and subdomains, no port, work with chapter, series, user/pseud, tag with unmunging, search, collection, account pages as other AO3) and an app-level `openAO3Link` that routes to native work/author/tag/series screens, falls back to the in-app web view, sends non-AO3 links to the system browser and refuses non-http(s). Replace the reader-only classifier with it and use it for comments, summaries, inbox and About. Optional, owner-gated: an Android VIEW intent filter for AO3 hosts.
- **iOS reference files:** App/AO3Link.swift, App/AppRouter.swift (open, openAO3Link, canonicalAO3URL)
- **Android files it changes:** new app/AO3Link.kt, new app/AO3LinkRouter.kt, reader/ReaderLinkHandler.kt, app/AppNavHost.kt, AndroidManifest.xml (only if owner agrees)
- **Shared files (touched by other areas too):** reader/ReaderLinkHandler.kt (Reader area), ui/components/AO3RichText.kt (Works/Comments areas), app/AppNavHost.kt
- **Depends on:** none (can land before SHELL-1)
- **Size:** M
- **Tests to add:** port KudosTests/AO3LinkTests, AppRouterTests, AppRouterM19Tests; extend reader/ReaderLinkHandlerTest; REGRESSION_TEST_MATRIX "Network + path boundaries (WP-B)" (lookalike hosts)
- **Device-only checks:** tapping series, collection and chapter links in a work's notes and comments; external AO3 link from another app if the filter is added

- **ID:** SHELL-6
- **Title:** Privacy: clear reveals on background and cover the recents snapshot
- **Scope:** Clear mature-content reveals when the app goes to the background (process lifecycle or the existing activity counter), matching PrivacyGate.handleScenePhase. While any reveal is active, set `setRecentsScreenshotEnabled(false)` (API 33+) or FLAG_SECURE as fallback so the recents thumbnail cannot show revealed content; clear it when reveals are cleared.
- **iOS reference files:** App/MatureContentSnapshotCover.swift, Features/Privacy/MatureContent.swift
- **Android files it changes:** app/PrivacyGate.kt, MainActivity.kt, KudosApplication.kt
- **Shared files (touched by other areas too):** KudosApplication.kt (sync and update areas)
- **Depends on:** none
- **Size:** S
- **Tests to add:** port KudosTests/MatureContentTests (background clears reveals); extend app/PrivacyGateTest, PrivacyGateClearRevealsTest; REGRESSION_TEST_MATRIX "Privacy — blur" and "Privacy — button"
- **Device-only checks:** recents screen thumbnail after revealing a mature work; split-screen and multi-window behaviour with FLAG_SECURE

- **ID:** SHELL-7
- **Title:** Onboarding copy and layout parity
- **Scope:** Update Welcome and Sync-folder onboarding copy to the current iOS wording, adapted for Android (device unlock, SAF folder picker). Move the "Free to use · Ad-free · Built by fans" line to the footer with the "open source and not affiliated with the OTW or AO3" sentence, and use the new launcher art once SHELL-10 lands. Use sentence case for the four sync points.
- **iOS reference files:** Features/Onboarding/WelcomeView.swift, Features/Onboarding/SyncFolderOnboardingView.swift, Features/Onboarding/OnboardingComponents.swift
- **Android files it changes:** onboarding/WelcomeScreen.kt, onboarding/SyncFolderOnboardingScreen.kt, onboarding/OnboardingComponents.kt
- **Shared files (touched by other areas too):** none
- **Depends on:** SHELL-2 (buttons)
- **Size:** S
- **Tests to add:** extend onboarding/FirstRunStateTest, FirstRunDemoScreensTest
- **Device-only checks:** small phone at largest font scale; landscape

- **ID:** SHELL-8
- **Title:** About screen credits, third-party notices and What's New row
- **Scope:** List every shipped third-party library with its licence on the About screen and bundle a full notices text (Apache-2.0 NOTICE content, MIT/BSD copyright lines), generated or hand-kept. Add the What's New row. Keep "Licence AGPL-3.0" and the disclaimer.
- **iOS reference files:** Features/Settings/AboutView.swift, Legal/ThirdPartyNotices.txt
- **Android files it changes:** account/AboutScreen.kt, new res/raw third-party notices file, possibly app/build.gradle.kts (if a licence plugin is used)
- **Shared files (touched by other areas too):** account/AboutScreen.kt (Account area may also touch)
- **Depends on:** none
- **Size:** S
- **Tests to add:** unit test that every dependency in the version catalogue has a notices entry; port KudosTests/WhatsNewTests About-row parts
- **Device-only checks:** notices screen scrolls and is readable on all themes

- **ID:** SHELL-9
- **Title:** Adaptive layouts for wide screens and foldables
- **Scope:** Add window size classes and fold detection (androidx.window, material3-adaptive). Switch the nav bar to a navigation rail on wide windows, show Account as a side panel or dialog, and give Home and Library two-pane layouts chosen by available space, not by device, following the iOS Duo rules. Clamp card widths on wide windows.
- **iOS reference files:** UIComponents/DuoLayoutSignal.swift, UIComponents/DuoFoldSplitView.swift, UIComponents/AdaptiveContentRegions.swift, UIComponents/WideLayout.swift, App/ContentView.swift (Duo rail, inspector), docs IPHONE-DUO-PLAN (Android port docs)
- **Android files it changes:** app/MainScaffold.kt, app/AppNavHost.kt, new ui/adaptive/ (WindowLayout.kt, ContentRegions.kt), gradle/libs.versions.toml, app/build.gradle.kts
- **Shared files (touched by other areas too):** home/ and library/ screen roots (Home and Library areas own their pane content)
- **Depends on:** SHELL-2, SHELL-4
- **Size:** XL
- **Tests to add:** port KudosTests/DuoLayoutSignalTests, WideLayoutTests, DuoFoldDashboardLayoutTests, DuoUprightLayoutTests, T620DuoFollowUpTests, WorkSurfaceLayoutTests; REGRESSION_TEST_MATRIX "iOS wide layout (Duo6, T-611)", "Duo Home and Library panes (T-611)", "iOS horizontal shelves and card clamp (Duo4)", "Home/Library usable regions (Duo8)"
- **Device-only checks:** tablet, foldable half-open and flat, freeform window resizing, ChromeOS

- **ID:** SHELL-10
- **Title:** Adaptive launcher icon and splash screen
- **Scope:** Replace the plain vector icon with an adaptive icon (foreground, background, monochrome layer for themed icons) drawn from the current iOS icon art, and adopt the core SplashScreen API so the launch screen matches the theme.
- **iOS reference files:** app icon assets (Icon Composer layers) in kudos-ao3-reader/ assets
- **Android files it changes:** AndroidManifest.xml, res/mipmap-anydpi-v26, res/drawable ic_kudos_mark, res/values styles.xml, MainActivity.kt, app/build.gradle.kts
- **Shared files (touched by other areas too):** AndroidManifest.xml
- **Depends on:** none
- **Size:** S
- **Tests to add:** none automated beyond build
- **Device-only checks:** themed icons on Android 13+, round and squircle masks, splash on cold start in dark mode

- **ID:** SHELL-11
- **Title:** Home-screen widget, Quick Settings tile and sprint notification
- **Scope:** Android-native equivalents of KudosWidgets: a Glance "New Idea" widget (and a Writing widget once ready), a Quick Settings tile that opens New Idea, and an ongoing notification for an active writing sprint in place of the Live Activity. Ask for POST_NOTIFICATIONS at first sprint start.
- **iOS reference files:** KudosWidgets/ (KudosWidgetsBundle, NewIdeaWidget, NewIdeaControl, SprintLiveActivity, WritingWidget)
- **Android files it changes:** new widgets/ package, AndroidManifest.xml, gradle/libs.versions.toml, app/build.gradle.kts, res/xml widget info
- **Shared files (touched by other areas too):** AndroidManifest.xml; writing/ (ideas and sprint state come from the Writing area)
- **Depends on:** Writing area packages for ideas and sprints; SHELL-1 for colours
- **Size:** L
- **Tests to add:** port KudosTests/SprintTests (state parts), KudosWidgetSnapshotTests as Glance preview tests
- **Device-only checks:** widget resize and dark mode; tile on lock screen; notification while the app is killed

- **ID:** SHELL-12
- **Title:** Haptics and small shared layout helpers
- **Scope:** Add a shared haptics helper used for toggles, swipe actions, selection and confirmations to match iOS sensory feedback sites, honouring the system touch-feedback setting. Add a staggered (masonry) skeleton layout and a fading-edge horizontal viewport for shelves.
- **iOS reference files:** UIComponents/TactileFeedback.swift, UIComponents/MasonryLayout.swift, UIComponents/HorizontalScrollViewport.swift, UIComponents/ListSwipeLift.swift
- **Android files it changes:** new ui/components/Haptics.kt, new ui/components/FadingEdgeRow.kt, ui/subject/SubjectSkeletons.kt
- **Shared files (touched by other areas too):** call sites in library/, search/, home/
- **Depends on:** SHELL-2
- **Size:** S
- **Tests to add:** port KudosTests/MasonryLayoutTests, ListSwipeLiftTests (logic parts)
- **Device-only checks:** haptics on devices with and without rich vibration motors

- **ID:** SHELL-13
- **Title:** External import result and file types
- **Scope:** Show an import result sheet with Read Now and Done like iOS instead of the "Show in Library" dialog, and widen the intent filters to the formats the import pipeline supports (html, txt, md, zip, docx, rtf, .kudosbackup) as the Import area enables them.
- **iOS reference files:** App/ContentView.swift (ExternalImportResultView, import confirmation), UIComponents/DownloadDateImportConfirmation.swift
- **Android files it changes:** app/KudosApp.kt, MainActivity.kt, AndroidManifest.xml
- **Shared files (touched by other areas too):** import pipeline (Import area), AndroidManifest.xml
- **Depends on:** Import area format support
- **Size:** S
- **Tests to add:** extend import routing tests; REGRESSION_TEST_MATRIX import rows (Import area)
- **Device-only checks:** open an EPUB from Files and from a browser download; share a PDF into Kudos

- **ID:** SHELL-14
- **Title:** Demo library reading history (debug)
- **Scope:** Seed reading history in the Android demo library the way iOS does, so statistics and Continue Reading have demo data.
- **iOS reference files:** App/DemoLibrary.swift (seedReadingHistory)
- **Android files it changes:** app/DemoLibrary.kt
- **Shared files (touched by other areas too):** none
- **Depends on:** none
- **Size:** S
- **Tests to add:** port KudosTests/DemoReadingHistoryTests; extend app/DemoLibraryTest
- **Device-only checks:** none

#### Method

Read the iOS shell, UI components, onboarding, privacy, support, About, widgets and design docs, then the Android counterparts, manifest, version catalogue and tests, comparing values (colours, radii, copy, routing rules) line by line where files exist. Rows marked "(names only)" were judged from file and symbol searches without reading the full implementation. No files in either checkout were changed; no network was used.

### Home and Library

Android tree read: `android/redesign-parity` at the A-LIB-2 tip (2026-11-29), clean working tree. Older notes in `docs/android-port/GAP-INVENTORY.md` (2026-10-02) are stale for this area: queue/collection colour, pin, keep-offline, notes, queue tags, Show on Home, collection work order, swipe actions, Recently Deleted's 60-day "Finished, not kept" hold, sessions, favourites and watermarks have all landed since. Verdicts below come from current code.

Recent landings checked against current iOS:
- **A-HOME-1** (Resume hero, Also Reading up to 3 + "+N more", header count excludes the hero): present in `home/HomeResumeHero.kt`, `ResumeCardModel.kt`, `HomeReadingShelf.kt`. Matches iOS `HomeReadingNowCount` (limit 3, count = total − 1). "See all" goes to Library › Reading Now on both (`app/AppNavHost.kt`).
- **A-HOME-2** (Subscriptions, New Chapters, Queues, pinned shelves in iPhone order): order matches iOS `HomeView` fallback (Resume, Subscriptions, New Chapters, Queues, pinned collections). Still missing, as the row says: the weekly stats line above Resume, smart queues, and mail-led Waiting rows.
- **A-LIB-1** (dashboard, shelves, All Works/Imported, Edit Shelves): matches iOS `LibraryView` / `LibraryPageArrangement`.
- **A-LIB-2** (filters, bulk select/edit, Favorites title, shelf counts): filters and bulk menu match except iOS's **Authors** facet, which Android doesn't have. Its "Left:" list (Collections, Add Works/reorder, Recently Deleted, History facts, Favorites screen) is now present in the tree.
- **A-509/508** (handoff, uncommitted elsewhere): this tree already has the fandom kicker (`ui/subject/WorkFandomKicker.kt`, T-509) and the categories/warnings filter grids (`LibraryFilterPanel.kt`). I didn't verify the rest of the handoff.

#### Feature and screen table

| iOS feature / screen | iOS files | Android files | State | What differs |
|---|---|---|---|---|
| Home board order and toolbar (New Queue +, ••• with Mature/Select, profile button) | `Features/Home/HomeView.swift` | `home/HomeScreen.kt`, `HomeShellChrome.kt`, `HomeSectionsUi.kt` | Partial | Same section order and toolbar items. The weekly stats line is missing (next row). |
| Weekly stats line ("Xh this week · N finished · N-day streak" → Reading Insights) | `HomeView.swift` (`statsLine`, `statsText`), `Features/Library/ReadingStatistics.swift` (`HomeReadingStats`) | none | Missing | No stats line on Home. `ReadingSessionEntity` and a streak calculation already exist in `library/ReadingStatistics*.kt`. |
| Resume hero (cover wash, chapter caption, Resume / Read Aloud) | `HomeResumeHero.swift` | `home/HomeResumeHero.kt`, `ResumeCardModel.kt` | Matches | A-HOME-1. Read at function level only. |
| Also Reading shelf, "+N more", AX vertical rows | `HomeView.swift`, `HomeSections.swift` (`HomeReadingNowCount`) | `home/HomeReadingShelf.kt`, `HomeScreen.kt` | Matches | — |
| Continue Reading empty state (Browse AO3 / Open Library) | `HomeView.swift` (`resumeEmptySection`) | `home/HomeSectionsUi.kt` (`ContinueReadingActions`) | Matches | — |
| Subscriptions section (4 rows, "N new", more row, empty/failed copy) | `HomeView.swift` (`subscriptionsSection`), `HomeSections.swift` (`HomeSubscriptionsCount/Copy`) | `home/HomeChapterRows.kt` (`HomeSubscriptionsSection`), `HomeViewModel.kt` | Partial | iOS shows mail-led `WaitingRow`s when the mail driver is connected (`mailCoveredWorkIDs`). Android has no mail ingestion (another area). |
| New Chapters section (3 rows, "N more updates", See All) | `HomeView.swift` (`newChaptersSection`, `HomeNewChapterRow`) | `home/HomeChapterRows.kt` | Matches | — |
| Home Queues section (up to 3 rows, cover stack, progress strip, "N to go", Start/Resume, press-and-hold menu) | `HomeView.swift` (`readingQueuesSection`, `HomeQueueRow`), `Library/QueueCardMenu.swift` | `home/HomeQueueCard.kt`, `library/QueueChrome.kt` (`QueueCardPress`) | Partial | Android lists `custom` queues only. iOS includes smart queues (`isUserQueue`). Empty labels differ: iOS has "N new to sort", "Waiting for new chapters" and "All finished". Android has "Empty queue", "Works hidden" and "All finished", because it has no membership state. |
| Pinned collection shelves (Show on Home, up to 4 cards, pin glyph) | `HomeCollectionShelves.swift` | `home/HomeSectionsUi.kt` (`HomePinnedShelf`), `HomeFacts.kt` | Matches | Same filter (flagged, not deleted) and order (sortOrder, then name). |
| Home "See all" page (Reading Now / New Chapters), All/WIP and update pills, grid/list | `HomeSectionListView.swift`, `HomeSections.swift` | `home/HomeSectionListScreen.kt`, `HomeSectionKind.kt` | Matches | — |
| Home select mode and bulk bar | `HomeView.swift`, `UIComponents/WorkBulkActionBar.swift` | `home/HomeBulkBar.kt`, `HomeScreen.kt` | Matches | Read at call-site level. |
| Cover cards / canonical cover card | `HomeCards.swift`, `CanonicalWorkCoverCard.swift` | `ui/components/WorkCoverCard.kt` and related | Matches (names only) | — |
| Duo fold layouts (split Home and Library panes, Account inspector, two-column queues) | `HomeView.swift` (`HomeFoldSections`, `HomeUprightDuoLayout`), `LibraryView.swift` (`duoPaneSections`) | none | Missing | No fold or two-pane handling in `home/` or `library/`. Whether Android foldables or tablets get this is an owner decision. |
| Local work context menu | `Library/WorkCardActions.swift` (`LocalWorkContextMenuModifier`) | `home/HomeWorkMenu.kt`, `library/LibraryScreen.kt` (`LibraryWorkMenu`) | Partial | Android lacks: Share outside a queue (iOS always offers `WorkShareLink`), "Stopped reading…" (`InsightsStoppedSheet`), and the queue-row items "Sort into line", "Move Up" and "Move Down". Everything else matches in order (Read, Download, Favorite, Save for Later, Add to Queue, Finished, Add to Collection, Rebuild, Work Details, scoped Remove, Delete). |
| Library dashboard (All Works header link, fandom chips + Reset, arranged shelves, shelf buttons, On AO3, Recently Deleted row) | `LibraryView.swift`, `LibraryPageArrangement.swift`, `LibraryShelfChrome.swift`, `LibraryShelfDestination.swift` | `library/LibraryScreen.kt`, `LibraryShelfPresentation.kt`, `core/model/LibraryPageArrangement.kt` | Matches | A-LIB-1. On AO3 has the same 4 routes in the same order. |
| Library toolbar and ••• menu | `LibraryView.swift` (`libraryMoreMenu`, toolbar) | `library/LibraryShellChrome.kt` | Partial | iOS: Filter (only when a visible work exists), +, ••• (Edit Shelves, Mature, Select, Reading Insights; Open Queues and On AO3 only when the Library is empty). Android always shows Filter, and its ••• always adds Reading Queues and Recently Deleted. |
| Empty Library state ("Your library is empty", Browse AO3, Import Files) | `LibraryView.swift` (`emptyLibraryView`, `showsEmptyLibraryState`) | none | Missing | Android draws the normal dashboard with empty shelves. |
| Edit Shelves (order, visibility, Carousel/List, buttons) | `LibraryEditShelvesSheet.swift` | `library/LibraryEditShelves.kt` | Matches | Shelf name: iOS "Favourites" on the tile and in Edit Shelves; Android shows "Favorites" (`displayTitle`). See Possible iOS bugs. |
| Section pages (Reading Now, Want to Read, Finished, Downloaded, History, Favorites), tally line, order phrase | `LibrarySectionListView.swift`, `LibrarySectionKind.swift` | `library/LibraryScreen.kt` (`LibrarySectionContent`), `LibrarySectionKind.kt`, `LibraryQuery.kt` | Matches | Titles, empty copy and order phrases are identical. |
| All Works / Imported catalogue, List/Grid | `LibraryCatalogueListView.swift` | `library/LibrarySectionKind.kt` (`AllWorks`, `Imported`), `LibraryScreen.kt` | Matches | A-LIB-1. |
| Completion pills (All N / WIP N) | `LibraryCompletionPills.swift` | `library/LibrarySectionQuickFilter.kt`, `home/HomeSectionListScreen.kt` | Matches | — |
| Filter panel and filters | `LibraryFilters.swift`, `LibraryFilterPanel.swift` | `library/LibraryFilter.kt`, `LibraryFilterPanel.kt`, `LibraryFilterRequest.kt` | Partial | Android has no **Authors** facet (`LibraryFilters.authors`, `LibraryFacet.authors`). Android adds a "Status" group (Favorites, Finished, Download, Collections, text search) that iOS lacks. The sorts are identical. |
| Filter collision / empty card | `LibraryFilterEmptyState.swift` | `library/LibraryFilterEmptyState.kt` | Matches | — |
| Select mode, bulk Actions menu | `LibraryView.swift` (`selectList`), `UIComponents/WorkBulkActionBar.swift` | `library/LibraryBulkActions.kt`, `LibrarySelection.kt`, `LibraryScreen.kt` | Partial | The action set matches. In select mode iOS keeps the dashboard and offers a "Show Detailed List" toggle. Android switches to one flat ledger. |
| EPUB export sheet (Include Cover, skipped count, progress, failures) | `WorkEPUBExportSheet.swift` | `library/LibraryBulkActions.kt` (`shareLibraryEpubs`) | Partial | Android opens the share sheet straight away: no Include Cover option, no progress and no failure list. |
| Swipe actions (leading: Save for Later on History/Favorites, Download, Favorite; trailing: Unfavorite / Remove / Delete) | `LibraryWorkSwipeActions.swift` | `library/LibraryScreen.kt` (`leading/trailingSwipeActions`), `ui/subject/WorkLibraryComponents.kt` (`SwipeActionRow`) | Matches | — |
| Work rows (ledger, fandom kicker, stats line) | `WorkRow.swift` | `ui/subject/WorkLibraryComponents.kt`, `WorkFandomKicker.kt`, `ui/components/SensitiveWorkRow.kt` | Matches | Read only in part. |
| Share link | `WorkShareLink.swift` | queue item menu only (`LibraryWorkMenu` `queueActions.share`) | Partial | See the context menu row. |
| Collections index and ledger row | `LibraryCollectionIndexView.swift`, `CollectionLedgerRow.swift` | `library/CollectionsScreen.kt` | Matches | — |
| Collection detail (filters, select, Rename, Details, Delete, Add Works, mature/filter empty states) | `Collections.swift` | `library/CollectionDetailScreen.kt`, `ScopedSelectionBar.kt` | Matches | — |
| New/Edit Collection (name, description, colour, Show on Home, Keep downloads, reader order) | `NewCollectionSheet.swift`, `Collections.swift` | `library/CollectionEditorSheet.kt`, `CollectionReorderSheet.kt` | Matches | — |
| Add Library Works sheet | `AddLibraryWorksSheet.swift` | `library/AddLibraryWorksSheet.kt` | Matches | — |
| Add to Queue / Add to Collection pickers | `ReadingQueues.swift` (`AddToQueueView`), `Collections.swift` | `library/WorkMembershipDialogs.kt` | Matches | — |
| Queue organizer (All Queues: search, tag rail, select, pin, tag, delete, reorder) | `ReadingQueueOrganizer.swift` | `library/QueueOrganizerScreen.kt` | Partial | No What Fits row, no smart queues. |
| Queue page (header, progress strip, quick filters All/Unread/Offline/WIP, display modes, select bar, Add Works) | `ReadingQueueBrowser.swift`, `ReadingQueuePageParts.swift`, `ReadingQueues.swift` | `library/QueuePageScreen.kt`, `QueueChrome.kt`, `ReadingQueueFacts.kt`, `ReadingQueueBrowserScreen.kt` | Partial | Android has only Up Next and In Line. It lacks the New, Waiting and Finished sections, the new-count badge, source context cards and source icon tiles. |
| Queue sections New / In line / Waiting / Finished, "Sort into line", Sort New | `ReadingQueueSections.swift`, `QueueSortNewView.swift`, `ReadingQueueBrowser.swift` | none | Missing | Needs membership `stateRaw`. |
| New/Edit Queue sheet | `NewReadingQueueSheet.swift` | `library/QueueEditorSheet.kt` | Partial | Name, colour, tags, keep offline, seed from Saved for Later and Add Works are present. Missing: the Kind picker (Custom/Smart), smart rules, and Find More (saved-search and source links). |
| Queue settings (description, colour, custom colour, keep offline, order, last read, Manage All Tags) | `ReadingQueueSettingsView.swift` | `library/QueueSettingsScreen.kt` | Matches | — |
| Queue press-and-hold menu (Edit, Pin, Delete) | `QueueCardMenu.swift` | `library/QueueChrome.kt` | Matches | — |
| Queue tags (manager, bulk tag sheet) | `QueueTagManagerView.swift`, `QueueTagSheet.swift` | `library/QueueTags.kt` | Matches | — |
| Queue switcher (sidebar only; iPhone bar removed, T-343) | `ReadingQueueSwitcher.swift` | `library/ReadingQueueBrowserScreen.kt` (no bar) | Matches | — |
| Queue sources (saved search, author, series, tag; checks, Find More) | `QueueSourcesSheet.swift`, `AddQueueSourceSheet.swift`, `Models/QueueSource.swift`, `Models/SavedSearch.swift` (`QueueSavedSearchLink`) | none | Missing | No entity, no UI, no checks. |
| Smart queues (rules, computed members, works page) | `SmartQueueRuleEditor.swift`, `SmartQueueWorksPage.swift`, `Models/SmartQueueRules.swift`, `Services/ReadingQueueSmartLibrarySnapshot.swift` | none | Missing | Android `ReadingQueueKind` has `savedForLater` and `custom` only. |
| What Fits (15 min / 30 min / 1 h / 2 h+) | `WhatFitsModel.swift`, `WhatFitsView.swift` | none | Missing | — |
| Queue storage page | `ReadingQueues.swift` (`ReadingQueueStorageView`) | `settings/QueueStorageScreen.kt` | Matches (names only) | — |
| Keep offline rules | `Services/KeepOffline.swift` | `library/KeepOffline.kt` | Matches | Port header says so. Not re-derived. |
| Recently Deleted (works, collections, queues, "Finished, not kept" 60 days, bulk) | `RecentlyDeletedView.swift` | `library/RecentlyDeletedScreen.kt` | Matches | — |
| Reading History (time/fandom grouping, abandoned, facts strip, Week/Month/Year timeline, Remove from History) | `LibraryHistoryGrouping.swift`, `ReadingHistoryTimeline.swift`, `ReadingHistoryTimelineView.swift`, `ReadingHistoryFactsStrip.swift` | `library/LibraryHistoryGrouping.kt`, `ReadingHistoryTimeline.kt`, `ReadingHistoryTimelineView.kt`, `ReadingHistoryFactsStrip.kt` | Matches | — |
| Favorites (Works/Authors/Fandoms/Tags scopes, All/Rereads/Offline/WIP, author rail "With new work", affinity rows) | `FavoriteQuickFilter.swift`, `FavoriteAffinityRow.swift`, `FavoriteAuthorFilterRail.swift`, `ReadingAffinities.swift` | `library/FavoriteAffinityRow.kt`, `ReadingAffinities.kt`, `AuthorNewestWorkStore.kt`, `LibrarySectionQuickFilter.kt` | Matches | — |
| Reading Insights screen | `ReadingInsightsView.swift`, `ReadingInsightsViewParts.swift`, `Services/ReadingInsights.swift`, `InsightsGatherActor.swift` | `library/ReadingStatisticsScreen.kt`, `ReadingStatistics.kt` | Partial | Android has one page (hours, weekly chart, fandom hours, pace, library card, most-read fandoms) with Month/Year. iOS has 4 tabs (Overview, Taste, Habits, Library) and about 35 cards. Missing examples: words-read hero, words per day, where the words went, reading vs listening, all Taste cards, Habits (time of day, calendar, sittings, saved-to-finished, rereads, fandom timeline, stopped, new chapters), Library cards (arrival, found early, series, authors, records, length, unread, where everything stands, still reading, WIP freshness, no longer on AO3, feedback, preserved), and drill-down work lists. |
| Insights options, How counted, CSV/JSON export | `ReadingInsightsSheets.swift` (`InsightsOptionsSheet`, `HowInsightsAreCountedSheet`), `Services/InsightsExportService.swift` | none | Missing | Options are `@AppStorage` keys (discreet mode, hide reading time, count rereads, count Read Aloud, ask about untouched, untouched days). |
| Insights exclusions ("Left Out of Insights") | `InsightsExclusionsView.swift` | none | Missing | — |
| Stopped reading sheet (reason, tag, note) | `ReadingInsightsSheets.swift` (`InsightsStoppedSheet`) | none | Missing | Needs the work status columns. |
| Insights reload digest | `InsightsReloadTracker.swift` | none | Missing | Internal performance code. Android recomputes in its ViewModel. Port only if Insights becomes slow. |

#### Room schema and backup fields

Room is at version 16 (`data/local/KudosDatabase.kt`, `app/schemas/.../16.json`). Fields the brief asked about:

| Field | Room | Android backup (`backup/BackupManifest.kt`) | iOS backup (`Services/KudosBackup.swift`) |
|---|---|---|---|
| Queue `hue`, `colorHex`, `isPinned`, `keepsWorksOffline`, `notes`, `tagNames` | Present (`ReadingQueueEntity`, `QueueTagCrossRef`) | Present | Present |
| Collection `hue`, `colorHex`, `keepsWorksOffline`, `showsOnHome`, `workOrderRaw`, `lastMembershipChangedAt` | Present (`CollectionEntity`) | Present except `lastMembershipChangedAt` | Present |
| Work `keepInProgressOverride`, `hiddenFromHistoryAt`, `freedAt`, `hasGivenKudos` | Present (`WorkEntity`) | `keepInProgressOverride` and `hiddenFromHistoryAt` present. `freedAt` isn't backed up on either side. | Same |
| Queue `smartRulesJSON` | Missing | Missing | Present |
| Queue `searchSources` / `sources` (`QueueSavedSearchLink` rows), `searchSourcesModifiedAt`, `sourcesModifiedAt` | Missing (no table) | Missing | Present |
| Membership `stateRaw`, `stateWasRecorded`, `originKindRaw`, `originSearchID`, `originLabel` | Missing | Missing | Present |
| Work status: `readingStatusRaw`, `statusChangedAt`, `stoppedAt`, `stopReasonRaw`, `stopTag`, `stopNote`, `stackThreshold`, `stackBaselineChapterCount`, `statusWasRecorded` | Missing | Missing | Present |
| Work provenance: `importSourceRaw`, `importSourceSince`, `kudosAtSave`, `hitsAtSave`, `bookmarksAtSave`, `statsSavedAt`, `ageDaysAtSave`, `fandomWorksAtSave` | Missing | Missing | Present |
| `chapterUpdateEvents`, `ownAO3ActionEvents`, `insightsEventTombstones` (top level) | Missing (no entities) | Missing | Present |
| `tagAliases` (smart queues and Insights use them) | Missing (no entity) | Missing | Present |

`docs/KUDOSBACKUP_FORMAT.md` describes only the container (ZIP layout, manifest version 8). It doesn't list manifest fields, so the field contract is the code above. Android's folder-sync path keeps unknown keys on matched records (`backup/SyncManifestPassthrough.kt`). I didn't verify whether a manual Android `.kudosbackup` export keeps them. Every missing field above needs a Room migration from 16 to 17 or later, typed fields in `BackupManifest.kt`, `BackupMappers.kt` and `BackupMergeService.kt`, and an exported schema JSON. Packages that touch the same table should share one migration or land in sequence: LIB-5, LIB-6 and LIB-7 all touch queues, and LIB-9 touches `works`.

#### Possible iOS bugs

- **Favourites/Favorites spelling within one screen flow.** `LibraryShelfID.title` (`LibraryPageArrangement.swift`) says "Favourites" on the dashboard tile and in Edit Shelves. The page it opens (`LibrarySectionKind.favorites.title`) and the empty copy say "Favorites". The comment calls the tile name "the export's name", so this may be intended. Android shows "Favorites" on both (A-LIB-2). Low confidence. Owner should confirm.
- **Queue "Unread" quick filter counts freed, half-read works.** `QueueQuickFilter.unread` includes `readingState == .freedHistory`, which covers any unfinished work without an EPUB, including one read halfway (`ReadingQueuePageParts.swift`, `Models.swift` `readingState`). Android copies this (`!isFinished && !isInProgress`). Low confidence: it may be meant as "not on this device to read".
- **Unused route kept on purpose.** The `HomeSectionKind.readingNow` destination in `HomeView.swift` is unreachable now that Resume "See all" deep-links into Library. iOS documents this itself. Not a bug. Android doesn't need it.

#### Android-only features

- Library filter panel "Status" group: Favorites only, Finished, Download, Collections, and a text search field (`library/LibraryFilterPanel.kt`, `LibraryFilter.kt`).
- Library ••• always lists Reading Queues and Recently Deleted (`library/LibraryShellChrome.kt`). iOS reaches them through shelves, the dashboard row, or the empty-Library menu only.

#### Dependencies and licenses

- iOS: Apple frameworks only (SwiftUI, SwiftData, Charts for Insights, UniformTypeIdentifiers, CoreTransferable). No third-party code in `Features/Home` or `Features/Library`. No copyleft.
- Android: Jetpack Compose, Room, Lifecycle, Navigation and kotlinx.serialization/coroutines (Apache 2.0). Covers use Coil (Apache 2.0). Charts are drawn by hand in Compose (`WeeklyChart` in `ReadingStatisticsScreen.kt`). For the Insights packages, keep drawing them by hand or use Vico (Apache 2.0) if the card count makes that worthwhile. No copyleft dependency is involved.

#### Work packages

- **ID:** LIB-1
- **Title:** Home weekly stats line
- **Scope:** Add iOS's `statsLine` above Resume: "<duration> this week · N finished · N streak", tappable to Reading Insights, with iOS's accessibility label and hint. Port `HomeReadingStats.calculate` (week window, finished count, streak) from sessions, and refresh on session saves and at day change.
- **iOS reference files:** `Features/Home/HomeView.swift` (`statsLine`, `statsText`, `updateReadingStats`), `Features/Library/ReadingStatistics.swift` (`HomeReadingStats`)
- **Android files it changes:** `home/HomeScreen.kt`, `home/HomeViewModel.kt`, new `home/HomeReadingStats.kt` (or extend `library/ReadingStatistics.kt`)
- **Shared files:** `data/local/dao/ReadingLogDao.kt` (read only). Navigation route to Reading Insights already exists.
- **Depends on:** none
- **Size:** S
- **Tests to add:** port `KudosTests/HomeReadingStatsTests.swift`. Matrix row "Local reading log".
- **Device-only checks:** line wraps correctly at 200% font; TalkBack reads the combined label; it updates after a reading session ends and after midnight.

- **ID:** LIB-2
- **Title:** Empty Library state and toolbar gating
- **Scope:** When the Library has no works, show iOS's "Your library is empty" view with Browse AO3 and Import Files (with progress), and the empty-state ••• destinations (Open Queues, On AO3 routes). Show the Filter button only when a visible work exists, and Reading Insights under iOS's `showsReadingInsightsMenuEntry` rule. Decide with the owner whether Android keeps its always-on Reading Queues and Recently Deleted menu items.
- **iOS reference files:** `Features/Library/LibraryView.swift` (`emptyLibraryView`, `showsEmptyLibraryState`, `emptyLibraryMoreMenuDestinations`, toolbar), `ReadingStatistics.swift` (`showsReadingInsightsMenuEntry`)
- **Android files it changes:** `library/LibraryScreen.kt`, `library/LibraryShellChrome.kt`, `library/LibraryViewModel.kt`
- **Shared files:** `works/ExternalFileImport.kt` and `works/WorkImporter.kt` (Import Files entry), `app/AppNavHost.kt` (Browse tab switch)
- **Depends on:** none
- **Size:** S
- **Tests to add:** `KudosTests/T604StatesAndReaderSettingsTests.swift` (empty-state and menu destination cases), `HomeReadingStatsTests.swift` (menu-entry rule)
- **Device-only checks:** fresh install shows the empty view; importing an EPUB from it switches to the dashboard; four themes.

- **ID:** LIB-3
- **Title:** Library filter Authors facet
- **Scope:** Add iOS's `authors` set to the Library filter state, an "Authors" row in "Tags and creators" (between Your Tags and Fandoms), pruning of covered works, summary labels and chip removal, and matching on author identities as iOS does.
- **iOS reference files:** `Features/Library/LibraryFilters.swift`, `LibraryFilterPanel.swift` (`LibraryFacet.authors`)
- **Android files it changes:** `library/LibraryFilter.kt`, `LibraryFilterPanel.kt`, `LibraryQuery.kt`, `LibraryFilterRequest.kt`
- **Shared files:** the same filter panel is reused by collection, queue and Home section pages (`CollectionDetailScreen.kt`, `QueuePageScreen.kt`, `home/HomeSectionListScreen.kt`)
- **Depends on:** none
- **Size:** S
- **Tests to add:** `KudosTests/LibraryFiltersTests.swift` (authors cases), `FilterSummaryLabelTests.swift`. Matrix row "Library filters".
- **Device-only checks:** long author lists in the picker at 200% font; relock with Hide Mature removes covered-only author selections.

- **ID:** LIB-4
- **Title:** Select-mode presentation, Share in menus, EPUB export sheet
- **Scope:** Keep the dashboard layout in Library select mode, with iOS's "Show Detailed List / Show Carousels" toggle, instead of switching to a flat list. Add Share (AO3 link) to the general work menu. Replace the direct share intent with iOS's export sheet: Include Cover toggle, "N will be skipped" note, per-item progress and a failure list.
- **iOS reference files:** `Features/Library/LibraryView.swift` (`selectList`, toolbar toggle), `WorkCardActions.swift` (Share), `WorkShareLink.swift`, `WorkEPUBExportSheet.swift`, `UIComponents/WorkBulkActionBar.swift`
- **Android files it changes:** `library/LibraryScreen.kt`, `LibraryBulkActions.kt`, `home/HomeWorkMenu.kt`, new `library/WorkEpubExportSheet.kt`
- **Shared files:** `works/WorkDetailScreen.kt` (iOS Work Detail uses the same export sheet), `reader/ReaderWorkActions.kt` (file URIs), the cover renderer used to add a cover to an exported copy (`ui/components/GeneratedCover*`)
- **Depends on:** none
- **Size:** M
- **Tests to add:** `KudosTests/EPUBCoverExportTests.swift`, `LibrarySelectModeChromeTests.swift`, `T609ConcealedBulkTests.swift`. Matrix row "Cards/select — Home/Library/Browse".
- **Device-only checks:** exported EPUB opens in another reader app, with and without the added cover; selection survives the carousel/list toggle.

- **ID:** LIB-5
- **Title:** Queue membership state: New / In line / Waiting / Finished, Sort into line, Sort New
- **Scope:** Add membership `stateRaw` (new, inLine), `stateWasRecorded` and the origin fields (`originKindRaw`, `originSearchID`, `originLabel`), with backup round-trip. Partition the queue page into iOS's four sections, with the Waiting caption, new-count badge, "Sort into line" (row menu and section action), Move Up/Move Down, and the one-at-a-time Sort New flow ("Swipe left to drop, right to keep"). Saved for Later and Add to Queue create `.new` as iOS does. Home queue rows get "N new to sort" and "Waiting for new chapters".
- **iOS reference files:** `Models/Models.swift` (`ReadingQueueMembership`, `ReadingQueueMembershipState`, `ReadingQueueMembershipOrigin`), `Features/Library/ReadingQueueSections.swift`, `QueueSortNewView.swift`, `ReadingQueueBrowser.swift`, `ReadingQueuePageParts.swift` (`QueueNewCountBadge`), `WorkCardActions.swift` (`QueueItemMenuActions`), `Features/Home/HomeView.swift` (`HomeQueueRow.resolveState`), `Services/KudosBackup.swift` (`KudosBackupReadingQueueMembership`)
- **Android files it changes:** `library/QueuePageScreen.kt`, `QueueChrome.kt`, `ReadingQueueFacts.kt`, `ReadingQueueRepository.kt`, `LibraryScreen.kt` (`LibraryWorkMenu`), `home/HomeQueueCard.kt`, new `library/QueueSortNewScreen.kt`
- **Shared files:** Room `ReadingQueueMembershipEntity` + migration 16→17 + `app/schemas`, `data/local/dao/ReadingQueueDao.kt`, `data/local/entity/EntityMappers.kt`, `backup/BackupManifest.kt`, `BackupMappers.kt`, `BackupMergeService.kt`, `core/model/SyncModels.kt`
- **Depends on:** none
- **Size:** L
- **Tests to add:** `KudosTests/ReadingQueueSectionsTests.swift`, `QueueSortNewTests.swift`, `QueueSortNewSyncTests.swift`, `ReadingQueueFactsTests.swift`, `QueueBoardCopyTests.swift`, `ReadingQueueTests.swift` (state cases). Android migration test 16→17. Matrix rows "Queues" and "Backup round-trip".
- **Device-only checks:** Sort New swipe gestures with TalkBack (iOS has `SortIntoLineAccessibilityModifier`); four themes and 200% font on the sectioned page; round-trip a backup with iOS.

- **ID:** LIB-6
- **Title:** Queue sources (saved search, author, series, tag) and Find More
- **Scope:** Store per-queue sources (iOS `QueueSavedSearchLink`: kind, target key, display fields, last checked, new count, unknown payload passthrough) and the two modified-at stamps. Port the Sources sheet, Add a Source (four kinds, URL/ID parsing), the queue page's context cards and icon tiles, and "Find More" in the queue sheet. Port the check engine with its limits: 6 h cooldown including failures, 5-source cap oldest first, at least 3 s between requests, cancel on exit, no retry after 429 plus a Retry-After hold, UTC-day newness, "20+ new", opening resets the count, anonymous page-1 reuse within the TTL, 403/maintenance stop. Found works enter as `.new` with a search origin.
- **iOS reference files:** `Features/Library/QueueSourcesSheet.swift`, `AddQueueSourceSheet.swift`, `NewReadingQueueSheet.swift` (Find More), `ReadingQueuePageParts.swift` (`QueueContextCard`, `QueueSourceIconTile`), `Models/QueueSource.swift`, `Models/SavedSearch.swift`, queue-source checks in `Services/` (by name: `QueueSourceChecks`), `Services/KudosBackup.swift` (`KudosBackupQueueSearchLink`, `KudosBackupQueueSource`)
- **Android files it changes:** new `library/QueueSources*.kt`, `QueuePageScreen.kt`, `QueueEditorSheet.kt`, `ReadingQueueRepository.kt`
- **Shared files:** new Room entity and table + migration + schema JSON, `ReadingQueueEntity` (two stamps), `SavedSearchEntity` and `SavedSearchDao`, backup manifest/mappers/merge, the AO3 search/author/series/tag page fetchers in `network/ao3/` (Search, Browse and Authors areas), request pacing and the 429 policy (networking area)
- **Depends on:** LIB-5
- **Size:** XL
- **Tests to add:** `KudosTests/QueueSourceChecksTests.swift`, `QueueSourceRequestTests.swift`, `QueueSourceBackupTests.swift`, `QueueQuickAddTests.swift`, `ReadingQueueTests.swift` (source cases). Matrix row "Queues" (the T-526 / T-530 list).
- **Device-only checks:** Sources sheet / Add a Source / Edit Queue in four themes, 200% font and TalkBack (as the matrix asks on iOS); a real check run against AO3 by the owner (no live AO3 in agent runs); leaving the page cancels checks.

- **ID:** LIB-7
- **Title:** Smart queues
- **Scope:** Add queue kind `smart` with `smartRulesJSON` (match all/any, rules, sort, limit, unknown-version read-only notice). Port the rule editor and the Kind picker in the New/Edit Queue sheet. Compute members from the Library (never stored) through a snapshot shared by Home, Organizer and the queue page. Port the smart queue works page, and the Home queue row's smart behaviour: up next is the first unfinished work, otherwise "All finished".
- **iOS reference files:** `Models/SmartQueueRules.swift`, `Features/Library/SmartQueueRuleEditor.swift`, `SmartQueueWorksPage.swift`, `NewReadingQueueSheet.swift`, `Services/ReadingQueueSmartLibrarySnapshot.swift`, `Models/TagAlias.swift` (`TagAliasResolver`), `Features/Home/HomeView.swift` (`smartSnapshot`)
- **Android files it changes:** `library/QueueEditorSheet.kt`, `QueueOrganizerScreen.kt`, `QueuePageScreen.kt`, `ReadingQueueRepository.kt`, `home/HomeQueueCard.kt`, new `library/SmartQueue*.kt`
- **Shared files:** `ReadingQueueEntity` + migration + schema, `core/model/SyncModels.kt` (`ReadingQueueKind`), backup manifest/mappers/merge (`smartRulesJSON`; smart queues carry no memberships or search links on iOS), tag aliases (no Android entity; Search/Insights areas)
- **Depends on:** none. LIB-5 and LIB-7 both touch `reading_queues`, so they need ordered migrations.
- **Size:** L
- **Tests to add:** `KudosTests/SmartQueueRulesTests.swift`, `SmartQueuePersistenceTests.swift`, `TagAliasInsightsTests.swift` (alias resolution parts)
- **Device-only checks:** rule editor at 200% font; a large Library (thousands of works) keeps Home smooth.

- **ID:** LIB-8
- **Title:** What Fits
- **Scope:** Port the What Fits organizer row and sheet: time budgets 15 min, 30 min, 1 h and 2 h+, and works from queues whose estimated reading time fits, using the iOS model's estimate and ordering. Smart-queue members come from LIB-7's snapshot.
- **iOS reference files:** `Features/Library/WhatFitsModel.swift`, `WhatFitsView.swift`, `ReadingQueueOrganizer.swift` (`WhatFitsOrganizerRow`)
- **Android files it changes:** `library/QueueOrganizerScreen.kt`, new `library/WhatFits*.kt`
- **Shared files:** `library/ReadingQueueFacts.kt` (reading-time estimate)
- **Depends on:** LIB-7 for smart-queue members. It can land first and leave smart queues out.
- **Size:** M
- **Tests to add:** `KudosTests/WhatFitsTests.swift`
- **Device-only checks:** sheet layout in four themes; hidden while selecting or reordering.

- **ID:** LIB-9
- **Title:** Insights data foundation: work status, save-time provenance, activity events, Stopped sheet
- **Scope:** Add the work status fields (reading status, stopped at, reason, tag, note, stack threshold and baseline, recorded flag) and the provenance fields (import source and since, kudos/hits/bookmarks/age/fandom-works at save, stats saved at). Add `ChapterUpdateEvent` and `OwnAO3ActionEvent` tables and their tombstones, all with backup round-trip. Port the "Stopped reading…" menu item and `InsightsStoppedSheet`. Record provenance at save time, as iOS does.
- **iOS reference files:** `Models/Models.swift` (`SavedWork` status and provenance fields, `insightsReadingStatus`), `Models/InsightsEventRecords.swift`, `Models/WorkProvenance.swift`, `Features/Library/ReadingInsightsSheets.swift` (`InsightsStoppedSheet`), `WorkCardActions.swift`, `Services/KudosBackup.swift` (`KudosBackupWork`, `chapterUpdateEvents`, `ownAO3ActionEvents`, `insightsEventTombstones`)
- **Android files it changes:** `library/LibraryScreen.kt` (`LibraryWorkMenu`), `home/HomeWorkMenu.kt`, new `library/InsightsStoppedSheet.kt`
- **Shared files:** `WorkEntity` + new entities + migration + schema, `core/model/SavedWork.kt`, backup manifest/mappers/merge, `works/WorkUpdateChecker.kt` (records chapter updates; Works area), AO3 write actions (record own kudos/comment/bookmark; Account/Comments areas), `works/WorkImporter.kt` and Browse/Search save paths (provenance at save)
- **Depends on:** none
- **Size:** L
- **Tests to add:** `KudosTests/InsightsD3D4PersistenceTests.swift`, `InsightsD5D6PersistenceTests.swift`, `InsightsD5D6Tests.swift`, `InsightsActivityEventTests.swift`, `InsightsP3BackupTests.swift`, `InsightsP3DataTests.swift`. Matrix rows "Insights chapter updates and AO3 actions (T-625)", "Insights P3 provenance" and "Backup round-trip".
- **Device-only checks:** Stopped sheet in four themes and at 200% font; backup round-trip with iOS keeps the status fields.

- **ID:** LIB-10
- **Title:** Reading Insights: tabs, Overview and Taste
- **Scope:** Restructure `ReadingStatisticsScreen` into iOS's four tabs with the Month/Year range. Port the Overview cards (words-read hero, words per day, where the words went, reading and listening, finished in period, records, length of what you read) and the Taste cards (usual fic, fandoms, relationships, characters, tags, ratings/categories/warnings, when posted, crossovers and languages), plus the hidden-scope header and the drill-down work list route.
- **iOS reference files:** `Features/Library/ReadingInsightsView.swift`, `ReadingInsightsViewParts.swift` (Overview and Taste structs, `InsightsWorkListView`, `InsightsRowPrivacy`, `InsightsBoardCopy`), `Services/ReadingInsights.swift`, `Services/InsightsGatherActor.swift`
- **Android files it changes:** `library/ReadingStatisticsScreen.kt`, `library/ReadingStatistics.kt`, new `library/insights/*.kt`
- **Shared files:** `ui/subject/*` card chrome, `LibraryPrivacy.kt` (hidden scope)
- **Depends on:** none for words and hours. Cards that need provenance or status depend on LIB-9.
- **Size:** L
- **Tests to add:** `KudosTests/ReadingInsightsTests.swift`, `InsightsDataTests.swift`, `InsightsBoardCopyTests.swift`, `InsightsHiddenScopeTests.swift`, `T610InsightsFiguresTests.swift`, `T512bInsightsTests.swift`
- **Device-only checks:** chart legibility in four themes; TalkBack reads chart values; Hide Mature hides titles in Taste.

- **ID:** LIB-11
- **Title:** Reading Insights: Habits and Library tabs
- **Scope:** Port the Habits cards (time of day, calendar, sittings, saved-to-finished, rereads, fandom timeline, stopped, new chapters row) and the Library cards (arrival, found early, series, authors, unread, where everything stands, still reading, WIP freshness, no longer on AO3, feedback, preserved stats), each with its drill-down list.
- **iOS reference files:** `Features/Library/ReadingInsightsViewParts.swift` (Habits and Library structs), `HabitsNewChaptersRow.swift`, `ReadingInsightsView.swift`
- **Android files it changes:** new `library/insights/*.kt`, `library/ReadingStatistics.kt`
- **Shared files:** none beyond LIB-9's data
- **Depends on:** LIB-9, LIB-10
- **Size:** L
- **Tests to add:** `KudosTests/InsightsD3D4Tests.swift`, `InsightsD5D6Tests.swift`, `InsightsGatherTests.swift`, `InsightsReadAloudReview4Tests.swift`, `ReadAloudRacesAndInsightsDigestTests.swift`
- **Device-only checks:** calendar card at 200% font; long Libraries stay responsive.

- **ID:** LIB-12
- **Title:** Insights options, exclusions, How counted, export
- **Scope:** Port `InsightsOptionsSheet`: discreet mode, hide reading time, count rereads, count Read Aloud, ask about untouched works and the untouched-days threshold. Port `InsightsExclusionsView` (leave fandoms, tags or works out of Insights, with hidden mature works never offered as choices), `HowInsightsAreCountedSheet`, and CSV/JSON export.
- **iOS reference files:** `Features/Library/ReadingInsightsSheets.swift`, `InsightsExclusionsView.swift`, `Services/InsightsExportService.swift`
- **Android files it changes:** new `library/insights/InsightsOptions*.kt`, `ReadingStatisticsScreen.kt`
- **Shared files:** `data/preferences/SettingsRepository.kt` (new keys), backup settings payload (check whether iOS `KudosBackupSettings` carries the Insights keys before adding them), file export via the share intent
- **Depends on:** LIB-10
- **Size:** M
- **Tests to add:** `KudosTests/InsightsHiddenScopeTests.swift`, `InsightsD5D6Tests.swift` (exclusion cases), and export format cases from `ReadingInsightsTests.swift`
- **Device-only checks:** an exported CSV opens in a spreadsheet app; discreet mode hides figures on screen and in the recent-apps thumbnail.

- **ID:** LIB-13
- **Title:** Mail-led Waiting rows on Home Subscriptions
- **Scope:** When mail ingestion is connected, lead Home's Subscriptions section with Waiting rows from mail updates, with library facts, and suppress update checks for mail-covered works, as iOS's `mailCoveredWorkIDs` does.
- **iOS reference files:** `Features/Home/HomeView.swift` (`subscriptionsSection`, `mailCoveredWorkIDs`), `WaitingListView` and `WaitingRow` (Subscriptions feature)
- **Android files it changes:** `home/HomeChapterRows.kt`, `home/HomeViewModel.kt`
- **Shared files:** the mail driver and subscription ingestion (Subscriptions/Account area), `works/WorkUpdateChecker.kt`
- **Depends on:** the Android mail-ingestion package from the Subscriptions area
- **Size:** S once mail exists
- **Tests to add:** `KudosTests/HomeSubscriptionsTests.swift`
- **Device-only checks:** with mail connected, rows appear and match the Subscriptions Waiting tab.

- **ID:** LIB-14
- **Title:** Foldable / large-screen Home and Library panes (owner decision first)
- **Scope:** If the owner wants Android parity for iOS's Duo layouts: split Home into leading sections (stats, resume, new chapters, pinned collections) and trailing sections (Reading Now, queues, subscriptions); use two-column queues at 560 dp or wider; split the Library dashboard into two panes; open Account as a trailing pane.
- **iOS reference files:** `Features/Home/HomeView.swift` (`HomeFoldSections`, `HomeUprightDuoLayout`, account inspector), `Features/Library/LibraryView.swift` (`duoPaneSections`), `LibraryPageArrangement.swift`
- **Android files it changes:** `home/HomeScreen.kt`, `home/HomeQueueCard.kt`, `library/LibraryScreen.kt`
- **Shared files:** app scaffold and navigation (`app/`), a window-size or fold signal (new; androidx.window, Apache 2.0)
- **Depends on:** LIB-1 (stats in the leading pane)
- **Size:** L
- **Tests to add:** `KudosTests/HomeAccessibilityLayoutTests.swift`, pure layout cases mirroring `HomeUprightDuoLayout`. Matrix rows "Duo Home and Library panes (T-611)" and "Home/Library usable regions (Duo8)".
- **Device-only checks:** a real foldable in folded, half-open and open postures; the hinge never splits a card.

#### Method

I read `BRIEF.md`, the iOS `Features/Home` and `Features/Library` sources (structure, labels and the key logic: sections, filters, swipe, context menu, queue rows and sections, collections, the backup structs in `Services/KudosBackup.swift`, and `Models/Models.swift`), and the Android `home/`, `library/`, `data/local` entities and migrations, and `backup/BackupManifest.kt` and `SyncManifestPassthrough.kt`. I compared mostly by UI labels, enum cases and model fields. Large files (`ReadingInsightsViewParts.swift`, `ReadingQueueBrowser.swift`, `LibraryScreen.kt`, `QueuePageScreen.kt`) were read at structure level, not line by line. Nothing was built or run, and I made no device or emulator checks. I didn't open the queue-source check engine in `Services/` beyond its references in tests and the regression matrix.

### Reader

Scope: the iOS Readium reader (`Features/ReaderReadium`), the iOS-only parts of `Features/Reader` (theme, page colours, customize sheet; `ReaderView`/`ReaderController`/`ReaderProgressBridge` are macOS-only and left out), `Reading/`, and the reading-related services (import converters, PDF, reading log, chapter timing, web isolation), against Android `reader/`, `reader/speech/`, `reader/readium/`, `reader/settings/`, `files/`, `works/converters/`, `works/WorkImporter.kt`, and the reading-log entities in `data/`.

#### Feature and screen table

| iOS feature / screen | iOS files | Android files | State | What differs |
|---|---|---|---|---|
| Reader open: skeleton, no theme flash, chrome starts hidden | `Features/ReaderReadium/ReadiumReaderView.swift` (`ReaderPageSkeletonFill`, `openBook`) | `reader/ReaderScreen.kt`, `ui/components/ReaderPageSkeleton` | Matches | Android shows "Opening "title"…" text on the skeleton; iOS is skeleton-only (T-185). Minor. |
| Open-failure state | `ReadiumReaderView.swift` (~l.800-900), `ReaderBoardPresentation.swift` (`ReaderOpenFailureCopy`) | `reader/ReaderScreen.kt` (`ReaderErrorView`), `reader/ReaderError.kt` | Partial | iOS: "This book won't open" with Rebuild from Original and "Details · Report a Bug". Android: Back, Retry, Remove offline copy. No rebuild or bug report from this state. |
| Floating top bar (close, title pill opens Work Detail) | `ReaderChromeTopBar.swift` | `reader/ReaderChromeTopBar.kt` | Matches | |
| Fan menu: pills and round actions | `ReaderFanMenu.swift` (`ReaderPhoneFanMenu`), `ReadiumReaderView.swift` (`fanPills`, round actions ~l.1870-1960), `ReaderBoardPresentation.swift` (`ReaderMenuCopy`) | `reader/ReaderFanMenu.kt`, `reader/ReaderScreen.kt` | Partial | Same pills and round actions (Share, Kudos, Original, Read Aloud, Rotation Lock, Bookmark). Android's "Bookmarks & Highlights" pill has no "· N" count (`ReaderMenuCopy.bookmarksRowTitle`). Share on iOS falls back to source URL, then the EPUB file (`WorkShareLink`); Android `readerShareUrl`/`ReaderWorkActions.shareIntent` not compared line by line. |
| Position card: page in chapter, time left, scrub with origin tick, work line, compact/opening variants | `ReaderPositionCard.swift`, `ReaderChapterScrub.swift`, `ReaderPageMetrics.swift`, `ReaderTimeEstimate.swift` | `reader/ReaderPositionCard.kt`, `reader/ReaderProgressDisplay.kt`, `reader/ReaderTimeEstimate.kt` | Matches | iOS page bar needs two agreeing layout samples before showing a count (REGRESSION row "Reader progress"); Android's viewport gating not traced. |
| Chrome hides after a user page turn; fades | `ReaderChromeAutoHide.swift`, `ReadiumReaderView.swift` (`hideControlsAfterTurn`) | none | Missing | Android chrome only toggles on a content tap. |
| Edge-tap page turns and hardware keys | `ReadiumPageTurn.swift` (`ReadiumPageTurnController`, `DirectionalNavigationAdapter`) | `reader/readium/ReadiumNavigatorHost.kt` (InputListener `onTap`) | Missing | Android's tap listener turns every tap into a chrome toggle; no directional adapter or key handling is registered. Paging is by swipe only (device check). |
| Page-turn style: None / Slide / Fast Fade / Curl | `Features/Reader/ReaderStyle.swift` (`ReaderPageTurnStyle`, key `readerPageTurn`), `Settings/SettingsView.swift` (`ReaderLayoutSection`) | none | Missing | No setting or animation choice. iOS uses its own Readium fork for transitions. |
| Scrolled vs paged, two-page spread, keep screen awake | `ReaderStyle.swift` (`ReadingMode`), `SettingsView.swift` (`ReaderLayoutSection`), `Reading/KeepScreenAwake.swift` | `reader/ReaderScreen.kt` (`ReaderDisplaySheet`), `reader/settings/ReaderPreferences.kt`, `reader/readium/ReadiumSettingsAdapter.kt` | Matches | |
| Themes & Settings sheet (Appearance, Text Size, Reading, Read Aloud, Font) | `Settings/SettingsView.swift` (`ReaderOptionsForm`), `Features/Reader/TextSizeSlider.swift` | `reader/ReaderScreen.kt` (`ReaderDisplaySheet`) | Partial | Same sections; missing the Page Turn picker. iOS title "Themes & Settings", Android "Display & Themes". |
| Customize Theme sheet (sample, bold, spacing, margins, justify, custom paper colour, reset) | `Features/Reader/CustomizeThemeView.swift`, `ReaderPageColors.swift`, `ReaderStyle.swift` | `reader/CustomizeThemeSheet.kt`, `reader/ReaderThemePreview.kt`, `reader/settings/ReaderColorTheme.kt`, `reader/settings/ReaderSettingsMapper.kt` | Matches | Same strings and controls (checked labels, not pixel values). |
| Reader fonts (built-ins + imported .ttf/.otf) | `ReaderStyle.swift` (`ReaderFontOption`), `SettingsView.swift` (`ReaderFontSection`) | `core/model/ReaderFontOption.kt`, `settings/ReaderFontSection`, `files/CustomFontRepository.kt`, `files/FontFileStore.kt` | Partial | Android lists iOS's eight names (New York, Georgia, Palatino, Times, Helvetica Neue, Avenir, Menlo) but `ReaderSettingsMapper.kt` maps them to three generic families, so four "different" serif choices render the same. Custom fonts match (ttf/otf, size caps). |
| Contents sheet: Contents / Bookmarks / Highlights | `ReaderContentsSheet.swift` (`ReaderContentsLabels`) | `reader/ReaderContentsSheet.kt`, `reader/ReaderTocBuilder.kt`, `reader/readium/ReadiumTocAdapter.kt` | Partial | Android chapter rows: title + start %. iOS rows: chapter number column, current row tinted with "37% · reading", earlier chapters "read", later chapters estimated time from word counts; header "x% of the work · about N min left"; segment titles "Bookmarks · N". Swipe Go/Bookmark/Add Note and annotation delete match. iOS builds rows from `ReaderSection`, Android from TOC entries. |
| Find in Work | `ReaderSearchView.swift`, `ReaderSearchGrouping.swift`, `ReaderBoardPresentation.swift` (`ReaderSearchCopy`) | `reader/ReaderSearchSheet.kt`, `reader/ReaderSearch.kt`, `reader/ReaderSearchGrouping.kt` | Partial | Grouping, current chapter pinned, paging, bookmark-a-hit match. Missing the This Chapter / Whole Work scope picker, its counts ("Whole Work · 9+") and the "No Matches in This Chapter / Show Whole Work" empty state. |
| Highlights: create in last colour, same colour toggles off, recolour, colour bar, custom colour well | `ReadiumReaderView.swift` (`createAnnotationFromSelection`, `applyHighlightColorRaw`), `ReaderHighlightHost.swift`, `ReadingAnnotationColorPicker.swift`, `ReadingAnnotationMatching.swift` | `reader/ReaderHighlightColorBar.kt`, `reader/ReaderAnnotationColor.kt`, `reader/AnnotationRepository.kt`, `reader/readium/ReaderSelectionContainer.kt`, `reader/readium/ReaderHighlightDecorationListener.kt` | Matches | Six presets incl. underline plus custom hex on both. |
| Note editor | `ReaderNoteEditor.swift` | `reader/ReaderNoteEditor.kt` | Matches | |
| Bookmarks (fan toggle, chapter swipe, search hit) | `ReadiumReaderView.swift` (`toggleBookmarkAtCurrentPosition`, `addBookmark`) | `reader/ReaderViewModel.kt`, `reader/ReaderScreen.kt` | Matches | |
| Fix Pronunciation from selection | `ReadiumReaderView.swift` (`beginPronunciationCorrection`), `ReaderPronunciationSettingsView.swift` | `reader/readium/ReaderSelectionContainer.kt`, `settings/PronunciationSettings.kt` (`PronunciationEditor`) | Partial | Store, list, editor, paste/copy, backup key match. Android's Kokoro pack ignores the lexicon (`KokoroTTSController.kt` comment; DECISIONS 2026-10-20), so a correction is not heard. iOS's Sherpa path also passes no lexicon; only iOS Core ML applies it. Respelling input (`KokoroRespelling`), guessed-word list (`KokoroGuessedWordStore`), Scan Chapter / cast discovery (`KokoroCastPreflight`, `KokoroCastDiscovery`) are Core-ML-only on iOS and absent on Android. |
| End-of-chapter card (end note, Next chapter, Comment, Kudos) | `ReaderChapterEndCard.swift`, `ReaderChapterEndFacts.swift`, `ReaderChapterEndHTML.swift`, `ReaderChapterEndProgress.swift`, `ReaderChapterEndStylesheet.swift` | none | Missing | |
| End-of-work card ("The End" / "You're caught up" / "End of this copy", read time, Kudos, Comment, Bookmark, Subscribe on WIP, Up next in queue) | `ReaderEndCard.swift`, `ReaderEndOfWorkFacts.swift` | `reader/EndOfWorkActions.kt` | Partial | Android has only the auto-finish rule (complete works only), which matches `ReaderEndOfWorkFacts.shouldAutoFinish`. No card. |
| Reader completion / auto-finish | `ReadiumReaderCompletion.swift`, `ReaderEndOfWorkFacts.applyPublicationEnd` | `reader/EndOfWorkActions.kt`, `reader/ReaderViewModel.kt` | Partial | iOS also learns `knownChapterCount` on a WIP's end; not found on Android (names only). |
| Drag to dismiss | `ReaderDismissDrag.swift` (T-186 says replace with zoom) | `reader/ReaderScreen.kt` (top-edge drag, `workCardZoomDestination`) | Partial | Android: 72 dp top-edge drag only while chrome shows. iOS: peel card snapshot. |
| Rotation lock | `ReadiumReaderView.swift` round action | `reader/ReaderOrientationLock.kt` | Matches | |
| Kudos / comments / AO3 links from the text | `ReadiumReaderView.swift` (`giveKudos`, `openCommentsLinkIfMatching`) | `reader/ReaderViewModel.kt`, `reader/ReaderLinkHandler.kt` | Matches | |
| Original file viewer | `ReadiumReaderView.swift` (QuickLook) | `reader/ReaderWorkActions.kt` (`originalIntent`) | Partial | iOS previews in-app; Android hands the file to another app. |
| Rebuild from Original (stale conversion) | `ReadiumReaderView.swift` (`rebuildFromOriginal`), `Services/WorkReconversion.swift` | `works/RebuildOriginalDialog.kt`, `works/WorkImporter.kt` (`conversionIsStale`, `rebuildFromOriginal`) | Matches | |
| iPhone Duo (foldable) chrome: rail, fold top bar, settings as panel, hinge-aware spreads | `ReaderDuoChrome.swift`, `ReadiumReaderView.swift` (`ReaderFoldProbe`, `HingeStatusRefresh`, `chromeLayout`) | none | Missing | No `androidx.window` dependency; no fold/hinge handling. Android two-page shows on width >= 600 dp only. |
| Progress persistence (debounce, flush on close/background, restore) | `ReadiumProgressPersistence.swift`, `ReadiumReaderPersistence.swift` | `reader/ReaderProgressSaver.kt`, `reader/ReaderProgressGate.kt`, `reader/ReaderProgressMapper.kt`, `reader/ReaderLocatorCodec.kt`, `reader/readium/ReadiumProgressAdapter.kt` | Matches | Flush on ON_STOP and close confirmed. |
| Reading log sittings (start/pause/resume/end, 15 s minimum, read/listen mode) | `Services/ReadingLogService.swift` | `reader/ReadingLogService.kt`, `data/local/entity/ReadingLogEntities.kt` | Partial | Lifecycle matches. Android `ReadingSessionEntity` lacks iOS `ReadingSession` fields: metadata snapshot (fandoms, relationships, characters, freeform, rating, warnings, categories, authors, language, isCompleteAtVisit, series, publishedYear), `chapterSecondsJSON`, `chapterWordsJSON`, `skimmedChaptersJSON` (Insights D7/P3, `Services/ChapterTiming.swift`). Insights screens belong to the Library group. |
| Per-chapter word counts | `Reading/AO3EPUBChapterWordCounter.swift`, `Services/ChapterLengthCache.swift` | `works/ChapterLengthCache.kt` (`wordCountOfXhtml`) | Partial (names + skim) | Android counts words per chapter; iOS also keeps a character unit for no-space scripts. Not compared further. |
| Read Aloud engine ladder | `ReaderSpeechController.swift`, `TTSService.swift`, `SystemTTSService.swift`, `SherpaKokoroTTSService.swift`, `CoreMLKokoroTTSService.swift`, `KokoroAne*.swift` | `reader/speech/AutomaticTTSService.kt` (incl. `SystemTTSService`), `reader/speech/KokoroTTSController.kt` | Partial | Android: Automatic = sherpa Kokoro when pack present, else device TTS. Matches iOS 26's Sherpa → system ladder. Core ML/ANE has no Android counterpart. Android is int8-only with `provider = "cpu"`, 2 threads; iOS 26 offers Int8/FP32 model and execution-provider pickers (`KokoroModelConfiguration.swift`, `KokoroFP32Installer.swift`). |
| Voice pack download | `TTSDownloadManager.swift`, `KokoroGitHubPack.swift`, `KokoroRuntimeFingerprint.swift`, `CoreMLKokoroPackInstaller.swift` | `reader/speech/TTSDownloadWorker.kt`, `reader/speech/VoicePackState.kt`, `settings/ListeningSpeechSettings.kt` | Partial | iOS checks the archive's SHA-256 against a pinned value. Android checks no hash, and its tar extraction joins entry names onto the target folder without rejecting `..` (path escape). Android's row is labelled "Kokoro Neural Engine" / "Download Kokoro (Neural Engine)", which is wrong on Android (CPU sherpa-onnx). |
| Voice list | `KokoroVoiceCatalog.swift`, `KokoroVoiceBlend.swift` | `reader/speech/KokoroTTSController.kt` (`availableVoices`) | Partial | Android names voices "Voice 0…N" by speaker index. iOS names them by id with locale and gender and supports voice blends. |
| Speech text pipeline | `KokoroBoilerplateFilter.swift`, `KokoroSemanticDocument.swift`, `KokoroPauseAssembler.swift`, `KokoroUtterancePacker.swift`, `KokoroSpeechNormalizer.swift`, `KokoroEmphasis.swift`, `KokoroPhonemeBudget.swift`, `KokoroInlinePronunciation.swift`, `TextChunker.swift` | `reader/ReaderContentText.kt` (`SpeechFilter`), `reader/speech/TextChunker.kt` | Partial | Boilerplate labels, AO3 plug, URL-as-host and author-note skipping match. Missing: `<br>` line pauses vs paragraph pauses, scene-break and dialogue boundaries, normaliser, emphasis. Phoneme budget and inline pronunciation are Core-ML-only. |
| Follow-along: page follows the voice, spoken range highlighted, position saved while listening | `ReaderSpeechController.swift` (`attachReader` `onAdvance`, `onSpokenRange`), `ReadiumBook.swift` (`applySpeechDecoration`, group `kudos-tts`) | none | Missing | Android speaks from the current locator and shows the spoken text in the mini player; the page never moves and no decoration is drawn. |
| Mini player transport (play/pause/stop, chapter skip, hold-seek, haptics) | `ReaderSpeechController.swift`, `ReaderSpeechSkip.swift`, `ReadiumReaderView.swift` (`speechMiniPlayer`, `handleSpeechSeekHold*`) | `reader/ReaderPositionCard.kt`, `reader/speech/ReaderSpeechSkip.kt`, `reader/speech/ReaderSpeechSeek.kt` | Partial | Transport matches. iOS mini player shows a spectrum equaliser (`SpeechSpectrum.swift`); Android none. |
| Empty/failed speech alerts | `ReadiumReaderView.swift` ("Nothing to Read Aloud", "Couldn't Start Read Aloud") | `reader/ReaderScreen.kt` (`withFallback`) | Partial | Android speaks the title and TOC titles when there is no text, instead of saying nothing is readable. |
| Lock screen / system transport | `ReaderSpeechController.swift` (`NowPlayingInfo`, `MPRemoteCommandCenter`, interruption handling) | `reader/speech/ReaderSpeechController.kt` (`MediaSession`) | Partial | Android publishes a MediaSession but posts no MediaStyle notification, holds no audio focus, does not pause on headphones unplugged, and has no foreground service (`AndroidManifest.xml` declares none), so playback is not protected in the background. |
| Detached Read Aloud (keeps playing after leaving the reader, app mini player, reopen to spoken passage, listen sittings) | `ReaderSpeechController.swift` (detach), `ReaderSpeechSessionPolicy.swift`, `ReadingLogService.handleDetachedSpeech` | none | Missing | Android calls `speechController.shutdown()` when the reader leaves composition. |
| Read Aloud settings (engine, voice, speed, pitch, read author's notes, voice pack, pronunciation, reset) | `ReaderSpeechSettingsSection.swift`, `ReaderSpeechSettingsSheet.swift`, `ReaderSpeechPreferences.swift`, `ReaderBoardPresentation.swift` (`ReaderSpeechSettingsCopy`) | `reader/ReaderSpeechSettingsSheet.kt`, `settings/ListeningSpeechSettings.kt`, `settings/SettingsListeningPage.kt`, `reader/settings/ReaderSpeechPreferences.kt` | Partial | Developer Settings left out by owner decision. Model/compute pickers, guessed words, scan chapter, voice blend absent (see rows above). Reset Read Aloud not found (names only). |
| Developer speech tuning, audition harness | `ReaderSpeechDeveloperSettingsView.swift`, `ReaderSpeechTuning.swift`, `ReaderSpeechAuditionHarness.swift` | none | Missing (by owner decision) | Recorded in `settings/ListeningSpeechSettings.kt` header. |
| Reader web isolation | `Services/ReaderWebIsolation.swift` (non-persistent data store, off-publication navigation cancel, scheme deny-list) | `reader/readium/ReadiumNavigatorHost.kt`, `auth/AO3CookieStore.kt` | Partial | AO3 cookies live in the process-wide `CookieManager`, which the reader WebView shares. Script-driven navigation cannot be cancelled (OWNER-DECISIONS-ANDROID §31, unanswered, "A" stands). |
| File format sniffing | `Services/ImportedFileFormat.swift` | `files/ImportedFileFormat.kt` | Matches (skim) | Same format set; Android falls back to extension earlier for text. |
| HTML import | `Services/HTMLWorkConverter.swift`, `HTMLWorkSanitizer.swift` | `works/converters/HTMLWorkConverter.kt` | Partial | Sanitising (no `<img>`, author-note asides) matches. iOS splits into chapters (AO3 `#chapters`, fanfiction.net, heading chapters) and reads title/language/subjects; Android emits one body. |
| Plain text / Markdown import | `Services/PlainTextWorkConverter.swift` | `works/converters/PlainTextWorkConverter.kt` | Partial | Android reflows and marks headings inside one chapter; iOS splits chapters on "Chapter N / roman / spelled numbers" lines and form feeds. |
| ZIP of chapters | `Services/ImportedDocumentConverter.swift` | `works/converters/ArchiveWorkConverter.kt` | Matches (skim) | |
| PDF import | `Services/PDFWorkConverter.swift`, `PDFParagraphRepair.swift`, `Reading/KudosMuPDF.h/.m` | `works/converters/PDFWorkConverter.kt`, `works/converters/KudosMuPDF.kt`, `app/src/main/cpp/kudos_mupdf.c`, `android/Scripts/build-mupdf.sh` | Partial | Both use MuPDF (AGPL-3.0). Android's .so is optional (not committed); without it PDF import is refused. iOS also keeps bold/italic (`styledParagraphsPerPage`), repairs paragraphs, builds chapters from the PDF outline, text headings or visual headings, reads PDF metadata, and OCRs pages with no text (Vision, 60-page cap). Android has none of these. |
| Calibre/FanFicFare metadata page | `Services/CalibreMetadataPage.swift` | `works/converters/CalibreMetadata.kt` | Matches (skim) | Android reads it only when MuPDF is present for PDFs. |
| Author's note detection | `Services/AuthorNoteDetector.swift` | `works/converters/AuthorNoteDetector.kt` | Matches | |
| DOCX/ODT/RTF/MOBI/RAR/7z | `ImportedFileFormat.swift` (detected, refused with a named message) | `files/ImportedFileFormat.kt`, `works/WorkImporter.kt` (`unsupportedMessage`) | Matches | Both refuse. |
| EPUB parsing for metadata | `Reading/EPUB.swift`, `OPFParser.swift`, `NCXParser.swift`, `NavTOCParser.swift`, `MiniZip.swift`, `ReadiumMetadataMapper.swift` | `works/EpubImportMetadata.kt`, Readium streamer | Matches (names only) | |
| EPUB export with cover | `Reading/EPUBCoverExport.swift` | none found by name | Missing (names only) | Export UI belongs to the Library group. |
| Work symbols placement (rating/category/warnings/status tiles) | `UIComponents/WorkSymbolTile.swift`, `Settings/SettingsReadingPages.swift` | `ui/components/WorkSymbolTile.kt`, `ui/components/SensitiveWorkRow.kt` (`WorkSymbolPlacement`) | Matches (skim) | Lives on list surfaces, not the reader; owned by UI/Library groups. |

#### Possible iOS bugs

- `kudos-ao3-reader/Legal/ThirdPartyNotices.txt` opens with "Kudos is free software released under the GNU General Public License v3.0", but `Legal/LICENSE.txt` and the repo `LICENSE` are AGPL-3.0. `docs/PDF_ENGINE_MUPDF.md` also calls Kudos GPL-3.0 and says MuPDF "is not yet wired into the app", which `Reading/KudosMuPDF.m` and `PDFWorkConverter.swift` contradict. Android's About says AGPL-3.0. The notices file and the doc look stale.
- `ThirdPartyNotices.txt` has no entry for espeak-ng, yet the Sherpa Kokoro path loads an `espeak-ng-data` directory (`KudosTests/KokoroModelConfigurationTests.swift`) and sherpa-onnx's TTS build uses espeak-ng for English G2P. espeak-ng is GPL-3.0-or-later. Needs confirming against the sherpa-onnx 1.13.6 package's own notices (not checked: no network, AAR not in the tree).
- None found in reader behaviour where Android looked more correct.

#### Android-only features

- Failure state offers "Remove offline copy" for a missing file (`reader/ReaderScreen.kt` `ReaderErrorView`).
- The device engine is any installed Android TTS engine, including third-party ones (`AutomaticTTSService.kt`, manifest `TTS_SERVICE` query).
- In-reader "Download Kokoro Voice Pack?" confirm dialog from the mini player (`ReaderScreen.kt`); iOS sends you to settings.
- Speech with no text falls back to reading the title and chapter titles (`withFallback`). Probably not wanted; see table.

#### Dependencies and licenses

| Library | Side | License | Notes |
|---|---|---|---|
| Readium Swift Toolkit (fork `cidy02/swift-toolkit`, 3.9.0 + transitions) | iOS | BSD-3-Clause | From `Legal/ThirdPartyNotices.txt`. |
| Readium Kotlin Toolkit 3.3.0 (shared, streamer, navigator) | Android | BSD-3-Clause | Version from `gradle/libs.versions.toml`; license as credited in `account/AboutScreen.kt`. |
| sherpa-onnx 1.13.6 | both | Apache-2.0 | iOS: SwiftPM, notice entry 13. Android: `app/libs/sherpa-onnx-1.13.6.aar` fetched by `Scripts/fetch-sherpa-onnx.sh` with a SHA-256 pin, gitignored. |
| ONNX Runtime 1.27.1 | iOS (Android via the AAR, assumed) | MIT | iOS notice entry 14. |
| espeak-ng (inside sherpa-onnx TTS, plus `espeak-ng-data` in the Kokoro pack) | both | GPL-3.0-or-later (to confirm) | Copyleft. Not credited on either side. If Android must carry no copyleft, Kokoro via sherpa-onnx needs a G2P that is not espeak-ng (for example a Misaki-style lexicon/G2P port under MIT/Apache, as iOS Core ML uses through FluidAudio), or Kokoro stays opt-in with the GPL component disclosed. Owner decision. |
| Kokoro-82M weights / voices | both | Apache-2.0 | Per iOS notice entry 10. Android downloads `kokoro-int8-en-v0_19.tar.bz2` from sherpa-onnx releases. |
| FluidAudio (Core ML Kokoro) | iOS | Apache-2.0 | No Android counterpart needed. |
| MuPDF | iOS (vendored), Android (optional `libkudosmupdf.so`, `cpp/kudos_mupdf.c`, `Scripts/build-mupdf.sh`) | AGPL-3.0+ | Copyleft; Android must drop it. Permissive replacements, best fit first: **PdfBox-Android** (Apache-2.0, port of Apache PDFBox): `PDFTextStripper` with position sorting and paragraph markers, per-glyph positions and font names (bold/italic), outline (`PDDocumentOutline`) and document info for metadata and chapters. **PDFium** via an Apache-2.0 JNI wrapper (PDFium itself BSD-3-Clause/Apache-2.0): fast, but per-character positions only; iOS's doc rejects it for the paragraph defects. **Platform `android.graphics.pdf.PdfRenderer`**: renders pages to bitmaps on all supported API levels (useful for OCR input and an in-app original viewer); text extraction only on recent API levels, so not usable at minSdk 26 alone. For scans, **Tesseract** via an Apache-2.0 Android wrapper; avoid ML Kit (not open source). |
| Apple PDFKit, Vision, AVSpeechSynthesizer | iOS | system | Android: PdfRenderer, Tesseract (above), `android.speech.tts`. |
| Apache Commons Compress 1.28.0 | Android | Apache-2.0 | Voice pack tar.bz2 extraction. Not credited in About. |
| jsoup 1.22.2 / SwiftSoup | Android / iOS | MIT / MIT | Import sanitising. |
| OkHttp 5.4.0 | Android | Apache-2.0 | Voice pack download. |
| MiniZip (own code) / ZIPFoundation / Zip | iOS | own / MIT | |

Android `account/AboutScreen.kt` credits only jsoup, Readium and ao3_api; sherpa-onnx, ONNX Runtime, Kokoro, commons-compress, OkHttp, Coil, Tink, ZXing and (while present) MuPDF are uncredited.

#### Work packages

- **ID:** READ-1
- **Title:** Replace MuPDF with a permissive PDF text engine
- **Scope:** Remove the AGPL MuPDF path (`KudosMuPDF.kt`, `cpp/kudos_mupdf.c`, `Scripts/build-mupdf.sh`, gitignore lines) and read PDF text with PdfBox-Android, keeping the shape `PDFWorkConverter.body()` consumes (paragraphs per page, plus lines per page for the calibre block). Keep iOS's running header/footer and page-number stripping and hyphen rejoin. Bump the Android converter version so `conversionIsStale` offers Rebuild from Original for existing PDFs.
- **iOS reference files:** `Services/PDFWorkConverter.swift`, `Services/PDFParagraphRepair.swift`, `Reading/KudosMuPDF.m`, `docs/PDF_ENGINE_MUPDF.md`
- **Android files it changes:** `works/converters/PDFWorkConverter.kt`, `works/converters/KudosMuPDF.kt` (delete), `app/src/main/cpp/kudos_mupdf.c` (delete), `android/Scripts/build-mupdf.sh` (delete), `android/.gitignore`, `works/WorkImporter.kt` (`unsupportedMessage` copy)
- **Shared files (touched by other areas too):** `android/gradle/libs.versions.toml`, `android/app/build.gradle.kts`, `works/WorkConversionRecord.kt` (converter version), `account/AboutScreen.kt` (credits)
- **Depends on:** none
- **Size:** M
- **Tests to add:** port fixtures and expectations from `PDFWorkConverterTests`, `PDFConversionQualityTests`, `PDFParagraphRepairTests` (defect 5 "prose relocated" case as a golden); keep `TxtPdfAuthorNoteConversionTest`, `CalibreMetadataTest`. REGRESSION rows: "EPUB import + enrichment".
- **Device-only checks:** import the owner's 171-page reference PDF and a calibre-exported PDF; compare paragraphs with iOS output; APK size delta; import time on a low-end phone.

- **ID:** READ-2
- **Title:** PDF structure: styles, chapters, metadata, OCR fallback
- **Scope:** Bring iOS's styled blocks (bold/italic kept), paragraph repair, chapters from the PDF outline, then text headings, then visual headings, and title/author from document info. Add OCR for pages with no text layer, capped at 60 pages like iOS, rendering with `PdfRenderer` and recognising with Tesseract (Apache-2.0); OCR may ship as a later sub-step if APK size is a concern.
- **iOS reference files:** `Services/PDFWorkConverter.swift` (`outlineChapters`, `textHeuristicChapters`, `visualHeadingChapters`, `ocrPages`, `metadata`), `Services/PDFParagraphRepair.swift`, `Services/PlainTextWorkConverter.swift` (styled-block chapter split), `docs/NON_EPUB_IMPORT_OWNER_INPUT.md` §0
- **Android files it changes:** `works/converters/PDFWorkConverter.kt`, `works/converters/EpubBuilder.kt` (multi-chapter + metadata), new OCR helper under `works/converters/`
- **Shared files (touched by other areas too):** `libs.versions.toml`, `app/build.gradle.kts`, `WorkConversionRecord.kt` (version bump), About credits
- **Depends on:** READ-1, READ-3 (chapter splitting helpers)
- **Size:** L
- **Tests to add:** `PDFStyledTextTests`, `PDFConversionT579fTests`, `PDFCorpusBenchmarkTests` equivalents (offline fixtures only).
- **Device-only checks:** a scanned PDF imports with text; a 600-page scan stops at 60 pages without hanging; outline chapters show in Contents.

- **ID:** READ-3
- **Title:** Multi-chapter conversion for HTML and plain text
- **Scope:** Split imported HTML into chapters as iOS does (AO3 `#chapters`, fanfiction.net chapter saves, heading-based, whole body last) and read title, language and subjects. Split plain text on iOS's heading rules (Chapter + digits, roman numerals, spelled numbers up to twenty, separator rule, form feed). Produce a multi-chapter EPUB so Contents, chapter-end and progress work.
- **iOS reference files:** `Services/HTMLWorkConverter.swift`, `Services/PlainTextWorkConverter.swift`, `Reading/EPUBBuilder.swift`
- **Android files it changes:** `works/converters/HTMLWorkConverter.kt`, `works/converters/PlainTextWorkConverter.kt`, `works/converters/EpubBuilder.kt`
- **Shared files (touched by other areas too):** `works/WorkConversionRecord.kt` (version bump triggers rebuild offers)
- **Depends on:** none
- **Size:** M
- **Tests to add:** `ImportedDocumentConverterTests`, `EPUBBuilderTests`, `UserDocumentImportTests` equivalents; keep `HTMLWorkConverterXhtmlTest`.
- **Device-only checks:** import an AO3 "Download → HTML" multi-chapter file and a long .txt; Contents lists chapters.

- **ID:** READ-4
- **Title:** Read Aloud follow-along
- **Scope:** While speaking, move the page to the spoken passage, draw a transient decoration on the spoken range, and save reading position from the voice, like iOS `onAdvance` / `onSpokenRange` / `applySpeechDecoration`. Requires `ReaderSpeechSource` to carry a locator per paragraph (Readium `Content.Element.locator`). Commit page moves only once the engine produces audio, as iOS does.
- **iOS reference files:** `ReaderSpeechController.swift` (`attachReader`), `ReadiumBook.swift` (`applySpeechDecoration`, `speechDecorationGroup`), `ReaderSpeechSkip.swift`
- **Android files it changes:** `reader/ReaderContentText.kt`, `reader/ReaderSpeechSource.kt`, `reader/speech/ReaderSpeechController.kt`, `reader/readium/ReadiumNavigatorController.kt`, `reader/ReaderScreen.kt`, `reader/ReaderViewModel.kt`
- **Shared files (touched by other areas too):** none
- **Depends on:** none
- **Size:** M
- **Tests to add:** `ReaderSpeechSkipTests`, `ReaderSpeechSessionPolicyTests` (page-follow parts); Android `ReaderSpeechSourceTest` extended for locators. REGRESSION row "Reader TTS (iOS)" (page-follow).
- **Device-only checks:** page turns in paged and scrolled mode while speaking; highlight visible in all four themes; position restored after close mid-chapter.

- **ID:** READ-5
- **Title:** Background and detached Read Aloud
- **Scope:** Run speech in a `mediaPlayback` foreground service with a MediaStyle notification, audio focus, pause on headphones unplugged, and keep it alive after leaving the reader with an app-level mini player that reopens the spoken passage. A different work's open ends the old session. Reading log keeps `.listen` until stop, as `ReadingLogService.handleDetachedSpeech`.
- **iOS reference files:** `ReaderSpeechController.swift` (detach, Now Playing, remote commands, interruptions), `ReaderSpeechSessionPolicy.swift`, `Services/ReadingLogService.swift` (`handleDetachedSpeech`, `handleSpeechStatusChange`)
- **Android files it changes:** `reader/speech/ReaderSpeechController.kt`, new service in `reader/speech/`, `reader/ReaderScreen.kt` (stop calling `shutdown()` on leave), `reader/ReadingLogService.kt`
- **Shared files (touched by other areas too):** `AndroidManifest.xml` (service, `FOREGROUND_SERVICE`, `FOREGROUND_SERVICE_MEDIA_PLAYBACK`), app shell/navigation for the global mini player (`app/`), work-cleanup paths that must not free the EPUB while it is being spoken (`works/WorkRepository.kt`)
- **Depends on:** READ-4
- **Size:** L
- **Tests to add:** `ReaderSpeechOwnershipTests`, `ReadingLogTests` (detached listen), `InsightsReadAloudReview4Tests`, `ReadAloudRacesAndInsightsDigestTests` equivalents.
- **Device-only checks:** lock screen and notification controls; screen off for 20 minutes; phone call interruption; Bluetooth headset buttons; leave the reader, keep listening, tap mini player; Android 14+ foreground-service rules.

- **ID:** READ-6
- **Title:** Voice pack integrity, labels and voice names
- **Scope:** Pin the int8 archive's SHA-256 and verify before extracting; reject tar entries that resolve outside the model folder; rename "Kokoro Neural Engine" copy to Android-true wording. Name voices from the v0_19 speaker order (af_*, am_*, bf_*, bm_*) with locale and gender like `KokoroVoiceCatalog`. Optionally offer FP32 and an execution-provider choice as iOS 26 does.
- **iOS reference files:** `TTSDownloadManager.swift`, `KokoroRuntimeFingerprint.swift`, `KokoroModelConfiguration.swift`, `KokoroVoiceCatalog.swift`, `KokoroFP32Installer.swift`
- **Android files it changes:** `reader/speech/TTSDownloadWorker.kt`, `reader/speech/KokoroTTSController.kt`, `settings/ListeningSpeechSettings.kt`, `settings/SettingsListeningPage.kt`
- **Shared files (touched by other areas too):** none
- **Depends on:** none
- **Size:** S (M with FP32)
- **Tests to add:** `KokoroModelConfigurationTests`, `KokoroVoiceCatalogTests`, `KokoroGitHubPackHashTests` equivalents; a tar-with-`../` fixture.
- **Device-only checks:** download, cancel, retry; picking two different voices changes the speaker.

- **ID:** READ-7
- **Title:** Speech text naturalness for sherpa and device voices
- **Scope:** Port the engine-independent parts: semantic blocks (heading, paragraph, dialogue, scene break), `<br>` line pauses vs paragraph pauses via shared CSS selector, normaliser, emphasis, utterance packing. Replace the "speak the title" fallback with iOS's "Nothing to Read Aloud" / "Couldn't Start Read Aloud" alerts.
- **iOS reference files:** `KokoroSemanticDocument.swift`, `KokoroPauseAssembler.swift`, `KokoroUtterancePacker.swift`, `KokoroSpeechNormalizer.swift`, `KokoroEmphasis.swift`, `TTSService.swift` (`TTSSpeechUnit.packedChunks`), `docs/TTS_KOKORO_NATURALNESS.md`
- **Android files it changes:** `reader/ReaderContentText.kt`, `reader/speech/TextChunker.kt`, `reader/speech/KokoroTTSController.kt`, `reader/speech/AutomaticTTSService.kt`, `reader/ReaderScreen.kt`
- **Shared files (touched by other areas too):** none
- **Depends on:** READ-4 (paragraph locators)
- **Size:** M
- **Tests to add:** `KokoroNaturalnessTests`, `KokoroLineBreakTests`, `KokoroDialogueBoundaryTests`, `KokoroEmphasisTests`, `TextChunkerTests`, `TTSSpeechUnitTests`, `KokoroBoilerplateFilterTests` (already partly covered by `ReaderContentTextTest`).
- **Device-only checks:** listen to a poem with `<br>` lines, dialogue-heavy chapter, scene breaks.

- **ID:** READ-8
- **Title:** Make pronunciation corrections audible (investigation + switch)
- **Scope:** Evaluate a sherpa-onnx Kokoro pack whose frontend reads a lexicon; if one exists, switch the download and keep the JSON store as the source of truth. If not, keep the page's honest note. Decide with READ-15 (espeak-ng licence) since the frontend choice is the same question.
- **iOS reference files:** `KokoroPronunciationStore.swift`, `ReaderPronunciationSettingsView.swift`, `SherpaKokoroTTSService.swift`
- **Android files it changes:** `reader/speech/KokoroTTSController.kt`, `reader/speech/KokoroPronunciationLexicon.kt`, `reader/speech/TTSDownloadWorker.kt`, `settings/PronunciationSettings.kt`
- **Shared files (touched by other areas too):** none
- **Depends on:** READ-6, READ-15
- **Size:** M
- **Tests to add:** `KokoroPronunciationStoreTests`, `KokoroPronunciationRevisionTests` equivalents.
- **Device-only checks:** a corrected fandom name is spoken as corrected.

- **ID:** READ-9
- **Title:** End-of-chapter and end-of-work cards
- **Scope:** Add the chapter-end card (end note cut to four lines with More, Next chapter with time estimate, Comment on this chapter, Kudos) and the end-of-work card ("The End" / "You're caught up" / "End of this copy", read time over N days, moved to Finished, Kudos, Comment, Bookmark, Subscribe on WIP, Up next in queue with Start, latest-chapter line). iOS injects the chapter-end card into the chapter HTML and corrects saved progression for the added height; Android may use bottom chrome instead, but must not shift saved positions.
- **iOS reference files:** `ReaderChapterEndCard.swift`, `ReaderChapterEndFacts.swift`, `ReaderChapterEndHTML.swift`, `ReaderChapterEndProgress.swift`, `ReaderChapterEndStylesheet.swift`, `ReaderEndCard.swift`, `ReaderEndOfWorkFacts.swift`, `ReaderBoardPresentation.swift` (`ReaderEndCopy`)
- **Android files it changes:** `reader/EndOfWorkActions.kt`, new `reader/ReaderChapterEndCard.kt`, `reader/ReaderEndCard.kt`, `reader/ReaderScreen.kt`, `reader/ReaderViewModel.kt`
- **Shared files (touched by other areas too):** queue lookup for "Up next" (`library/` queue repository), subscription action (account/AO3 write actions), reading-log totals (`reader/ReadingLogService.kt`), comments route (`app/Routes.kt`)
- **Depends on:** none (READ-12 improves the read-time line)
- **Size:** L
- **Tests to add:** `ReaderChapterEndFactsTests`, `ReaderChapterEndHTMLTests`, `ReaderChapterEndViewportTests`, `ReaderEndOfWorkTests`, `ReaderBoardCopyTests` (end copy).
- **Device-only checks:** card appears on the last page in paged and scrolled mode; saved position unchanged after the card shows; large font sizes scroll inside the card.

- **ID:** READ-10
- **Title:** Page turning: edge taps, keys, turn style, chrome auto-hide
- **Scope:** Register Readium's directional navigation adapter so edge taps and hardware keys (including volume keys, if the owner wants them) turn pages and only centre taps toggle chrome. Add the Page Turn setting (None, Slide, Fast Fade; Curl has no Readium Kotlin equivalent, so show it only if built) and hide chrome after a user-committed turn, never after a jump, scrub or speech.
- **iOS reference files:** `ReadiumPageTurn.swift`, `ReaderChromeAutoHide.swift`, `Features/Reader/ReaderStyle.swift` (`ReaderPageTurnStyle`), `Settings/SettingsView.swift` (`ReaderLayoutSection`)
- **Android files it changes:** `reader/readium/ReadiumNavigatorHost.kt`, `reader/readium/ReadiumSettingsAdapter.kt`, `reader/ReaderScreen.kt`, `reader/settings/ReaderPreferences.kt`, `reader/settings/ReaderSettingsMapper.kt`
- **Shared files (touched by other areas too):** settings store and synced/backed-up settings key `readerPageTurn` (`data/preferences/SettingsRepository`, backup settings DTO), Settings › Reader page
- **Depends on:** none
- **Size:** M
- **Tests to add:** `ReaderPageTurnTests`, `ReaderChromeAutoHideTests`.
- **Device-only checks:** edge taps in paged mode, ignored in scroll mode; TalkBack still reaches controls; keyboard and volume keys.

- **ID:** READ-11
- **Title:** Contents and Find in Work detail parity
- **Scope:** Contents rows from reader sections with chapter number, current row tint and "N% · reading", "read" on earlier chapters, time estimate on later ones, the "x% of the work · about N min left" header, and counts on segment titles and the Bookmarks pill. Find in Work gets the This Chapter / Whole Work scope picker with counts and the "No Matches in This Chapter / Show Whole Work" empty state.
- **iOS reference files:** `ReaderContentsSheet.swift` (`ReaderContentsLabels`), `ReaderSearchView.swift`, `ReaderBoardPresentation.swift` (`ReaderMenuCopy`, `ReaderSearchCopy`)
- **Android files it changes:** `reader/ReaderContentsSheet.kt`, `reader/ReaderSearchSheet.kt`, `reader/ReaderSearch.kt`, `reader/ReaderFanMenu.kt`, `reader/ReaderScreen.kt`
- **Shared files (touched by other areas too):** `works/ChapterLengthCache.kt` (word counts)
- **Depends on:** none
- **Size:** S
- **Tests to add:** `ReaderContentsSheetTests`, `ReaderSearchGroupingTests`, `ReaderBoardCopyTests`.
- **Device-only checks:** search "the" in a long work; This Chapter fills promptly.

- **ID:** READ-12
- **Title:** Reading sitting data parity (Insights D7/P3)
- **Scope:** Add iOS `ReadingSession` fields missing from `ReadingSessionEntity`: metadata snapshot at visit, per-chapter seconds and words, skimmed chapters, and the D7 rules (credit seconds to the chapter left, skim judged once after 20 chapters of history, listen sittings never judged). Carry them in backup without dropping iOS keys.
- **iOS reference files:** `Models/ReadingSession.swift`, `Services/ReadingLogService.swift`, `Services/ChapterTiming.swift`, `Services/InsightsProvenance.swift`
- **Android files it changes:** `reader/ReadingLogService.kt`, `data/local/entity/ReadingLogEntities.kt`, `data/local/dao/ReadingLogDao.kt`
- **Shared files (touched by other areas too):** Room schema and `data/local/KudosDatabaseMigrations.kt`, `app/schemas/`, backup manifest/DTOs (`backup/BackupManifest.kt`), Library insights screens that read these fields
- **Depends on:** none
- **Size:** M
- **Tests to add:** `InsightsP3DataTests`, `InsightsP3BackupTests`, `ReadingLogTests`, `ReadingLogBackupTests`; Room migration test.
- **Device-only checks:** a real sitting writes chapter seconds; backup from Android restores on iOS with the fields intact.

- **ID:** READ-13
- **Title:** Reader failure state and in-app original viewer
- **Scope:** Failure view gets iOS copy ("This book won't open", "Your place in the story is safe."), Rebuild from Original when an original exists, and "Details · Report a Bug". Optionally preview a PDF original in-app with `PdfRenderer` instead of an external intent.
- **iOS reference files:** `ReadiumReaderView.swift` (~l.800-900), `ReaderBoardPresentation.swift` (`ReaderOpenFailureCopy`)
- **Android files it changes:** `reader/ReaderScreen.kt` (`ReaderErrorView`), `reader/ReaderWorkActions.kt`
- **Shared files (touched by other areas too):** bug report entry point (`support/`)
- **Depends on:** none
- **Size:** S
- **Tests to add:** `T604StatesAndReaderSettingsTests` (failure copy), `ReaderBoardCopyTests`.
- **Device-only checks:** open a corrupted EPUB; rebuild a converted import from the failure view.

- **ID:** READ-14
- **Title:** Honest reader fonts
- **Scope:** Either bundle open fonts (SIL OFL) that stand in for New York, Georgia, Palatino, Times, Helvetica, Avenir and Menlo, or show Android names for the three generic families. Keep the stored ids unchanged so backup and sync with iOS still round-trip.
- **iOS reference files:** `Features/Reader/ReaderStyle.swift` (`ReaderFontOption`)
- **Android files it changes:** `core/model/ReaderFontOption.kt`, `reader/settings/ReaderSettingsMapper.kt`, `settings/ReaderFontSection`, assets for bundled fonts
- **Shared files (touched by other areas too):** Settings › Font page (Settings group), About credits if fonts are bundled
- **Depends on:** none
- **Size:** S
- **Tests to add:** Android `ReaderFontSectionTest` extended; `CustomFontBackupCompatibilityTests` behaviour (ids unchanged).
- **Device-only checks:** each font choice renders differently.

- **ID:** READ-15
- **Title:** Licence cleanup for reading features
- **Scope:** Confirm whether the sherpa-onnx AAR and the Kokoro pack carry espeak-ng (GPL-3.0+); record an owner decision (keep with notice, or move to a permissive G2P). Credit every bundled or downloaded component in About. Fix iOS `ThirdPartyNotices.txt` header (AGPL) and add espeak-ng if confirmed; update `docs/PDF_ENGINE_MUPDF.md` status.
- **iOS reference files:** `Legal/ThirdPartyNotices.txt`, `Legal/LICENSE.txt`, `docs/PDF_ENGINE_MUPDF.md`
- **Android files it changes:** `account/AboutScreen.kt`
- **Shared files (touched by other areas too):** About screen (Settings group), iOS `Scripts/check-invariants.sh` notices rule
- **Depends on:** READ-1
- **Size:** S
- **Tests to add:** an Android check that every Gradle dependency and vendored AAR has an About entry (mirror of iOS invariant 9).
- **Device-only checks:** none.

- **ID:** READ-16
- **Title:** Reader WebView hardening
- **Scope:** Answer OWNER-DECISIONS-ANDROID §31 (ask before opening links not tapped). Make sure the reader WebView refuses third-party cookies and remote loads from EPUB content where Readium allows it, since AO3 session cookies share the process `CookieManager`. Match iOS's scheme deny-list (`javascript:`, `data:`, `blob:`, `vbscript:`) for links handed to `onExternalLink`.
- **iOS reference files:** `Services/ReaderWebIsolation.swift`
- **Android files it changes:** `reader/readium/ReadiumNavigatorHost.kt`, `reader/ReaderLinkHandler.kt`
- **Shared files (touched by other areas too):** `auth/AO3CookieStore.kt` (if session cookies move out of `CookieManager`)
- **Depends on:** owner answer to §31
- **Size:** S
- **Tests to add:** `ReaderWebIsolationTests` scheme cases in `ReaderLinkHandlerTest`.
- **Device-only checks:** hostile EPUB with `window.location` assignment and a `fetch` to AO3 (REGRESSION row "Network + path boundaries").

- **ID:** READ-17
- **Title:** Foldable and large-screen reader chrome
- **Scope:** Android counterpart of the iPhone Duo bars: a side rail when system bars sit on a side edge, a fold-aware top bar on inner portrait, Themes & Settings as a panel, and spreads that respect the hinge. Needs `androidx.window` (Apache-2.0) and a design pass for Android foldables.
- **iOS reference files:** `ReaderDuoChrome.swift`, `ReadiumReaderView.swift` (Duo bars, `ReaderFoldProbe`, `HingeStatusRefresh`)
- **Android files it changes:** `reader/ReaderScreen.kt`, `reader/ReaderChromeTopBar.kt`, `reader/ReaderFanMenu.kt`, `reader/readium/ReadiumSettingsAdapter.kt`
- **Shared files (touched by other areas too):** `libs.versions.toml`, `app/build.gradle.kts`, any shared foldable layout helper the Home/Browse groups add
- **Depends on:** READ-10
- **Size:** L
- **Tests to add:** `ReaderDuoChromeTests`, `ReaderDuoSettingsPanelTests`, `WideLayoutTests` equivalents.
- **Device-only checks:** a book-style foldable and a flip phone, posture changes mid-chapter.

#### Method

Read the iOS reader views and helpers by outline and targeted sections (fan menu, contents, search, end cards, page turn, auto-hide, Duo chrome, speech controller and settings, Kokoro docs, PDF converter and MuPDF doc, licence notices) and the matching Android files, `build.gradle.kts`, `libs.versions.toml`, `.gitignore`, `Scripts/`, manifest and About screen. No network: the sherpa-onnx AAR and MuPDF .so are not in the tree, so their bundled notices (espeak-ng, ONNX Runtime) are unconfirmed, and library API claims for PdfBox-Android, PDFium wrappers and PdfRenderer text APIs are from memory and need checking before work starts. Nothing was run on a device.

### Work detail, comments and people

iOS paths are relative to `kudos-ao3-reader/`; Android paths are relative to `android/app/src/main/java/io/github/cidy02/kudos/`. "AO3 write" means a POST to AO3.

#### Feature and screen table

| iOS feature / screen | iOS files | Android files | State | What differs |
|---|---|---|---|---|
| Work Detail page, version E: identity header, resume card, stats card, summary, tags, series, My copy, Comments row | Features/WorkDetail/WorkDetailView.swift, WorkDetailIdentityBlock.swift, WorkDetailStatsCard.swift, WorkDetailOverviewSections.swift, WorkDetailSections.swift, WorkDetailLayout.swift | works/WorkDetailScreen.kt, works/detail/WorkDetailIdentity.kt, WorkDetailStats.kt, WorkDetailSections.kt | Partial | A-511 landed the structure. Still open (as A-511 says, confirmed in code): the series row shows "Part N" only (`WorkDetailSections.kt` around line 638), not iOS "part N of M"; there are no Shuffle Cover or Reset Cover items. |
| Work Detail toolbar: Favorite star | WorkDetailView.swift `detailToolbar` | WorkDetailScreen.kt (`onToggleFavorite`, star icon) | Matches | Same yellow star and labels. |
| Work Detail "More Actions" menu: top row Kudos / Bookmark / Subscribe / Share, then sections Library, Cover, On AO3 (Comments with count, Mark for Later, Open on AO3), Rebuild from Original, Delete from Library | WorkDetailView.swift lines 813-937, AO3WorkActionsMenu.swift | WorkDetailScreen.kt DropdownMenu, lines 1540-1760 | Partial | Android uses one flat list: Finished, Queue, Collection, Save for Later, Download, Share, Open on AO3, Give Kudos, Comments, Bookmark on AO3, Mark for Later (AO3), Subscribe, Cover, Rebuild, Refresh Metadata, Log in to AO3, Redownload EPUB, Download series, Delete EPUB, Remove from Library. Missing compared with iOS: the top row, section headings, the comment count on Comments, "Kudos Given" (shown greyed out), "Edit Bookmark" (Android says "Edit Bookmark on AO3"), Export EPUB (A-539), Shuffle Cover / Reset Cover (A-524c), and the Stopped-reading item (`InsightsStoppedSheet`). |
| Give Kudos (AO3 write) | Services/AO3WriteActions.swift `giveKudos`, AO3WorkActionsModel.swift | network/ao3/writes/AO3WriteRepository.kt `giveKudos`, WorkDetailScreen.kt `onKudos` | Partial | The request matches (work-page CSRF, `kudos.js`, AJAX headers, 422 "already left kudos" counts as success). Differences: iOS disables the button once kudos is given; Android's "Give Kudos" menu item stays enabled, so a second tap sends a second POST. iOS also records an Insights action; Android does not. |
| Bookmark composer (AO3 write) | AO3WorkActionsModel.swift `AO3BookmarkComposer`; AO3WriteActions.swift `saveBookmark` | works/detail/WorkDetailForms.kt `WorkDetailBookmarkForm`; AO3WriteRepository.kt `createBookmark` | Partial | iOS reads the live bookmark when the composer opens, with Log In, "Looking up your bookmark…", Retry and "Saved" states, and a work-context row. Android opens with values prefetched earlier and has none of these states. Copy differs: "Tags" vs "Your tags", "Recommend" vs "Rec" with its detail line, and iOS has icon tiles. On write, iOS refuses when the bookmark changed since it was read (`AO3BookmarkChanged`), when the page is signed out, or when no bookmark form is recognised. Android has none of these checks (Android gap, WORK-1). |
| Subscribe / Unsubscribe to a work (AO3 write) | AO3WriteActions.swift `toggleSubscribe(workID:to:)` | AO3WriteRepository.kt `toggleSubscribe` | Partial | iOS sends the state the reader asked for (`want`), so a stale label can never send the opposite write. It also checks the page is signed in, requires a recognised subscribe or unsubscribe form, and treats a flashless 2xx subscribe as unconfirmed (`readingsWriteResult`). Android flips whatever the page shows, has no signed-in or form check, and its subscribe branch counts any 2xx or 3xx with no error as success (`toOutcome` without `needsEvidence`). Both download on subscribe when that setting is on. |
| Mark for Later from Work Detail (AO3 write) | AO3WriteActions.swift `markForLater` | AO3WriteRepository.kt `markForLater` | Matches | Both use `_method=patch` and need AO3's evidence before reporting success. Label differs: "Mark for Later" vs "Mark for Later (AO3)". |
| Work-page state fetch (subscribed and bookmark labels) | AO3WorkActionsMenu.swift `.onAppear { refreshWorkPageStates }`, AO3WriteActions.swift `workActionStates` | WorkDetailScreen.kt `LaunchedEffect(state.ao3WorkId, state.loading)` → `fetchWorkActionStates` | Partial | iOS reads the page only when the menu opens or the composer opens. Android sends one authenticated GET every time a signed-in reader opens Work Detail (see the policy table below). |
| Share work | AO3WorkActionsTopRow `ShareLink` | WorkDetailScreen.kt `shareWork` | Matches | Android's chooser title is "Share Work". |
| Comments row on Work Detail | WorkDetailSections.swift `WorkDetailCommentsRow` | detail/WorkDetailSections.kt `WorkDetailCommentsSection` | Matches | |
| Linked-work landing (AO3 link with only an id; chapter links open the reader at that chapter) | LinkedWorkLandingView.swift, WorkDetailView.swift `LinkedChapterTarget`, `openLinkedChapter` | WorkDetailScreen.kt `WorkDetailSource.RemoteUrl` / `Ao3WorkId` | Partial | Android opens the work from a link but keeps no chapter id, so a chapter link lands on Work Detail rather than at the chapter. There is no signed-out "Log In to AO3" landing state. |
| Series preservation prompt from Work Detail | WorkDetailView.swift `SeriesPreservationPromptSheet` | detail/WorkDetailForms.kt `WorkDetailSeriesForm` | Matches | |
| My copy sheet (storage, history, tags, queues, collections, original file) | WorkDetailFactsSections.swift, WorkDetailSections.swift, WorkProvenanceSections.swift | detail/WorkDetailMyCopySheet.kt | Matches (names only for sub-rows) | Only headings and actions were compared. |
| Comments screen: All Comments / Browse by chapter, Newest/Oldest, pager, pull to refresh, kept-copy notice | Features/Comments/CommentsView.swift, CommentsModel.swift, CommentsHeaderLayout.swift | comments/CommentsScreen.kt, CommentsViewModel.kt | Partial | A-COM-1 landed. iOS's toolbar "…" (Refresh, Copy Link, Share, Open on AO3) is missing on Android, which shows only Expand and Close when modal. The Android chapter index is read without the session (comment in `CommentsViewModel.loadChapterComments`), so chapter browsing fails on signed-in-only works. iOS reads `/navigate` with the account. |
| Comment row menu: Reply / Log in to Reply, Copy Link, Share; Show Thread (N replies), Parent Thread, Go to Chapter N; Mute author, Edit Comment, Delete Comment | CommentThreadRow.swift `CommentMenuItems` | comments/CommentThreadComponents.kt (menu around lines 815-930) | Partial | Android lacks **Go to Chapter N** and **Mute <author>**. A-COM-1 calls the second "Hide This Commenter", but no iOS item has that name: iOS uses `Mute <author>` through the author moderation flow (`muteTargetRoute`, `AO3AuthorProfileModel.beginModeration`). |
| Thread screen (single thread, Parent Thread, Continue thread) | CommentThreadScreen.swift | comments/CommentThreadScreen.kt, CommentThreadGeometry.kt | Matches | "Thread Unavailable" on Android vs iOS "This comment is no longer on this page…". |
| Composer: New Comment / Reply to X / Edit Comment, formatting bar, characters left, drafts per account, duplicate-post guard with "Check Again" | CommentsView.swift composer, CommentMarkup.swift, Services/CommentSubmission.swift, AO3CommentActions.swift | comments/CommentComposerSheet.kt, CommentMarkup.kt, network/ao3/comments/CommentDraftStore.kt, AO3CommentRepository.kt | Partial | iOS opens at medium height with ↗ to go to large. Android opens fully expanded and has no detent toggle (A-COM-1 says full-screen is still open). iOS requires a posting pseud (`requiredCommentPseudID`, CAA-1); Android posts with no pseud when none is found. |
| Edit / Delete comment (AO3 writes) | AO3CommentActions.swift `editComment`, `deleteComment(expectedGeneration:)` | AO3CommentRepository.kt `editComment`, `deleteComment` | Matches | Both are session-fenced and send a single POST. Android takes the session at call time, iOS at the tap. |
| Inbox (Activity › Inbox): rows, staged filter, select mode with Mark Read/Unread/Delete, Reply, Chapter Comments, Copy Link | Features/Account/AccountInboxScreen.swift, AccountInboxViews.swift, AccountInboxFilterSheet.swift, Services/AO3InboxActions.swift | account/AccountInboxPane.kt, AccountInboxViewModel.kt, network/ao3/inbox/* | Partial | Missing on Android: row swipes (`swipeActions`, as A-COM-1 says), "Inbox Settings on AO3", "See All Comments", the "N unread" header, the "Showing cached AO3 data" label, and iOS's delete-confirmation messages ("This removes the notification from your AO3 Inbox…"). Work-author enrichment reads each work's comments page; iOS reads metadata with local and profile cache first, a 128-entry cap and session-generation isolation. Android's cache has no cap ("unbounded per VM instance") and keeps no local-first step. |
| Author profile overview: header with Subscribe, Mute, Block; Latest, Most Kudos, Series and Bookmarks loaded when they appear; About | Features/Authors/AuthorProfileView.swift, AuthorProfileOverviewSections.swift, AuthorProfileComponents.swift, AuthorDashboardSections.swift | author/AuthorProfileScreen.kt, AuthorOverview.kt, AuthorProfileComponents.kt | Matches | Sections load lazily on both. Mute and Block circles have landed: `AuthorOverview.kt` lines 197-268 use the same confirm-page-then-single-POST flow. Unsubscribe asks first on both. |
| Author works / series / bookmarks / gifts lists with scope (pseud) and sort/filter | WorksScopeAndSort.swift, AuthorProfileContentSections.swift | author/AuthorWorksScreen.kt, AuthorWorksSortFields.kt, AuthorProfileScreen.kt | Matches (names only for sort fields) | |
| Own profile: Your Works segments Works / Series / Drafts, "Posting as", Stats, bulk bar (Edit N, Collections, Visibility, Delete on AO3) | YourWorksSegment.swift, OwnWorksBulkBar.swift, AuthorProfileView.swift | author/OwnWorksControls.kt, AuthorProfileScreen.kt | Partial | The bulk bar and delete copy match. Android has no Drafts segment on the profile (it has a separate `account/WritingDraftsScreen.kt`), no "Posting as" line, and no Stats menu destination (it loads stats into the header line only). Android adds "My Works / My Collections / My Bookmarks / My Subscriptions / Marked for Later / My History" and "Ledger / Detailed Mode" to the profile menu. |
| AO3 series page | Features/Authors/AO3SeriesDetailView.swift | app/SeriesWorksScreen.kt, network/ao3/series/AO3SeriesRepository.kt | Partial | Android has Select, Expand/Collapse, Edit series, Reorder, Open on AO3 and Share Series. Missing: Subscribe/Unsubscribe series (an AO3 write, `toggleSubscribe(seriesID:)`, with its own confirmation), Preserve ("Downloads every work in this series to Want to Read"), Remove Works, and the "Showing cached AO3 data" banner. |
| Account works lists: Marked for Later (All / Updated / Downloaded), Bookmarks (All / Recs / Private / With notes), History (groups, Delete from History, Clear History), Subscriptions (Works / Series / Authors, All / Updated, Mark All as Seen, Unsubscribe) | Features/Bookmarks/AO3AccountWorksList.swift, AO3MarkedForLaterWorksBrowser.swift, AO3BookmarksWorksBrowser.swift, AO3HistoryWorksBrowser.swift, AO3SubscriptionsWorksBrowser.swift, AO3NamedSubscriptionsList.swift, AO3SubscriptionsRefine.swift, AO3SubscriptionsPageEnrichment.swift, AO3AccountWorksSessionReload.swift | account/AccountWorksListScreen.kt, AccountListType.kt, NamedSubscriptionsLoader.kt, SubscriptionUnsubscribeState.kt, SubscriptionWatermarks.kt, AccountListRepository.kt | Partial | Behaviour is broadly ported, including the confirmations and the page-bound chapter-count enrichment. Titles differ: Android "My AO3 Bookmarks", "My AO3 History", "My Subscriptions" vs iOS "Bookmarks", "History", "Subscriptions". iOS's local **Tags** tab beside Works/Series/Authors is missing. "Flagged to skip" vs "Flagged to Skip". There is no "Open on AO3" item. |
| Subscriptions destination (Waiting · Following · Tidy up; kinds works/series/authors/tags) | Features/Subscriptions/SubscriptionsView.swift, SubscriptionsBoardParts.swift, FollowingListView.swift, FollowedListPages.swift, WaitingListView.swift | none (Home has a Subscriptions section from A-HOME-2) | Missing | No Android screen. The searches for "Tidy up", "Still going", "Ready to read" and `type=series` / `type=users` paging outside the account list found nothing. |
| Followed tags (follow a tag locally, settings sheet, feed checks, Mark Seen, show on Home) | FollowTagSheet.swift, FollowedTagsListView.swift, Services/FollowedTagChecks.swift, FollowedTagUpdateStore.swift | none | Missing | There is no `feed.atom` client on Android. |
| Subscriptions scan (Cold Start, Scan AO3, scan banner, Update sources) | ColdStartScanView.swift, SubscriptionScanBanner.swift, UpdateSourcesView.swift, Services/SubscriptionScanService.swift, AO3WorkUpdateSearch.swift | none | Missing | |
| New to you deck (mail-led) | NewToYouCardsView.swift, NewToYouDeck.swift, SubscriptionUpdate.swift, Services/MailSubscriptionDriver.swift | none | Missing | Needs mail ingestion (`kudos-mail-core`). A-HOME-2 lists the same gap. |
| End-of-chapter kudos in the reader | Features/ReaderReadium/ReaderChapterEndHTML.swift | reader/ReaderViewModel.kt `giveKudos` | Matches (names only) | Belongs to the reader group; listed here only because it calls the same write. |

#### AO3 request behaviour (networking policy) for this area

| Behaviour | iOS | Android | State | What differs |
|---|---|---|---|---|
| User-Agent | `AO3RequestDefaults.userAgent` plus `userAgent(feature:)` tags | `network/ao3/AO3UserAgent.kt`, same base string | Partial | The base string is identical. Android has no `feature=` tag mechanism, which this area's iOS-only automated reads need (`update-search`, `followed-tag-feeds`, `favorite-authors-search`). |
| Pacing between request starts | 0.6 s, `AO3Client.pace()` | `AO3RequestCoordinator.awaitSpacingTurn`, 600 ms, 3 slots | Matches | |
| Rolling budget: at most 40 starts per 60 s | `AO3Client+Budget.swift` `budgetedStart` | none (no "budget" anywhere in `network/`) | Missing | Shared with the networking group. |
| Writes are never retried and never coalesced | `submitWrite` | `AO3RetryPolicy` (GET only), OkHttp `retryOnConnectionFailure(false)`, one-shot request body | Matches | |
| Write session fence (before and after the pacing wait) | `writeRequest` stamp, checked in `submitWrite` | `DefaultAO3AuthenticatedClient.postAuthenticatedInSession` plus `postFormChecked(…, ::requireSession)` | Matches | Android's kudos, bookmark, subscribe and mark-for-later take the generation at the POST rather than at the tap. The GET's own generation check closes most of that gap. |
| 429 on writes: show it, never retry | yes | `mapWriteResponse` returns `RateLimited`, no retry | Matches | |
| Maintenance (418, or the maintenance page on a non-2xx answer) with a 60 s hold | yes | `AO3Client.isMaintenance`, `holdForMaintenance` | Matches | |
| Work-page state read only when the reader asks | on menu or composer open | on every Work Detail open when signed in | Partial | One extra authenticated GET per signed-in Work Detail visit. |
| Comment pages kept in memory only, per screen, keyed by account scope and session generation, 5-minute TTL | `CommentsPageCache` | in-memory 5-minute cache in `CommentsViewModel` (`PAGE_KEPT_MS`), **plus** a disk copy, `network/ao3/comments/CommentCache.kt` (`cacheDir/comment_threads`, keyed by a hash of the username, not the session generation) | Partial | Android keeps comment text on disk for offline reading. It strips forms and edit paths, but this is still beyond the iOS policy. Owner decision needed (WORK-7). |
| Inbox metadata hydration: visible page only, sequential, cache capped at 128 and isolated by account and session generation, local first | yes | `AccountInboxViewModel.startWorkContextEnrichment` | Partial | Sequential and stops on a systemic error. The cache is not capped and is per VM, the lookup does not check local data first, and it reads the comments page instead of work metadata. It also wraps `loadThread` in `coordinator.coordinate`, though `getAuthenticated` coordinates again, so each read takes two slots and waits for two spacing turns. |
| Author profile cache: 128 entries, 5 min fresh, 24 h stale, scope plus generation | `AO3AuthorPageCache` | `network/ao3/AO3PageCache.kt` | Matches | |
| Mute and Block: GET the confirm page once, native confirm, single POST | yes | `loadAuthorModerationForm` / `submitAuthorModeration` | Matches | |

#### Possible iOS bugs

None found. Every Android difference in this area is an Android gap or an Android-only choice. Two notes for the owner:
- iOS `AO3WriteActions.markForLater(workID:)` takes no `expectedGeneration` and does not re-check the session between its GET and the POST, unlike `unmarkForLater`. `submitWrite`'s stamp still fences the POST, so this is low risk, not a bug.
- `AO3HitReporter` (T-663) has no call site in iOS. That matches the policy ("Backend-only until the UI lane wires…"); Android has no counterpart. Recorded here so no one ports half of it.

#### Android-only features

- Work Detail menu items iOS does not have: Refresh Metadata, Redownload EPUB, Download series, "Log in to AO3" (shown even when signed in), and **Delete EPUB**. Delete EPUB conflicts with iOS owner rule T-346 ("only Delete may remove an EPUB"), so it should be checked with the owner.
- A disk copy of comment pages for offline reading, per viewer (`CommentCache.kt`).
- The author profile menu has shortcuts to the reader's own AO3 lists (My Works, My Collections, My Bookmarks, My Subscriptions, Marked for Later, My History) and a Ledger / Detailed mode toggle.
- An own-work row swipe that reveals Delete / Chapter / Tags / Edit (`OwnWorksControls.kt` `OwnWorkRow`; "swiping never writes").

#### Dependencies and licenses

| Library | Side | Used for here | License | Notes |
|---|---|---|---|---|
| SwiftSoup 2.13.5 | iOS | All AO3 HTML parsing (comments, inbox, authors, subscriptions) | MIT (`Legal/ThirdPartyNotices.txt`) | |
| kudos-mail-core (first-party Rust crate) | iOS | Mail-led subscription updates, New to you | AGPL-3.0-or-later (`kudos-mail-core/Cargo.toml`), the same as the app | First-party, so it needs no permissive swap. The licenses of its crates (async-imap, mail-parser, tokio-rustls, webpki-roots) are not recorded in ThirdPartyNotices and could not be checked offline. Check them before any Android binding. |
| Jsoup 1.22.2 | Android | HTML parsing | MIT | Licence from general knowledge; no notices file was found on the Android branch. |
| OkHttp 5.4.0 | Android | HTTP client | Apache-2.0 | Same. |
| Coil 3.5.0 (coil-compose, coil-network-okhttp) | Android | Comment and author avatars | Apache-2.0 | Same. |

No copyleft third-party dependency was found in this area on iOS.

#### Work packages

- **ID:** WORK-1
- **Title:** Work actions write hardening (bookmark, subscribe, kudos)
- **Scope:** Bring iOS's safety checks to Android's work-page writes. A bookmark save re-reads the page and refuses if the existing bookmark differs from the one the composer showed (`AO3BookmarkChanged`). Every write refuses a signed-out page (`LiveAO3SessionValidator.isLoggedIn`) and an unrecognised form. Subscribe takes the requested state (`want`), and its subscribe branch needs AO3's evidence (`readingsWriteResult`). The session generation is captured at the tap and passed through, and kudos is disabled once given.
- **iOS reference files:** Services/AO3WriteActions.swift (`giveKudos`, `toggleSubscribe`, `saveBookmark`, `workActionStates`, `readingsWriteResult`), Features/WorkDetail/AO3WorkActionsModel.swift
- **Android files it changes:** network/ao3/writes/AO3WriteRepository.kt, network/ao3/writes/AO3WriteFormParser.kt, works/WorkDetailScreen.kt (handlers), reader/ReaderViewModel.kt (`giveKudos` caller)
- **Shared files (touched by other areas too):** AO3WriteRepository.kt (collections, challenges and writing writes live there too); `AO3WriteOutcome` / `AO3WriteActionKind` in network/ao3/writes/AO3WriteModels.kt
- **Depends on:** none
- **Size:** M
- **Tests to add:** port the cases in KudosTests/AO3WriteActionsTests.swift (bookmark changed, signed-out page, unrecognised form, subscribe `want` no-op, flashless subscribe unconfirmed), KudosTests/AO3PostingPseudTests.swift, KudosTests/DownloadOnSubscribeTests.swift; REGRESSION_TEST_MATRIX "Write actions" and "Insights chapter updates and AO3 actions (T-625)" (bookmark visibility)
- **Device-only checks:** Against a real signed-in account: bookmark an adult work twice and confirm there is one bookmark; edit a bookmark from a second device, then save on the phone and confirm it refuses; subscribe, then unsubscribe and check AO3.

- **ID:** WORK-2
- **Title:** Work-page state read on demand and a bookmark composer with lookup states
- **Scope:** Stop the automatic authenticated GET on every Work Detail open. Read work-page states when the overflow menu or the bookmark composer opens, as iOS does. Give the composer iOS's states (Log In to AO3, "Looking up your bookmark…", error with Retry, "Saved" after an update) and the work-context row, and match its copy ("Your tags", "Rec" with "Shows as a recommendation on your AO3 bookmarks", title "Edit Bookmark").
- **iOS reference files:** Features/WorkDetail/AO3WorkActionsMenu.swift, AO3WorkActionsModel.swift (`refreshWorkPageStates`, `startBookmark`, `AO3BookmarkComposer`), BrowseBoardWorkContext.swift
- **Android files it changes:** works/WorkDetailScreen.kt, works/detail/WorkDetailForms.kt
- **Shared files (touched by other areas too):** ui/subject form components (`SettingsSection`, `SubjectToggle`) if icon-tile toggles are added
- **Depends on:** WORK-1
- **Size:** M
- **Tests to add:** a Robolectric test that opening Work Detail signed in sends no work-page GET until the menu opens; composer state tests modelled on KudosTests/WorkDetailBoardCopyTests.swift; REGRESSION_TEST_MATRIX "Write actions"
- **Device-only checks:** Watch traffic (proxy) while opening five works signed in: no GET until the menu opens. Check the composer at the largest text size.

- **ID:** WORK-3
- **Title:** Work Detail overflow menu in iOS order
- **Scope:** Rebuild the "More Actions" menu as iOS draws it. Top row: Kudos (becomes "Kudos Given", disabled), Bookmark / Edit Bookmark, Subscribe / Unsubscribe, Share. Then a Library section, Cover (art choice; Shuffle and Reset once A-524c lands), On AO3 (Comments with count, Mark for Later, Open on AO3), Rebuild from Original, and Delete from Library. Add the Stopped-reading item. Ask the owner what happens to the Android-only items (Delete EPUB, Refresh Metadata, Redownload, Download series, the always-shown Log in).
- **iOS reference files:** Features/WorkDetail/WorkDetailView.swift (`detailToolbar`, `localWorkMenuItems`), AO3WorkActionsMenu.swift, Features/Insights `InsightsStoppedSheet` (names only)
- **Android files it changes:** works/WorkDetailScreen.kt, works/WorkActionLabels.kt
- **Shared files (touched by other areas too):** the shared menu top-row component if one is added in ui/components (Home and Library work menus may want it); Insights stopped-reading sheet (Insights group)
- **Depends on:** WORK-2; Export EPUB depends on A-539, Shuffle/Reset on A-524c
- **Size:** M
- **Tests to add:** menu order and label tests in the style of KudosTests/WorkDetailBoardCopyTests.swift and BrowseAndWorkDetailRulesTests.swift; REGRESSION_TEST_MATRIX "Privacy — blur" (a concealed work names nothing in menu alerts)
- **Device-only checks:** Menu fit at the largest text size; the kudos heart state after giving kudos; the destructive red on Delete.

- **ID:** WORK-4
- **Title:** Linked chapter landing
- **Scope:** Carry an AO3 link's chapter id into Work Detail so Read opens the reader at that chapter, mapping the chapter to the spine as iOS `LinkedChapterTarget.spineIndex` does. Add the signed-out landing state (Log In to AO3, Retry, Close) for links that need an account.
- **iOS reference files:** Features/WorkDetail/LinkedWorkLandingView.swift, WorkDetailView.swift (`LinkedChapterTarget`, `openLinkedChapter`)
- **Android files it changes:** works/WorkDetailSource.kt, works/WorkDetailScreen.kt, app/AppNavHost.kt, app/Routes.kt, app/ReaderLaunchRequest.kt
- **Shared files (touched by other areas too):** navigation routes (Routes.kt, NavArgCodecs.kt), the reader launch request (reader group)
- **Depends on:** none
- **Size:** S
- **Tests to add:** URL-to-chapter parsing and spine mapping (no iOS test of that name was found; model on `WorkDetailView.spineIndex`)
- **Device-only checks:** Open a `/works/N/chapters/M` link from another app and check the reader lands on chapter M.

- **ID:** WORK-5
- **Title:** Comments screen toolbar, Go to Chapter, composer height and signed-in chapter index
- **Scope:** Add iOS's "…" toolbar menu (Refresh, Copy Link, Share, Open on AO3) and "Go to Chapter N" in the comment menu, opening the reader at that chapter. Give the composer iOS's medium and large heights with the ↗ toggle. Read the `/navigate` chapter index with the session when signed in, so restricted works can browse by chapter.
- **iOS reference files:** Features/Comments/CommentsView.swift (toolbar, `toggledDetent`), CommentThreadRow.swift (`CommentMenuItems`, `onGoToChapter`), CommentsModel.swift
- **Android files it changes:** comments/CommentsScreen.kt, CommentThreadComponents.kt, CommentComposerSheet.kt, CommentsViewModel.kt, network/ao3 chapter-index repository
- **Shared files (touched by other areas too):** the reader launch request (reader group); pushed shell chrome (app/PushedShellChrome.kt)
- **Depends on:** WORK-4 (chapter spine mapping)
- **Size:** M
- **Tests to add:** KudosTests/CommentsInitialIntentTests.swift, CommentPolishTests.swift, CommentsHeaderLayoutTests.swift, CommentsKeptCopyNoticeTests.swift; REGRESSION_TEST_MATRIX "Native comments"
- **Device-only checks:** Composer heights with the keyboard up, at large text; Go to Chapter on a restricted work signed in.

- **ID:** WORK-6
- **Title:** Mute a commenter from Comments
- **Scope:** Add "Mute <author>" to the comment menu with iOS's eligibility rules (signed in; not deleted, guest, anonymous, orphan, your own, or a cutoff placeholder). It runs the author-page mute flow: GET the confirm page once, show a native confirm, send one POST. This is what A-COM-1 called "Hide This Commenter".
- **iOS reference files:** Models/AO3CommentModels.swift (`muteTargetRoute`), Features/Comments/CommentThreadRow.swift, CommentsView.swift (moderation alerts)
- **Android files it changes:** comments/CommentThreadComponents.kt, CommentsScreen.kt, CommentsViewModel.kt, network/ao3/comments/AO3CommentModels.kt
- **Shared files (touched by other areas too):** AO3WriteRepository.kt `loadAuthorModerationForm` / `submitAuthorModeration` (author screen uses them)
- **Depends on:** none
- **Size:** S
- **Tests to add:** port KudosTests/CommentMuteTests.swift and KudosTests/AO3AuthorActionFencingTests.swift; REGRESSION_TEST_MATRIX "Native comments", "Write actions"
- **Device-only checks:** Mute a test account from a comment and check AO3's muted-users page.

- **ID:** WORK-7
- **Title:** Comment cache policy alignment (owner decision)
- **Scope:** iOS keeps comment pages only in memory, per screen, keyed by account scope **and** session generation. Android also writes a disk copy keyed by a hash of the username. Either remove the disk copy, or keep it and record it in AO3_NETWORKING_POLICY.md with the owner's yes, keyed by session generation as well and cleared on sign-out.
- **iOS reference files:** docs/AO3_NETWORKING_POLICY.md "Comments", Features/Comments/CommentsModel.swift (`CommentsPageCache`)
- **Android files it changes:** network/ao3/comments/CommentCache.kt, AO3CommentRepository.kt, auth sign-out path
- **Shared files (touched by other areas too):** docs/AO3_NETWORKING_POLICY.md; sign-out cleanup (auth/)
- **Depends on:** none
- **Size:** S
- **Tests to add:** KudosTests/CommentsAccountTransitionTests.swift (account switch shows no other account's copy); REGRESSION_TEST_MATRIX "Native comments"
- **Device-only checks:** Sign out, then open a restricted work's comments in airplane mode: nothing is shown.

- **ID:** WORK-8
- **Title:** Inbox parity: swipes, header, AO3 links and enrichment limits
- **Scope:** Add row swipes (Mark Read/Unread, Delete with iOS's confirmation copy), the "N unread" header, "See All Comments", "Inbox Settings on AO3" and the "Showing cached AO3 data" label. Bound work-author enrichment as the policy says: cache capped at 128 and isolated by account and session generation, local and profile data first, one coordinator slot per read (drop the outer `coordinate`).
- **iOS reference files:** Features/Account/AccountInboxScreen.swift, AccountInboxViews.swift, AccountInboxFilterSheet.swift, Services/AO3InboxActions.swift, AO3Client+Inbox.swift
- **Android files it changes:** account/AccountInboxPane.kt, AccountInboxViewModel.kt, network/ao3/inbox/AO3InboxRepository.kt
- **Shared files (touched by other areas too):** the Account tab shell (account/AccountScreen.kt); the Inbox unread badge used by Home and Account
- **Depends on:** none
- **Size:** M
- **Tests to add:** KudosTests/AO3InboxParseTests.swift, AO3InboxAccountTransitionTests.swift, AO3InboxPaginationFailureTests.swift, AO3InboxTimeLabelTests.swift; REGRESSION_TEST_MATRIX "Native Inbox"
- **Device-only checks:** Swipe feel and accidental-delete risk; screen-reader actions for the swipes.

- **ID:** WORK-9
- **Title:** Series page: subscribe, preserve, remove works, cached banner
- **Scope:** Add Subscribe / Unsubscribe for a series. The write reuses WORK-1's `want`-based toggle with `subscribable_type=Series`, and Unsubscribe asks first ("You will stop receiving email updates for this series on AO3."). Add Preserve (download every work to Want to Read, skipping ones already saved, paced as series preservation), Remove Works for owners, and the "Showing cached AO3 data" banner. Use iOS's "…" order: Mature, Select, Reorder, Edit Series, Remove Works, Open on AO3.
- **iOS reference files:** Features/Authors/AO3SeriesDetailView.swift, Services/AO3WriteActions.swift `toggleSubscribe(seriesID:)`, ReadingQueueService `preserveSeries` (names only)
- **Android files it changes:** app/SeriesWorksScreen.kt, network/ao3/series/AO3SeriesRepository.kt, network/ao3/writes/AO3WriteRepository.kt
- **Shared files (touched by other areas too):** library/SeriesPreservation.kt and works/DownloadQueue.kt (queues group); Saved Series storage if subscribe affects the weekly check
- **Depends on:** WORK-1
- **Size:** M
- **Tests to add:** port KudosTests/AO3SeriesSubscribeTests.swift, AO3SeriesHeaderTests.swift, SavedSeriesTests.swift; REGRESSION_TEST_MATRIX "Queues" (series preservation accounting), "Write actions"
- **Device-only checks:** Preserve a 10-work series and check the spacing between downloads and cancellation when leaving the screen.

- **ID:** WORK-10
- **Title:** Subscriptions destination: Following and Tidy up
- **Scope:** Add the Subscriptions screen with Following (works under "Still going" / "Finished", then series and authors), Load more per kind, Unfollow, and Tidy up. Requests follow the policy: one paced authenticated page of `?type=series`, then one of `?type=users`, later pages only from Load more, and a page without `dl.subscription.index.group` treated as parser drift. Add the local Tags tab to the account Subscriptions list, and match the iOS list titles ("Bookmarks", "History", "Subscriptions").
- **iOS reference files:** Features/Subscriptions/SubscriptionsView.swift, FollowingListView.swift, FollowedListPages.swift, SubscriptionsBoardParts.swift, Features/Bookmarks/AO3NamedSubscriptionsList.swift, Services/AO3Client+Subscriptions.swift
- **Android files it changes:** new subscriptions/ package (screen and view model), account/AccountWorksListScreen.kt, account/AccountListType.kt, network/ao3/account/AO3NamedSubscriptions.kt
- **Shared files (touched by other areas too):** navigation routes (app/Routes.kt, AppNavHost.kt); Home's Subscriptions section and its See All (home/, A-HOME-2); theme subject colours by kind (work red, series blue, author purple, tag green)
- **Depends on:** WORK-1
- **Size:** L
- **Tests to add:** KudosTests/FollowedListLoadTests.swift, AO3NamedSubscriptionsParseTests.swift, AO3SubscriptionsParseTests.swift, SubscriptionIndexDriftTests.swift, SubscriptionsBoardCopyTests.swift, SubscriptionsRebuildTests.swift, AO3SubscriptionsScreenTests.swift, AO3SubscriptionsRefineTests.swift; REGRESSION_TEST_MATRIX "AO3 parsing"
- **Device-only checks:** Load more with a real account that follows more than 20 series; behaviour when switching accounts while a page loads.

- **ID:** WORK-11
- **Title:** Followed tags
- **Scope:** Let the reader follow a tag locally from a tag or single-fandom works page, with the Follow Tag / Followed Tag sheet (Show new works on Home, Complete works only, Hide works rated Explicit, Unfollow). Add the Tags list with Mark Seen. Feed checks follow the policy: anonymous `GET /tags/:id/feed.atom` with no cookie, sequential, at least 3 s apart, `feature=followed-tag-feeds`, at most once per tag per 6 h, only while Subscriptions or Home is visible, at most 20 tags, the pass stops on 429/403/5xx/maintenance, and nothing ever runs in the background.
- **iOS reference files:** Features/Subscriptions/FollowTagSheet.swift, FollowedTagsListView.swift, Services/FollowedTagChecks.swift, FollowedTagUpdateStore.swift, AO3Client+TagFeed.swift
- **Android files it changes:** new followed-tags store and checker, browse/ tag works screens (Follow entry point), home/ (Home rows), network/ao3 (feed client)
- **Shared files (touched by other areas too):** Room entity, schema and migration for followed tags (data/local/); backup format key for followed tags (backup/BackupManifest.kt, BackupMappers.kt, BackupMergeService.kt); the UA feature tag from WORK-15
- **Depends on:** WORK-10, WORK-15
- **Size:** L
- **Tests to add:** KudosTests/FollowedTagFeedParserTests.swift, FollowedTagChecksTests.swift, FollowedTagBackupTests.swift; REGRESSION_TEST_MATRIX "Followed tags (T-464)"
- **Device-only checks:** Check that no request is made while the app is in the background (proxy), and the Home rows look right with feed results.

- **ID:** WORK-15
- **Title:** Network core for automated reads: rolling budget and feature-tagged User-Agent
- **Scope:** Add iOS's rolling budget (at most 40 request starts in any 60 s, waiting for the oldest start to leave the window) to `AO3RequestCoordinator`. Add `AO3UserAgent.value(feature)`, which appends the feature token inside the KudosReader comment, single-sourced as iOS does.
- **iOS reference files:** Services/AO3Client+Budget.swift, Services/AO3AuthService.swift (`userAgent(feature:)`, `AO3AutomatedFeature`)
- **Android files it changes:** network/ao3/AO3RequestCoordinator.kt, AO3UserAgent.kt, AO3Client.kt (`buildRequest`), AO3NetworkConfig.kt
- **Shared files (touched by other areas too):** every AO3 caller (all groups). Coordinate with the networking/search group, which may list the same package.
- **Depends on:** none
- **Size:** S
- **Tests to add:** budget window tests modelled on the iOS budget tests in KudosTests (names only); a UA string test; REGRESSION_TEST_MATRIX "Write actions" (pacing)
- **Device-only checks:** none beyond the unit tests.

- **ID:** WORK-12
- **Title:** Subscriptions scan, Waiting list and Update sources
- **Scope:** A user-started scan (Cold Start's Start, Sources › Scan AO3, Waiting › Check N) that reads the reader's `?type=works` list and checks due follows through a batched authenticated `/works/search` (25 ids per request, `feature=update-search`), with one-page fallback. It uses a one-slot coordinator and the preservation pause, owns its own Retry-After handling (stops after three waits), stops on maintenance, 403 or drift, and keeps a device-local snapshot. Add the Waiting list ("Ready to read") and the app-wide scan banner. Add the Update sources page with mail shown as not connected until WORK-13.
- **iOS reference files:** Services/SubscriptionScanService.swift, SubscriptionScanStore.swift, SubscriptionScanModels.swift, AO3WorkUpdateSearch.swift, Features/Subscriptions/ColdStartScanView.swift, WaitingListView.swift, SubscriptionScanBanner.swift, UpdateSourcesView.swift
- **Android files it changes:** new scan service and store, the subscriptions/ package from WORK-10, network/ao3 search client, works/WorkUpdateChecker.kt (shares batched search)
- **Shared files (touched by other areas too):** Room or DataStore for the scan snapshot (device-local, not in backup); Home's Waiting and New Chapters rows (home/); WorkUpdateChecker (library/home groups)
- **Depends on:** WORK-10, WORK-15
- **Size:** XL
- **Tests to add:** KudosTests/SubscriptionScanTests.swift, AO3WorkUpdateSearchScanTests.swift, SubscriptionSnapshotTests.swift, SubscriptionWatermarkTests.swift, ColdStartScanViewTests.swift, WaitingGutterClockTests.swift, HomeSubscriptionsTests.swift; REGRESSION_TEST_MATRIX "Subscriptions scan"
- **Device-only checks:** A full scan on a real account with more than 100 follows: total time, the banner after leaving the screen, cancellation, and behaviour on a 429.

- **ID:** WORK-13
- **Title:** Mail-led updates and New to you (owner decision first)
- **Scope:** Connect a mail source (device-only credentials), read AO3 notification mail through `kudos-mail-core`, show mail-led Waiting by day, and offer the New to you deck (Save / Not for me / Next, with mature works hidden or blurred by privacy settings). This needs an Android binding of the first-party Rust crate (AGPL, as the app) and a review of that crate's dependencies' licenses.
- **iOS reference files:** Services/MailSubscriptionDriver.swift, MailCredentialsVault.swift, SubscriptionUpdateStore.swift, Features/Subscriptions/NewToYouCardsView.swift, NewToYouDeck.swift, SubscriptionUpdate.swift, UpdateSourcesView.swift; kudos-mail-core/
- **Android files it changes:** new mail module (JNI binding), subscriptions/ package, settings/ (Connect Mail)
- **Shared files (touched by other areas too):** Keystore-backed credential storage (auth/); privacy blur components (ui/, library/LibraryPrivacy.kt); backup exclusions for credentials
- **Depends on:** WORK-12
- **Size:** XL
- **Tests to add:** KudosTests/MailSubscriptionDriverTests.swift, NewToYouTests.swift, SubscriptionUpdateTests.swift; REGRESSION_TEST_MATRIX "Mail-backed subscriptions", "New to you (mail)", "Privacy — blur"
- **Device-only checks:** Real IMAP accounts (Gmail app password, iCloud); credentials survive an app update and are excluded from backups.

- **ID:** WORK-14
- **Title:** Own-profile extras: Drafts segment, Posting as, Stats
- **Scope:** On the reader's own profile, add the Works · N / Series · N / Drafts · N segment control, the "Posting as <pseud>" line above the counts, and a Stats menu item opening the stats destination, as iOS board 41 has them.
- **iOS reference files:** Features/Authors/YourWorksSegment.swift, AuthorProfileView.swift (`accountHeader`, `isShowingStats`)
- **Android files it changes:** author/AuthorProfileScreen.kt, author/AuthorProfileComponents.kt
- **Shared files (touched by other areas too):** account/WritingDraftsScreen.kt and the stats screen (writing group)
- **Depends on:** none
- **Size:** S
- **Tests to add:** KudosTests/AO3AuthorProfileTests.swift, AO3AuthorProfileOverviewTests.swift; REGRESSION_TEST_MATRIX "Native author profiles"
- **Device-only checks:** Segment layout at the largest text size.

#### Method

Read the iOS Features/WorkDetail, Comments, Bookmarks, Subscriptions and Authors folders (outlines and user-facing strings), the iOS Inbox views under Features/Account, and the iOS write services (AO3WriteActions.swift; comment and inbox actions by function list). On Android I read WorkDetailScreen.kt and its detail/ files, comments/, author/, account/ (works lists and Inbox), app/SeriesWorksScreen.kt and the network layer (AO3Client, coordinator, retry policy, write repository, comment repository and cache, page cache). I checked docs/AO3_NETWORKING_POLICY.md (iOS tip) and the A-511, A-COM-1 and A-509 rows in TASKS.md. Not checked: the visual layout of any screen, the parser selector details, the reader-side comment and kudos entry points beyond their names, and the licenses of the mail crate's dependencies (no offline source). No build or tests were run.

### Search, Browse and Challenges

iOS paths are relative to `kudos-ao3-reader/`. Android paths are relative to `android/app/src/main/java/io/github/cidy02/kudos/`. "AO3 read" means a GET to AO3. Task ids T-xxx are in the iOS `TASKS.md`; A-xxx are in the Android branch `TASKS.md`.

A-512a (Android, landed 2026-11-29) brought over the range line, Rank Top 100 in the overflow menu with its status line, the fixed pager, iOS result rows and labelled stats. Checked against the current iOS code, those parts still match. The follow-ups the row lists are still open on Android: the Filter button's spoken label, T-512b (Insights facets, last-visit divider, pseud bylines) and Rank Top 100 fetching (owner decision). iOS has since landed T-520 (ranking fixes), T-525/T-526 (queue swipe, Find More), T-538 (Reader Response sheet), T-601/T-631/T-636 (Search board polish), T-630/T-634 (Blur privacy in Browse and Search), T-605/T-611 (Duo two-column) and T-665 (fandom-scoped autocomplete). Android has none of these.

The specs `docs/android-port/specs/search.md`, `browse.md`, `challenges.md` and `ao3-collections.md` are stale. They list Android screens as missing that now exist (fandom list, tag works, all nine challenge screens).

#### Feature and screen table

| iOS feature / screen | iOS files | Android files | State | What differs |
|---|---|---|---|---|
| Search idle state: prompt, Saved Searches list | Features/Search/SearchView.swift | search/SearchScreen.kt (`SearchPrompt`, `SavedSearchesList`) | Partial | iOS rows have an icon tile, a two-line name and filter summary, a count line, an "N new" badge driven by `queueLinks`, and an Edit/Done mode. Android rows are one line plus a subtitle, with no tile, badge or Edit button; delete is swipe or long-press. |
| Saved search model | Models (SavedSearch with `lastOpenedAt`, `queueLinks` / QueueSavedSearchLink) | data/local/entity/SavedSearchEntity.kt, search/SavedSearchRepository.kt | Partial | Android stores only id, name, dateAdded and filtersJson. There is no last-opened time and no link to a queue, so no "new since" badge is possible. |
| Search local results: "Archive of Our Own", "In your library" with count, chips "Your tags, collections, fandoms", "Fandoms on AO3" | Features/Search/SearchLocalResultsList.swift, SearchLocalChipsView.swift, SearchCombinedResultsLogic.swift | search/SearchScreen.kt (`LocalMatchesList`), search/SearchLocalMatches.kt | Partial | Android keeps the older separate sections ("In Your Library", "Fandoms in Your Library", "Fandoms on AO3", "Your Tags", "Collections"). It has no chips section, and a tag tap does not route to the Library filter as iOS `router.filterLibrary` does. |
| Search local matches under privacy Blur (T-634) | SearchLocalResultsList.swift, SearchCombinedResultsLogic.swift (`gate.worksExposingMetadata`) | search/SearchLocalMatches.kt (`computeSearchLocalMatches`), search/SearchViewModel.kt | Partial | `computeSearchLocalMatches` takes no privacy input. In Blur mode, covered works still match by title, summary and tags and so reveal what is hidden. Only Hide mode is applied (`hiddenWorks`). |
| AO3 results list, hero, range line, pager, labelled stats | SearchView.swift, SearchResultsHero.swift, SearchPaginationBar.swift, AO3WorkRow.swift | search/SearchScreen.kt, search/SearchResultsHero.kt, ui/components/KudosPaginationBar.kt, ui/components/SensitiveWorkRow.kt | Matches | Landed by A-512a. Go-to-page sheet with Nearby matches. The T-601/T-631 badge and wash details were not checked line by line. |
| Empty and error states | SearchView.swift | search/SearchScreen.kt (`SearchEmpty`, `SearchFailed`) | Matches | "No Results" and retry wording match. |
| Filter panel (Refine) | Features/Search/AO3FilterPanel.swift, SearchFilterPanelActions.swift, FilterRangeSlider.swift, FilterLanguagePicker.swift | search/SearchFilterSheet.kt, search/SearchFilterHelpers.kt, search/FilterRangeSlider.kt, search/FilterLanguagePicker.kt | Partial | Groups and fields match (Rating, Match, Warnings, Categories, Crossovers, Completion, Updated, Language, Tags, Title and creator, ranges). iOS pins a results bar with "Show N Works" and Save. Android puts "Save Search…" and "Close" rows at the bottom of the sheet, with Reset/Apply in the header. There is no docked or side-panel mode. |
| Sort By | Features/Search/SearchSortByView.swift | search/SearchSortByScreen.kt | Matches | |
| Ways to find (sort plus ranking entry points) | Features/Search/SearchWaysToFind.swift | search/SearchSortByScreen.kt, search/SearchRanking.kt | Matches | |
| Loaded-works ranking (rank the pages already loaded) | Features/Search/LoadedWorksRanking.swift | network/ao3/search/LoadedWorksRanking.kt, search/SearchRanking.kt | Partial | Android lacks the T-520 fixes. `isUnusual` uses `kudos > hits` (iOS needs kudos − 20 ≥ hits with hits ≥ 20, plus a bookmarks-to-kudos test). Kudos per 1,000 words has no 1,000-word floor. Momentum is absolute gain, not relative growth. Shrink is always weighted by hits (iOS weights saves and comments by kudos). Two subtitles differ ("Comments, replies included, ÷ kudos"; "Kudos ÷ max(words, 1,000) × 1,000; favours short works"). Android also stores the ranking inside the filters (see Android-only). |
| Quality signal chip and Reader Response sheet (T-538) | Features/Search/WorkSignal.swift, QualitySignalViews.swift, QualityResponseSheet.swift | ui/components/SensitiveWorkRow.kt | Missing | Android shows the signal as plain text. There is no tone chip and no sheet. |
| Rank Top 100 | Services/RankTop100.swift, SearchView.swift, NativeBrowseView.swift | search/SearchRanking.kt (`RankTopSearchPages`), search/SearchScreen.kt, browse/FandomWorksScreen.kt | Partial | iOS fetches pages 2–5 itself (at least 3 s apart, 10 pages per 10 minutes, 10-minute cache, 120 s to 24 h cooldown, User-Agent feature tag `rank-top-100`). Android ranks only pages already opened and tells the reader to "Open pages 1–N". It makes no new request. Fetching waits on an owner decision. |
| Tag picker and autocomplete in filters (T-665) | Features/Search/TagSelectField.swift (`TagPickerAutocompleteController`) | search/FilterTagPicker.kt, search/TagSuggestField.kt, network/ao3/search/AO3TagAutocompleteRepository.kt | Partial | iOS: at least 2 characters, 300 ms debounce, scoped to the chosen fandom for characters and relationships, popular tags on open, no free text. Android: `FilterTagPicker` calls autocomplete with `minimumTermLength = 1`, never scoped (`/autocomplete/<kind>?term=` only), and allows free comma-separated entry plus library suggestions. Popular tags (page 1 of `/tags/<fandom>/works`) match. |
| Save Search sheet | Features/Search/SaveSearchSheet.swift | search/SaveSearchSheet.kt | Partial | iOS has a context header ("AO3 Search"), "This search" chips and a "Search name" field. Android uses the older layout with "What gets saved" and explanation lines ("Only the choices you changed are saved."). |
| Tag drill-down, filter history, back-out | SearchView.swift (`filterHistory`, `activeSavedSearch`) | search/SearchViewModel.kt, search/SearchTagRequest.kt | Matches | |
| Select mode, Expand/Collapse All Cards, Show Summaries | SearchView.swift, UIComponents/RemoteWorkSelection.swift | search/SearchScreen.kt (More menu), ui/components/RemoteWorkSelection.kt | Matches | |
| Swipe a result into a queue with undo toast and "In <queue>" origin (T-525) | UIComponents/RemoteWorkSelection.swift, SearchView.swift | ui/components/RemoteWorkSelection.kt | Missing | Android result rows in Search and Browse have no swipe quick-add. Batch add from Select mode exists. |
| Find More (T-526) | SearchView.swift, NativeBrowseView.swift | — | Missing | |
| Duo / wide two-column results and docked filters (T-605, T-611) | Features/Search/SearchUprightDuoResults.swift, AO3FilterPanel.swift | — | Missing | Android has no two-pane layout for Search or Browse. |
| Filter button spoken label | UIComponents (Filter button: label "Filter", value "N active") | ui/subject/SubjectComponents.kt (`FilterButton`) | Partial | Android reads "Filter, N active" as one label. Listed as an A-512a follow-up. |
| Browse root: categories board | Features/Search/MediaBrowserView.swift, Features/Browse/BrowseBoardCopy.swift | browse/BrowseScreen.kt, browse/BrowseCategoryPanels.kt, browse/BrowseUi.kt | Partial | iOS (Board 13) is a two-column masonry of solid colour cards under a "Categories" heading, with a globe toolbar button "AO3 website". Android uses full-width tinted panel rows, no heading and no globe button. |
| Browse root refresh | MediaBrowserView.swift (`invalidateCachedResponses`, then `catalog.refresh`) | browse/BrowseScreen.kt (`loadNow()`) | Partial | iOS pull-to-refresh drops cached responses, lifts the maintenance hold and bypasses the 7-day catalog staleness. Android's pull-to-refresh does neither, so it may show the same cached data. The fandom list's refresh does bypass (`bypassCache = true`). |
| Jump Back In and category stats | Features/Search/MediaBrowserJumpBackIn.swift | browse/BrowseScreen.kt, browse/BrowseLocalIndicators.kt | Matches | Content matches. See the Blur row below. |
| Browse under privacy Blur (T-630) | MediaBrowserView.swift, MediaBrowserJumpBackIn.swift (`gate.worksExposingMetadata`) | browse/BrowseScreen.kt (`rememberShownWorks` → `LibraryPrivacy.withoutHidden`) | Partial | Android filters works only in Hide mode. In Blur, covered works feed Jump Back In and the local indicators. |
| Fandom catalog and cache | Features/Search/FandomCatalog.swift, FandomCatalogCache.swift | network/ao3/browse/AO3BrowseRepository.kt, network/ao3/browse/FandomCatalogCache.kt | Matches | Both keep 7 days. Android adds `Semaphore(2)` prefetch in BrowseScreen. |
| Fandom list (letter index, sort rail, search, filter sheet) | Features/Search/FandomListView.swift, FandomListFilterSheet.swift | browse/FandomListScreen.kt, browse/FandomListChrome.kt | Partial | Index, sort rail and filter sheet strings match. iOS pins a "Favourites" section, indexed "★". Android has none. |
| Fandom families, umbrellas, display names | Features/Search/FandomFamily.swift, FandomFamilyRows.swift, FandomUmbrellas.swift, FandomDisplayExceptions.swift | browse/FandomFamily.kt, browse/FandomUmbrellas.kt, browse/FandomDisplayExceptions.kt, browse/FandomDisplayName.kt | Matches | |
| Family union search (`filter_ids:(A OR B)`, fallback to `fandom_names` intersection) | Services (AO3FandomUnion) | network/ao3/search/AO3FandomUnion.kt, AO3BrowseRepository.kt (`worksForFandoms`) | Matches | Both are all-or-nothing on ID resolution. Android resolves IDs one after another and keeps a 128-entry cache. |
| Fandom works and tag works pages | Features/Browse/NativeBrowseView.swift (`FandomWorksView`, `TagWorksView`) | browse/FandomWorksScreen.kt, network/ao3/search/AO3SearchRepository.kt (`searchTagWorks`) | Partial | Shared: Select, local Rank Top 100, empty states. Missing on Android: Follow Tag (`FollowTagSheet`), Insights facets row, "New since your last visit" divider, learned TagAlias. Android reads these pages anonymously even when signed in. iOS uses an authenticated request, so restricted works show. |
| Insights facets row (T-512b) | Features/Browse/InsightsRow.swift | — | Missing | |
| New since last visit divider (T-512b) | Features/Browse/NewSinceLastVisit.swift | browse/FandomVisits.kt (watermark only) | Partial | Android records `lastVisitedAt` but draws no divider. |
| In-app AO3 web browser | Features/Browse/BrowseView.swift (`AO3WebBrowserView`), WebBrowser.swift | web/AO3WebViewFallbackScreen.kt | Partial | Android has Back, Done, address field and Add Bookmark, plus EPUB capture (Android-only). It lacks Forward and Open in browser. |
| Search by pasted AO3 URL | — | search/SearchUrlEntry.kt | Android-only | See below. |
| Challenge hub: Challenge Settings (rows Items, Prompts or Sign-ups, Assignments, Maintainers, Moderation; ••• menu with Collection Settings, Run Matching on AO3, Open on AO3; Schedule card) | Features/Challenges/ChallengeSettingsView.swift, ChallengeBoardStyle.swift | account/AO3ChallengeSettingsScreen.kt, AO3ChallengeSettingsState.kt | Partial | Android predates T-507. It has old rows (Edit settings, Prompts per sign-up, tag sets, Sign-ups, Assignments, Defaults and pinch hits, Run matching "Opens AO3"). No hub rows for Items, Maintainers or Moderation and no ••• menu. Spinner "Loading …" instead of the T-607 skeleton. |
| Challenge settings edit (General Sign-up Instructions card, Save and Reveal, Open/Closed) | Features/Challenges/ChallengeSettingsEditView.swift, ChallengeSettingsEditSections.swift | account/AO3ChallengeSettingsEditScreen.kt, AO3ChallengeSettingsEditState.kt | Partial | Fields exist (including `signup_instructions_general`). Layout and copy are pre-T-507. |
| Challenge sign-ups list | Features/Challenges/ChallengeSignUpsView.swift | account/AO3ChallengeSignUpsScreen.kt, AO3ChallengeSignUpsState.kt | Partial | Pre-T-507 layout. Android runs the assignment match join only for a closed gift exchange; iOS runs it on every load (see Possible iOS bugs). |
| Challenge sign-up form (per-kind tag fields, pseud, prompt notes, Withdraw Sign-Up) | Features/Challenges/ChallengeSignUpView.swift, PromptTagsEditorView.swift | account/AO3ChallengeSignUpScreen.kt, AO3ChallengeSignUpState.kt | Partial | Android has one comma-separated "Tags" editor per prompt and "Any Fandom". There are no separate Fandoms, Characters, Relationships and Additional tags fields, no pseud choice and no "Prompt notes" heading. |
| Challenge assignments (Delivered, Late, Defaulted, Posted badges; "To go"; "Recently posted") | Features/Challenges/ChallengeAssignmentsView.swift | account/AO3ChallengeAssignmentsScreen.kt, AO3ChallengeAssignmentsState.kt | Partial | Data matches. Badge and section wording and layout are pre-T-507. |
| Prompt meme (Claimed, Unclaimed, Yours filters) | Features/Challenges/PromptMemeView.swift | account/AO3PromptMemeScreen.kt, AO3PromptMemeState.kt | Partial | Filters exist. Board layout and copy are pre-T-507. |
| Tag set ("Nomination limits", per-kind "… per person", "Allowed", "To review") | Features/Challenges/TagSetView.swift | account/AO3TagSetScreen.kt, AO3TagSetState.kt | Partial | No "Nomination limits" block and no per-kind add fields. |
| Collection moderation (stat strip Waiting/Requests/Maintainers; chip rail Waiting/Approved/Rejected; Approve, Reject, Message creator; membership Accept/Decline; Reveal and anonymity) | Features/Challenges/CollectionModerationView.swift | account/AO3CollectionModerationScreen.kt, AO3CollectionModerationState.kt | Partial | Actions exist. Android has a "Recently decided" row and a pager instead of the stat strip and chip rail. |
| Collection maintainers (Members, Invited, Invite As, Send invitation) | Features/Challenges/CollectionMaintainersView.swift | account/AO3CollectionMaintainersScreen.kt, AO3CollectionMaintainersState.kt | Partial | Function exists. Layout and copy are pre-T-507. |
| Challenge board style (copy helpers, colours, section headers, context card, loading skeletons) | Features/Challenges/ChallengeBoardStyle.swift | — | Missing | There is no Android equivalent. iOS Account collection views also use it. |
| AO3 collections list, detail, items, form | Features/Account (collection views) | account/AO3CollectionsScreen.kt, AO3CollectionDetailScreen.kt, AO3CollectionItemsScreen.kt, AO3CollectionFormScreen.kt | (names only) | These live in iOS Features/Account, outside this group. Only their shared use of ChallengeBoardStyle is noted here. |

#### Possible iOS bugs

1. `Features/Challenges/ChallengeSignUpsView.swift` `loadSignUps(resetPage:)` calls `loadSchedule()` and then `loadAssignments()` on every load and every refresh. `loadAssignments` calls `allChallengeAssignments`, which walks every page of the Complete, Open and Defaults lists. It does this even while sign-ups are open, and even when the reader cannot see the owner-only assignment pages, so a refresh can cost many AO3 reads for nothing. Android (`account/AO3ChallengeSignUpsState.kt`) only runs the join for a gift exchange whose sign-ups are closed. Related: the Android policy copy has a "Challenge sign-up match joins" row; the iOS `docs/AO3_NETWORKING_POLICY.md` has no such row, so this traffic is not covered by the policy.

#### Android-only features

- Search kept across process death (`KeptSearch` in search/SearchScreen.kt). Harmless; iOS restores differently.
- Open a pasted AO3 URL from Search (search/SearchUrlEntry.kt).
- Free-text tag entry and library tag suggestions in the filter tag picker (search/FilterTagPicker.kt). iOS deliberately allows only canonical choices because a wrongly cased name makes a duplicate filter. This is a risk, not a plus.
- Swipe-to-delete on saved searches.
- Ranking settings saved inside the filters: `SearchFiltersCodec` writes `loadedWorksRank`, `loadedWorksRankOrder`, `ranksCautiously`, `setsAsideUnusual` and `showsSignal` into saved-search and backup JSON when not default. iOS keeps the ranking per session and ignores these keys on decode, so the formats stay compatible, but the behaviour differs.
- EPUB capture from the web fallback ("Saved “x” to Library").
- Separate "Your Tags" and "Collections" sections in local matches (iOS merged them into chips).

#### Dependencies and licenses

- iOS: SwiftSoup 2.13.5 (MIT), listed in `Legal/ThirdPartyNotices.txt`. No other third-party code in this area.
- Android: Jsoup 1.22.2 (MIT), OkHttp 5.4.0 (Apache-2.0), kotlinx-serialization-json (Apache-2.0). Readium Kotlin Toolkit (BSD-3) appears in the About screen but is not used in this area.
- The Android About screen lists Jsoup, Readium and ao3_api only. OkHttp and kotlinx.serialization have no notice. Apache-2.0 asks for the licence text and any NOTICE to be shipped.
- No copyleft dependency found in this area.

#### Networking policy mismatches (request and parsing layers)

The iOS `docs/AO3_NETWORKING_POLICY.md` (80 lines) is newer than the Android branch copy (57 lines). Rows only iOS has: User-Agent feature tags, the rolling budget of 40 request starts per 60 s (`Services/AO3Client+Budget.swift`), the maintenance-page hold, Rank Top 100, tag autocomplete T-665, batched update search T-660, queue sources, saved series, followed tags, hit counts, robots.txt. Rows only Android's copy has: AO3 Preferences help, reading-history writes, challenge sign-up match joins.

Android code compared with the iOS policy:
- No rolling 40-per-60 s budget. `network/ao3/AO3RequestCoordinator.kt` has 3 slots, 600 ms between starts and a 60 s maintenance hold. Shared network core.
- No User-Agent feature tag (`network/ao3/AO3UserAgent.kt` is the iOS base string only). Needed before Rank Top 100 fetching is ported.
- No HTTP cache for search or browse. iOS `Services/AO3Client.swift` uses a URLCache (8 MB memory) that honours AO3's `max-age=600` on `/works/search`, so paging back is free. Android re-fetches. `AO3PageCache` exists but serves only series, inbox and author pages.
- Pull-to-refresh on Browse never invalidates cached responses or lifts the maintenance hold.
- Tag autocomplete is never fandom-scoped and the Search picker starts at 1 character (policy T-665: at least 2 characters, at least 300 ms, scoped).
- Browse fandom and tag works are read anonymously when signed in (`AO3SearchRepository.searchTagWorks` uses `client.get`). Policy-neutral, but restricted works are missing.
- Any 418 counts as maintenance on Android. Not checked against the iOS detector in detail.
- Search URL parameters match iOS (`AO3SearchUrlBuilder.kt`), except warning and category IDs are ordered by enum order rather than by ID. AO3 accepts either; it only changes cache keys.
- Rank Top 100 makes no request on Android. This complies with the policy but is not at parity.

#### Work packages

- **ID:** FIND-1
- **Title:** Loaded-works ranking maths to T-520
- **Scope:** Port the T-520a–d fixes to `LoadedWorksRanking.kt`: the unusual-figures test, the 1,000-word floor, relative momentum with the earlier floor and "N of 40 seen before", and kudos-weighted shrink for saves and comments. Align the two subtitles. Keep the saved-filter keys for compatibility.
- **iOS reference files:** Features/Search/LoadedWorksRanking.swift, SearchWaysToFind.swift
- **Android files it changes:** network/ao3/search/LoadedWorksRanking.kt, search/SearchRanking.kt, search/SearchSortByScreen.kt
- **Shared files (touched by other areas too):** none
- **Depends on:** none
- **Size:** S
- **Tests to add:** port the cases in KudosTests LoadedWorksRankingTests into LoadedWorksRankingTest; REGRESSION_TEST_MATRIX "Search/index"
- **Device-only checks:** none

- **ID:** FIND-2
- **Title:** Quality signal chip and Reader Response sheet
- **Scope:** Replace the plain-text ranking signal on result rows with the iOS tone chip and add the Reader Response sheet (T-538). Uses FIND-1's figures.
- **iOS reference files:** Features/Search/WorkSignal.swift, QualitySignalViews.swift, QualityResponseSheet.swift
- **Android files it changes:** ui/components/SensitiveWorkRow.kt, new search/QualityResponseSheet.kt
- **Shared files (touched by other areas too):** ui/components/SensitiveWorkRow.kt (all remote work rows)
- **Depends on:** FIND-1
- **Size:** M
- **Tests to add:** QualitySignalsTests equivalents; REGRESSION_TEST_MATRIX "Search/index"
- **Device-only checks:** TalkBack reading of the chip; sheet at large font sizes

- **ID:** FIND-3
- **Title:** Fandom-scoped tag autocomplete and 2-character gate
- **Scope:** Add `character_in_fandom` and `relationship_in_fandom` scoping to `AO3TagAutocompleteRepository` when a fandom is chosen, and make `FilterTagPicker` use the 2-character minimum and 300 ms debounce. Decide (owner) whether free-text entry stays; if it stays, normalise casing against autocomplete results.
- **iOS reference files:** Features/Search/TagSelectField.swift, Services (AO3 tag autocomplete), docs/AO3_NETWORKING_POLICY.md T-665 row
- **Android files it changes:** network/ao3/search/AO3TagAutocompleteRepository.kt, search/FilterTagPicker.kt
- **Shared files (touched by other areas too):** none
- **Depends on:** none
- **Size:** S
- **Tests to add:** AO3TagAutocompleteTests, TagAutocompleteTests equivalents; REGRESSION_TEST_MATRIX "Networking politeness"
- **Device-only checks:** typing speed against the debounce on a slow phone

- **ID:** FIND-4
- **Title:** Authenticated Browse reads and refresh semantics
- **Scope:** Use the authenticated client for fandom and tag works when signed in, as Search already does. Make Browse root pull-to-refresh drop cached responses, lift the maintenance hold and bypass catalog staleness, as iOS does.
- **iOS reference files:** Features/Browse/NativeBrowseView.swift, Features/Search/MediaBrowserView.swift, Services/AO3Client.swift
- **Android files it changes:** network/ao3/search/AO3SearchRepository.kt, network/ao3/browse/AO3BrowseRepository.kt, browse/BrowseScreen.kt
- **Shared files (touched by other areas too):** network/ao3/AO3RequestCoordinator.kt (hold lift entry point)
- **Depends on:** none
- **Size:** S
- **Tests to add:** FandomWorksURLTests, FandomCatalogCacheTests equivalents; REGRESSION_TEST_MATRIX "AO3 parsing", "Networking politeness"
- **Device-only checks:** signed-in restricted works appear on a tag page

- **ID:** FIND-5
- **Title:** Privacy Blur in Search local matches and Browse
- **Scope:** Pass the privacy gate into `computeSearchLocalMatches` so covered works do not match by title, summary or tags in Blur (T-634). Apply the same rule to Browse Jump Back In and local indicators (T-630).
- **iOS reference files:** Features/Search/SearchLocalResultsList.swift, SearchCombinedResultsLogic.swift, MediaBrowserView.swift, MediaBrowserJumpBackIn.swift
- **Android files it changes:** search/SearchLocalMatches.kt, search/SearchViewModel.kt, browse/BrowseScreen.kt, browse/BrowseLocalIndicators.kt
- **Shared files (touched by other areas too):** library privacy helpers (LibraryPrivacy, shown-works helpers)
- **Depends on:** none
- **Size:** M
- **Tests to add:** SearchCombinedResultsLogicTests, BrowseAndWorkDetailRulesTests equivalents; REGRESSION_TEST_MATRIX "Privacy — blur"
- **Device-only checks:** Blur on, search a covered title, confirm no match

- **ID:** FIND-6
- **Title:** Search local results chips layout and saved-search rows
- **Scope:** Rebuild local results as iOS: "Archive of Our Own", "In your library" with count, one chips section for tags, collections and fandoms that routes to the Library filter, then "Fandoms on AO3". Redesign saved-search rows (icon tile, two lines, count, Edit mode). Add `lastOpenedAt` to SavedSearchEntity with a Room migration; the "N new" badge waits for queue links.
- **iOS reference files:** Features/Search/SearchLocalResultsList.swift, SearchLocalChipsView.swift, SearchView.swift
- **Android files it changes:** search/SearchScreen.kt, search/SearchLocalMatches.kt, search/SavedSearchRepository.kt, data/local/entity/SavedSearchEntity.kt
- **Shared files (touched by other areas too):** Room database and migrations, backup format, Library filter routing
- **Depends on:** FIND-5 (same files); queue-source work in the queues area for the badge
- **Size:** M
- **Tests to add:** SearchBoardCopyTests, SearchCombinedResultsLogicTests equivalents; REGRESSION_TEST_MATRIX "Search/index"
- **Device-only checks:** chip wrapping on narrow phones

- **ID:** FIND-7
- **Title:** Filter panel pinned results bar and Save Search sheet
- **Scope:** Add the pinned bar with "Show N Works" and Save to the filter sheet and drop the bottom Save and Close rows. Bring the Save Search sheet to the iOS layout ("AO3 Search" header, "This search" chips, "Search name").
- **iOS reference files:** Features/Search/AO3FilterPanel.swift, SearchFilterPanelActions.swift, SaveSearchSheet.swift
- **Android files it changes:** search/SearchFilterSheet.kt, search/SaveSearchSheet.kt
- **Shared files (touched by other areas too):** none
- **Depends on:** none
- **Size:** S
- **Tests to add:** SearchPanelRulesTests, FilterRegroupedTests, FilterSummaryLabelTests equivalents
- **Device-only checks:** bar stays above the keyboard and gesture bar

- **ID:** FIND-8
- **Title:** Filter button spoken label
- **Scope:** Split the FilterButton accessibility text into a label "Filter" and a state "N active", as iOS does. A-512a follow-up.
- **iOS reference files:** UIComponents (Filter button)
- **Android files it changes:** ui/subject/SubjectComponents.kt
- **Shared files (touched by other areas too):** ui/subject/SubjectComponents.kt (Library and other subject screens)
- **Depends on:** none
- **Size:** S
- **Tests to add:** none on iOS; a Compose semantics test
- **Device-only checks:** TalkBack reading

- **ID:** FIND-9
- **Title:** Browse root Board 13 masonry
- **Scope:** Replace the full-width category panels with the two-column masonry of solid colour cards, add the "Categories" heading and the globe "AO3 website" toolbar button.
- **iOS reference files:** Features/Search/MediaBrowserView.swift, Features/Browse/BrowseBoardCopy.swift
- **Android files it changes:** browse/BrowseScreen.kt, browse/BrowseCategoryPanels.kt, browse/BrowseUi.kt
- **Shared files (touched by other areas too):** theme tokens
- **Depends on:** FIND-4 (same screen)
- **Size:** M
- **Tests to add:** BrowseBoardCopyTests, BrowseCategoryCardPillTests equivalents
- **Device-only checks:** dark mode contrast; large font sizes

- **ID:** FIND-10
- **Title:** Fandom list Favourites section
- **Scope:** Pin a "Favourites" section at the top of the fandom list, indexed "★" in the letter index.
- **iOS reference files:** Features/Search/FandomListView.swift
- **Android files it changes:** browse/FandomListScreen.kt, browse/FandomListChrome.kt
- **Shared files (touched by other areas too):** none
- **Depends on:** none
- **Size:** S
- **Tests to add:** FandomIndexTests equivalent
- **Device-only checks:** index scrubbing to ★

- **ID:** FIND-11
- **Title:** Fandom and tag works: Insights facets, new-since divider, TagAlias (T-512b)
- **Scope:** Parse facets from the works page (as iOS `AO3Client.parseFacets`) and show the Insights row. Draw "↑ New since your last visit · <date>" from the existing FandomVisits watermark. Learn tag aliases from redirects. Pseud bylines need sign-in and can follow.
- **iOS reference files:** Features/Browse/InsightsRow.swift, NewSinceLastVisit.swift, NativeBrowseView.swift
- **Android files it changes:** browse/FandomWorksScreen.kt, browse/FandomVisits.kt, network/ao3/search/AO3SearchParser.kt
- **Shared files (touched by other areas too):** none
- **Depends on:** FIND-4
- **Size:** M
- **Tests to add:** T512bInsightsTests, TagAliasInsightsTests equivalents; REGRESSION_TEST_MATRIX "AO3 parsing"
- **Device-only checks:** none

- **ID:** FIND-12
- **Title:** Follow Tag from Browse
- **Scope:** Add the Follow Tag action and sheet on tag and fandom works pages, writing to the followed-tags feed.
- **iOS reference files:** Features/Browse/NativeBrowseView.swift (`FollowTagSheet`, `feedTagID`)
- **Android files it changes:** browse/FandomWorksScreen.kt
- **Shared files (touched by other areas too):** followed-tags model and feed (another area)
- **Depends on:** the followed-tags port in its own area
- **Size:** M
- **Tests to add:** REGRESSION_TEST_MATRIX "Followed tags (T-464)"
- **Device-only checks:** none

- **ID:** FIND-13
- **Title:** Search and Browse results into a queue; Find More
- **Scope:** Add the swipe quick-add to a queue with undo toast and "In <queue>" origin on remote rows (T-525). Add Find More (T-526).
- **iOS reference files:** UIComponents/RemoteWorkSelection.swift, Features/Search/SearchView.swift, Features/Browse/NativeBrowseView.swift
- **Android files it changes:** ui/components/RemoteWorkSelection.kt, search/SearchScreen.kt, browse/FandomWorksScreen.kt
- **Shared files (touched by other areas too):** queue repository and toasts (queues area)
- **Depends on:** queue-source work in the queues area
- **Size:** M–L
- **Tests to add:** REGRESSION_TEST_MATRIX "Multi-select batch actions"
- **Device-only checks:** swipe against the system back gesture

- **ID:** FIND-14
- **Title:** Rank Top 100 lookahead fetch
- **Scope:** Owner decision first. If approved, fetch pages 2–5 with the iOS limits (at least 3 s apart, 10 pages per 10 minutes, 10-minute cache, 120 s to 24 h cooldown) and the `rank-top-100` User-Agent tag.
- **iOS reference files:** Services/RankTop100.swift
- **Android files it changes:** search/SearchRanking.kt, search/SearchScreen.kt, browse/FandomWorksScreen.kt
- **Shared files (touched by other areas too):** network/ao3/AO3UserAgent.kt, network/ao3/AO3Client.kt, AO3RequestCoordinator.kt (feature tag and budget)
- **Depends on:** shared network work: User-Agent feature tags and the 40-per-60 s budget
- **Size:** M
- **Tests to add:** RankTop100Tests equivalent; REGRESSION_TEST_MATRIX "Networking politeness"
- **Device-only checks:** none (never test against the live site without the owner)

- **ID:** FIND-15
- **Title:** HTTP cache for search and browse reads
- **Scope:** Add an in-memory response cache that honours AO3's `max-age` for `/works/search` and tag works pages, keyed by viewer, matching iOS URLCache (memory only). Drop it on refresh and on sign-out.
- **iOS reference files:** Services/AO3Client.swift (`makeAnonymousSessionConfiguration`)
- **Android files it changes:** network/ao3/AO3Client.kt, network/ao3/search/AO3SearchRepository.kt
- **Shared files (touched by other areas too):** network/ao3/AO3Client.kt, auth sign-out path
- **Depends on:** FIND-4
- **Size:** M
- **Tests to add:** SearchPaginationTests equivalent; REGRESSION_TEST_MATRIX "Networking politeness"
- **Device-only checks:** none

- **ID:** FIND-16
- **Title:** Web fallback Forward and Open in browser
- **Scope:** Add Forward and Open in browser to the AO3 web view, keeping the Android EPUB capture.
- **iOS reference files:** Features/Browse/BrowseView.swift, WebBrowser.swift
- **Android files it changes:** web/AO3WebViewFallbackScreen.kt
- **Shared files (touched by other areas too):** web/AO3WebViewFallbackScreen.kt (opened from many places)
- **Depends on:** none
- **Size:** S
- **Tests to add:** BrowserNavigationVerdictTests, BrowserThemeTests equivalents
- **Device-only checks:** Open in browser with no browser installed

- **ID:** FIND-17
- **Title:** Duo and wide two-pane Search and Browse
- **Scope:** Two-column results and a docked filter panel on wide windows and foldables, as T-605/T-611. Low priority.
- **iOS reference files:** Features/Search/SearchUprightDuoResults.swift, AO3FilterPanel.swift
- **Android files it changes:** search/SearchScreen.kt, search/SearchFilterSheet.kt, browse/FandomWorksScreen.kt
- **Shared files (touched by other areas too):** app/Routes.kt, AppNavHost.kt, window-size helpers
- **Depends on:** FIND-7
- **Size:** L
- **Tests to add:** DuoLayoutSignalTests equivalent; REGRESSION_TEST_MATRIX "iOS wide layout (Duo6, T-611)"
- **Device-only checks:** foldable and tablet posture changes

- **ID:** FIND-18
- **Title:** Challenge board style and skeletons
- **Scope:** Port ChallengeBoardStyle (copy helpers, colours, section headers, context card) and the T-607 loading skeletons and undo toasts as a shared Compose file. All later challenge packages use it.
- **iOS reference files:** Features/Challenges/ChallengeBoardStyle.swift
- **Android files it changes:** new account/ChallengeBoardStyle.kt
- **Shared files (touched by other areas too):** AO3 collections screens (Account area), theme tokens
- **Depends on:** none
- **Size:** M
- **Tests to add:** ChallengesBoardCopyTests equivalent
- **Device-only checks:** dark mode

- **ID:** FIND-19
- **Title:** Collection moderation and maintainers to T-507
- **Scope:** Rebuild moderation with the stat strip and Waiting/Approved/Rejected chip rail, and bring maintainers to the iOS layout and copy.
- **iOS reference files:** Features/Challenges/CollectionModerationView.swift, CollectionMaintainersView.swift
- **Android files it changes:** account/AO3CollectionModerationScreen.kt, AO3CollectionModerationState.kt, AO3CollectionMaintainersScreen.kt
- **Shared files (touched by other areas too):** none
- **Depends on:** FIND-18
- **Size:** M
- **Tests to add:** CollectionModerationCopyTests equivalent; REGRESSION_TEST_MATRIX "Challenge bottom bars (I21 / T-456)"
- **Device-only checks:** none

- **ID:** FIND-20
- **Title:** Challenge settings hub and edit to T-507
- **Scope:** Turn Challenge Settings into the hub (Items, Prompts or Sign-ups, Assignments, Maintainers, Moderation; ••• menu; Schedule card) and restyle the edit form.
- **iOS reference files:** Features/Challenges/ChallengeSettingsView.swift, ChallengeSettingsEditView.swift, ChallengeSettingsEditSections.swift
- **Android files it changes:** account/AO3ChallengeSettingsScreen.kt, AO3ChallengeSettingsState.kt, AO3ChallengeSettingsEditScreen.kt
- **Shared files (touched by other areas too):** app/Routes.kt, AppNavHost.kt (hub links)
- **Depends on:** FIND-18
- **Size:** M
- **Tests to add:** AO3ChallengeFormTests, ChallengesBoardCopyTests equivalents
- **Device-only checks:** none

- **ID:** FIND-21
- **Title:** Challenge sign-up editor and tag set
- **Scope:** Replace the single "Tags" field with per-kind fields (Fandoms, Characters, Relationships, Additional tags), add the pseud choice and "Prompt notes". Add "Nomination limits" and per-kind add fields to the tag set screen.
- **iOS reference files:** Features/Challenges/ChallengeSignUpView.swift, PromptTagsEditorView.swift, TagSetView.swift
- **Android files it changes:** account/AO3ChallengeSignUpScreen.kt, AO3ChallengeSignUpState.kt, AO3TagSetScreen.kt, AO3TagSetState.kt
- **Shared files (touched by other areas too):** AO3 write repository (form posting)
- **Depends on:** FIND-18
- **Size:** M
- **Tests to add:** AO3ChallengeFormTests, AO3ChallengeWriteStubTests, AO3ChallengeParsingTests equivalents
- **Device-only checks:** none (writes must not be tested against the live site)

- **ID:** FIND-22
- **Title:** Sign-ups, assignments and prompt meme to T-507
- **Scope:** Restyle the sign-ups list, assignments (badges, "To go", "Recently posted") and prompt meme to the board style. Keep the Android gating of the match join.
- **iOS reference files:** Features/Challenges/ChallengeSignUpsView.swift, ChallengeAssignmentsView.swift, PromptMemeView.swift
- **Android files it changes:** account/AO3ChallengeSignUpsScreen.kt, AO3ChallengeAssignmentsScreen.kt, AO3PromptMemeScreen.kt
- **Shared files (touched by other areas too):** none
- **Depends on:** FIND-18
- **Size:** M
- **Tests to add:** PromptMemeFixtureTests, ChallengesBoardCopyTests equivalents
- **Device-only checks:** none

- **ID:** FIND-23
- **Title:** Third-party notices for OkHttp and kotlinx.serialization
- **Scope:** Add both Apache-2.0 notices to the About screen's licence list.
- **iOS reference files:** Legal/ThirdPartyNotices.txt
- **Android files it changes:** account/AboutScreen.kt
- **Shared files (touched by other areas too):** account/AboutScreen.kt (all areas)
- **Depends on:** none
- **Size:** S
- **Tests to add:** none
- **Device-only checks:** none

#### Method

Read every Swift file in Features/Search, Features/Browse and Features/Challenges plus the AO3 client, autocomplete and Rank Top 100 services, and the matching Android search/, browse/, account/ challenge and network/ao3 files, comparing logic, strings and request parameters directly. Compared both networking policy copies line by line, the A-512a and T-5xx/T-6xx rows in both TASKS.md files, and local git history (read only) for dates. No builds, no network, nothing changed.

### Account, settings, data and sync (DATA)

Paths: iOS relative to `kudos-ao3-reader/` (the app folder); Android relative to `android/app/src/main/java/io/github/cidy02/kudos/`; docs and tests relative to the repo root. Android = `android/redesign-parity` (Nov 29); A-SET-1, A-563, A-ORIG, A-541a (manifest pass-through, commit `38951110`) and A-573 (per-work cover choice) are landed there.

#### Feature and screen table

#### Settings hub and pages

| iOS feature / screen | iOS files | Android files | State | What differs |
|---|---|---|---|---|
| Settings hub: groups, order, icon tiles, values, search, Report a Bug under About | Settings/SettingsHubView.swift, Settings/SettingsRoute.swift | settings/SettingsHubScreen.kt, settings/SettingsScreen.kt | Partial | Groups, rows, tile colours and search terms match (A-SET-1). Missing: the iOS **Writing** section (Start Writing, Daily Writing Goal, Rich Text editor (beta) toggle, footer) below the groups. Android group titles use sentence case ("Downloads & storage", "Library & sync") where iOS uses "Downloads & Storage", "Library & Sync". |
| Appearance (theme, match reader, accent colour, custom theme, work symbols, lists, covers) | Settings/SettingsReadingPages.swift (`SettingsAppearancePage`) | settings/SettingsPages.kt (`SettingsAppearancePage`) | Partial | Landed by A-SET-1. iOS has an **Update Covers** button in Covers; Android has none. |
| Font | Settings/SettingsReadingPages.swift (`SettingsFontPage`) | settings/SettingsPages2.kt (`SettingsFontPage`, `ReaderFontSection`) | Matches | A-SET-1. |
| Reader | Settings/SettingsReadingPages.swift (`ReaderLayoutSection`) | settings/SettingsPages.kt (`SettingsReaderPage`) | Partial (names only) | Rows exist (Paged/Scrolled, two-page spread, keep screen awake). Not in A-SET-1's list; the reader area should compare row by row. |
| Listening | Settings/SettingsReadingPages.swift (`ReaderSpeechSettingsSection`) | settings/SettingsListeningPage.kt, ListeningSpeechSettings.kt, PronunciationSettings.kt | Partial (names only) | Owned by the reader/TTS area. |
| Storage (Downloads): keep works you read, download on subscribe, storage used, queue storage | Settings/SettingsStoragePages.swift, Settings/StorageUsedRow.swift | settings/SettingsPages.kt (`SettingsDownloadsPage`), settings/LocalDataFootprint.kt, settings/QueueStorageScreen.kt | Matches | A-SET-1. |
| Preservation (check availability, last checked, footer) | Settings/SettingsStoragePages.swift, Features/Account/AvailabilitySweepView.swift | settings/SettingsPages2.kt (`SettingsPreservationPage`), settings/AvailabilitySweepScreen.kt | Partial | Android row reads "Check what's still on AO3" / "Works that leave AO3"; iOS "Check Availability". |
| Reading Queues (auto-preserve series, threshold) | Settings/SettingsStoragePages.swift | settings/SettingsPages2.kt (`SettingsReadingQueuesPageWrapper`, `SeriesLimitStepper`) | Partial | iOS **Add Saved Works to Want to Read** migration row is missing on Android. |
| Library (Edit Shelves, show zero counts, confirm before deleting, Recently Deleted window, work lists, Check saved series weekly) | Settings/SettingsStoragePages.swift | settings/SettingsPages2.kt (`SettingsLibraryPage`) | Partial | iOS **Check saved series weekly** toggle is missing (Android has no `SavedSeries` model, see DATA-3). |
| Import (Files) | Settings/SettingsImportPage.swift | settings/SettingsPages2.kt (`SettingsImportPage`) | Matches | A-SET-1. Converters belong to the import area. |
| Backup page: Export Backup…, Import Backup…, footer, Sync Folder summary row | Settings/SettingsBackupPage.swift | backup/BackupScreen.kt | Partial | Android adds "Reset settings to defaults" and a Pairing card on this page; iOS shows devices only on Sync Folder. iOS footer ("A .kudosbackup holds your works…") not checked word for word on Android. A-SET-1 left this page. |
| Restore sheet: contents card, Merge with This Library / Replace This Library mode rows, one Restore button, Replace step with preview, pause sync, undo copy | Settings/BackupImportSheet.swift, Settings/SettingsView.swift (replace confirm, `PreReplaceBackupNaming`) | backup/BackupScreen.kt (`ImportBackupDialog`, `ImportBackupChoices`), backup/PreReplaceSafetyCopy.kt, backup/KudosSafetyDocumentsProvider.kt | Partial | Android: a dialog with "Merge" and "Replace Library…" action rows instead of the selectable mode rows plus Restore button; the Replace step (far-fewer-works warning, Remove N works, Pause Library Sync, undo-copy note) matches in content. |
| Sync Folder page: status heading, Auto Sync, Sync Now, Sync Details (pending label, last run detail view), Change Folder, Remove This <device> from Sync, Choose Sync Folder, preparing/syncing row, Library metadata section, footer | Settings/SettingsSyncFolderPage.swift | settings/SettingsPages2.kt (`SettingsFolderSyncPage`) | Partial | Android: Metadata and Folder rows, Auto Sync, Sync Now, Change Folder, **Disconnect** (iOS "Remove This iPhone from Sync" with detail line), Last Checked / Last Synced rows instead of the **Sync Details** destination (`FolderSyncDetailsView`). Footer copy differs ("Kudos stores your library data, including reading history…" vs iOS "Kudos keeps a copy of your library in this folder…"). |
| Devices and pairing: own key, QR, Copy Key, trusted devices (rename, undo trust, revoke with reason), scan, paste | Settings/PairingSheet.swift (`TombstoneTrustSettingsSection`, `PairingSheet`, `RevokeDeviceSheet`, `QRScannerSheet`) | backup/PairingSheet.kt (`PairingCard`, `PairingSheetContent`, `RevokeDeviceDialog`), backup/QrCodeGenerator.kt, backup/PairingKeyCodec.kt, backup/KeyRevocationService.kt, backup/TombstoneTrustStore.kt | Partial | By decision Android never scans (QR display plus "Advanced: paste a key manually"). No automatic same-account trust (iOS trusts devices on the same Apple account through Keychain sync). Two Android devices can pair only by paste. |
| AO3 Account settings page: avatar initial, "Logged in as …", session subtitle, AO3 Preferences row, Log Out, Log In to AO3…, restoring skeleton, notice footer | Settings/SettingsAccountPages.swift (`SettingsAccountPage`, `AO3AccountSettingsSection`) | settings/SettingsPages2.kt (`SettingsAccountPage`) | Partial | Android shows an older "Signed In" green-check row with the username as value; no avatar, no session subtitle, **no AO3 Preferences row**, "Checking AO3 session…" text instead of a skeleton. |
| Privacy settings page: hide mature content, Hide/Blur, biometric, **Data on this device panel** (Browse cache, Reading history, Reading positions, Downloads of finished works, each with a confirm), link to Privacy and Local Data | Settings/SettingsAccountPages.swift (`SettingsPrivacyPage`), Settings/LocalDataClearDialogs.swift | settings/SettingsPages2.kt (`SettingsPrivacySettingsPage`) | Partial | Android has the toggles and the link only; the four clear rows are not on this page (they exist on Privacy and Local Data). Link label "Privacy & Local Data" vs iOS "Privacy and Local Data". |
| Privacy and Local Data (1ac): promise panel, stored on this device figures, Read Aloud downloads, AO3 session, clear actions with confirms, pull to re-measure | Features/Account/PrivacyDataView.swift, Settings/LocalDataClearDialogs.swift, Services/LocalDataClearing.swift, Services/LocalDataFootprint.swift | settings/PrivacyDataScreen.kt, settings/LocalDataFootprint.kt | Partial | Content and confirms match. Section titles use sentence case on Android ("Stored on this device", "Read Aloud downloads", "AO3 session") vs iOS Title Case. Android adds a "Draft recovery" figure. A-SET-1 left this page. |
| About: version, What's New, Third-Party Notices (Legal page), source, Report a Bug | Settings/AboutView.swift, Settings/LegalNoticesView.swift, Legal/ThirdPartyNotices.txt | settings/SettingsPages2.kt (`SettingsAboutPage`), account/AboutScreen.kt | Partial | Android has credits rows and a GitHub update check; no **What's New** row and no separate Legal/Third-Party Notices page. |

#### Account and auth

| iOS feature / screen | iOS files | Android files | State | What differs |
|---|---|---|---|---|
| Account hub: profile card, Shortcuts grid, Your Latest, Inbox row, AO3 section (Start Writing, Inbox, Preferences, Dashboard, More on AO3, Open AO3), Kudos section (Drafts on This Device, Settings, Backup & Sync, About), Log Out, signed-out Start Writing | Features/Account/AccountView.swift, AccountComponents.swift, AccountSheetBoardStyle.swift, AccountControlStyle.swift | account/AccountScreen.kt, account/AccountViewModel.kt, account/AccountUiState.kt | Partial | Same sections and order. Android Kudos section has Settings, Backup & Sync, About; iOS also has **Drafts on This Device**. Pixel layout not compared (names and order only). |
| Account shortcuts (12 destinations, six defaults, "none" sentinel, editor) | Features/Account/AccountShortcuts.swift | account/AccountShortcuts.kt, account/AccountShortcutsEditor.kt | Matches | Same ids, defaults and stored string (`account.shortcuts`). |
| My Dashboard (own author profile in dashboard mode) | Features/Account/AO3DashboardView.swift | account/AO3DashboardScreen.kt | Matches | Both wrap the author profile with `isDashboard`. GAP-INVENTORY's "link list" note is stale. |
| AO3 Preferences | Features/Account/AO3PreferencesView.swift, Models/AO3PreferencesModels.swift, Services/AO3PreferencesActions.swift, Services/AO3Client+Preferences.swift | account/AO3PreferencesScreen.kt, network/ao3/preferences/*.kt | Partial (names only) | Android uses subject rows (7 uses); field-by-field form not compared. Not reachable from Settings › AO3 Account on Android. |
| Inbox: list, filter sheet, select, mark read/unread, delete, sort, thread/comment open | Features/Account/AccountInboxScreen.swift, AccountInboxViews.swift, AccountInboxFilterSheet.swift, AO3InboxModel.swift, Services/AO3InboxActions.swift | account/AccountInboxPane.kt, account/AccountInboxViewModel.kt, network/ao3/inbox/*.kt | Partial | Own route now (`Routes.AccountInbox`). Strings largely match. iOS has "Recent Comments", "See All Comments", "Open Chapter Comments" which Android lacks; Android has "Awaiting reply". |
| More on AO3 (Post and Manage, Challenges, Your account, The archive) | Features/Account/AccountMoreOnAO3View.swift, AccountExternalNavCard.swift | account/AccountMoreOnAO3Screen.kt | Partial | Same destinations. Copy differs: "Post and manage", "Co-Creator Requests", "Import work", "Gifts given and received", "Sign-ups" vs iOS "Post and Manage", "Co-creator requests", "Import works", "Gifts", "Sign-Ups". |
| AO3 collections list, filter panel, detail, form, items, staging, session reload | Features/Account/AO3Collections*.swift, AO3CollectionDetailView.swift, AO3CollectionFormView.swift, AO3CollectionItemsView.swift, AO3CollectionItemStaging.swift, AO3CollectionSessionReload.swift, AO3CollectionScreenDecisions.swift | account/AO3CollectionsScreen.kt, AO3CollectionsFilter(Panel).kt, AO3CollectionDetail*.kt, AO3CollectionForm*.kt, AO3CollectionItems*.kt | Partial (names only) | All screens exist; GAP-INVENTORY "no filter panel" is stale. Left to the collections/challenges area for detail. |
| Availability sweep screen | Features/Account/AvailabilitySweepView.swift, Services/WorkAvailabilitySweep.swift | settings/AvailabilitySweepScreen.kt | Matches (names only) | Android cancels any old periodic sweep worker; manual only, as iOS policy. |
| AO3 login: native username/password form, alternative web login, forgot password, create account, notice | Features/Auth/AO3LoginView.swift, Services/AO3WebLoginCoordinator.swift, Services/AO3AuthService.swift | auth/AO3NativeLoginScreen.kt, AO3NativeLoginScript.kt, AO3WebLoginScreen.kt, AO3AuthRepository.kt | Matches | Copy matches; iOS footer mentions Keychain, Android "Your password is never saved." |
| Session storage and validation | Services/AO3SessionVault.swift (Keychain, device-only), Models/AO3Session.swift, `LiveAO3SessionValidator` in AO3AuthService.swift | auth/AO3SessionStore.kt (EncryptedFile + MasterKey), AO3SessionValidator.kt, AO3SessionHealth.kt, AO3CookieStore.kt, AO3CookieJar.kt | Matches | Platform-appropriate secure store. `androidx.security:security-crypto` is deprecated upstream (see Dependencies). |
| Redirect cookie relay, posting pseud store, account list counts cache | Services/AO3RedirectCookieRelay.swift, AO3PostingPseudStore.swift, AO3AccountListCountsCache.swift | network/ao3/AO3RedirectCookieRelay(Interceptor).kt, auth/AO3PostingPseudStore.kt, account/AO3AccountListCountsCache.kt | Matches (names only) | |

#### Data model, backup, sync

| iOS feature / screen | iOS files | Android files | State | What differs |
|---|---|---|---|---|
| `.kudosbackup` container (ZIP, store/deflate, UTF-8 paths, Works/, Fonts/, Originals/ + `.conversion.json`, legacy directory package) | Services/KudosBackup.swift, KudosBackupExport.swift, KudosBackupOriginalFiles.swift, Reading/MiniZip.swift | backup/BackupExporter.kt, BackupImporter.kt, BackupPaths.kt, ZipCentralDirectory.kt, BackupValidator.kt | Partial | Same layout and uppercase UUID names. **Limits differ:** iOS export streams to a file, reader accepts 250k entries, 1 GB per entry, 64 GB total, no manifest cap. Android builds and reads the whole archive in memory with 1 GiB archive, 128 MiB entry, 8 MiB manifest caps (`BackupLimits`). An iOS backup over 1 GiB, an original over 128 MiB, or a manifest over 8 MiB cannot be imported on Android. |
| Manifest version (current 8, accept 1…8) | KudosBackup.swift `KudosBackupManifest.currentVersion` | backup/BackupVersion.kt | Matches | Both 8; both reject 9. Android adds `exportedBy`. |
| Top-level manifest keys | KudosBackup.swift (`KudosBackupManifest.CodingKeys`) | backup/BackupManifest.kt, backup/SyncManifestPassthrough.kt | Partial | Android types every iOS key except `followedTags`, `tagAliases`, `chapterUpdateEvents`, `ownAO3ActionEvents`, `insightsEventTombstones`, `writingRecovery`, `documents`. Those ride A-541a's raw overlay (kept from the last imported/synced manifest, never applied, never produced by Android edits). |
| Work record keys | KudosBackup.swift (`KudosBackupWork`) | BackupManifest.kt (`BackupWork`), data/local/entity/WorkEntity.kt | Partial | Not typed on Android: reading status group (`readingStatusRaw`, `statusChangedAt`, `stoppedAt`, `stopReasonRaw`, `stopTag`, `stopNote`, `stackThreshold`, `stackBaselineChapterCount`, `statusWasRecorded`), `authorIdentitiesJSON` (in Room but never exported, kept local on overlap), `coverRecipeJSON`, `chapterWordCountsJSON`, `wordUnitRaw`, insights provenance (`importSourceRaw`, `importSourceSince`, `kudosAtSave`, `hitsAtSave`, `bookmarksAtSave`, `statsSavedAt`, `ageDaysAtSave`, `fandomWorksAtSave`). Android-only keys: `collectionIDs`, `readiumLocatorPlatform/Engine/Version`. `coverArtPreference(+ChangedAt)` matches (A-573). |
| Reading session keys | KudosBackup.swift (`KudosBackupReadingSession`), Models/ReadingSession.swift | BackupManifest.kt (`BackupReadingSession`), entity/ReadingLogEntities.kt | Partial | D4–D7 timing fields match. Not typed: metadata snapshot (`fandoms`, `relationships`, `characters`, `freeformTags`, `rating`, `warnings`, `categories`, `authorAccounts`, `language`, `isCompleteAtVisit`, `metadataSnapshotRecorded`, `ao3SeriesID`, `seriesPosition`, `publishedYear`) and chapter timing (`chapterSecondsJSON`, `chapterWordsJSON`, `skimmedChaptersJSON`, `skimmedStoryChaptersJSON`, `reachedStoryChaptersJSON`, `endedAtChapterEnd`, `peekedAtEnding`). |
| Queue, membership, collection, saved search keys | KudosBackup.swift | BackupManifest.kt, entity/ReadingQueueEntity.kt, CollectionEntity.kt, SavedSearchEntity.kt | Partial | Not typed: queue `smartRulesJSON`, `searchSources`, `searchSourcesModifiedAt`, `sources`, `sourcesModifiedAt`; membership `stateRaw`, `stateWasRecorded`, `originKindRaw`, `originSearchID`, `originLabel`; collection `lastMembershipChangedAt`; saved search `lastOpenedAt`. Annotation, bookmark, font, favorite, watermark and tombstone keys match. |
| Settings payload | KudosBackup.swift (`KudosBackupSettings`, `extraKeys`, `extraKind(for:)`), Services/SyncedSettingsClock.swift | BackupManifest.kt (`BackupSettingsPayload`), data/preferences/SettingsRepository.kt | Partial | Android types the 23 older named fields. Not typed: `modifiedAt` (per-setting stamps), `extras`, and T-541 named fields (`checksSavedSeriesWeekly`, `readerPageTurn`, `readerSpeechVoiceID/Name`, `lastAddedReadingQueueID`, nine Insights options). Android stores many of the same keys in DataStore (`keepScreenAwake`, `downloadOnSubscribe`, `keepsWorksYouRead`, `showsZeroStats`, `readerSpeechRate/Pitch/Engine`, `readerCustomPaperHex`, `browse.fandoms.groupsVariants`, `library.favorites.*`, `writing.recentTags.v1`, `account.shortcuts`) but never exports them; the overlay only echoes what iOS last wrote. Typed settings are assigned wholesale on non-Replace imports (SYNC matrix X-9). |
| Pronunciation corrections with per-entry stamps | KudosBackup.swift (`KudosBackupPronunciations`: global, fandoms, works, stamps) | reader/speech PronunciationCorrections, SyncManifestPassthrough.kt | Partial | Android types global/fandoms/works; `stamps` only in the raw fold; typed merge is "archive wins" (X-9). |
| Tombstones: signed Ed25519, trust store, revoke denylist, unknown-signer count, 14 record types | Services/TombstoneSigning.swift, PersistenceSync.swift, SyncDeletionWitness.swift, Models/Models.swift (`SyncTombstoneRecordType`) | backup/TombstoneSigning.kt, TombstoneTrustStore.kt, TombstoneLocalMigration.kt, KeyRevocationService.kt, core/model/SyncModels.kt, entity/SyncTombstoneEntity.kt | Partial | Android knows 11 types; skips `followedTag`, `tagAlias`, `queueSource`, `chapterUpdateEvent`, `ownAO3ActionEvent` on import, and because it exports tombstones from Room only, **drops them from every manifest it writes** (backup export and folder-sync publish; `carryUnknownRecordKeys` never re-adds a record missing from the outgoing list). No `SyncDeletionWitness` equivalent (names only). |
| Merge modes: Merge (add-only), Replace Library (snapshot, absent ≠ empty), Folder Sync reconcile | KudosBackup.swift (`KudosBackupService.restore`), PersistenceSync.swift | backup/BackupMergeService.kt, BackupRepository.kt (`BackupImportMode`) | Partial | A-563 landed: absent keys keep rows for the eight snapshot kinds. Open disagreements from docs/SYNC_OPERATION_MATRIX.md §1, spot-checked still present on this branch: X-2 (blank text and zero counters overwrite on an archive win), X-2b (`workTagsFetched`), X-2c (`authorIdentitiesJSON` overlap), X-2d (`ao3WorkID` archive-first), X-2f (`epubDigest` copied), X-3 (Merge fills nil `downloadedAt`), X-4 (memberships keyed by id, not (queue, work)), X-5b (Replace user tags), X-7 (tombstone tie rules), X-8 (followed tags/aliases), X-9 (settings/pronunciation clocks), X-10 (blank-locator dedupe), X-12 (collection/search renamed on collision), X-16 (originals equal-length shortcut). |
| Followed tags, tag aliases (typed merge, 20-tag cap, tombstones) | Models/FollowedTag.swift, Models/TagAlias.swift, KudosBackup.swift | none (overlay only) | Missing | No Room entity, no merge, no tombstone type. |
| Saved series cache (device-local, weekly check) | Models/SavedSeries.swift, Services/SavedSeriesWeeklyCheck.swift | none | Missing | Not in backups by rule; Settings toggle `checksSavedSeriesWeekly` is backed up. |
| Queue sources and smart rules (data layer) | Models/SavedSearch.swift (`QueueSavedSearchLink`), Models/SmartQueueRules.swift, Models/QueueSource.swift | none (overlay only) | Missing | UI belongs to the queues area; data layer and merge rules here. |
| Insights event records (chapter updates, own AO3 actions) | Models/InsightsEventRecords.swift, Services/InsightsEventStore.swift | none (overlay only) | Missing | Belongs to the insights area for UI. |
| Writing recovery drafts and documents in the snapshot (T-541) | Services/BackupAppState.swift, KudosBackup.swift (`writingRecovery`, `documents`) | network/ao3/writing/recovery/WritingRecoveryWriter.kt (local only) | Missing | Android writes recovery checkpoints but never exports them; `documents` (mail updates list, subscription scans) has no Android producer (no mail driver, no scan service). |
| Originals in backup and sync | Services/KudosBackupOriginalFiles.swift, FolderSyncService.swift | BackupExporter.kt, SyncRepository.kt, BackupRepository.kt (`importOriginalFiles`) | Matches | A-ORIG. X-16: Android skips an upload when lengths are equal; iOS compares bytes. |
| Folder sync: plain `KudosLibrary/`, assets first, manifest last, `.bak` recovery, conflict fold, case-folded EPUB names, prune only on a current view, gate | Services/FolderSyncService.swift, PersistenceSync.swift, FolderSyncBackgroundTask.swift | backup/SyncRepository.kt, FolderSyncWorker.kt, PersistenceGate.kt, SyncMetadataCheck.kt, DatabaseChangeTracker.kt, SyncManifestPassthrough.kt | Matches (names only for prune rules) | Background: iOS BGAppRefresh; Android 6 h WorkManager periodic (battery not low). |
| Shared golden fixtures | KudosTests/CrossPlatformBackupTests.swift, CrossPlatformFolderSyncTests.swift, CrossPlatformFixtureFields.swift, KudosTests/Fixtures/cross-platform/ | android/app/src/test/.../backup/CrossPlatformRestoreTest.kt, BackupReplacePresenceTest.kt, android/app/src/test/resources/cross-platform/ | Partial | Both sides read the other's archive and folder; fixtures are byte-identical on both branches (only `expected-values.json` differs by a final newline). The iOS golden carries only the shared subset: no followed tags, aliases, insights events, writing recovery, documents, settings `modifiedAt`/`extras`, T-541 named settings, work reading status, cover recipe, author identities, queue sources, membership state/origin, session metadata or D4–D7 session fields. So the overlay and the gaps above are not covered by the golden. |
| Sync operation fixtures (v8-compat, v9) | docs/sync-fixtures/*.json, docs/sync-fixtures/projector/check.py | none | Partial | Only the Python projector reads them. No Swift or Kotlin test loads a v8-compat fixture's `expected.ios` / `expected.android`. |
| AO3 client: UA with contact, 0.6 s pacing, 3-slot coordinator, coalescer, retries, 429/403/404 typing, maintenance 60 s hold, host allow-list, single-shot writes, session-generation write fence | Services/AO3Client.swift, AO3Client+Budget.swift, AO3RequestCoordinator.swift, RequestCoalescer.swift, AO3AuthService.swift, docs/AO3_NETWORKING_POLICY.md | network/ao3/AO3Client.kt, AO3RequestCoordinator.kt, AO3RequestCoalescer.kt, AO3RetryPolicy.kt, AO3RetryAfter.kt, AO3UserAgent.kt, AO3NetworkConfig.kt, AO3PageCache.kt | Partial | Missing on Android: the **rolling budget** (≤40 request starts per 60 s, `AO3Client.budgetedStart`) and the **`feature=` User-Agent tag** (`userAgent(feature:)`); no Android code contains `feature=`. Hit reporting (`AO3HitReporter`, T-663) has no Android counterpart (no `hit_count` / `token_dispenser`). |
| WIP update checks | Services/WorkUpdateChecker.swift, AO3WorkUpdateSearch.swift | works/WorkUpdateChecker.kt | Partial | Android keeps WIP-only and 6 h per work. Missing: 15-work cap per Home pass ordered by `lastReadDate`, batched `/works/search` (25 ids), ≥3 s spacing (`paceUpdateCheck`), `feature=update-search`/`update-checks`. Android checks every due WIP in one pass through 0.6 s pacing only. |
| Notifications and background work | Services/FolderSyncBackgroundTask.swift (only BGTask) | KudosApplication.kt (`scheduleWorkManagerTasks`), backup/FolderSyncWorker.kt, update/AppUpdateNotifier.kt | Matches / Android-only | Neither app polls AO3 in the background. Android's only notification is its own app-update notice. |

#### Possible iOS bugs

- **Same-passage annotation dedupe groups empty locators.** `Services/KudosBackup.swift` `dedupeSamePassageAnnotations` keys on `work|kind|locatorString` with no blank check, so two distinct bookmarks of one work that both have an empty locator collapse; the loser gets a `samePassageDeduped` tombstone. Android skips blank locators (`BackupMergeService.kt` ~2385, `locatorString.isNotBlank()`), and docs/SYNC_OPERATION_MATRIX.md DEC-21 decides "blank/whitespace-only never dedupe" (X-10, fixture `b3`). iOS looks wrong.
- **Third-party notices omit the mail core's Rust dependencies.** `Legal/ThirdPartyNotices.txt` lists no `async-imap`, `mail-parser`, `tokio`, `tokio-rustls`/`rustls`, `webpki-roots`, `zeroize`, `thiserror` or `futures`, all compiled into `Generated/KudosMail` from `kudos-mail-core/Cargo.toml`, and does not state that `kudos-mail-core` itself is `AGPL-3.0-or-later`. Licences of those crates were not verifiable offline.
- **Doc drift that misleads porters (not code):** docs/KUDOSBACKUP_FORMAT.md says ZIP64 is used in its container table but lists ZIP64 and streaming restore as non-goals; docs/DATA_AND_PERSISTENCE_INVARIANTS.md still says Android decodes a missing `accentColorHex` as `#990000` (now `String? = null`) and that Android lists default to `[]` (fixed by A-563); docs/SYNC_OPERATION_MATRIX.md X-5 is likewise stale.

#### Android-only features

- "Reset settings to defaults" on the Backup page (`backup/BackupScreen.kt`).
- GitHub release update check, download and install prompt, with an update notification (`update/*.kt`, `network/github/*.kt`, `POST_NOTIFICATIONS`, `REQUEST_INSTALL_PACKAGES`).
- Read-only documents provider listing pre-Replace undo copies (`backup/KudosSafetyDocumentsProvider.kt`).
- Pairing card also on the Backup page; explicit "Disconnect" sync folder row.
- `exportedBy` manifest object; `collectionIDs` and `readiumLocatorPlatform/Engine/Version` work keys.
- DataStore keys with no iOS counterpart: `readerOrientationLock`, `library.history.grouping`, `collapsedSections` (names only).
- Three import modes exposed in code (`RECONCILE`, `MERGE`, `REPLACE_LIBRARY`); iOS has the same three, so this is parity, not extra.

#### Dependencies and licenses

| Side | Library | Used for | License |
|---|---|---|---|
| iOS | SwiftSoup | AO3 HTML parsing | MIT |
| iOS | CryptoKit (system) | Ed25519 tombstone signing | Apple SDK |
| iOS | MiniZip (in-app, `Reading/MiniZip.swift`) | backup ZIP read/write | app code (GPL-3.0) |
| iOS | Zip, ZIPFoundation, SWCompression, BitByteData | EPUB/ZIP handling (reader and import) | MIT |
| iOS | kudos-mail-core (Rust via UniFFI, `Generated/KudosMail`) | Gmail IMAP updates list | **AGPL-3.0-or-later** (own code); crates `async-imap`, `mail-parser`, `tokio`, `tokio-rustls`, `webpki-roots`, `zeroize` not verified offline |
| Android | OkHttp, kotlinx.serialization, Room, DataStore, WorkManager, DocumentFile, Biometric | network, JSON, DB, prefs, background sync, SAF, reveal gate | Apache-2.0 |
| Android | jsoup | AO3 HTML parsing | MIT |
| Android | Tink (`tink-android`) | Ed25519 tombstone signing | Apache-2.0 |
| Android | ZXing core | pairing QR generation | Apache-2.0 |
| Android | androidx.security:security-crypto | encrypted AO3 session file | Apache-2.0 (deprecated upstream; plan a move to Tink/Keystore directly) |
| Android | commons-compress | archives (import area) | Apache-2.0 |

Copyleft iOS dependency in this area: kudos-mail-core (AGPL, the project's own code, compatible with the GPL-3.0 app). Android has no mail feature; if one is ported, the same Rust core can be built for Android (rustls keeps TLS identical), or a permissive JVM IMAP client could be used (Jakarta Mail / Angus Mail are EPL-2.0 or GPL-2.0+CE, weak copyleft; check before choosing). MuPDF (AGPL) belongs to the import area.

#### Work packages

- **ID:** DATA-1
- **Title:** Keep iOS tombstone kinds through Android writes
- **Scope:** Android drops `followedTag`, `tagAlias`, `queueSource`, `chapterUpdateEvent` and `ownAO3ActionEvent` tombstones from every manifest it writes, so a third device can resurrect what iOS deleted. Store unknown-kind tombstones verbatim (signed fields intact) or carry them from the read manifest into the outgoing list, and re-emit them on export and folder-sync publish. Keep skipping them in merge.
- **iOS reference files:** Models/Models.swift (`SyncTombstoneRecordType`), Services/TombstoneSigning.swift, Services/KudosBackup.swift (tombstone adoption)
- **Android files it changes:** backup/BackupMergeService.kt (tombstone loop ~84), backup/SyncManifestPassthrough.kt (`carryUnknownRecordKeys`), backup/BackupRepository.kt (export), backup/SyncRepository.kt (publish)
- **Shared files (touched by other areas too):** backup format (`tombstones` list); possibly a Room column or table for opaque tombstones (`data/local/entity/SyncTombstoneEntity.kt`, `KudosDatabaseMigrations.kt`)
- **Depends on:** none
- **Size:** S
- **Tests to add:** Android test: import an iOS manifest with each skipped kind, export and sync-publish, assert the tombstone is byte-identical. iOS references: KudosTests/FollowedTagBackupTests.swift, QueueSourceBackupTests.swift, TagAliasBackupTests.swift, NewestTombstoneWinsTests.swift. REGRESSION_TEST_MATRIX rows "Backup round-trip", "Folder sync", "Deletion/recovery".
- **Device-only checks:** iPhone deletes a followed tag; Android syncs; a second iPhone restored from the folder does not get the tag back.

- **ID:** DATA-2
- **Title:** Typed work fields Android does not carry (backup schema, Room)
- **Scope:** Add Room columns and backup mapping for the reading-status group, `coverRecipeJSON` (own `pinnedAt` clock), `chapterWordCountsJSON`/`wordUnitRaw`, insights provenance (set-once), and export `authorIdentitiesJSON` with iOS's overlap rule (X-2c). Apply iOS merge rules per field from docs/DATA_AND_PERSISTENCE_INVARIANTS.md and the matrix §1.1. No UI; feature areas consume the columns.
- **iOS reference files:** Models/Models.swift (`SavedWork`), Models/WorkProvenance.swift, Services/KudosBackup.swift (`KudosBackupWork`, `mergeProvenance`, cover recipe merge), Services/PersistenceSync.swift
- **Android files it changes:** backup/BackupManifest.kt, backup/BackupMappers.kt, backup/BackupMergeService.kt, data/local/entity/WorkEntity.kt, data/local/entity/EntityMappers.kt, core/model/SavedWork.kt
- **Shared files (touched by other areas too):** **Owns** Room `WorkEntity` schema, `KudosDatabase.kt` version bump (16 → 17), `KudosDatabaseMigrations.kt`, exported schema JSON, `BackupWork` in the backup format. Library (reading status, Stopped/Abandoned), work detail (cover recipe) and insights areas depend on it.
- **Depends on:** none
- **Size:** L
- **Tests to add:** Room migration test 16→17; field round-trip per iOS rule. iOS: KudosTests/KudosBackupTests.swift, InsightsP3BackupTests.swift, OmittedFieldKeepsPreferenceTests.swift. Matrix rows "Backup round-trip".
- **Device-only checks:** iPhone sets a work to Stopped with a note; after sync Android keeps the status and sends it back unchanged after its own edit.

- **ID:** DATA-3
- **Title:** Missing entities: followed tags, tag aliases, saved series, insights events
- **Scope:** Add Room entities and DAOs for `FollowedTag`, `TagAlias`, `SavedSeries` (device-local, never in backup), `ChapterUpdateEvent` and `OwnAO3ActionEvent`; typed backup merge for the first two and the events (`chapterUpdateEvents`, `ownAO3ActionEvents`, `insightsEventTombstones`), with the iOS caps (20 followed tags), natural keys and tombstone kinds. Replaces DATA-1's opaque handling for these kinds.
- **iOS reference files:** Models/FollowedTag.swift, Models/TagAlias.swift, Models/SavedSeries.swift, Models/InsightsEventRecords.swift, Services/KudosBackup.swift (followed tag and alias merge), Services/InsightsEventStore.swift
- **Android files it changes:** new entities/DAOs under data/local/, backup/BackupManifest.kt, BackupMappers.kt, BackupMergeService.kt, core/model/SyncModels.kt (`KNOWN`)
- **Shared files (touched by other areas too):** Room schema and migrations (after DATA-2, same migration file), backup format, `SyncTombstoneRecordType`. UI for followed tags (subscriptions/home), series (work detail/Settings "Check saved series weekly") and insights lives in those areas.
- **Depends on:** DATA-1, DATA-2 (migration order)
- **Size:** L
- **Tests to add:** iOS: FollowedTagBackupTests.swift, TagAliasBackupTests.swift, TagAliasTests.swift, SavedSeriesTests.swift, InsightsP3BackupTests.swift. Matrix rows "Followed tags (T-464)", "Insights chapter updates and AO3 actions (T-625)".
- **Device-only checks:** follow a tag on Android, unfollow on iPhone, sync both ways; the tag stays gone on both.

- **ID:** DATA-4
- **Title:** Session metadata, membership state/origin, queue sources and small record keys
- **Scope:** Type the remaining record keys: reading session metadata snapshot and chapter timing (fill-only), membership `stateRaw`/`stateWasRecorded`/origin, collection `lastMembershipChangedAt`, saved search `lastOpenedAt`, queue `smartRulesJSON`, `searchSources`/`sources` with their stamps and `.queueSource` tombstones. Also fix X-4 (match memberships by (queue, work), keep the local id).
- **iOS reference files:** Models/ReadingSession.swift, Models/SavedSearch.swift (`QueueSavedSearchLink`), Models/QueueSource.swift, Models/SmartQueueRules.swift, Services/KudosBackup.swift (`KudosBackupReadingSession`, `KudosBackupQueueSource`, membership restore), Services/ReadingQueueService.swift
- **Android files it changes:** backup/BackupManifest.kt, BackupMappers.kt, BackupMergeService.kt (memberships ~1888), data/local/entity/ReadingLogEntities.kt, ReadingQueueEntity.kt, CollectionEntity.kt, SavedSearchEntity.kt
- **Shared files (touched by other areas too):** Room schema and migrations (after DATA-3), backup format; queues area (smart queues, Find More sources) and insights area consume them.
- **Depends on:** DATA-2
- **Size:** L
- **Tests to add:** iOS: ReadingLogBackupTests.swift, QueueSourceBackupTests.swift, SmartQueuePersistenceTests.swift, QueueSortNewSyncTests.swift, CollectionMembershipDeletionTests.swift. Matrix rows "Queues", "Local reading log".
- **Device-only checks:** add the same work to the same queue offline on both phones, sync; one membership remains.

- **ID:** DATA-5
- **Title:** Settings sync parity (stamps, extras, T-541 named fields, pronunciation stamps)
- **Scope:** Port `SyncedSettingsClock`: per-setting stamps written on local edits, newer-wins on sync, stamped resets, unstamped values dated by `exportedAt`. Export Android's DataStore values under iOS `extras` keys and the T-541 named fields; apply incoming ones Android supports; keep pass-through for the rest. Merge pronunciation corrections per entry by `stamps`.
- **iOS reference files:** Services/SyncedSettingsClock.swift, Services/KudosBackup.swift (`KudosBackupSettings`, `extraKeys`, `extraKind(for:)`), Settings/* (writers)
- **Android files it changes:** data/preferences/SettingsRepository.kt, backup/BackupManifest.kt (`BackupSettingsPayload`), BackupMergeService.kt (settings ~449–463), SyncManifestPassthrough.kt (settings fold), reader/speech pronunciation store
- **Shared files (touched by other areas too):** backup format `settings` object; every settings writer in other areas must stamp through the repository.
- **Depends on:** none
- **Size:** L
- **Tests to add:** iOS: SyncedSettingsTests.swift, OmittedFieldKeepsPreferenceTests.swift, KokoroPronunciationBackupTests.swift, CompleteSnapshotSyncTests.swift. Matrix rows "Backup round-trip", "Folder sync".
- **Device-only checks:** change Keep screen awake on Android, then text size on iPhone, sync both; each phone keeps both edits.

- **ID:** DATA-6
- **Title:** Complete snapshot: writing recovery drafts and documents
- **Scope:** Export Android's writing recovery checkpoints as `writingRecovery` (iOS file-name rules, add or newer-replaces only, never removed by absence) and restore incoming ones. Keep `documents` as pass-through, but fold incoming documents by newer file instead of whole-manifest overlay.
- **iOS reference files:** Services/BackupAppState.swift, Services/WritingRecoveryWriter.swift, Services/WritingTextRecovery.swift, Services/KudosBackup.swift (`KudosBackupRecoveryCopy`, `KudosBackupDocument`)
- **Android files it changes:** backup/BackupManifest.kt, BackupRepository.kt, SyncRepository.kt, network/ao3/writing/recovery/*.kt
- **Shared files (touched by other areas too):** backup format; writing area's recovery store.
- **Depends on:** none
- **Size:** M
- **Tests to add:** iOS: CompleteSnapshotSyncTests.swift, WritingDocumentStoreTests.swift (recovery parts). Matrix row "Backup round-trip".
- **Device-only checks:** force-quit Android mid-edit, sync, open the iPhone editor's recovery.

- **ID:** DATA-7
- **Title:** Align remaining merge rules with iOS
- **Scope:** Bring Android to iOS for X-2 (blank text / zero counters never overwrite), X-2b, X-2d (`ao3WorkID` local-first), X-2f (never restore mapped `epubDigest`), X-3 (Merge overlap leaves `downloadedAt`), X-5b, X-7 (tombstone ties: newest per (type, recordID), permanent wins a tie), X-12 (keep archive names), X-16 (compare bytes for originals). X-10 is resolved the other way (iOS changes, see Possible iOS bugs).
- **iOS reference files:** Services/KudosBackup.swift (`mergedText`, `mergedPositive`, tombstone adoption), Services/PersistenceSync.swift, Services/FolderSyncService.swift
- **Android files it changes:** backup/BackupMergeService.kt, BackupMappers.kt, SyncRepository.kt
- **Shared files (touched by other areas too):** merge semantics of the backup format (no schema change)
- **Depends on:** DATA-9 (fixture harness first, so each rule lands with a shared case)
- **Size:** M
- **Tests to add:** one v8-compat fixture case per X-row run on both platforms; iOS NewestTombstoneWinsTests.swift, KudosBackupTests.swift. Matrix rows "Backup round-trip", "Deletion/recovery".
- **Device-only checks:** none beyond the fixtures.

- **ID:** DATA-8
- **Title:** Archive size and streaming parity
- **Scope:** Android reads and writes the whole archive in memory with 1 GiB / 128 MiB entry / 8 MiB manifest caps; iOS streams export and accepts far larger archives with no manifest cap. Stream export to a temp file and read with `ZipFile` from a cached copy, raise caps to iOS's, and keep the per-entry font limits. Large manifests (reading sessions grow without bound) must not lock an Android device out of an iOS library.
- **iOS reference files:** Services/KudosBackupExport.swift, Reading/MiniZip.swift (`.backup` limits), KudosTests/BackupLazyReadTests.swift, HostileZipFixture.swift
- **Android files it changes:** backup/BackupExporter.kt, BackupImporter.kt, BackupVersion.kt (`BackupLimits`), BackupRepository.kt, SyncRepository.kt (manifest read cap), works/PickedDocumentReader.kt
- **Shared files (touched by other areas too):** backup container limits (docs/KUDOSBACKUP_FORMAT.md)
- **Depends on:** none
- **Size:** M
- **Tests to add:** Android: 2 GiB synthetic archive export/import without OOM (Robolectric with file-backed bytes); manifest over 8 MiB imports. iOS reference: IncompleteBackupReportingTests.swift, BackupLazyReadTests.swift.
- **Device-only checks:** export a library with several large PDFs on a low-RAM phone; import an iPhone backup over 1 GB.

- **ID:** DATA-9
- **Title:** Shared fixtures run on both platforms
- **Scope:** Extend the iOS cross-platform golden so it carries every key iOS writes (followed tags, aliases, insights events and tombstones, writing recovery, documents, settings `modifiedAt`/`extras`, named T-541 settings, reading status, cover recipe, author identities, queue sources, membership state/origin, all session fields) and assert Android round-trips each byte for byte. Add a small harness on each side that loads docs/sync-fixtures v8-compat cases and checks `expected.ios` / `expected.android`.
- **iOS reference files:** KudosTests/CrossPlatformBackupTests.swift, CrossPlatformFolderSyncTests.swift, CrossPlatformFixtureFields.swift, docs/sync-fixtures/_schema.json, _v8-builder.json
- **Android files it changes:** android/app/src/test/.../backup/CrossPlatformRestoreTest.kt, new fixture runner; android/app/src/test/resources/cross-platform/
- **Shared files (touched by other areas too):** KudosTests/Fixtures/cross-platform/, android/app/src/test/resources/cross-platform/ (both regenerated together), docs/sync-fixtures/
- **Depends on:** none
- **Size:** M
- **Tests to add:** the harnesses themselves. Matrix row "Backup round-trip".
- **Device-only checks:** none.

- **ID:** DATA-10
- **Title:** AO3 networking policy parity
- **Scope:** Add the rolling budget (≤40 starts per 60 s, wait for the oldest to leave the window), the single-sourced `feature=` UA tag for every automated request, and iOS's update-check limits: 15 works per Home pass by most recent read, batched `/works/search` of up to 25 ids with the `revised_at` rule and per-work fallback, ≥3 s between starts. Port hit reporting only if the owner wants it on Android.
- **iOS reference files:** Services/AO3Client.swift, AO3Client+Budget.swift, AO3AuthService.swift (`userAgent(feature:)`), WorkUpdateChecker.swift, AO3WorkUpdateSearch.swift, AO3HitReporter.swift, docs/AO3_NETWORKING_POLICY.md
- **Android files it changes:** network/ao3/AO3RequestCoordinator.kt, AO3Client.kt, AO3UserAgent.kt, AO3NetworkConfig.kt, works/WorkUpdateChecker.kt, network/ao3/search/AO3SearchUrlBuilder.kt
- **Shared files (touched by other areas too):** the AO3 client used by every area; `Scripts/check-invariants.sh` single-UA rule
- **Depends on:** none
- **Size:** M
- **Tests to add:** iOS: AO3ClientBudgetTests.swift, AO3ClientPolicyTests.swift, AO3RequestCoordinatorTests.swift, WorkUpdateCheckerTests.swift, AO3WorkUpdateSearchTests.swift. Matrix row "Network + path boundaries (WP-B)".
- **Device-only checks:** open Home with 60 WIP works; network log shows at most 15 checks, batched, ≥3 s apart.

- **ID:** DATA-11
- **Title:** Settings pages left after A-SET-1 (privacy, account, about)
- **Scope:** Privacy page gets the "Data on this device" panel with the four clear rows and confirms; Privacy and Local Data uses iOS Title Case section titles and link label. AO3 Account page: avatar initial, "Logged in as", session subtitle, AO3 Preferences row, skeleton while restoring. About: What's New row and a Third-Party Notices (Legal) page from a checked-in notices file.
- **iOS reference files:** Settings/SettingsAccountPages.swift, Settings/LocalDataClearDialogs.swift, Features/Account/PrivacyDataView.swift, Settings/AboutView.swift, Settings/LegalNoticesView.swift, Legal/ThirdPartyNotices.txt
- **Android files it changes:** settings/SettingsPages2.kt, settings/PrivacyDataScreen.kt, account/AboutScreen.kt, settings/SettingsScreen.kt (routes)
- **Shared files (touched by other areas too):** settings chrome components (settings/SettingsChrome.kt), shared subject UI rows
- **Depends on:** none
- **Size:** M
- **Tests to add:** iOS: SettingsBoardCopyTests.swift, SettingsHubTests.swift, LocalDataClearingTests.swift. Matrix rows "Privacy — blur", "Privacy — button".
- **Device-only checks:** biometric prompt on reveal; clear actions free the measured space.

- **ID:** DATA-12
- **Title:** Backup, Sync Folder and Devices pages
- **Scope:** Restore sheet as iOS (contents card, selectable Merge/Replace rows, one Restore button, Replace step in the same sheet). Sync Folder: Sync Details destination with pending state and last-run detail, "Remove This <device> from Sync" copy and detail, iOS footer, Library metadata section; Devices section only on Sync Folder. Decide with the owner whether "Reset settings to defaults" stays.
- **iOS reference files:** Settings/SettingsBackupPage.swift, Settings/BackupImportSheet.swift, Settings/SettingsSyncFolderPage.swift, Settings/PairingSheet.swift
- **Android files it changes:** backup/BackupScreen.kt, backup/PairingSheet.kt, settings/SettingsPages2.kt (`SettingsFolderSyncPage`)
- **Shared files (touched by other areas too):** settings chrome components
- **Depends on:** none
- **Size:** M
- **Tests to add:** iOS: SettingsBoardCopyTests.swift, PreReplaceBackupNamingTests.swift, ReplaceUndoCopyRecoveryTests.swift, PairingKeyCodecTests.swift. Matrix row "Folder sync".
- **Device-only checks:** SAF folder picker on Google Drive and a local folder; Replace on a real library with Pause Library Sync.

- **ID:** DATA-13
- **Title:** Settings hub Writing section and missing rows
- **Scope:** Add the hub Writing section (Start Writing, Daily Writing Goal sheet, Rich Text editor (beta) toggle, footer, search terms) and the rows Android lacks: Update Covers (Appearance), Add Saved Works to Want to Read (Reading Queues), Check saved series weekly (Library, after DATA-3). Use iOS group title case.
- **iOS reference files:** Settings/SettingsHubView.swift, Settings/SettingsReadingPages.swift, Settings/SettingsStoragePages.swift
- **Android files it changes:** settings/SettingsHubScreen.kt, settings/SettingsPages.kt, settings/SettingsPages2.kt
- **Shared files (touched by other areas too):** writing area (document creation, daily goal store), covers engine, queues service
- **Depends on:** DATA-3 for the series toggle; writing area for the goal store
- **Size:** M
- **Tests to add:** iOS: SettingsHubTests.swift, SavedSeriesWeeklyCheckTests.swift.
- **Device-only checks:** Start Writing without an AO3 account shows the Writing tab.

- **ID:** DATA-14
- **Title:** Account hub and More on AO3 copy
- **Scope:** Add "Drafts on This Device" to the Kudos section; match More on AO3 headings and row titles to iOS ("Post and Manage", "Co-creator requests", "Import works", "Gifts", "Sign-Ups"); Inbox "Recent Comments" preview, "See All Comments" and "Open Chapter Comments" where iOS shows them.
- **iOS reference files:** Features/Account/AccountView.swift, AccountMoreOnAO3View.swift, AccountInboxViews.swift
- **Android files it changes:** account/AccountScreen.kt, account/AccountMoreOnAO3Screen.kt, account/AccountInboxPane.kt
- **Shared files (touched by other areas too):** none
- **Depends on:** none
- **Size:** S
- **Tests to add:** iOS: AccountHubRowsTests.swift, AccountMoreOnAO3Tests.swift, AccountBoardCopyTests.swift.
- **Device-only checks:** none.

- **ID:** DATA-15
- **Title:** Shake-to-report haptic
- **Scope:** `support/ShakeDetector.kt` calls `Vibrator.vibrate` but the manifest has no `android.permission.VIBRATE`; the SecurityException is swallowed by `runCatching`, so the confirm buzz never plays. Use `View.performHapticFeedback` (no permission) or add the permission.
- **iOS reference files:** ShakeDetector.swift (success haptic)
- **Android files it changes:** support/ShakeDetector.kt or app/src/main/AndroidManifest.xml
- **Shared files (touched by other areas too):** AndroidManifest.xml
- **Depends on:** none
- **Size:** S
- **Tests to add:** Robolectric check that the haptic call is made without a permission error.
- **Device-only checks:** shake on a phone with vibration on; feel the buzz.

#### Method

Read the four cross-platform docs, docs/contracts/ listing, docs/sync-fixtures (schema, projector header), iOS `KudosBackup.swift` (manifest and record CodingKeys diffed by script against Android `BackupManifest.kt`), settings and account Swift files, Android backup/settings/account/auth/network/data sources, the cross-platform golden archive's manifest, and TASKS rows and local git log for A-SET-1, A-563, A-ORIG, A-541a, A-573. Merge disagreements come from docs/SYNC_OPERATION_MATRIX.md (code read at `rd-a541a`); X-2c, X-4 and X-10 were re-checked on this branch, the rest were not re-verified line by line. Screen comparisons are by strings, rows and sections, not pixels; nothing ran on a device and no tests were run.
CI test: `clampsLastModifiedAtToExportedAtAndRejectsFarFuture` (class `BackupTombstoneTrustPhase1MergeTest` inside `BackupCompatibilityTest.kt`) is date-dependent in the older integration copy (line 1223): `BackupMergeService.merge` calls `BackupValidator.validateManifest(backup.manifest)` without the injected `now`, so the far-future check uses the real clock; the forged `2026-08-20T12:00Z` stopped being "more than 24 h ahead" after 2026-08-19 12:00 UTC and the expected `InvalidDate` no longer throws. On redesign-parity the test is identical (line 1271) but `merge` passes `now` (`validateManifest(backup.manifest, now)`), so it is clock-stable there; landing that change fixes CI.
ShakeDetector on redesign-parity still vibrates without `VIBRATE` (manifest declares only INTERNET, REQUEST_INSTALL_PACKAGES, POST_NOTIFICATIONS; debug manifest adds none), see DATA-15. Not checked: crate licences of kudos-mail-core (offline), Reader/Listening page rows, collections/challenges screens in depth.

### Writing

iOS paths are relative to `kudos-ao3-reader/` (app code). Android paths are relative to `android/app/src/main/java/io/github/cidy02/kudos/` on the Android branch. "Studio" means iOS `Features/Writing/Studio/`; "Editor" means `Features/Writing/Editor/`.

Context that shapes every row below:

- The iOS Writing tab root is now **Writing Studio** (`Studio/WritingStudioView.swift`, mounted in `App/ContentView.swift:630`). The older launchpad `Features/Writing/WritingView.swift` is no longer mounted anywhere; only `KudosTests/WritingTabReloadTests.swift` still calls its `isStale`. Android's `writing/WritingScreen.kt` is a port of that older launchpad.
- iOS has two writing worlds: **AO3 forms** (work form, chapter form, tags, series, bulk edit, drafts; text edited in the HTML-mode field editor) and **local manuscripts** (files under Application Support `Writing/`, edited in the whole-chapter `ChapterEditorScreen`, usable with no AO3 account). Android has a close port of the first and nothing of the second.
- The Rich Text (ProseMirror in a WebView) mode is behind a device-local flag, `RichEditorFeatureFlag` (`experimentalRichTextEditorEnabled`, default off, toggled in Settings › Writing › "Rich Text editor (beta)"). With it off, every editor on iOS is the native HTML-mode field. Android has HTML mode only.

#### Feature and screen table

| iOS feature / screen | iOS files | Android files | State | What differs |
|---|---|---|---|---|
| Writing tab root (Studio shell): "Writing" title, pseud switcher or "Not signed in · your writing stays on this iPhone", pinned 4-part bar Overview · Documents · Comments · Stats (2×2 at AX sizes), toolbar New Document + More menu (Writing Goal, New Work on AO3, Import from a URL, Requests, Your Works, AO3 Drafts, Series, Collections & Challenges, Gifts, Stats by Work, AO3 Inbox, Settings), 15-min AO3 freshness rule | `Studio/WritingStudioView.swift`, `Studio/StudioShellChrome.swift`, `Studio/StudioSection.swift` | `writing/WritingScreen.kt`, `app/MainScaffold.kt` (`WritingToolbarActions`) | Partial | Android shows the superseded iOS `WritingView` launchpad: Posting-as row, latest Draft row, "This Week" rows hard-coded "Unavailable", Inbox row, Your Works, Manage (Drafts, Series, Collections). No section bar, no offline/signed-out mode (shows "Log in to write"), no New Document, toolbar has only New Work. Cache-only: never fetches drafts itself. |
| Writing tab visibility rule | `App/AppRouter.swift` (`WritingTabRule`, `WritingTabStateStore`, `hasLiveLocalDocuments`) | `app/WritingTabVisibility.kt` | Partial | iOS: a live local manuscript shows the tab even signed out; signing out keeps it if one exists. Android returns false whenever signed out, and treats editor recovery copies (`WritingTextRecovery.hasLocalDrafts`) as "local drafts" instead of manuscripts. |
| Overview: Today ring, daily goal, streak, 7-day strip | `Studio/StudioOverviewView.swift`, `Studio/StudioOverviewCards.swift`, `Studio/StudioWritingDayLog.swift` (`Writing/day-log.json`, positive deltas only) | none | Missing | Android has no word log, goal or streak. |
| Overview: Continue card, Recent strip, Comments and Stats glances, Manage links / "Ready to share it?" (signed out) | `Studio/StudioOverviewView.swift`, `Studio/StudioOverviewCards.swift`, `Studio/StudioSection.swift` (excerpt helper) | `writing/WritingScreen.kt` (latest AO3 draft row, Inbox unread row only) | Partial | Android's continue row covers only the newest AO3 draft; no local docs, no needs-reply count, no stats glance. |
| Writing goal sheet (presets 250–2,000, off) | `Studio/StudioWritingDayLog.swift` (`StudioWritingGoal`, `StudioWritingGoalSheet`) | none | Missing | |
| Settings › Writing section (Start Writing, Daily Writing Goal, Rich Text editor (beta) toggle, footer) | `Settings/SettingsHubView.swift:95-102, 156-199` | `settings/SettingsPages.kt` (no Writing section) | Missing | |
| Start Writing without an account (signed-out Account card; creates a local manuscript and reveals the tab) | `Studio/StudioStartWriting.swift`, `Features/Account/AccountView.swift` (`showsStartWritingRow`, `startWritingLocally`, lines 83-88, 694-799) | `account/AccountScreen.kt:973-991` | Partial | Android's Start Writing row (signed in, tab hidden) opens the AO3 new-work form, as iOS signed-in does. The signed-out local-document path is missing. |
| Documents › Pages: search, chips All/Drafts/Posted/Gifts, Recent paper cards, featured manuscript with chapter dots and Add Chapter, other manuscripts, Loose Drafts; merges local works with AO3 works and drafts | `Studio/StudioDocumentsView.swift`, `StudioDocumentsPagesView.swift`, `StudioDocumentsModel.swift`, `StudioDocumentsCatalog.swift`, `StudioDocumentsManuscriptCards.swift` | none | Missing | Search matches work title, chapter titles, story-note names, AO3 fandoms, summary, gift recipients (no text search inside chapters). |
| Documents › Files: work folders with Posted / AO3 draft / device badges, sort, legend, Recently Deleted, on-device storage summary | `Studio/StudioFilesView.swift`, `Studio/StudioFilesRecentlyDeletedView.swift` | none | Missing | |
| Import a document (.docx, .txt, .md, .html) into a new local manuscript | `Studio/StudioFilesImporter.swift`, `Studio/StudioFilesDocxImport.swift` (reuses `Beta/BetaDOCXReader.swift` zip limits) | none | Missing | Markdown and HTML conversion are in-house (SwiftSoup for HTML). |
| Work Files: chapters with status badges (open, rename, duplicate, move up/down, delete), Story Notes (character/place/canon/timeline/other, pinned), For AO3 › Work details | `Studio/StudioWorkFilesView.swift`, `StudioWorkFilesModel.swift`, `StudioWorkFilesSections.swift` | none | Missing | |
| Local manuscript store: `work.json`, `chapters/<id>/chapter.json` + `body.html` + `versions/`, `storyNotes.json`, `annotations.json`, device id, 30-day Recently Deleted, interrupted-write `.tmp` rule | `Models/WritingDocument.swift`, `Services/WritingDocumentStore*.swift`, `Services/WritingDocumentIO.swift`, `Models/WritingAnnotationReanchor.swift` | none | Missing | Not in `.kudosbackup` or Folder Sync on iOS either (`docs/DATA_AND_PERSISTENCE_INVARIANTS.md:117-119`). |
| Version history (auto snapshot on first save after 10 min quiet, keep 20; destructive saves kept 30 days) | `Services/WritingDocumentStore+Chapters.swift` (`listVersions`, `restoreVersion`), `Editor/EditorMoreMenu.swift` (`versionHistory` item) | none | Missing | iOS stores versions but ships no browse/restore UI: the menu item is filtered out (`Editor/ChapterEditorScreenModel.swift:70-93`). Port the store behaviour; the UI does not exist to copy. |
| Local drafts list (Account › Drafts on This Device, flag on; Ideas inbox above works) | `Editor/LocalDraftsView.swift`, `Features/Account/AccountView.swift:742` | none | Missing | |
| Whole-chapter editor screen: Done, work title over chapter switcher, Notes + ••• capsule, chapter notes blocks, embedded field editor, status line (words today, goal, notes/TK count, Saved), accessibility-size header reflow | `Editor/ChapterEditorScreen*.swift`, `Editor/ChapterEditorScreenModel.swift`, `Editor/EditorHeader.swift`, `Editor/EditorStatusLine.swift`, `Editor/ChapterNotesBlocks.swift`, `Editor/ChapterEditorLocalScreen.swift`, `Editor/ChapterEditorDocumentBridge.swift` | `writing/WritingTextEditorScreen.kt` (single-field screen only) | Missing | Android opens one AO3 form field at a time. iOS also mirrors an AO3 chapter into a local copy when opened in this screen (flag on). |
| Chapter switcher menu (new chapter, status, words) | `Editor/ChapterSwitcherMenu.swift` | none | Missing | |
| ••• menu: Post/Update, Preview, Find, Save as AO3 Draft, Compare with Posted, Discard Changes, Chapter Title/Summary/Notes, Work Details, Edit Tags, Copy as AO3 HTML, Send to a Beta, Add Note, Format, Start/End Sprint, Delete Chapter | `Editor/EditorMoreMenu.swift`, `Editor/ChapterEditorScreenModel.swift` | `writing/WritingTextEditorScreen.kt` (Paste as plain text, Preview on AO3, Delete chapter) | Partial | Export As (EPUB/PDF/Word/HTML/Markdown/Text), Share, Print, Version History and Writing Tools are designed on iOS but hidden (`availableExportFormats: []`). Do not port them until iOS ships them. |
| Chapter metadata sheet ("For AO3": title, summary, notes with live AO3 limits amber at 90%, red over; "In Chapter": notes list) | `Editor/ChapterEditorNotesSheet.swift`, `Editor/ChapterNotesBlocks.swift` | `writing/WritingChapterFormScreen.kt` (AO3 chapter form only) | Partial | Android has the fields on the AO3 form but no in-editor sheet and no limit colouring. |
| HTML-mode field editor (native buffer, O(1) keystrokes, tag bar Text / Blocks & links, link alert, paste as plain text, preview, recovery prompt, spell-check on, autocorrect off) | `WritingTextEditor.swift`, `WritingNativeTextView.swift`, `Models/AO3Markup.swift`, `WritingPreviewView.swift` (`WritingTextEditorRow`) | `writing/WritingTextEditorScreen.kt`, `WritingNativeTextField.kt`, `WritingMarkup.kt`, `WritingBufferPreview.kt`, `WritingEditorSession.kt` | Matches | Same tag set and insertion rules; Android adds `p`/`br` to the comment vocabulary as iOS does. Android `inputType` sets neither `NO_SUGGESTIONS` nor auto-correct flags; iOS turns autocorrect and smart quotes off explicitly (device check). |
| Checkpoints and recovery copies (1.5 s idle / 20 s max, off-main writes, newest-5 pruning, unreadable copy skipped, recovery sheet, restore/copy text) | `WritingCheckpoint.swift`, `DraftSession+Checkpoints.swift`, `Services/WritingTextRecovery.swift`, `Services/WritingRecoveryWriter.swift` | `network/ao3/writing/recovery/WritingCheckpoint.kt`, `WritingRecoveryWriter.kt`, `WritingTextRecovery.kt`, `writing/WritingEditorSession.kt` | Matches | Both still write the E1 JSON format. Android also falls back to a "Recovered text.txt" share when the clipboard refuses. |
| DraftSession (owner, revision, hand-off state machine, explicit commit with IME composition, loss report, switch check, R1 no-op restore) | `DraftSession.swift`, `DraftSession+Handoff.swift`, `DraftSession+Checkpoints.swift` | `writing/WritingEditorSession.kt` | Partial | Android session has no owner/revision concept, so nothing to hand off to. |
| Rich Text mode: ProseMirror page from `editor-core`, `kudos-editor://` scheme, CSP, bridge v1, native keys bar over the keyboard (N3), edit menu, hardware shortcuts, system Find, appearance push, caret-follow and typewriter scrolling, undo routing, web-process-death fallback | `RichEditorWebView.swift`, `RichEditorWebView+NativeFeel.swift`, `RichEditorHost.swift`, `RichEditorBridge.swift`, `RichEditorBridge+NativeFeel.swift`, `RichEditorCommandMapping.swift`, `RichEditorNativeCommands.swift`, `RichEditorInputAccessory.swift`, `RichEditorScrolling.swift`, `WritingTextEditor+RichMode.swift`, `Resources/EditorCore/`, repo `editor-core/` | none (no WebView editor, no `androidx.webkit`, no `assets/editor/`) | Missing | Architecture doc E5 is not started on Android. The Android branch checkout has no `editor-core/` folder; it exists only on the iOS branch. |
| Pre-warm pool (one hidden WebView while on Writing screens; evicted on memory warning) | `RichEditorPrewarmPool.swift` | none | Missing | |
| Two views at once (Rich Text beside read-only HTML mirror on wide layouts) | `RichEditorHTMLMirror.swift` | none | Missing | Android twin would be tablets/unfolded foldables. |
| Format panel (marks, block styles, alignment, link form, image form, lists, hr, undo/redo, open table in HTML) | `Editor/FormatPanel.swift`, `Editor/FormatPanelForms.swift`, `Editor/EditorCommands.swift` | none | Missing | Needs Rich Text. |
| Keys bar (formatting keys, cursor/punctuation keys, Undo long-press Redo, word-slide caret movement) | `Editor/WritingKeysBar.swift`, `Editor/KeysBarWordSlide.swift` | none (Android has the HTML tag bar only) | Missing | |
| Paste report card ("Pasted 2,140 words from Google Docs", kept / removed / normalized) | `Editor/PasteReportCard.swift` | none | Missing | Rich Text paste path. |
| Notes in the text and TK markers (anchored by quote/prefix/suffix, re-anchored after edits, resolved state) | `Editor/ChapterEditorAnnotationsModel.swift`, `Editor/ChapterEditorAnnotationSheets.swift`, `Editor/ChapterEditorScreen+Annotations.swift`, `Editor/ChapterEditorParagraphScanner.swift`, `Models/WritingAnnotationReanchor.swift` | none | Missing | Private, never posted. |
| Story-note name chips on the keys bar (diacritic-insensitive prefix match) | `Editor/ChapterEditorAnnotationsModel.swift`, `Editor/ChapterEditorAnnotationSheets.swift` | none | Missing | |
| Word count (AO3 algorithm: text nodes, `--`→`—`, drop `'’‘-`, Han/Hiragana/Katakana/Thai per character, word runs incl. Join_Control) | `Models/AO3WordCounter.swift`, `editor-core/src/words/index.ts`, goldens `editor-core/test/golden/words.golden.json` | `network/ao3/writing/AO3WordCounter.kt` | Partial | Android omits `\p{Join_Control}`: it counts "a‌b" as 2 and "日‌本" as 2 (its test asserts this); iOS counts 1 and 3, checked against Ruby 3.4. Android has no `measure()` script-character breakdown and does not run the shared goldens. |
| Writing sprints (length picker, status row, 100-word haptic, Sprint Done sheet with 5-min bars, shareable numbers-only card, "best this week", Live Activity, Lock Screen widget count) | `Sprint/*.swift`, `KudosWidgets/SprintLiveActivity.swift`, `KudosShared/SprintActivityAttributes.swift`, `KudosShared/KudosWidgetSnapshot.swift` | none | Missing | Android twin: ongoing notification with chronometer; no Live Activity equivalent. |
| New Idea capture and Ideas inbox (App Intent from Lock Screen widget and Control Center control; save to inbox or a work's story notes; move later) | `Capture/*.swift`, `KudosShared/NewIdeaIntent.swift`, `KudosWidgets/LockScreenWidgets.swift` | none | Missing | Android twin: Quick Settings tile, launcher shortcut, Glance widget. |
| Dictation (iPhone, on-device only, commands for italic/new paragraph etc., panel replaces keyboard) | `Dictation/*.swift`, `Editor/...` via `ChapterEditorPhoneWriting.swift` | none | Missing | |
| Beta reading: send chapter as .docx with Track Changes on (or PDF), record which beta has which copy, import the returned .docx, compare against the HTML sent, accept suggestions one by one or all, returned comments become chapter notes | `Beta/*.swift`, `Services/WritingDocumentStore+Betas.swift` | none | Missing | |
| Edit a posted chapter: Changes view (struck deletions, highlighted additions, metadata changes), Discard Changes, unposted-changes dot | `Studio/StudioEditPostedModel.swift`, `Studio/StudioEditPostedView.swift`, `Editor/EditorHeader.swift` | none | Missing | Baseline is the text AO3 served at open; no posted copy is stored. |
| Post from the editor: Post Chapter sheet (to a posted work) and Post New Work sheet (required-field checklist "Post — <field> first", template) | `Studio/StudioPostChapterView.swift`, `StudioPostChapterSections.swift`, `StudioPostNewWorkView.swift`, `StudioPostNewWorkSections.swift`, `StudioPostModels.swift`, `StudioPostSubmissionModels.swift`, `StudioPostSharedEditors.swift` | none (Android posts only from `writing/WritingWorkFormScreen.kt` and `WritingChapterFormScreen.kt`) | Missing | Reuses the same AO3 form services Android already has. |
| Work Details (AO3 edit-page order: About, Tags, Creators with Invite / Remove Me, Connections, Who can see and comment, Give up or delete) | `Studio/StudioWorkDetailsView.swift`, `StudioWorkDetailsModel.swift`, `StudioWorkDetailsActions.swift` | `writing/WritingWorkFormScreen.kt` (classic form) | Partial | Same data on Android's work form; the Studio layout and the give-up (orphan) row are missing. |
| Studio Select (multi-select documents; bulk Edit, Orphan, Delete with frozen confirmation list, per-selection applicability) | `Studio/StudioSelectView.swift` | `author/AuthorProfileScreen.kt` (own-works selection → bulk edit) | Partial | Android bulk-selects only on the own author profile; no orphan or delete in bulk. |
| Studio Comments: inbox comments on your works, chips incl. Needs Reply (`span.replied`), thread with reply box, Post Reply, Mark Read | `Studio/StudioCommentsView.swift`, `StudioCommentsModel.swift`, `StudioCommentsThreadView.swift`, `StudioCommentsBoard.swift` | `account/AccountInboxPane` and inbox screens (Account), `network/ao3/inbox/AO3InboxParser.kt` (parses `isReplied`) | Partial | The parser already reads the replied state; no Writing-side Comments section or Needs Reply filter. |
| Studio Stats: AO3 stats page with year filter, totals, per-work table, changes since last look, sparklines, Kudos per Week from saved history | `Studio/StudioStatsView.swift`, `StudioStatsParts.swift`, `StudioStatsHistory.swift` | `network/ao3/author/AO3AuthorParser.kt` (`parseUserStats`, totals only) | Missing | Android reads account totals for the profile; no stats screen, per-work rows, year filter or history. |
| Stats by Work (AO3 stats page as is) | `WritingStatsView.swift` | none | Missing | |
| AO3 Drafts list (1x: expiry notice, "N days left" chip, Created date, pagination, New Work) | `WritingDraftsView.swift`, `Models/AO3WritingModels.swift` (`DraftExpiry`) | `account/WritingDraftsScreen.kt`, `WritingDraftsState.kt`, `WritingDraftsRepository.kt` | Matches | Same 30-day notice text, chip, created date and pager. |
| AO3 work form (new / draft / posted): title, rating, warnings, fandoms, categories, relationships, characters, additional tags, summary, notes, work text, associations, language, skin, publication date, chapters, complete, registered-only, moderation, Save Draft / Preview / Post, delete with implications | `WorkEditView.swift`, `WritingFormFields.swift`, `Services/AO3Client+Works.swift` | `writing/WritingWorkFormScreen.kt`, `WritingWorkFormState.kt`, `network/ao3/writing/AO3WorkForm*.kt`, `AO3WorkActions.kt` | Partial | Android lacks "Orphan Work…" and "Remove Me as Co-Creator". Rich chapter-1 editor route (flag on) absent. |
| Add / edit chapter (number, total, position "After chapter", last chapter, backdate, post without preview, save as draft, total-retry partial failure) | `AddChapterView.swift` | `writing/WritingChapterFormScreen.kt`, `WritingChapterFormState.kt`, `network/ao3/writing/AO3ChapterForm*.kt` | Matches (names and strings compared) | Rich chapter editor route (flag on) absent. |
| Chapters list (AO3 `/navigate`, drafts included for owner) | `WritingChaptersView.swift` | `writing/WritingChaptersScreen.kt` | Matches (names and strings only) | |
| AO3 preview (Edit, Post/Update) | `WritingPreviewView.swift` | `writing/WritingAO3PreviewScreen.kt` | Matches (names and strings only) | |
| Edit tags (1bp) and tag picker (1bu: autocomplete, chips, reorder, 20 recent, "From your other works") | `EditTagsView.swift`, `WritingTagsEditor.swift`, `WritingTagConvenience.swift` | `writing/WritingEditTagsScreen.kt`, `WritingTagsEditorScreen.kt`, `WritingTagsEditorState.kt` | Matches (names and strings only) | |
| Association pickers (collections and gifts, series incl. create, your pseuds vs invite a co-creator, inspired by / translation) | `WorkAssociationPickers.swift` | `writing/WritingAssociationPickers.kt`, `WritingCollectionsSearchState.kt` | Matches (names and strings only) | |
| Edit multiple works (1bn, three-state add/remove/leave, Leave as is for rating/language) | `EditMultipleWorksView.swift`, `BulkTagStatePicker.swift` | `writing/WritingBulkEditScreen.kt`, `WritingBulkEditState.kt`, `network/ao3/writing/AO3BulkEdit.kt` | Matches (names and strings only) | |
| Series edit and reorder (1br; delete is an AO3 link; one reorder write) | `SeriesEditView.swift`, `SeriesReorderDestination.swift` | `writing/WritingSeriesScreen.kt`, `WritingSeriesState.kt`, `network/ao3/writing/AO3SeriesForm*.kt`, `app/SeriesWorksScreen.kt` | Partial | Android lacks Orphan Series and Remove Me as Co-Creator on the series form. |
| Orphan sheet (work, several works, series; optional local copy first; final system alert) | `OrphanSheet.swift`, `WritingSubmissionFlows.swift` | none | Missing | |
| Writing Requests (co-creator invitations, works linking to yours, gifts accept/refuse, collection invitations) and Refused Gifts | `WritingRequestsView.swift`, `WritingRequestsModel.swift`, `WritingRequestsSubviews.swift`, `Services/AO3Client+WritingRequests.swift`, `Services/AO3WritingRequestActions.swift`, `Models/AO3WritingRequestModels.swift` | `account/AccountMoreOnAO3Screen.kt` (web links: Related works, Gifts, Co-Creator Requests) | Missing | Android only links out to AO3 pages. |
| Import works from URLs (max 25 works / 200 chapters, "may have gone through" gate) | `ImportWorkView.swift`, `Services/AO3Client+WritingWorkActions.swift` | none | Missing | |
| Recent writing tags carried in backups (`writing.recentTags.v1` in settings extras) and writing recovery copies in `.kudosbackup` (`manifest.writingRecovery`) | `Services/KudosBackup.swift:667, 739, 814, 2509, 3483, 5199`, `Services/BackupAppState.swift` | `data/preferences/SettingsRepository.kt:126`, `backup/SyncManifestPassthrough.kt` | Partial | Android stores recent tags as "outside backup" and neither captures nor applies `writingRecovery`; it only passes unknown manifest keys through on merge. |
| On-device storage figure counts recovery copies | `Services/LocalDataFootprint.swift` | `settings/LocalDataFootprint.kt`, `settings/SettingsPages.kt:572` | Matches | Both omit local manuscripts (see iOS bugs). |

#### Possible iOS bugs

1. **Two different draft lifetimes in the copy.** `WritingDraftsView.swift:160` says "AO3 deletes an unposted draft 30 days after you create it" (and its comment explains the spec's 29 is off by one). But `Editor/EditorMoreMenu.swift:228` ("AO3 keeps drafts for 29 days"), `Studio/StudioPostNewWorkSections.swift:380` and `Studio/StudioPostChapterSections.swift:247` ("deleted by AO3 29 days after it is created") interpolate `DraftExpiry.noticeOffsetDays` (`Models/AO3WritingModels.swift:1145`), which is the offset of AO3's *notice date*, not the lifetime. The same rule reads 30 in one place and 29 in three. Android should use 30 everywhere and iOS should get a `DraftExpiry.lifetimeDays = 30` for those three strings.
2. **Storage/Privacy figure leaves out local manuscripts.** `Services/LocalDataFootprint.swift:30-39, 77-80` counts only `WritingTextRecovery`'s folder as "the reader's own work", and its comment says a privacy screen that omitted unpublished writing would answer the wrong question. Application Support `Writing/` (manuscripts, `versions/`, `Recently Deleted/`, `day-log.json`), `Ideas/ideas.json` and `Sprints/sprints.json` are not counted.
3. **Editor bundle licences are not shown in the app.** `Settings/LegalNoticesView.swift` shows only `LICENSE` and `Legal/ThirdPartyNotices.txt`; the latter has no ProseMirror, parse5, entities, orderedmap, rope-sequence or w3c-keyname entries. Those notices exist in `Resources/EditorCore/THIRD-PARTY-NOTICES.txt`, which ships in the bundle but nothing displays it. The otwarchive (GPL-2.0-or-later) derivation note is only in the repo's `editor-core/NOTICE`. Compliance is arguably met by shipping the file; user visibility is not.
4. **Daily goal ignores the AO3 forms when the Rich Text beta is off** (low confidence, may be intended). The day log is attached only in `Editor/ChapterEditorScreen.swift:262` (`writingDayLogHost`). With the flag off, `WorkEditView` and `AddChapterView` use the legacy `WritingTextEditorRow`, so words typed into an AO3 chapter there never reach Today or the streak.
5. **Version history is unreachable.** `WritingDocumentStore` keeps automatic and destructive snapshots and has `restoreVersion`, and `EditorMoreMenu` computes a "N saved versions" subtitle, but `ChapterEditorMenuCapabilities.visibleActions` never includes `.versionHistory`. Destructive saves (paste-report undo, beta accept, restore) promise a 30-day copy the writer cannot open.
6. **Documents search is not diacritic-insensitive.** `Studio/StudioDocumentsCatalog.swift:179-193` uses `lowercased().contains`, while the keys-bar name chips (`Editor/ChapterEditorAnnotationsModel.swift`) match "aodhan" to "Aodhán". Searching Documents for "aodhan" misses that story note.
7. **Dead code, not a user bug:** `Features/Writing/WritingView.swift` (803 lines) is no longer mounted; `StudioAO3Load`'s comment "This branch predates it" (`Studio/WritingStudioView.swift:7`) and `StudioDocumentsModel.swift:412` are stale. Android should not keep porting from `WritingView`.

#### Android-only features

- `writing/WritingEditorDemoScreen.kt` and the `writing-*-demo` / `writing-editor-fixture` routes in `app/Routes.kt` (DEBUG builds only; fixture entrances).
- `writing/WritingScreen.kt` "This Week" panel showing Kudos / Hits / Comments as "Unavailable" with a footnote. iOS Studio has no such placeholder rows.
- Recovery text falls back to sharing a "Recovered text.txt" file when the clipboard refuses (`writing/WritingTextEditorScreen.kt:393-398`).
- The Writing tab counts editor recovery copies as a reason to show the tab (`app/WritingTabVisibility.kt`, `WritingTextRecovery.hasLocalDrafts`). iOS counts manuscripts instead.

#### Dependencies and licenses

| Side | Component | Used for | Licence | Notes |
|---|---|---|---|---|
| Both | Kudos itself | whole app | AGPL-3.0 (`LICENSE` on both branches) | Copyleft, but it is the project's own licence. |
| iOS (and future Android) | `editor-core/` (Kudos's own JS package, `package.json` `"license": "AGPL-3.0-only"`) | Rich Text canvas, AO3 sanitizer, ParagraphMaker, serializer, paste cleaner, word counter | AGPL-3.0-only; parts derived from otwarchive under GPL-2.0-or-later (`editor-core/NOTICE`) | Copyleft by origin, but GPL-2.0-or-later is compatible with AGPL-3.0 and the code is Kudos's own port with attribution. No action needed for Android beyond shipping the same NOTICE. `test/golden/generate/upstream/otwarchive/` vendors otwarchive Ruby for test tooling only (not shipped). |
| iOS bundle (and future Android) | parse5 8.1.1, prosemirror-commands/-history/-keymap/-model/-schema-list/-state/-transform/-view, orderedmap, rope-sequence, w3c-keyname | `Resources/EditorCore/editor.js` | MIT | Permissive. Same bundle goes into Android assets. |
| iOS bundle | entities 9.0.0 (parse5 dependency) | HTML entity decoding | BSD-2-Clause | Permissive. |
| editor-core dev only | esbuild, typescript, jsdom, fast-check, @types/* | build and tests | MIT / Apache-2.0 | Not shipped. |
| iOS | SwiftSoup 2.13.5 | `AO3WordCounter`, beta DOCX writer, HTML import | MIT | Android equivalent already in use: jsoup 1.22.2 (MIT). |
| iOS | `Reading/MiniZip.swift` + Apple `Compression` | beta .docx read/write, Studio .docx import | Kudos code + Apple SDK | Android: `java.util.zip` (platform) or Apache Commons Compress 1.28.0 (Apache-2.0, already in `libs.versions.toml`). |
| iOS | WebKit, Speech (`SFSpeechRecognizer` on-device), ActivityKit, WidgetKit, AppIntents, UIKit printing (`UIMarkupTextPrintFormatter`) | Rich Text host, dictation, sprint Live Activity, widgets, beta PDF | Apple SDK | Android: system WebView + `androidx.webkit` (Apache-2.0, not yet in `libs.versions.toml`), `android.speech.SpeechRecognizer` (`createOnDeviceSpeechRecognizer`, API 31+; minSdk is 26, so gate it), ongoing notification for sprints, Glance (Apache-2.0) or a Quick Settings tile for New Idea, `WebView.createPrintDocumentAdapter` / `PdfDocument` for PDF. |
| Android fallback (doc §4, D2) | CodeMirror 6 | HTML mode only if the native field fails the B1 typing gate | MIT | Not needed unless the gate fails. |
| Android | jsoup 1.22.2 | `AO3WordCounter.kt`, form parsers | MIT | |

Copyleft findings: **none of the third-party editor or word-counter dependencies on iOS is copyleft.** The only copyleft code is Kudos's own (AGPL-3.0) and its otwarchive-derived port (GPL-2.0-or-later, compatible). The rejected alternatives in `docs/WRITING_EDITOR_ARCHITECTURE.md` §4 include copyleft engines (TinyMCE LGPL, Aztec GPL-2.0); neither is used on either side, and Android must not pick them up. The `cleanroom-*` and `rd-license-editor` branches named in the task are not present in either local checkout (no local or remote-tracking refs, and no mention in docs or TASKS), so I could not see what they changed.

Licence display: Android's About screen (`account/AboutScreen.kt:101-121`) lists only jsoup, Readium and ao3_api, and there is no third-party notices file on Android at all. Shipping the editor bundle on Android requires showing `THIRD-PARTY-NOTICES.txt` and `editor-core/NOTICE`.

#### Work packages

Android storage choice for all local-writing packages: **files under `filesDir/Writing/`, byte-compatible with iOS's layout**, not Room. iOS keeps them as JSON + HTML files, out of SwiftData, backup and sync; matching that avoids a Room migration and keeps a future sync format shared. Android has `android:allowBackup="false"`, so OD4 (recovery copies in device backups) is moot on Android; record that in DECISIONS rather than change it.

- **ID:** WRITE-1
- **Title:** Local manuscript store (data model, file store, Recently Deleted, versions, notes, annotations)
- **Scope:** Port `WritingDocumentStore` and its models as a Kotlin class whose disk work runs on `Dispatchers.IO.limitedParallelism(1)`: works, chapter order, chapters with `body.html`, `bodySavedAt`, AO3 word count, status (local / AO3 draft / posted); story notes; annotations with quote/prefix/suffix anchors and re-anchoring; 30-day Recently Deleted with deletion markers and crash settling; `.tmp` writes never promoted; automatic versions (first save after 10 min, keep 20) and 30-day destructive versions; device id file; beta-copy records file. Same paths and JSON keys as iOS so a later sync or transfer needs no conversion.
- **iOS reference files:** `Models/WritingDocument.swift`, `Models/WritingAnnotationReanchor.swift`, `Services/WritingDocumentStore.swift`, `+Chapters.swift`, `+Notes.swift`, `+Betas.swift`, `Services/WritingDocumentIO.swift`
- **Android files it changes:** new `writing/store/` (e.g. `WritingDocumentModels.kt`, `WritingDocumentStore.kt`, `WritingDocumentIO.kt`, `WritingAnnotationReanchor.kt`)
- **Shared files (touched by other areas too):** `app/KudosAppContainer.kt` (one store instance); `settings/LocalDataFootprint.kt` (decide whether to count `Writing/`; iOS does not, see iOS bug 2).
- **Depends on:** none
- **Size:** L
- **Tests to add:** port `KudosTests/WritingDocumentStoreTests.swift`, the re-anchor cases in `KudosTests/ChapterEditorAnnotationTests.swift`; JSON round-trip fixtures written by iOS read by Android.
- **Device-only checks:** kill the app mid-save and confirm no `.tmp` is promoted; Recently Deleted entries expire after 30 days with the device clock moved.

- **ID:** WRITE-2
- **Title:** AO3 word counter parity and shared goldens
- **Scope:** Add `\p{Join_Control}` (ZWNJ/ZWJ) to Android's word-character class, add `measure()` with the script-character count, and run `editor-core/test/golden/words.golden.json` and `words-cases.json` in Android unit tests. Fix the two assertions in Android's `AO3WordCounterTests.kt` that encode the old behaviour.
- **iOS reference files:** `Models/AO3WordCounter.swift`, `KudosTests/AO3WordCounterTests.swift`, `KudosTests/AO3WordCounterGoldenTests.swift`, `editor-core/src/words/index.ts`
- **Android files it changes:** `network/ao3/writing/AO3WordCounter.kt`, its test
- **Shared files (touched by other areas too):** test resources copy of the golden JSON (also used by WRITE-3).
- **Depends on:** none
- **Size:** S
- **Tests to add:** `AO3WordCounterGoldenTests` equivalent; Persian ZWNJ case; "日‌本" = 3.
- **Device-only checks:** none.

- **ID:** WRITE-3
- **Title:** editor-core on Android: asset pipeline, licences, bridge fixtures
- **Scope:** Make `editor-core`'s `npm run bundle` also copy `dist/` into `android/app/src/main/assets/editor/` (or a Gradle copy task), add `androidx.webkit` to the version catalog for `WebViewAssetLoader` at `https://appassets.androidplatform.net/editor/`, and show the bundle's `THIRD-PARTY-NOTICES.txt` and `editor-core/NOTICE` from About. Load `editor-core/test/bridge-fixtures/` in Kotlin tests so both platforms read the same command fixtures.
- **iOS reference files:** `editor-core/scripts/bundle.ts`, `RichEditorWebView.swift` (`RichEditorBundleLocation`, CSP), `RichEditorCommandMapping.swift`, `KudosTests/RichEditorBridgeFixtureTests.swift`, `Settings/LegalNoticesView.swift`
- **Android files it changes:** `assets/editor/*` (generated), new `writing/rich/RichEditorAssets.kt`
- **Shared files (touched by other areas too):** `android/gradle/libs.versions.toml`, `android/app/build.gradle.kts`, `account/AboutScreen.kt` (Open-Source Components / notices), `editor-core/scripts/bundle.ts` (iOS build too).
- **Depends on:** none
- **Size:** S
- **Tests to add:** bundle present and version matches `bridgeVersion`/`schemaVersion`; fixture parse test.
- **Device-only checks:** About shows the notices.

- **ID:** WRITE-4
- **Title:** DraftSession for Android and the Rich Text host (E5)
- **Scope:** Grow `WritingEditorSession` into iOS's `DraftSession`: owner and revision, explicit commit that finishes IME composition, hand-off state machine HTML↔Rich (§7.3–7.4), loss-report confirmation, switch check (§7.11), R1 no-op restore, web-process-death fallback to HTML with the last checkpoint (`onRenderProcessGone`). Build the WebView host (navigation blocked except the asset origin, CSP, JSON-only bridge v1, focus and keyboard per §7.7/N13), pre-warm one hidden WebView while on Writing screens, and the device-local "Rich Text editor (beta)" flag. Run the §9.2 HTML-mode gate (B1 on a Pixel 6a class with the 510,000-char fixture) and record the result in the E5 row.
- **iOS reference files:** `DraftSession.swift`, `DraftSession+Handoff.swift`, `DraftSession+Checkpoints.swift`, `RichEditorHost.swift`, `RichEditorBridge.swift`, `RichEditorBridge+NativeFeel.swift`, `RichEditorWebView*.swift`, `RichEditorScrolling.swift`, `RichEditorPrewarmPool.swift`, `RichEditorNativeCommands.swift`, `WritingTextEditor+RichMode.swift`, `docs/WRITING_EDITOR_ARCHITECTURE.md` §5–§11
- **Android files it changes:** `writing/WritingEditorSession.kt`, `writing/WritingTextEditorScreen.kt`, new `writing/rich/` (host, bridge, prewarm)
- **Shared files (touched by other areas too):** `data/preferences/SettingsRepository.kt` (flag key, device-local, not in backup), `settings/SettingsPages.kt` (toggle row; coordinate with WRITE-7).
- **Depends on:** WRITE-3
- **Size:** XL
- **Tests to add:** port `DraftSessionHandoffTests`, `DraftSessionCheckpointTests`, `DraftSessionFormatCommandTests`, `RichEditorBridgeAndHostTests`, `RichEditorPrewarmAndMirrorTests`; budgets B2, B9–B11 measured by hand.
- **Device-only checks:** Gboard suggestions, glide typing and voice typing in Rich Text; Japanese/Chinese composition across a switch; killing the WebView renderer mid-typing; B1/B2 typing latency on a mid-range phone; keyboard shows on programmatic focus.

- **ID:** WRITE-5
- **Title:** Whole-chapter editor screen and chrome
- **Scope:** Port `ChapterEditorScreen` for local manuscripts (and AO3 chapters when the flag is on): header with Done, title over chapter switcher, Notes and ••• capsule; chapter switcher with new chapter; status line (today's words, goal, notes/TK count, Saved); "For AO3" metadata sheet with AO3 limits (amber at 90%, red over); ••• menu with exactly iOS's visible items (hide Export, Share, Print, Version History, Writing Tools as iOS does); Copy as AO3 HTML; save-before-leave failure alert. HTML mode works without WRITE-4; Format panel, keys bar, Find and paste report light up when WRITE-4 lands.
- **iOS reference files:** `Editor/ChapterEditorScreen*.swift`, `Editor/ChapterEditorScreenModel.swift`, `Editor/ChapterEditorLocalScreen.swift`, `Editor/ChapterEditorDocumentBridge.swift`, `Editor/EditorHeader.swift`, `Editor/EditorStatusLine.swift`, `Editor/EditorMoreMenu.swift`, `Editor/ChapterSwitcherMenu.swift`, `Editor/ChapterEditorNotesSheet.swift`, `Editor/ChapterNotesBlocks.swift`, `Editor/FormatPanel*.swift`, `Editor/EditorCommands.swift`, `Editor/WritingKeysBar.swift`, `Editor/PasteReportCard.swift`, `Editor/WritingTextEditor+Embedding.swift`
- **Android files it changes:** new `writing/editor/` (screen, header, status line, menu, switcher, notes sheet, format panel, keys bar, paste card)
- **Shared files (touched by other areas too):** `app/Routes.kt` (local-document route), `app/AppNavHost.kt`, theme tokens in `ui/subject/` if new badge colours are needed (Light, Sepia, Dark, OLED).
- **Depends on:** WRITE-1 (local mode), WRITE-4 (rich-only parts)
- **Size:** L
- **Tests to add:** port `ChapterEditorScreenTests`, `EditorChromeTests`, `EditorBoardCopyTests`, `ChapterEditorRoutePrivacyTests`, `WritingLargeChapterLayoutTests`.
- **Device-only checks:** header reflow at the largest font size; status line updates while typing without jank on a 510k chapter; back gesture with an unsaved failure.

- **ID:** WRITE-6
- **Title:** Notes in the text, TK markers and story-note name chips
- **Scope:** Add Note from a selection, TK markers, the "In Chapter" list with paragraph labels, resolve and delete, re-anchoring after edits (lost notes listed), and up to three story-note name chips on the keys bar (case- and diacritic-insensitive prefix). Private, never posted.
- **iOS reference files:** `Editor/ChapterEditorAnnotationsModel.swift`, `Editor/ChapterEditorAnnotationSheets.swift`, `Editor/ChapterEditorScreen+Annotations.swift`, `Editor/ChapterEditorParagraphScanner.swift`
- **Android files it changes:** `writing/editor/` annotation files
- **Shared files (touched by other areas too):** none beyond WRITE-1's store.
- **Depends on:** WRITE-1, WRITE-5
- **Size:** M
- **Tests to add:** port `ChapterEditorAnnotationTests`, `AnnotationNotePreservationTests` (writing cases).
- **Device-only checks:** anchoring a note in Rich Text and in HTML mode; chips with an accented name on Gboard.

- **ID:** WRITE-7
- **Title:** Writing Studio shell, Overview, goal, Start Writing and tab rule
- **Scope:** Replace `WritingScreen` with the Studio shell: section bar (persisted selection, 2×2 at large text), pseud switcher or offline line, New Document, More menu in iOS order, signed-out panels for Comments and Stats, 15-min freshness rule for drafts/stats. Overview: Today ring, goal, streak, 7-day strip from a ported day log, Continue, Recent, glances, Manage or "Ready to share it?". Goal sheet; Settings › Writing section (Start Writing, Daily Writing Goal, Rich Text toggle slot); signed-out "Write without an account" on Account; Writing tab rule shows the tab for a live local manuscript even signed out (drop recovery copies as the signal).
- **iOS reference files:** `Studio/WritingStudioView.swift`, `Studio/StudioShellChrome.swift`, `Studio/StudioSection.swift`, `Studio/StudioOverviewView.swift`, `Studio/StudioOverviewCards.swift`, `Studio/StudioWritingDayLog.swift`, `Studio/StudioStartWriting.swift`, `Studio/StudioBoardPresentation.swift`, `App/AppRouter.swift` (`WritingTabRule`), `Settings/SettingsHubView.swift`, `Features/Account/AccountView.swift`
- **Android files it changes:** `writing/WritingScreen.kt` (rewrite), new `writing/studio/` (shell, overview, day log, goal sheet)
- **Shared files (touched by other areas too):** `app/WritingTabVisibility.kt`, `app/Routes.kt` (`WritingRoute`, `Routes.Writing`), `app/AppNavHost.kt`, `app/MainScaffold.kt` (`WritingShellChrome` / toolbar), `settings/SettingsPages.kt`, `account/AccountScreen.kt`, `data/preferences/SettingsRepository.kt` (goal key `writingStudioDailyWordGoal`, section key; device-local, not backed up, as iOS).
- **Depends on:** WRITE-1 (local documents and Start Writing); the AO3 parts can start without it.
- **Size:** L
- **Tests to add:** port `StudioShellTests`, `StudioBoardCopyTests`, `WritingTabReloadTests` (as `StudioAO3Load`), `WritingScreensPresentationTests`; update `WritingTabVisibilityTest` for the signed-out local case.
- **Device-only checks:** day rollover at midnight and time-zone change; tab appears immediately after Start Writing signed out; section bar at the largest font size.

- **ID:** WRITE-8
- **Title:** Documents section (Pages, Files, Work Files, import, Recently Deleted, local drafts list)
- **Scope:** Pages with search, chips, Recent cards, featured manuscript and Loose Drafts, merging local works with AO3 works and drafts; Files with folder badges, sort, storage summary and Recently Deleted (restore, delete now, empty); Work Files with chapter actions and Story Notes; import of .docx/.txt/.md/.html into a new manuscript (in-house Markdown, jsoup for HTML, zip limits as iOS); Account › Drafts on This Device and the Ideas inbox header (flag on).
- **iOS reference files:** `Studio/StudioDocuments*.swift`, `Studio/StudioFiles*.swift`, `Studio/StudioWorkFiles*.swift`, `Editor/LocalDraftsView.swift`, `Beta/BetaDOCXReader.swift` (limits), `Beta/BetaShareHelpers.swift` (20 MB cap)
- **Android files it changes:** new `writing/studio/documents/`, `writing/studio/files/`, new `writing/docx/DocxReader.kt` (shared with WRITE-12)
- **Shared files (touched by other areas too):** `app/Routes.kt`, `app/AppNavHost.kt`, `account/AccountScreen.kt` (Drafts on This Device row), the existing Storage Access Framework picker plumbing used by library import (one-picker rule, check `Scripts/check-invariants.sh` equivalent).
- **Depends on:** WRITE-1, WRITE-7 (shell)
- **Size:** L
- **Tests to add:** port `StudioDocumentsCatalogTests`, `StudioDocumentsDocxImportTests`, `StudioDocumentsFilesAndSelectTests` (files part), `LocalDraftsViewTests`, `UserDocumentImportTests` (writing cases).
- **Device-only checks:** importing a real Word and Google Docs .docx; a hostile zip is refused; picker from Drive/Files providers.

- **ID:** WRITE-9
- **Title:** Post from the editor, Work Details, edit posted chapters
- **Scope:** Post Chapter sheet and Post New Work sheet from a local manuscript (required-field checklist and "Post — <field> first" phrasing, templates, preview), using Android's existing `AO3WorkFormRepository`/chapter form services; Work Details in AO3 edit-page order; Changes view for posted chapters with Discard Changes and the unposted-changes dot; Save as AO3 Draft. Fix the 29/30-day copy (use 30) rather than port iOS bug 1.
- **iOS reference files:** `Studio/StudioPost*.swift`, `Studio/StudioWorkDetails*.swift`, `Studio/StudioEditPosted*.swift`, `WorkPostRefusal.swift`
- **Android files it changes:** new `writing/studio/post/`, `writing/studio/details/`, `writing/editor/` (Changes view)
- **Shared files (touched by other areas too):** `network/ao3/writing/AO3WorkFormRepository.kt`, `AO3WorkForm.kt`, `AO3ChapterForm.kt` (read-only reuse; any change coordinates with the AO3 forms owner), `network/ao3/writes/AO3WriteRepository.kt` (single-shot write rules).
- **Depends on:** WRITE-1, WRITE-5
- **Size:** L
- **Tests to add:** port `StudioPostTests`, `StudioPostSubmissionAndDetailsTests`, `WritingPreviewChaptersTests`, `AO3WritingWritePathAndCopyTests` (post cases).
- **Device-only checks:** a real post, update and draft save against AO3 are release-gate items, not agent tasks (`docs/AO3_NETWORKING_POLICY.md:74-79`).

- **ID:** WRITE-10
- **Title:** Studio Comments section
- **Scope:** Writing-side list of inbox comments on your works with chips incl. Needs Reply (from `span.replied`), opened thread with reply box, Post Reply through the existing comment submission guard, and Mark Read through the inbox bulk form; link to the full Inbox for the rest.
- **iOS reference files:** `Studio/StudioComments*.swift`
- **Android files it changes:** new `writing/studio/comments/`
- **Shared files (touched by other areas too):** `network/ao3/inbox/AO3InboxParser.kt`, `AO3InboxRepository.kt`, the comments composer (owned by the Comments area).
- **Depends on:** WRITE-7 (shell)
- **Size:** M
- **Tests to add:** port `StudioCommentsTests`, `StudioCommentsSubmissionTests`.
- **Device-only checks:** reply posting is a release-gate item.

- **ID:** WRITE-11
- **Title:** Studio Stats and Stats by Work
- **Scope:** Parse AO3's full stats page (year filter, totals, per-work figures), save a snapshot per account and year on each load, and show changes since the last look, sparklines and Kudos per Week; plus the plain Stats by Work screen. Device-local history, per account.
- **iOS reference files:** `Studio/StudioStatsView.swift`, `Studio/StudioStatsParts.swift`, `Studio/StudioStatsHistory.swift`, `WritingStatsView.swift`, `KudosTests/AO3UserStatsParsingTests.swift`
- **Android files it changes:** new `writing/studio/stats/`, new or extended stats parser in `network/ao3/author/`
- **Shared files (touched by other areas too):** `network/ao3/author/AO3AuthorParser.kt` (`parseUserStats`), `AO3AuthorModels.kt` (`AO3UserStats`), `network/ao3/AO3PageCache.kt` (`Kind.Stats`). Home's weekly stats line (Home area) reads the same data.
- **Depends on:** WRITE-7
- **Size:** M
- **Tests to add:** port `StudioStatsHistoryTests`, `AO3UserStatsParsingTests`.
- **Device-only checks:** year filter against a real account with several years.

- **ID:** WRITE-12
- **Title:** Beta reading
- **Scope:** Send a chapter as .docx with Track Changes on (and PDF), record beta copies, import a returned .docx (size and zip limits), compare with the HTML sent (smart-quote folding, word diff, tracked insert/delete, comments), accept one or all suggestions with the live-HTML placement check, and turn returned comments into chapter notes.
- **iOS reference files:** `Beta/*.swift`, `Services/WritingDocumentStore+Betas.swift`
- **Android files it changes:** new `writing/beta/`, `writing/docx/` (writer; reader shared with WRITE-8)
- **Shared files (touched by other areas too):** `res/xml/file_paths.xml` (FileProvider for sharing the .docx/PDF).
- **Depends on:** WRITE-1, WRITE-6; WRITE-4 for accepting in Rich Text (HTML-mode accept can ship first)
- **Size:** XL
- **Tests to add:** port `BetaRoundTripTests`, `BetaPlacementAndStoreTests`, `DraftSessionPhoneAndBetaTests` (beta part); open the writer's output in a .docx validator.
- **Device-only checks:** round trip through Microsoft Word for Android and Google Docs; PDF render with no network.

- **ID:** WRITE-13
- **Title:** Writing Requests, Import from URL, Orphan, Remove Me as Co-Creator
- **Scope:** Native Requests screen (co-creator invitations, works linking to yours, gifts accept/refuse, collection invitations) and Refused Gifts, loaded only on open and sequentially; Import from a URL (25 works / 200 chapters); Orphan sheet for a work, several works and a series with optional local copy first; Remove Me as Co-Creator on work and series forms. All writes single-shot, toggles re-read state first.
- **iOS reference files:** `WritingRequests*.swift`, `ImportWorkView.swift`, `OrphanSheet.swift`, `WritingSubmissionFlows.swift`, `Services/AO3Client+WritingRequests.swift`, `Services/AO3WritingRequestActions.swift`, `Services/AO3Client+WritingWorkActions.swift`, `Models/AO3WritingRequestModels.swift`
- **Android files it changes:** new `writing/requests/`, `writing/WritingImportScreen.kt`, `writing/WritingOrphanSheet.kt`, `network/ao3/writing/` (request and orphan forms), `writing/WritingWorkFormScreen.kt` and `WritingSeriesScreen.kt` (new rows)
- **Shared files (touched by other areas too):** `network/ao3/writes/AO3WriteRepository.kt`, `account/AccountMoreOnAO3Screen.kt` (swap web links for native rows), the library save path used for "keep a copy first".
- **Depends on:** none (WRITE-7 only for the menu entry)
- **Size:** L
- **Tests to add:** port `AO3WritingRequestsTests`, `AO3WritingRequestsSafetyTests`, `AO3WritingRequestsScreensTests`, `AO3WritingRequestsP3Tests`, `AO3WritingRequestsWorkActionsTests`, `AO3WriteDispatchFenceTests`; REGRESSION_TEST_MATRIX row "Writing actions — requests, orphan, remove me, import (T-575)".
- **Device-only checks:** live writes are release-gate items.

- **ID:** WRITE-14
- **Title:** Studio Select (bulk actions over documents)
- **Scope:** Multi-select in Documents with per-selection applicability (Edit via the existing bulk editor, Orphan up to the URL cap, Delete with a frozen confirmation list).
- **iOS reference files:** `Studio/StudioSelectView.swift`, `EditMultipleWorksView.swift`
- **Android files it changes:** new `writing/studio/select/`, `writing/WritingBulkEditScreen.kt` (entry from Studio)
- **Shared files (touched by other areas too):** `ui/components/` remote work selection (`rememberRemoteWorkSelection`, used by Author profiles).
- **Depends on:** WRITE-8, WRITE-13
- **Size:** M
- **Tests to add:** port `StudioDocumentsFilesAndSelectTests` (select part), `T609ConcealedBulkTests` (writing cases).
- **Device-only checks:** none beyond release-gate writes.

- **ID:** WRITE-15
- **Title:** Sprints and New Idea capture
- **Scope:** Sprint controller (length picker, status row, haptic every 100 words, Sprint Done sheet with 5-min bars, numbers-only share image, best-this-week from `Sprints/sprints.json`), shown as an ongoing notification with a chronometer in place of the Live Activity. New Idea sheet, Ideas inbox (`Ideas/ideas.json`, refuse to overwrite an unreadable file), move into a work's story notes, remembered destination; entry points as a Quick Settings tile and a launcher shortcut (and optionally a Glance widget).
- **iOS reference files:** `Sprint/*.swift`, `Capture/*.swift`, `KudosShared/NewIdeaIntent.swift`, `KudosShared/SprintActivityAttributes.swift`, `KudosWidgets/SprintLiveActivity.swift`, `KudosWidgets/LockScreenWidgets.swift`
- **Android files it changes:** new `writing/sprint/`, `writing/capture/`, a `TileService`
- **Shared files (touched by other areas too):** `AndroidManifest.xml` (tile service, shortcuts, `POST_NOTIFICATIONS` already used by other areas?), notification channels setup, `res/xml/` shortcuts.
- **Depends on:** WRITE-1, WRITE-5
- **Size:** M
- **Tests to add:** port `SprintTests`, `NewIdeaTests`.
- **Device-only checks:** sprint notification on the lock screen; tile adds an idea while another app is open; sprint ends correctly after the app was backgrounded.

- **ID:** WRITE-16
- **Title:** Dictation and keys-bar word slide
- **Scope:** On-device dictation only (`createOnDeviceSpeechRecognizer`, API 31+; hide below), command parser (italic on/off, new paragraph and the rest), panel replacing the keyboard, restart on recogniser timeout without losing words; horizontal slide on the keys bar moves the caret by words.
- **iOS reference files:** `Dictation/*.swift`, `Editor/KeysBarWordSlide.swift`
- **Android files it changes:** new `writing/dictation/`, `writing/editor/` keys bar
- **Shared files (touched by other areas too):** `AndroidManifest.xml` (`RECORD_AUDIO`).
- **Depends on:** WRITE-5 (WRITE-4 for formatting commands in Rich Text)
- **Size:** M
- **Tests to add:** port `DictationTests` (parser), word-slide distance tests.
- **Device-only checks:** on-device recognition with networking off; permission denial path.

- **ID:** WRITE-17
- **Title:** Writing data in backups
- **Scope:** Capture and apply `manifest.writingRecovery` exactly as iOS (file-name shape check, add or replace only with a newer save of the same session, never remove) and carry `writing.recentTags.v1` in settings extras as iOS does. Local manuscripts, goal, day log, sprints and ideas stay out, matching iOS.
- **iOS reference files:** `Services/BackupAppState.swift`, `Services/KudosBackup.swift:667, 739, 814-815, 2509, 3483, 5199`, `docs/SYNC_OPERATION_MATRIX.md:316`
- **Android files it changes:** `backup/BackupManifest.kt`, `BackupExporter.kt`, `BackupImporter.kt`, `BackupMergeService.kt`
- **Shared files (touched by other areas too):** `backup/SyncManifestPassthrough.kt`, `data/preferences/SettingsRepository.kt:126, 780` (backup area owns these).
- **Depends on:** none
- **Size:** S
- **Tests to add:** iOS-made archive with recovery copies restores on Android and back; a malicious file name is refused.
- **Device-only checks:** none.

- **ID:** WRITE-18
- **Title:** Two views at once on wide layouts
- **Scope:** On tablets and unfolded foldables, show Rich Text beside a read-only HTML mirror updated by block splices; phones keep one view.
- **iOS reference files:** `RichEditorHTMLMirror.swift`, `docs/WRITING_EDITOR_ARCHITECTURE.md` §7.10
- **Android files it changes:** `writing/rich/` mirror, `writing/editor/` layout
- **Shared files (touched by other areas too):** window-size class helpers used by the app shell.
- **Depends on:** WRITE-4, WRITE-5
- **Size:** M
- **Tests to add:** port `RichEditorPrewarmAndMirrorTests` (mirror part).
- **Device-only checks:** fold/unfold mid-edit keeps the owner and caret.

Parallel start: WRITE-1, WRITE-2, WRITE-3, WRITE-13 and WRITE-17 have no dependencies. WRITE-7's AO3-only parts can start alongside WRITE-1.

#### Method

Read `docs/WRITING_EDITOR_ARCHITECTURE.md`, `editor-core/package.json`, `NOTICE`, `README.md`, `scripts/bundle.ts`, the bundled `Resources/EditorCore/THIRD-PARTY-NOTICES.txt` and `package-lock.json`, the Swift `Package.resolved`, `Legal/`, the leading doc comments of every file in `Features/Writing/` and opened the Studio shell, store, word counter, menu capability, flag, settings, account, backup and footprint code. On Android read the version catalog, build file, manifest, all of `writing/` by outline and strings, `network/ao3/writing/`, the Writing tab rule, nav host and the word-counter test. Form screens marked "names and strings only" were compared by labels, not logic. The `cleanroom-*` and `rd-license-editor` branches are not in either checkout, so I could not see what they hold. Nothing was run; nothing was checked on a device.

## Appendix A: the brief each area helper followed

Seven helpers audited one area each, in parallel and read-only, from local checkouts of the two branches named at the top. Each was told: iOS is the source of truth; every Matches/Partial/Missing verdict must come from files opened, otherwise marked "(names only)"; no network and no contact with AO3; flag suspected iOS bugs, Android-only features and licences; split the work into independently buildable packages with shared files named. Design sources read: `docs/REDESIGN_PLAN.md`, `REDESIGN_DECISIONS.md`, `REDESIGN_HANDOFF.md`, `Kudos_Layout_Structure.md`, `UI_Polish_Todo.md`, `docs/design/`, `Design/`, and the older `docs/Android_Parity_Review_2026-08-04.md`. The Android branch's own notes in `docs/android-port/` (GAP-INVENTORY.md of 2026-10-02 and `specs/*.md`) were used as leads only; several areas found them out of date.

## Appendix B: spot checks of helper claims

Checked directly against the code by the session that assembled this audit:

| Claim | Result |
|---|---|
| Android PDF import uses MuPDF | Confirmed: `works/converters/KudosMuPDF.kt` and `app/src/main/cpp/kudos_mupdf.c` exist on `android/redesign-parity`. |
| The CI backup test fails because of the real clock on the integration copy | Confirmed: integration `BackupMergeService.kt:40` calls `validateManifest(backup.manifest)`; redesign-parity line 62 passes `now`. |
| `ThirdPartyNotices.txt` calls Kudos GPL-3.0 | Confirmed at line 561. |
| Android "Give Kudos" stays enabled after kudos is given | Confirmed: `WorkDetailScreen.kt` menu item has `enabled = !busy` only. |
| Android skips iOS tombstone kinds it doesn't know | Confirmed on import (`BackupMergeService.kt` around line 85). The export-side loss follows from not storing them; not traced line by line. |
| iOS draft lifetime 30 vs 29 days | Confirmed: `WritingDraftsView.swift:160` says 30; `DraftExpiry.noticeOffsetDays = 29` is used as the lifetime in three other places. |
| Android Kokoro uses `espeak-ng-data` | Confirmed: `reader/speech/TTSDownloadWorker.kt:51`. What the sherpa-onnx AAR links is still unchecked. |
| iOS uses both "Favourites" and "Favorites" | Confirmed "Favourites" in `Features/Library/LibraryPageArrangement.swift` and two Search files. |

Everything else in §6 is the helpers' reading and has not been re-verified. Reviewers should treat rows marked "(names only)" as leads.
