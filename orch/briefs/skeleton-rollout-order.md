# Skeleton handoff: order for widening past Work Detail

Update Dec 24, 2026, 8:54 PM ET: Yan asked to expand it to the rest of the app in one test build. All six batches go ahead without stopping between them; see ui-test-build.md. Nothing lands until Yan has tried it. The paragraph below is the earlier draft's status.

Drafted Dec 24, 2026. Nothing here is approved. Yan's rule (Dec 22): Work Detail first, then back to Yan before any other screen. This list only says which screens would come next, in small batches, each one landed and shown to Yan before the next starts.

Starting point, checked on GitHub claude/kudos-iphone-redesign-74f213 at 8999ca5:
- Work Detail pilot landed (T-SKEL, merge 49935f667, Dec 23): `LoadingHandoff` in UIComponents/SkeletonHandoff.swift, 180 ms fade, request-scoped "Waiting on AO3…" line, VoiceOver keeps its place on failure.
- T-689 follow-ups landed (merge b231f2308, Dec 24): skeleton doesn't scroll while loading, readable width on wide screens, waiting line steady through the fade. TASKS.md says wide layouts were not looked at.
- Open minor follow-ups from the last reviews are in work/out/skel-r6-codex.md and skel-r6-agy1.md on the Mac (not read from here).

Each batch uses the brief (skeleton-handoff.md) as written. Same checks each time: no layout jump when content lands, no skeleton on fast or saved loads, Reduce Motion, VoiceOver, largest text, Light/Sepia/Dark/OLED, and a before and after clip for Yan.

## Batch 1: Search and Subscriptions
Why first: the busiest AO3-backed lists, and both already use `AO3WorkRowSkeleton`, so one row shape covers them.
- Search: first results page, the "On AO3" section under library matches, next page (two skeleton rows at the end, no spinner row).
- Subscriptions: works, series, authors, New to You cards.
- Adds the skeleton count memory (last row count per screen).

## Batch 2: Comments and Author profile
Why next: one card shape each, already skeletoned, read often from Work Detail.

## Batch 3: Inbox
Needs the new `InboxMessageRowSkeleton` (no 40 pt circle) in place of the hand-built rows.

## Batch 4: Home and Library tab shells
Riskiest: changes `ProgressiveTabContent` (skip the shell when the tab's data is ready within 150 ms) and the tab-switch morph. Home's sections hand off on their own; local sections never show a skeleton.

## Batch 5: Browse and the reader opening
- Browse categories and fandom lists.
- Reader opening: move the existing fade from 150 ms to the shared 180 ms, page and position card as one piece. Small change, but the reader is sensitive, so it gets its own look.

## Batch 6: the rest, no new design
Account work lists (bookmarks, Marked for Later, history, subscriptions browsers), challenge and collection screens, settings account pages, tag suggestion rows.

Out of scope as before: inline action progress (posting, "Checking series size…", imports, downloads).
