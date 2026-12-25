# Kudos iPhone: whole-app UI test build

Written Dec 24, 2026 by the main chat. Yan, 8:54 PM ET: "Let's expand skeleton handoff and the other UI improvements to the rest of the app so I can test it properly".

This lifts the Dec 22 rule "Work Detail first, then back to Yan before any other screen". The batches no longer stop for Yan one by one.

How the main chat read the ask (told to Yan; Yan may correct it):
- Goal: one build on Yan's iPhone with everything below in it, to try as a whole.
- It is an ask to build and install for testing. It is not a go to land. Nothing below lands until Yan has tried it and says so.

## In
1. Skeleton handoff on every remaining screen: all six batches in skeleton-rollout-order.md, built to skeleton-handoff.md. Includes the open minor follow-ups in work/out/skel-r6-codex.md and skel-r6-agy1.md where they still apply.
2. Origin-aware menus, sheets and dialogs: origin-aware-menus.md, sections 1 to 6 (the selected sites with a clear origin, not every sheet).
3. The motion items the agent group agreed on (pachat-ui-consensus.md, AGREED 3 and 5): named motion values wrapping ReduceMotion.swift; custom pill rows glide; custom buttons use interactive Liquid Glass; the reader position bar snaps near chapter starts with a haptic tick while free seeking still works.
4. The kudos heart Yan approved on Dec 22 (pachat-ui-consensus.md, APPROVED). Check what the code already does first.
5. claude/rd-feel1: its four fixes, already reviewed and gated. Merge into the test branch only.

## Out
- Anything that changes stored data or the library format (T-677, T-691 and the like), the license swap and the ONNX trial. The test build goes on the phone Yan uses, so it must not migrate their library.
- The OPEN calls in pachat-ui-consensus.md (bar height scale, "% of the work" wording) and its "Findings not yet built" list, except the failed-refresh notice, which skeleton-handoff.md already includes.
- Chapter bar widths stay equal (Yan, Dec 22).
- claude/rd-home-batch: separate task, waits on Yan.
- Android (the other account does it).

## Reported state to re-check
- GitHub claude/kudos-iphone-redesign-74f213 was at 8999ca50 on Dec 24, with the skeleton pilot and T-689 landed. The Mac may be ahead.
- The two design briefs name code as of 8eb0e17. Re-check names before editing.
