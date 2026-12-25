# Kudos: custom glass follows the Liquid Glass setting (build, review and look)

Written Dec 25, 2026 by the glass task. Yan, 11:25 AM ET: "do make sure our custom glass respect's users opacity choice", "i'm sure apple exposes a native way to do this".

Branch `claude/rd-glass-setting`, commit `4938518a9`, one commit on `8999ca50e`. Written in the cloud: NOT compiled, NOT run, NOT reviewed. The repo's syntax check gives the same known false positives before and after; check-invariants is OK. TASKS.md has no row yet, so that row is the loop's to add.

## How it works
- The setting is Settings > Appearance > Liquid Glass (iOS 27 slider). Apple says Liquid Glass "automatically responds" to it (WWDC26 session 269), and its Human Interface Guidelines say both the regular and clear kinds change with it.
- Found no public API for the level. An undocumented defaults key exists and is not used, because it is an App Store risk.
- So the fix is to draw with `.glassEffect`, or draw nothing where a toolbar already supplies glass.

## Changed
| Control | File | Change |
|---|---|---|
| Page pill on every paged list | Features/Search/SearchPaginationBar.swift | Grey fill, blur, hairline and shadow replaced by regular glass. Secondary text uses `.secondaryInk` in every theme |
| Round Cancel and Go buttons in the "Go to page" sheet | UIComponents/SubjectSurface.swift (`GlassCircleButton`, its only users) | Interactive glass; Go is tinted with the accent at 30% |
| Close button on My copy | Features/WorkDetail/WorkDetailView.swift | Interactive glass circle |
| Message at the bottom of AO3 preferences | Features/Account/AO3PreferencesView.swift | Two stacked capsules became one glass capsule. The old inner one put an 86% white fill under white text in Dark and OLED |
| "Switching to Rich Text…" | Features/Writing/WritingTextEditor+RichMode.swift | Regular glass |
| Actions in the select bar (Library list, Search, Collection) | UIComponents/WorkBulkActionBar.swift, ScopedRemovalBulkActionBar.swift | Own capsule removed; the toolbar draws the glass. Also changes the Mac toolbar |
| Read/Unread pair in the Inbox select bar | Features/Account/AccountInboxViews.swift | Same |

## Left alone
- About 31 places already use Apple's glass, the reader's ••• pills included (Yan wants those kept).
- An active round button in the ••• fan (bookmarked, kudos given): solid accent colour under clear glass, on purpose, so the state is obvious.
- Tap to Reveal, the selection circle and the reorder grip: they sit on cards. Apple says not to use Liquid Glass in content.
- Full-width bars in the chapter editor, the HTML editor's tag bar and the posted-chapter diff: docked, not floating. In Sepia, Dark and OLED they are the theme's own solid or near-solid colour; in Light they use the system's older bar material.
- The Undo and "Added to queue" pill: solid dark by the States-Feedback board.
- Mac-only pieces: the Mac reader's end card and the editor header.
- Comments' bar in the tab accessory (CommentsView.swift 1305): both layers are Apple's glass, so it already follows. Not changed because TASKS.md T-512a says a child `.tabViewBottomAccessory` drew nothing on device, and on iPad the system may draw no outer glass, so removing the inner one unseen could leave the text bare. Look at it (below).

## For the loop
1. Build iOS and macOS, full test suite. Tests that lay out the pill: QueueQuickAddTests, SearchPaginationTests, TopPagerRuleTests.
2. Fresh non-Claude review of the one commit. Yan: land only "the fixes that reviewers have found no further issue in".
3. Check for overlap with the UI test build's lanes (pills and buttons, lists, Inbox, Work Detail). Those are not on GitHub, so this branch was made without seeing them. If a lane already moved one of these controls to glass, keep the lane's version. No conflict in these files with html-phone-build, rd-home-batch or rd-license-cleanroom.
4. Simulator on iOS 27.x, invented content only, never AO3. Set the slider fully clear, then fully tinted, and change it once while the app is open to see that it updates live. Also Reduce Transparency and Increase Contrast. Light, Sepia, Dark, OLED; largest text.

What to look at, at both ends:
- Reader over a full page of text, dark cover art and a light page: position bar, chapter end card, ••• closed and open, highlight colour bar. Is every label readable at fully clear? This is the main risk, and nothing was changed there.
- Page pill over a busy results list, also under the queue toast: page number, total and arrows readable; the accent circle on the forward arrow still shows.
- Go to page sheet: glass buttons on the sheet's own glass. Do the two circles still stand out, and does Go look disabled when the page is unchanged?
- Select mode in Library list, Search, a collection and the Inbox: one capsule per group, not two, and "Actions" not cramped.
- My copy: the close button while the list scrolls under it.
- AO3 preferences message: success, and an error with Try Again, in Dark and at the largest text.
- Comments on iPhone and iPad: does the bar show at all, and is there a capsule inside a capsule? If it is doubled on iPhone, remove the inner glass only where the system draws its own.
