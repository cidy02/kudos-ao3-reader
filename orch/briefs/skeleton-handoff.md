# Kudos iPhone: skeleton handoff (loading placeholders to content)

Implementation brief for an iOS coding agent. Behaviour only. Status: designed Dec 21, 2026, updated Dec 22 with the Kudos agent group's consensus (pachat-ui-consensus.md), APPROVED by Yan for build on Dec 22, 2026 at 9:18 PM ET ("Do it, signed off to build"), with the Duet timing below.

Design source: Kudos PRIMARY design board, page "Skeleton handoff · for approval" (artboards listed at the end). Board copy is invented example content.

Code read for this brief: GitHub branch claude/kudos-iphone-redesign-74f213 at 8eb0e17 (Dec 20). The Mac checkout may be ahead; re-check names before editing.

## 0a. Reference motion: Claude Duet (Yan's screen recording, Dec 22)
Yan named Claude Duet's iPhone app as the model. In the recording, Yan switches to the Make tab. Read from stills at 15 and 30 fps; timings are approximate:
- The tab slides in already showing skeletons whose shapes match the final layout: a large hero card, a row of two template cards, then the recent list. They read as plain dark rounded blocks; no pulse is visible in about half a second of stills.
- After about 0.5 s the real content cross-fades in over about 0.15 to 0.2 s, in the same place, with no slide, scale or row-by-row step that the stills can show. The hero card's tint warms in just behind its text.
- Once content is in, the hero card plays its own small illustration. That's content, not part of the handoff.
- What this means for this brief: it matches the cross-fade in place, matched shapes and no movement. Yan chose to match Duet on Dec 22: a 180 ms fade and no row step (applied below). Duet shows the skeleton right away on a tab switch, which matches keeping `ProgressiveTabContent`'s cheap shell for the switch.

## 0. What exists today (keep it)
- `UIComponents/SkeletonLoading.swift` already has matched skeletons: `AO3WorkRowSkeleton`, `ResumeCardSkeleton`, `WorkCoverCardSkeleton`, `FollowedEntityRowSkeleton`, `CategoryCardSkeleton`, `FandomRowSkeleton`, `ReaderPageSkeleton` / `ReaderOpeningSkeleton`, `ReaderPositionCardSkeleton`, `SkeletonListRow`, and the ready-made lists. Keep their shapes; this work adds how they arrive and leave.
- Problems this brief fixes:
  - Skeleton to content is a hard `if/else` cut on every screen except the Readium reader (which fades its page skeleton over 0.15 s).
  - `ProgressiveTabContent` (TabDashboardShell.swift) always shows the Home/Library dashboard skeleton for a fixed 160 ms on first mount, even when the data is local.
  - Skeleton counts are fixed (Home subscriptions 2, Inbox 3, Search 7 and 5, lists 6), so the list jumps when the real count differs.
  - Inbox's `loadingRows` (AccountInboxViews.swift) is hand-built with a 40 pt circle the real message row doesn't have.
  - `skeletonShimmer()` starts its pulse per view on appear, so rows pulse out of step.
  - VoiceOver hears nothing when content arrives; most skeletons are just hidden.

## 0b. Rollout order (agent group, Dec 22)
- Pilot on Work Detail first. Today it has no skeleton and shows spinners, so it gets a matched skeleton from the existing kit plus `LoadingHandoff`.
- Record a before and after clip on the demo library (same method as work/out/clips-20261222), and widen to the other screens only after Yan has seen the pilot.
- Failed refresh with content kept: show a quiet notice with Try Again near the top of the view (or a native transient notice), not only at the end of the list behind the page control.

