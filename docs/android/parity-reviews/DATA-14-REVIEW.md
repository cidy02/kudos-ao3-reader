# Adversarial review: DATA-14 (A-055) Account hub, More on AO3 and Inbox copy

- Branch: `claude/android-parity-data-14`
- Head: `cb65e3a8` (code last changed in `ce823801`; `4ebfe3c5` and `cb65e3a8` touch only `docs/android/parity-reviews/DATA-14.md`, checked with `git diff --stat ce823801 HEAD`)
- Base: `73d5cd02`; reviewed `git diff 73d5cd02 HEAD` (9 files, +716 / -103)
- iOS truth read: `kudos-ao3-reader/Features/Account/AccountView.swift` (`standardListBody`, `accountInboxSection`, `accountAO3Section`, `accountKudosSection`, `openAO3FromAccount`), `AccountSheetBoardStyle.swift` (`AccountSheetCopy`, `AccountSheetRow`), `AccountMoreOnAO3View.swift`, `AccountExternalNavCard.swift`, `AccountInboxViews.swift` (`AccountInboxPreviewRow`, `AccountInboxItemRow`), `Models/AO3InboxModels.swift` (`chapterPosition`, `workTitle`, `AO3InboxTimeLabel`), `Features/Writing/WritingView.swift` (`openInboxItem(_:focus:)`), `KudosTests/AccountMoreOnAO3Tests.swift`
- Method: `docs/ADVERSARIAL_REVIEW_TEMPLATE.md`; `docs/android/LESSONS.md`; `docs/AO3_NETWORKING_POLICY.md`. The builder's note was treated as a claim and checked against the tree.

## Verdict: LAND

No P1 or P2. Every row goes where iOS's does, every address is a fixed AO3 https page or `/comments/<numeric id>` opened through the app's own link router (in-app web view, GET only, nothing that writes), signed-out disabling matches iOS row for row, and the Sync Folder line maps Error / date / On / Paused as iOS with no I/O. Three P3s and two test gaps below; none blocks the merge. The P3-1 layout is worth a small follow-up.

## Findings

### P3-1. Backup & Sync detail sits beside the title at accessibility font sizes; iOS stacks it under the title

`android/app/src/main/java/io/github/cidy02/kudos/account/AccountScreen.kt:1245` (detail `Text` in `AccountPanelNavRow`)

- Mechanism: the new trailing `detail` is an unweighted 16sp `Text` with `maxLines = 1` and no ellipsis, placed in the same `Row` as the title, which has `weight(1f)` and no line limit. Compose measures the unweighted detail first and the title gets what is left. iOS `AccountSheetRow` switches to `accessibilityLayout` at accessibility sizes, putting the detail on its own line under the title (`AccountSheetBoardStyle.swift`, `accessibilityLayout`).
- Failure scenario: font scale 2.0 on a 360dp-wide phone, Sync Folder connected, last sync in an earlier calendar year (every January after a December sync, for example "Dec 30, 2026"). The detail takes roughly 190dp of about 225dp available, so "Backup & Sync" is left about 35dp wide and breaks a letter or two to a line. This is the same "label one letter wide" failure `SubjectFormRow` documents having fixed. "About Kudos" with a short version string and the one-word states ("On", "Paused", "Error") stay readable.
- Fix: when `isAccessibilityFontScale()`, draw the detail under the title, as iOS's `accessibilityLayout` does. Or at minimum give the detail `TextOverflow.Ellipsis` and a width cap.
- Status: PLAUSIBLE. The widths are estimated from glyph size; not run on a device.

### P3-2. The preview row's custom click label is probably overwritten by `clickable`

`android/app/src/main/java/io/github/cidy02/kudos/account/AccountScreen.kt:970` and `:976`

