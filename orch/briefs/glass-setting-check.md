# Kudos: custom glass follows the Liquid Glass setting (build, look and outside review)

Updated Dec 25, 2026, 2 PM ET by the glass task. This replaces the 12:35 PM version. Yan, 11:25 AM ET: "do make sure our custom glass respect's users opacity choice", "i'm sure apple exposes a native way to do this". 12:57 PM ET: fresh Claude agents review first, then the outside reviewers, and they still have to pass before anything lands.

**Branch `claude/rd-glass-setting`, final commit `738bf6cdb`**, on `8999ca50e`. Task row T-694.

## What is proven, and what isn't
- `507aa8459` passed all tests on the Mac, and the reader was readable at the clearest setting in all four themes (reported by the loop).
- Seven commits came after it (`d5d614ec5` to `738bf6cdb`). They were written in the cloud and are **not compiled, tested or seen**.
- check-invariants is OK. The syntax check gives the same known false positives as the base. SwiftLint can't run in the cloud, so two sizes in `.swiftlint-baseline.json` were edited by hand (AO3PreferencesView 496 to 497, AccountInboxViews.swift 768 to 767). Confirm or regenerate.

## How it works
- The setting is Settings > Appearance > Liquid Glass. Apple says its glass responds to it by itself (WWDC26 session 269), and the Human Interface Guidelines say both the regular and clear kinds do.
- There is no public API for the level. An undocumented defaults key exists and is not used, because it is an App Store risk.
- So the fix is to draw with `.glassEffect` or `.buttonStyle(.glass)`, or draw nothing where a toolbar already supplies the glass.

## Changed
| Control | File |
|---|---|
| Page pill on every paged list: system glass, primary ink, words stay undimmed only while a page loads | Features/Search/SearchPaginationBar.swift |
| My copy's close button | Features/WorkDetail/WorkDetailView.swift |
| AO3 preferences message: one glass layer, stacked card at the largest text, taps don't pass through | Features/Account/AO3PreferencesView.swift |
| "Switching to Rich Text…" | Features/Writing/WritingTextEditor+RichMode.swift |
| "Your sign-up" and "Report a default" | Features/Challenges/ChallengeSignUpsView.swift, ChallengeAssignmentsView.swift |
| Reset in the Duo's docked Search filters: was the bordered grey | UIComponents/FilterPanelPresentation.swift |
| Actions in the select bars, and Read/Unread in the Inbox: own background removed, the toolbar draws the glass (Mac toolbar too) | UIComponents/WorkBulkActionBar.swift, ScopedRemovalBulkActionBar.swift, Features/Account/AccountInboxViews.swift |
| Ink only, already glass: "Checking Gmail…", the subscription check's note, the highlight bar's close mark, the Mac download banner's second line | UpdateSourcesView, SubscriptionScanBanner, ReadingAnnotationColorPicker, DownloadQueue |

The page sheet's round buttons keep a flat fill (the sheet is already glass). An earlier commit made them glass and round 1 undid it.

What stays as it is, and why, is in `docs/REDESIGN_DECISIONS.md`, "What does not become glass", for Yan to review. The reader's ••• pills are unchanged (Yan wants them kept).

## The Claude review rounds, each with a new agent
| Round | Commit read | Found | Fixed in |
|---|---|---|---|
| 1 | 507aa8459 | 11: glass on glass in the page sheet, the preferences message at large text, grey ink, wording | d5d614ec5 |
| 2 | d5d614ec5 | 4: two missed Challenges bars, tap-through on the preferences message, shape, wording | f77827cd6 |
| 3 | f77827cd6 | 5 small: close mark ink, dimming while loading, room around labels, wording | 8f40a9351 |
| 4 | 8f40a9351 | 2 small: pill looked live while a write disabled it, lint baseline | d49f0df46 |
| 5 | d49f0df46 | 3 small: Mac download banner ink, exceptions list, a comment | fa0f1486c |
| 6 | fa0f1486c | 3 small: Reset on the Duo, wording twice | dceef49b4 |
| 7 | dceef49b4 | 1 wording, no code | 738bf6cdb |
| 8 | 738bf6cdb | nothing | |

## For the loop
1. **Build iOS and macOS and run the full suite** on `738bf6cdb`, plus SwiftLint. Closest tests: QueueQuickAddTests, SearchPaginationTests, TopPagerRuleTests, ConcealedWorkSweepTests (docked Reset), MenuTopRowTests.
2. **Then the outside (non-Claude) review** of the whole diff from `8999ca50e`. Yan: land only "the fixes that reviewers have found no further issue in".
3. **Merging:** no Swift file on this branch conflicts with html-phone-build, html-reader-parity, ios-target-latest, rd-home-batch, rd-license-cleanroom, rd-t677a, rd-t691 or rd-t692. The one-line lint baseline conflicts with most of them, so regenerate it on the second merge. TASKS.md conflicts with rd-home-batch (rows next to each other).
4. **UI test build lanes** (pills and buttons, lists, Inbox, Work Detail) aren't on GitHub, so overlap with them is unchecked. If a lane already moved one of these controls to glass, keep the lane's version.

## What to look at
Simulator on iOS 27.x, invented content only, never AO3. Slider fully clear, then fully tinted, and change it once with the app open. Light, Sepia, Dark, OLED; largest text; Reduce Transparency; Increase Contrast.
- **Page pill:** over busy results while the next page loads, and at the end of Account > History. Is the accent forward arrow readable at clear? Tap the pill's rim: the work underneath must not open.
- **Go to page sheet:** round buttons as before; Go looks disabled when the page is unchanged.
- **AO3 preferences message:** success, and an error with Try Again, in Dark at the largest text. Tap just above Try Again: no preference may flip. Accent words, green tick and red triangle at clear.
- **Select bars** (Library list, Search, a collection, Inbox): one capsule per group, "Actions" not cramped. On the Mac, Read/Unread still has glass behind it.
- **My copy:** the close button while the list scrolls under it.
- **Challenges bars:** both buttons at the largest text, and "Report a default" when disabled still looks disabled.
- **Duo, docked Search filters:** Reset on and off while the filters scroll under it, in all four themes.
- **"Checking Gmail…" and "Switching to Rich Text…"** at the largest text: words clear of the corners.
- **Highlight bar** at the largest text: the close mark and the red trash at clear.
- **Reader position card** at the largest text.
- **Mac download banner:** second line and Cancel over a list.
- **Comments bar on iPhone and iPad** (CommentsView.swift about 1305, not changed): does it show at all, and is there a capsule inside a capsule? If it is doubled on iPhone, remove the inner glass only where the system draws its own.

## Seen on the way, not part of this branch
- Header words with no backing while rows scroll under them: My copy, and the Duo's docked Filters title. Old, not glass, Yan's call. Apple's `safeAreaBar` would be the native fix.
- The Challenges bars keep two buttons side by side at the largest text, with little room at the sides. Old layout.
