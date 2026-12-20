Risk: high
Areas: reader ui settings tests
Suites: (writer: name the reader / settings suites you touch)
# T-END1: One end card (chapter end, The End, caught up) shown after an extra swipe, merged with the bottom controls; new bottom controls layout
Lane: new, ~/Kudos_App/lanes/ios/rd-endcards from the integration tip (claude/kudos-iphone-redesign-74f213). No TASKS.md row yet: this brief is the spec of record (owner approved the design 2026-12-20). The board copy is not attached: the behaviour below wins; older local board exports are history only. All example text is invented. Never commit to main, never push.
Shared components: ReaderPositionCard (bottom controls) is also used by the reader everywhere; change it once, for both uses.
Accessibility branches already in these files stay (see preamble).
Privacy: a concealed work's card shows no title, counts or chapter title (MatureContent / PrivacyGate), including VoiceOver values.

## Areas
Reader (ReaderReadium): end-of-chapter / end-of-work / caught-up cards; bottom controls (position bar); Read Aloud bar slider layout; one new Reader setting.

## Files in scope (start here, others only if needed)
- kudos-ao3-reader/Features/ReaderReadium/ReaderEndCard.swift (work end / caught up card)
- kudos-ao3-reader/Features/ReaderReadium/ReaderChapterEndCard.swift (SwiftUI chapter card)
- kudos-ao3-reader/Features/ReaderReadium/ReaderChapterEndHTML.swift and ReaderChapterEndStylesheet.swift (in-chapter HTML card from T-578: to be removed from the chapter flow)
- kudos-ao3-reader/Features/ReaderReadium/ReadiumReaderView.swift (bottomChromeLayer, endOfWorkCard)
- kudos-ao3-reader/Features/ReaderReadium/ReaderPositionCard.swift (bottom controls)
- ReaderEndOfWorkFacts / ReaderChapterEndFacts (headings, facts lines)
- Reader settings view (Themes & Settings) for the new toggle; the Read Aloud player bar view.

## Behaviour
1. One card, three kinds (chapter end, The End, caught up), styled like the reader's bottom controls: glass, 32 pt corners, 16 pt side inset, 28 pt above the home indicator, grabber at top.
   - Heading block centred: kicker (work title; none on chapter end), serif heading ("End of Chapter N" / "The End" / "You're caught up"), one facts line (chapter N of M · posted count / read time · moved to Finished / latest chapter · posted when).
   - Chapter end only: author's end note, 3 lines, More expands.
   - Reactions row, fixed order: Kudos (accent tint until given, then "Kudos Given"), Comment (on the chapter for chapter end), Bookmark (AO3 bookmark). Three equal tiles, icon over label. Reuse the existing actions; no new AO3 write paths.
   - One filled "go on" button (title, subtitle, chevron): next chapter / Up next work from the queue / Subscribe (WIP; once subscribed, next queued work takes the spot). The End with nothing queued: no filled button.
2. When it appears:
   - Last page stays fully readable. A 44 pt tab ("End of Chapter 7" / "The End" / "You're caught up", chevron up) sits in the bottom margin.
   - Card appears only after one more forward swipe past the last page, or when the tab is tapped or pulled up. Never on arrival.
   - Page behind is blurred ~3 pt and slightly faded (Reduce Transparency: dim instead of blur).
   - Swipe card down: closes, returns to the page, blur clears.
   - Chapter end: next swipe or the filled button goes to the next chapter.
   - New setting in Themes & Settings: "Card at chapter ends", default on. Off: swiping past a chapter's last page goes straight to the next chapter (tab still opens the card). The End and caught up always show their card.
   - The card is no longer injected into chapter text, so it can never split across pages. Remove the in-chapter HTML card from the flow.
3. Controls while the card is up:
   - Tap toggles controls as usual; the card does NOT hide with the controls (today it fades with chromeVisible: change that). Top bar appears as usual.
   - Bottom controls merge into the card: hairline at the card bottom, full-width page slider, then row: Contents (left), page text centred ("Page 18 of 18 · End of Chapter 7" / "Last page · The End"), Read Aloud (right). No work-title line and no page bookmark in the merged panel.
   - Controls hidden: that strip folds away, card shrinks back.
   - Taps inside the card that miss a button do nothing. VoiceOver order: controls, then card; escape gesture closes the card.
4. Bottom controls everywhere:
   - Row 1: work title (left), "Ch N of M" (right), as today.
   - Row 2: page slider alone, full width.
   - Row 3: Contents, Add bookmark (left), page text centred ("Page 4 of 18 · 21 min left"), Read Aloud (right).
   - Read Aloud bar: slider full width with "Page 2 of 17 · 18 min left" centred under it; player buttons unchanged.
5. Accessibility text sizes: card fills between top safe area and home indicator and scrolls inside; reactions stack into full-width rows; labels wrap, never truncate.

## Acceptance criteria (shown on the simulator, screenshots in the lane's out folder)
- Short last page (a few lines) and nearly full last page: page reads in full, tab shows, card only after the extra swipe.
- Card up + tap: controls appear, card stays; tap again: controls hide, card stays.
- Swipe card down: page returns, blur clears.
- Setting off: chapter ends turn straight to the next chapter; The End and caught up still show the card.
- Light, Sepia, Dark, OLED; largest accessibility size; VoiceOver order; Reduce Transparency; Reduce Motion.
- build-check.sh and rgate.sh green.

## Tests
- Unit tests for the end-card state logic: which kind shows, when it shows (extra swipe / tab), setting on/off, filled-button target (next chapter / queue / subscribe / none).
- Snapshot or UI test of the merged panel and the new position bar layout if the project has snapshot tooling; otherwise screenshots per acceptance list.

## Out of scope
- Any new AO3 network write or change to how kudos/comment/bookmark are sent.
- Android (other account owns it). Home, Library, Inbox.
- Changing gates, signing, App Store items.
- Opening archiveofourown.org. Use invented text only.
