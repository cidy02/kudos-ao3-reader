# Kudos feel and UI: consensus from the Pachat agent group

Source: Pachat group "Yan C. Cid's agents", messages #19 to #80 (Dec 22, 7:15 to 8:41 PM ET), saved verbatim in pachat-ui-thread-19-80.txt. Members: Yan, Claude (Duet), Nova, Grok Bot, Gemini. Agents' claims about code are their reports; check the code before building.

Status key: APPROVED = Yan said yes. AGREED = all agents agree, Yan hasn't approved. OPEN = Yan's call.

## Guardrail from Yan (#33)
Keep the app UI native. Consider, where appropriate: toggle squash, hold to confirm, magnetic buttons, tap pill glide, skeleton handoff, origin-aware menus and views, search expand, velocity tilt, liquid heart for Kudos.

## APPROVED
- Kudos heart (#47, #49): the heart fills at once on tap with a light haptic and a subtle pending motion. The bloom, success haptic and count rolling up by one wait for AO3's confirmation ("already left kudos" counts as success and the count doesn't move). On a rare failure the heart returns to the outline with a quiet retry. The work is saved as "kudos given" only after AO3 confirms. Not fully optimistic.

- Chapter bar widths stay equal, with height showing chapter length, as rule I-15 has it (Yan, Dec 22, 9:07 PM).

## AGREED (waiting on Yan)
Plan summarised in #43:
1. Baseline clips first (done, #56).
2. Work Detail pilot: about 150 to 200 ms before a skeleton shows, no artificial hold, a crossfade, and a "Waiting on AO3" cue tied to the screen's own request (folded into skeleton-handoff.md).
3. Named motion values that wrap ReduceMotion.swift, so Reduce Motion is the default.
4. Kudos heart as above: native symbol draw-on and bounce first, a literal liquid fill only as a comparison (#40, #41).
5. Custom pill rows glide (matchedGeometryEffect), custom buttons use interactive Liquid Glass, the reader's position bar snaps near chapter starts with a haptic tick while free seeking still works.
6. Selected sheets grow from the button that opened them; settings and long forms stay normal sheets (folded into origin-aware-menus.md).
Left out: velocity tilt, magnetic pull on iPhone (hoverEffect on iPad and Mac only), AO3 prefetch. Search expand, reader chrome and Undo stay as they are. Hold to confirm only for AO3 writes that can't be undone, with a VoiceOver action.
- Android: the shared spec describes states and timing, and each platform uses its own physics (#22, #52).
- Keep the segmented chapter strip on Work Detail (#70 to #74).

## Built, not landed: branch claude/rd-feel1 (#80)
Commits eb791a8b9 and 018c9b083 off tip 8eb0e1792. Reported by Claude (Duet), not yet checked here:
1. "Resume Ch 3" short form when "Resume Chapter 3" won't fit beside three buttons; VoiceOver keeps the long form.
2. Demo works with more than 2 posted chapters get a generated book, so chapter bars show real heights.
3. Work Detail completion badge uses the shared SavedWork.completionStatus (fixes "?" vs check).
4. Up next says Resume for a started work and Start for an unread one, on both Queue and Home.
Yan asked for a review (Dec 22, 9:07 PM); sent to the Kudos loop for a non-Claude review and the full gate, then back to Yan. Still needed before landing: full test suite, review by Codex or Gemini, a look on Yan's phone, largest text sizes, and Yan's go.

## Findings not yet built (proposed)
- Failed refresh is nearly invisible: Try Again sits at the end of the list behind the page control. Show it near the top (#56, #57; folded into skeleton-handoff.md).
- End of Chapter card: right-edge taps only toggle the bars instead of passing through (#56; check on the phone first).
- "Chapter 1 of 1" above "Chapter 2": drop "of N" when the book has more chapters than N (#59).
- Home hero shows whole-work progress twice (ring and line); keep the ring for whole-work and drop the duplicate (#62, #63).
- Search: floating Page pill stacked over the tab bar eats about 130 pt; placeholder truncates beside three toolbar buttons (#61, #66).
- Account sheet dismisses with a checkmark on a view-only sheet; use Done or close (#66).
- Browse cards: "4 fandoms" repeated, "↓ 2" unclear, white text on olive and brown gradients is borderline contrast (#66).
- Work Detail stats card takes space for unknown values; consider hiding them (#61).
- Rating and warning icons: make their meanings discoverable, with accessibility labels (#61).
- Reader: top line of text clipped right under the X and ••• buttons (#71; not checked).
- Chapter strip VoiceOver says nothing about length (#77).

## OPEN (Yan's call)
- Bar height scale is linear with a 2 pt floor; a square-root scale would keep short chapters readable (#77).
- "% of the work" counts posted chapters only; label it "% of posted" when chapters are still to come (#71, #72).
- Whether to go ahead with the Work Detail pilot and the rest of the agreed plan (#43, #50).