- Mechanism: `.clickable(onClick = onClick)` is outer to `.clearAndSetSemantics { ... this.onClick(label = "Open the comment thread") ... }` on the same layout node. Compose collapses a node's semantics modifiers from tail to head, so the outer `clickable` writes `OnClick` with a null label after the inner block has set its labelled one. `contentDescription` and `Role.Button` survive, because `clickable` sets neither here.
- Failure scenario: TalkBack reads the right label but says "Double-tap to activate" instead of "Double-tap to Open the comment thread" (iOS hint: "Opens the comment thread"). The tap itself still opens the thread, because both lambdas call the same `onClick`.
- Fix: `clickable(onClickLabel = "Open the comment thread", onClick = onClick)`, or move `clearAndSetSemantics` outside `clickable`.
- Status: PLAUSIBLE. It rests on Compose's collapse order; no test reads the action label.

### P3-3. Spoken time and the date format drift from iOS outside the US locale (disclosed as decisions 3 and 4)

`android/app/src/main/java/io/github/cidy02/kudos/account/AccountScreen.kt:963`; `android/app/src/main/java/io/github/cidy02/kudos/account/AccountSheetCopy.kt:44-45`

- Mechanism: the preview row now shows the local short time (`inboxTimeLabel`) but speaks AO3's raw stamp. iOS speaks a full localized date when the stamp is exact (`AO3InboxTimeLabel.label(...).spoken`). `backupSyncDetail` uses fixed `MMM d` / `MMM d, yyyy` patterns, where iOS uses locale-aware `FormatStyle`.
- Failure scenario: a reader in New York sees "4:12 AM" while TalkBack says "Mon 20 Oct 2026 09:12AM UTC", the same moment in another zone. On a German phone the Backup row reads "Okt. 21" where iOS gives "21. Okt.".
- The builder's note names both as decisions with a way to reverse them. Listed here so they are not lost; this does not block. A best-pattern formatter (`DateFormat.getBestDateTimePattern(locale, "MMMd")`, already used by `inboxTimeLabel`) would close the date half cheaply.

### Test gaps (no defect today; nothing would catch a regression)

- TalkBack badge: nothing in Compose asserts the hub's Inbox badge says "3 unread". Deleting the `.semantics { contentDescription = spoken }` at `AccountScreen.kt:1233-1243` leaves every test green. Only the pure `inboxUnreadAccessibilityValue` is pinned.
- Backup detail wiring: `AccountHubCopyScreenTest` passes `backupDetail = "Paused"` straight to `AccountKudosSection`. The production wiring at `AccountScreen.kt:378` (`settingsState?.let { backupSyncDetail(FolderSyncSnapshot.of(it.sync)) }`) is not exercised, so passing `null` there would pass every test.
- `See All Comments`, `AccountInboxPane.kt:411`: the new `state.items.isNotEmpty()` guard has no caller in production. `AppNavHost` passes no `onSeeAll`, and neither does iOS, as the note says. It is unreachable rather than wrong.

## Checked and holds