## 1. Timing (one set of numbers, in one place)
Put these in one `SkeletonHandoffTiming` type; nothing else hard-codes them.
- Show delay: 150 ms. If content is ready sooner, no skeleton ever appears and content shows without a fade.
- No minimum hold: once data lands, the handoff starts at once, even if the skeleton has only just appeared (a load that lands at 240 ms hands off at 240 ms). Fast completion wins over animation consistency (agent group, Dec 22).
- Cross-fade: 180 ms ease-out per piece (matched to Claude Duet, Yan Dec 22). Skeleton opacity 1 to 0 and content 0 to 1 at the same frame, in the same place. No offset, scale, blur or slide.
- No row step: the whole view cross-fades at once, as Claude Duet does (Yan Dec 22). A full screen settles 180 ms after data lands.
- Pulse: 100% to 55% opacity and back over 1.1 s, ease-in-out. All skeletons on screen share one phase (one clock), so they pulse in step. The pulse stops the moment a handoff starts.
- Waiting on AO3: a quiet "Waiting on AO3…" line shows only while the request this screen is waiting on is held by AO3Client's pacing, never for local work such as processing a downloaded book. It needs a small read-only signal from AO3Client scoped to that request (not the actor's global next-allowed time), so a background fetch can't trigger it. The line has a reserved slot above the skeleton, so nothing shifts when it fades in or out. When the request fails or times out, the error state takes over with the same cross-fade.
- Reduce Motion: no pulse (static at the resting tone), no row step, one 150 ms cross-fade for everything.

## 2. Shared component plan
- `LoadingHandoff` (new, UIComponents/SkeletonHandoff.swift): a container view that takes a load phase (loading, loaded, empty, failed) plus a skeleton builder and a content builder. It owns the 150 ms delay, the cross-fade, the empty and error cross-fade, the Waiting on AO3 line and the VoiceOver behaviour below. Skeleton and content sit in one ZStack/overlay during the fade, so the content takes the skeleton's frame and nothing below moves until the fade ends.
- `skeletonShimmer()`: change it to read a shared phase from the environment (one `TimelineView` or one clock object at the handoff/screen level) instead of each view's own `onAppear` animation, and to freeze when the enclosing handoff starts.
- Skeleton count memory: `LoadingHandoff` takes an optional key (for example "inbox.unread", "subscriptions.works"). It remembers the last loaded row count for that key and shows that many skeleton rows next time, clamped between 1 and a screenful. No key: fill the visible height.
- Leftover rows: if fewer real rows arrive than skeleton rows, the extra skeletons fade out with the last row's timing, then the space closes with the list's normal animation (at once under Reduce Motion). If more arrive, the extra rows fade in with the rest.
- `ProgressiveTabContent`: keep the cheap shell for the tab-switch morph, but if the tab's content is ready within 150 ms, skip the shell entirely. If the shell showed, cross-fade it out with the shared timing instead of the hard cut.
- `InboxMessageRowSkeleton` (new, in SkeletonLoading.swift): replaces the inline `loadingRows`. Matches the real row: 10 pt unread-dot space, sender line with time at the trailing edge, the work line, two lines of preview. No avatar circle.
- Skeleton heights: line boxes use the real text style's line height (scaled with Dynamic Type), with the bar centred inside, so a skeleton row is the same height as the real row at every text size. At accessibility sizes, skeletons switch to the same stacked layout the real row uses (several already do; make the rest match).
- No new dependencies. Everything is SwiftUI opacity, environment and timers. Android parity (other Duet) does the same in Compose with `animateFloatAsState`/`LaunchedEffect`, no third-party shimmer library.

## 3. Where it applies
In scope (move each onto `LoadingHandoff`):
- Home: tab shell (Continue Reading hero and shelves) and the Subscriptions/New Chapters section. Local sections (Continue Reading, Reading Now from the library) are real from the first frame and never show a skeleton.
- Library tab shell.
- Subscriptions: works, series, authors, and New to You cards.
- Inbox (Account).
- Search: first results page, the "On AO3" section under library matches, and the next page (two skeleton rows at the end of the list instead of any spinner row).
- Browse categories and fandom lists (`CategoryCardSkeletonList`, `FandomRowSkeletonList`).
- Author profile.
- Comments.
- Reader opening (Readium and the legacy `ReaderView`): the page and the position card fade as one surface, no row step, using the shared 180 ms (today 150 ms in ReadiumReaderView).
- Then, with no new design needed: account work lists (bookmarks, Marked for Later, history, subscriptions browsers), challenge and collection screens, settings account pages, and tag suggestion rows.

Out of scope: inline action progress (posting a comment, "Checking series size…", imports, downloads, preservation progress). Keep their `ProgressView`s.

