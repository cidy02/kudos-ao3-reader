# DATA-14: Account hub and More on AO3 copy

Branch `claude/android-parity-data-14`, cut from `claude/android-parity-wave2` (head `73d5cd02`).
Board row A-055.

The audit block is from 2026-12-13. Both sides were read again at the base first; some of it
already matched, and some of what it named is no longer on iOS.

## What changed and why

iOS files followed: `Features/Account/AccountView.swift` (`standardListBody`,
`accountInboxSection`, `accountInboxPreview`, `accountAO3Section`, `accountKudosSection`),
`AccountSheetBoardStyle.swift` (`AccountSheetCopy`, `AccountSheetRow`),
`AccountMoreOnAO3View.swift`, `AccountExternalNavCard.swift`, `AccountInboxViews.swift`
(`AccountInboxPreviewRow`, `AccountInboxItemRow`, `AccountInboxSeeAllRow`),
`AccountInboxScreen.swift`, `Models/AO3InboxModels.swift` (`workTitle`, `AO3InboxTimeLabel`).

**Already matched at the base (no change):**

- "Drafts on This Device" is already the Kudos group's first row while the Rich Text beta is on,
  opening the local drafts screen (WRITE-8, `Routes.LocalDrafts`). Only its title now comes from
  `AccountSheetCopy`.
- The Inbox pane already had "See All Comments" (`AccountInboxSeeAllRow`), "Open Chapter
  Comments" (TalkBack action) and "Chapter Comments" (long-press menu).
- "Recent Comments" is not drawn anywhere on iOS any more: it survives only in a code comment at
  the top of `AccountInboxViews.swift`. The hub's inbox card is an "Inbox" row with two preview
  rows, which Android already had. Nothing added for it.
- On iOS, `onSeeAll` is never passed (`AccountInboxScreen.inboxStatus` builds `AccountInboxRows`
  without it), so "See All Comments" is never shown there; Android's call site passes none either.

**Account hub (`account/AccountScreen.kt`, new `account/AccountSheetCopy.kt`):**

- The AO3 group's heading is iOS's "On AO3" (`AccountSheetCopy.onAO3SectionTitle`; Android's
  rule header draws it upper-case, as it does every group heading).
- That group no longer has an "Inbox" row. iOS's `accountAO3Section` has none: the Inbox is its
  own card just above (Android drew it twice, there and in the card).
- "Open AO3" is "Open AO3 in Kudos"; "About" is "About Kudos".
- "Backup & Sync" shows iOS's `backupSyncDetail`: nothing with no Sync Folder, else "Error",
  the last sync date ("Oct 21" this year, "Oct 21, 2025" before), "On" or "Paused". It reads the
  existing `FolderSyncSnapshot.of(settings.sync)`.
- "About Kudos" shows the version (`BuildConfig.VERSION_NAME`, iOS `Changelog.currentVersion`).
- The Inbox row's unread badge is spoken "3 unread" (iOS `badgeAccessibilityText`).
- Inbox preview rows (iOS `AccountInboxPreviewRow`): one accessibility element whose label is
  iOS's `previewAccessibilityLabel` ("Unread. name. on Work. excerpt. time", or "A comment here is
  unavailable"), with the action "Open the comment thread"; the time is the Inbox's own short
  label (`inboxTimeLabel`, as the full Inbox draws it) rather than AO3's raw words; the excerpt is
  one line (three at accessibility sizes) in primary ink, as iOS.

**More on AO3 (`account/AccountMoreOnAO3Screen.kt`):**

- Sections in iOS's order and words: "Your account", "AO3", "Post and Manage", "Challenges"
  (was "Post and manage", "Challenges", "Your account", "The archive").
- Rows moved and renamed to iOS's: Gifts and Claims go to Your account (were "Gifts given and
  received" and Claims under Challenges); "Co-creator requests" (was "Co-Creator Requests");
  "Import works" moves from Post and Manage to Your account (was "Import work"); "Sign-Ups" (was
  "Sign-ups"); the archive pages in iOS's `archivePanel` order with "FAQ" and "Content Policy"
  (were "FAQs", "Content policy").
- Footnotes: "These open AO3 in the in-app browser." under AO3 (Android had its own sentence);
  the creator-tools footnote stays under Post and Manage.
- A row that needs the account (a page of the reader's own, and Import works, which is a
  native, signed-in-only row on iOS) is dimmed to 0.45, marked disabled for TalkBack and does
  nothing when signed out, as iOS's `.disabled(isDisabled).opacity(0.45)`. Before, it looked live
  and silently did nothing.
- The screen's title is iOS's "Open AO3" (`subjectScreenWash(title: "Open AO3")`); the
  subtitle "Opens on AO3 in Browse", which iOS does not have, is gone.
- `AO3ArchivePage` and `AO3MoreOnAO3Route` are mirrored as `MoreOnAO3.ArchivePage` and
  `MoreOnAO3.Route`, so the tests pin the same routes iOS's do.

**Inbox (`account/AccountInboxPane.kt`):**

- "Chapter Comments" / "Open Chapter Comments" is offered whenever the subject names a chapter,
  as iOS (`item.chapterPosition != nil`). With no work id it opens the comment's page on AO3,
  as iOS's `openInboxItem(_, focus: .chapter)` does; before, Android left it out then.