- **Destinations.** Every More on AO3 row resolves to iOS's path: user pages under `/users/<encoded>/<suffix>`, site pages via `siteUrl`, Import works `/works/new?import=true`, Bulk edit `works/show_multiple`. `MoreOnAO3Test.everyRowIsAnAddressTheBrowserKeeps` checks each against `AO3WebUrlPolicy.isAllowedInApp`. Sections, titles, order and footnotes match `AccountMoreOnAO3View.body` and its four panels exactly. Claims and Gifts left Challenges, as on iOS, and nothing was dropped (23 rows: 15 needing the account, 8 public).
- **Open path.** `AccountMoreOnAO3Screen` and the hub call `openExternalWeb`, which is `AO3LinkRouter.open`: http(s) only; an AO3 host goes to `OpenInAppWeb`, which leaves the Account sheet for Browse via `Routes.externalWebJump`. "Open AO3 in Kudos" opens `https://archiveofourown.org` the same way, matching iOS `openWebsiteAfterDismissingAccount`. No row builds a POST or opens any write. The networking policy is untouched: no fetch, prefetch or hydration was added.
- **Inbox-derived URL.** The only address built from parsed inbox data is `commentThreadUrl(item.id)`, a `Long` id formatted into `https://archiveofourown.org/comments/<id>`. No subject text, work title or `subjectUrl` reaches a URL. The row's main tap already used it before this change.
- **Chapter detection.** `chapterPosition` parses the same way as iOS (`"Chapter "` prefix, `" of "`, `toIntOrNull`). In the new no-work-id branch the parsed number is ignored and the comment's own page opens, the same destination as a plain tap, so a subject that only looks like a chapter (an admin post or a literal title) can at worst offer a redundant action and never a malformed link. With a work id the behaviour is unchanged from base. This matches iOS `openInboxItem(_, focus: .chapter)` in both branches.
- **Signed-out rows.** A null URL gives `onClick = null`, so `SubjectFormRow` adds no `clickable` and the row cannot be tapped. The dimming at 0.45 and `disabled()` are applied on the merged node, which the test asserts on "Import works". Public rows (the archive pages and "Post new work") stay enabled, as iOS's `.site` targets do. The three iOS native rows (Co-creator requests, Related works, Import works) are disabled signed out, as `nativeUserRow` is. The screen collects `authRepository.state`, so a sign-out or expiry while it is open dims the rows live. `Expired` and `Restoring` read as signed out (`usernameOrNull`), which is the cautious direction (LESSONS, sign-in states).
- **Sync Folder line.** `backupSyncDetail` matches iOS's order and cases exactly. `lastError` is never stored blank (`updateSyncLastError` removes blank values), so `isNotEmpty` here agrees with the Settings hub's `isNullOrBlank`. `FolderSyncSnapshot.of` is pure: `Uri.parse` plus field copies, no disk or SAF I/O. It reads the DataStore-backed `settingsState` flow, so it updates when sync writes. It is null without a settings repository or a folder.
- **Privacy Blur in the preview.** Neither platform covers inbox preview rows with Privacy Blur: there is no privacy code in `AccountInboxViews.swift` or `AccountInboxPane.kt`. The new TalkBack label speaks exactly the visible text (commenter, visible subject, excerpt, time) and, for an unavailable item, only "A comment here is unavailable". Nothing that is hidden on screen is spoken.
- **Inbox row removal.** `AccountAO3Section` has one call site, plus the tests. The Inbox stays reachable from the `AccountInboxSection` header, which sits in the same `signedIn && activeRoute != null` block as the old row, so no state reaches On AO3 without the Inbox card. No test or deep link relied on the removed row: before this change "Inbox" appeared twice, so any `onNodeWithText("Inbox")` would already have failed. `unreadCount` still feeds the card's badge.
- **Call sites of changed shared code.** `MoreOnAO3.url` (block body now) is also used at `AccountScreen.kt:521` for `profile/edit`, with the same result. The `when` over `Target` is exhaustive, including the new `SignedInSite`. `requiresSignIn` is used only by tests. `AccountPanelNavRow` is private and every call passes named arguments. `inboxChapterCommentsAction` has one call site.
- **Tests.** `AccountSheetCopyTest` mirrors iOS `AccountBoardCopyTests` with the same dates and cases. `MoreOnAO3Test` mirrors `AccountMoreOnAO3Tests` and pins the order. `AccountOverviewRowsTest` now finds preview rows by content description, which proves the single-element label is set. The new Compose test uses the v2 rule, as LESSONS asks.

## Caveats

- No Android SDK here: nothing was compiled or run. The CI result (run `51413534506`, green on its second attempt after Maven Central 429s) is the builder's claim and was not checked independently, since this review did not contact GitHub.
- P3-1 widths are estimated, not measured. P3-2 depends on Compose's tail-to-head collapse order. Both need a device or a Robolectric assertion to confirm.
- Untested on device: TalkBack reading of the hub badge. I expect "Inbox, 3 unread", because TalkBack joins non-focusable children of a merged row, but this was not seen.
- Minor and not filed: `remember(item.postedAgo) { inboxTimeLabel(...) }` freezes "now", so a preview left on screen across midnight keeps "9:12" instead of "Yesterday" until it recomposes with new data.