## 4. Saved content, partial loads, errors, empty
- Saved content: if a screen has cached rows, show them at once with no skeleton. Refresh quietly; changed rows update in place and new rows insert with the list's normal insert animation. Pull to refresh keeps the system control and shows no skeleton.
- Sections are independent: each section of Home (and any multi-section screen) runs its own `LoadingHandoff`. One slow or failing section never holds the others.
- Error: the skeleton cross-fades into the existing inline error card (board States-Error style: "Couldn't reach AO3", Try Again) in the same place. The section header stays. Full-screen failures keep today's failed views, reached with the same fade.
- Empty: the skeleton cross-fades into the existing empty state for that screen; extra space closes after the fade.

## 5. Accessibility
- While a skeleton is up, the loading region is one VoiceOver element labelled "Loading <section>" (for example "Loading Subscriptions"). Skeleton shapes stay hidden and untouchable.
- When the screen's primary content lands, post one announcement ("Subscriptions loaded", or the result count for Search: "1,284 results"). One per screen, not per section and not per row. If VoiceOver focus was on the loading element, move focus to the first real row instead of announcing. Nothing is announced for loads that never showed a skeleton.
- Rows are not exposed to VoiceOver until their fade starts; no row is read twice.
- Reduce Motion as in section 1. Reduce Transparency: glass skeletons (the reader position card) use a solid fill. Increase Contrast: skeleton fill one step darker (lighter on dark themes).
- Themes: skeleton fill comes from the theme, one step off the surface it sits on: Light #E9E9EE-ish, Dark #2C2C2E-ish, OLED brighter still (never near-black on #000), Sepia from the Sepia ink (warm, never cool grey). Reader skeletons keep using the reader theme background, as today.

## 6. Tests
Unit (KudosTests, with an injectable clock):
- Handoff state machine: data at 50 ms never shows a skeleton; at 240 ms skeleton 150 to 240 ms then handoff; at 600 ms handoff at 600 ms; a request held by AO3 pacing shows the Waiting on AO3 line, and a slow local load does not; failure at any point goes to error through the fade.
- Count memory: stores and clamps (0 becomes 1, huge becomes a screenful), separate per key.
- Height match: for `AO3WorkRowSkeleton` vs the real work row, `InboxMessageRowSkeleton` vs the real message row, `ResumeCardSkeleton` vs `WorkResumeCard`: measured heights equal within 1 pt at default text size and at AX5.
- `ProgressiveTabContent` skips the shell when content is ready within 150 ms.

## Board artboards (Kudos PRIMARY design board, page "Skeleton handoff · for approval")
- Skeleton-Timing: timeline of four load speeds, the rules, and a working demo (Play, Slow motion, Reduce Motion).
- Skeleton-Home: Home in three moments (before data, mid-handoff with progress tags, settled).
- Skeleton-Lists: Subscriptions and Inbox mid-handoff (new matched Inbox skeleton), Search next page.
- Skeleton-Reader: reader opening in Sepia (one-piece fade with position card), Comments mid-handoff, saved content with no skeleton.
- Skeleton-Edges: one section failing into the error card, empty Inbox, slow answer line.
- Skeleton-Themes: Dark, OLED, Sepia mid-handoff, and AX5.
- Notes on the page: today's state (gray), the pick (orange), the option considered and not picked (gray).

## Checks before calling it done
- Open Home cold with AO3 slow (Network Link Conditioner) and fast: no skeleton flash on fast loads; on slow loads, the whole view fades in at once with nothing moving.
- Switch tabs to Home and Library with everything local: no skeleton shown.
- Subscriptions, Inbox, Search (first page and next page), Comments, Browse, Author: no layout jump when content lands; extra skeleton rows fade, then close.
- Airplane mode: sections fade into the error card; the rest of Home stays.
- Empty Inbox filter: fades into the empty state.
- Reader open in Light, Sepia, Dark, OLED: one-piece fade, no system background flash.
- Reduce Motion on: no pulse, no steps, one short fade. VoiceOver: "Loading …" once, then "… loaded" once (or focus moves to the first row).
- Largest accessibility text: skeleton rows match real rows' height and stacked layout.