- "See All Comments" only under comments (iOS `!model.items.isEmpty`), if a caller ever passes it.

## Tests

- `account/MoreOnAO3Test.kt` (rewritten): mirrors iOS `AccountMoreOnAO3Tests`
  (`siteWideURLsMatchExactArchiveRoutes`, `directSiteWideURLBuildingMatchesExactRoutes`,
  `siteWideURLNormalizesLeadingSlash`, `userScopedURLBuilding`, `longTailRoutesMatchOtwarchive`),
  plus section/row order against `AccountMoreOnAO3View.body`, footnotes, title, and which rows
  need the account.
- `account/AccountSheetCopyTest.kt` (new, plain JVM): mirrors iOS `AccountBoardCopyTests`
  `accountSheetSignedOutAndSectionCopy` (the strings Android draws),
  `backupSyncDetailReflectsFolderSyncState` (same dates and cases) and
  `inboxPreviewAccessibilityNamesTheVisibleWorkAndUnavailableFallback`; and the chapter-comments
  rule (`AccountInboxItemRow.accessibilityActions` / `rowMenuItems`).
- `account/AccountHubCopyScreenTest.kt` (new, Robolectric, v2 Compose rule): the On AO3 and Kudos
  groups' rows top to bottom with no Inbox row, details drawn, Drafts on This Device only when
  passed; More on AO3 signed out dims and disables own-page rows and Import works while the
  archive pages still open.
- `account/AccountOverviewRowsTest.kt` (updated): new headings and titles; preview rows are found
  by their accessibility label now that they are one element.
- iOS `AccountHubRowsTests` pins `AccountView.readingRowOrder` / `writingRowOrder` /
  `activityRowOrder`. Those feed `tabSections` and `signedOutPreviewSection`, which nothing on
  iOS mounts any more (`standardListBody` draws neither), so there is no Android screen to pin
  it against; not ported.

## Decisions

1. **Native iOS rows kept as AO3 pages.** iOS opens "Co-creator requests" and "Related works"
   in `WritingRequestsView` and "Import works" in the `ImportWorkView` sheet. Android has neither
   screen, so they keep opening AO3's own pages in Browse (`/users/<name>/creatorships`,
   `/users/<name>/related_works`, `/works/new?import=true`), now with iOS's titles, places and
   signed-in-only state. Follow-up: port `WritingRequestsView`/`WritingRequestsModel` and
   `ImportWorkView` and point these rows at them. Reverse: change the three `Row`s back.
2. **Screen header kept as Android's header block, retitled.** iOS has no in-page header, only
   the inline bar title "Open AO3". Android keeps its `SubjectHeaderBlock` (kicker "AO3 Account")
   so the pushed-screen chrome and spacing are unchanged, with title "Open AO3" and no subtitle.
   `Routes.titleFor(AccountMoreOnAO3)` still says "More on AO3" (it is not drawn while the screen
   has a subject header). Reverse: `MoreOnAO3.SCREEN_TITLE`.
3. **Spoken time in the preview is AO3's own words.** iOS speaks a full date when AO3 gave an
   exact one and AO3's words otherwise; Android speaks AO3's words always, as its full Inbox
   already does. Reverse: build the full date in `AccountInboxPreviewRow`.
4. **Backup & Sync detail dates** use `MMM d` and `MMM d, yyyy` in the device locale, the
   patterns Android's `SyncDisplayDates` already uses for iOS's `.month(.abbreviated).day()` and
   `WorkStat.displayDate` (`date: .abbreviated`). Locales other than English may differ from
   iOS's abbreviated style.
5. **The duplicate Inbox row was removed** from the On AO3 group to match iOS; the Inbox stays
   one tap away on the card header. Reverse: restore the row in `AccountAO3Section`.

## Not checked / for a person on a phone

- Nothing ran on a device. Look at: More on AO3 signed out (dimmed rows, no tap), the order and
  headings of its four sections, and that every row opens its AO3 page in Browse; the Account
  hub's On AO3 and Kudos groups with a Sync Folder connected (detail shows the date) and paused;
  TalkBack on an inbox preview row (one element, label as above) and on the Inbox badge.
- Not in this package and left as found: the signed-out card's copy (iOS "Not logged in", "Log
  In to AO3", "Your library and reading stay on this … either way.") and iOS's session footnote
  ("Logged in to archiveofourown.org. Kudos keeps the session on this … only.") differ from
  Android's; preview rows draw an initial, not iOS's `CommentAvatar` picture; the Inbox card
  row's semibold title. Candidates for a later copy package.
- iOS's `nativeUserRow` reads `auth.isLoggedIn`; Android reads whether a user name is known
  (`username` passed to the screen). During a session restore both are signed-out states.

## CI

Android workflow run `51413534506` on `ce823801` (the last commit that touches `android/`).
Attempt 1 failed only on infrastructure: 106 Robolectric classes could not fetch
`android-all-instrumented` from Maven Central (HTTP 429), out of 4,925 tests; nothing else
failed and everything compiled. Attempt 2 (failed jobs rerun): **success**, "Build and unit
tests" and the Kokoro variant both green, so every unit test, the new ones included, passed.
The later commits change only this note. The iOS "CI" workflow's macOS job was cancelled; it
does not build Android.
