# UI test build lanes: fresh Claude self-review, round 1 (Dec 25-26)

Read-only reviews by fresh cloud Claude agents. Nothing compiled. One writer per lane: these go to each lane's own writer on the Mac, on the lane branch (not claude/ui-test-build). Line numbers are at the tips named.

## Shared base 8999ca50e..d022b93a5
- P2: "Start" shown next to "33% read" after Clear Reading Positions. Models.swift:748 startedReadingProgress uses hasStartedReading (counts lastReadDate); QueueUpNextAction.continues (QueueUpNextAction.swift:9) leaves it out. ResumeCardModel (HomeResumeHero.swift:66), WorkRow, cover cards, HomeNewChapterRow show "Ch 1 · 33%"; Work Detail says "Resume Chapter 1". Tests ChapterBarsTests.unopenedMultiChapterCardDrawsNoProgress and queueCardsPresentTheSavedPositionAction lock in the split. Fix: one rule from the position fields.
- P2 (DEBUG only): demo books only reach newly seeded works (DemoLibrary.swift:1151 createDemoEPUB; removed installFixtureEPUBs and the readerchapterendnote swap). Reused simulators open old placeholder books. Fix: erase/reinstall before shot runs, or upgrade a 2,048-byte zero placeholder.

## ui-lists 435b6ca60 (vs ba26931d0)
- P1 (likely, check on device): pull to refresh on an empty or failed first page with no library matches can leave the skeleton up for good. SearchLoading.swift:73-90, SearchView.swift:652 (.refreshable), :1700-1725. Loading removes the List that owns .refreshable, SwiftUI cancels the refresh task, onCancel cancels loadTask, CancellationError swallowed, phase stays .loading. Fix: keep the page in place during a refresh while results are empty, or don't cancel the load with the refresh task.
- P2: refresh from page 2+ shows next-page skeleton rows and a failure reads "Couldn't load page 1" (SearchLoading.swift:22-27). Fix: a refresh flag.
- P2: VoiceOver focus lost when a next page fails (SearchLoading.swift:120-135). Fix: focus the end footer.
- P2: leftover skeleton rows vanish without the fade in the upright Duo grid when all results are "Not ranked" (SearchUprightDuoResults.swift:202-208).

## ui-reader 7081ce1b1 (vs d022b93a5)
- P2: scrub end magnet 0.025 hides pages 2 and N-1 in chapters of 61+ pages (ReaderChapterScrub.swift ~58-68; the test asserts settled(0.02, from: 0.5) == 0). Fix: min(endMagnet, 0.5/Double(pageCount-1)).
- P2: reader kudos fails silently on authenticationRequired when the session didn't expire (AO3WorkActionsModel.run): heart fills then empties with no message. Fix: kudosLedger.fail(...) in that branch.
- P2: a failed kudos stays shown ("Kudos not sent", Try Again row) for the whole app session.
- P2 (macOS): legacy reader skeleton lifts on a cancelled navigation (ReaderController.swift 185-191). Ignore NSURLErrorCancelled and WebKit 102.
- Owner note: the kudos work goes beyond the Dec 22 approval (app-wide KudosLedger, +1 on Work Detail's count, a Try Again row, a signed-out check). Yan sees it in the test build; nothing lands without him.

## ui-work 79fe07462 (vs d022b93a5)
- P2: sliding pill highlight can vanish in gaps beside narrower pills (SubjectForm.swift:470-489 PillGlideSelection): the anchor is on a ZStack sized by the non-source matchedGeometryEffect. Fix: anchor bounds on content or a separate Color.clear.
- P2: SaveSearchSheet.swift:44-50 Save toolbar button is glass on glass; add .onGlassPanel() (check other toolbar-hosted Kudos buttons).

## ui-social 966754c26 (vs f5c6facf2)
- P2: Inbox Select / Select All / Delete act on the old filter's hidden rows while a filter loads (AccountInboxScreen.swift:352, AccountInboxViews.swift ~548). Fix: no selection while model.isChangingFilter.
- P2: Array(enumerated()) in ForEach on every body pass in Comments (CommentsView.swift ~1085, undoing a deliberate choice), Inbox and author lists. Fix: index on the row model.
- Behaviour changes for the owner: comment ••• Delete question opens from the button; single deletes are centred alerts; Inbox bulk delete question on Delete; Unsubscribe question on Subscribe; Comments kept-copy banner is a "Couldn't refresh" notice with Try Again; Inbox filter change hides old rows behind the skeleton; author overview spinners are skeletons and some section failures are no longer shown.
- Check on device: the ••• Delete confirmationDialog raised from a Menu in a lazy List row may be dropped.

## ui-shell 6292ae809 (vs ba3224caf)
- P2: Home subscription skeleton rows are 16 pt shorter than rows for Library works with chapters (HomeSubscriptionsHandoff.swift:51-80 vs HomeView.swift:1269-1277, ChapterBars 16 pt): a row step. The test uses a work with no chapters. Fix: reserve the bar slot; add a test with chapters.
