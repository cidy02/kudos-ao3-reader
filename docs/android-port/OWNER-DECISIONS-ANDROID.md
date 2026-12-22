# Kudos Android: questions waiting for the owner

One entry per open product question: what differs, what each choice means, and what Android does
until it is answered. What Claude has already decided is in `DECISIONS.md`.

## 1. The "+" on a light queue colour (T-356)

On a queue with a light colour (Neon reread's light purple), the filled "+" at the top right has a
white glyph on iOS and a black one on Android. iOS's is a system toolbar button, and the system
forces white; two attempts to recolour it failed.

- **A.** Build a custom "+" button on iOS, so both platforms draw a dark glyph on a light fill.
- **B.** Make Android's glyph white, to match iOS as it renders today (harder to read).

Until answered: the two differ.

## 2. The default accent on dark chrome

*2026-10-05, later: more places seen on Android in OLED, where the default accent is close to
unreadable: the Backup page's "Export Backup…", "Import Backup…" and "Rename"; the links on the
About page; and the selected tab of the reader's Contents sheet. Also the first screens a new
reader sees in Dark or OLED: "View on GitHub" on Welcome, "Not Now" on the sync-folder setup,
and "Cancel", "Create an AO3 account" and "Forgot your password?" on the login screen.*

*2026-10-05: on Android the tab bar and the toolbar no longer show this. The new navigation bar
and buttons draw a lighter glyph on an accent-tinted ground (see question 11). What is left on
Android is the action rows in Settings and a sheet's selected tab; iOS is unchanged.*

In Dark and OLED the default accent (AO3 red, `#990000`) is hard to read wherever it is text or a
glyph on the dark page: the tab bar's selected tab, the toolbar's "+", action rows in Settings
("Customize Theme…", "Add Font…", "Check Availability…", "Pair a Device", "Import Files") and a
sheet's selected tab. It is about 2.4 to 1 against black, on both platforms. iOS's system chrome
lifts the colour slightly, to about (173, 20, 20), and draws the selected tab on a neutral pill.
Android draws the exact colour on a pill tinted with the accent, which reads a little worse.

- **A.** Leave both as they are: your colour exactly as picked (T-348).
- **B.** Android only: a neutral pill behind the selected tab, as iOS draws it.
- **C.** Both platforms: lift the accent on dark chrome only (tab bar and toolbar glyphs), keeping
  it exact everywhere else.

Until answered: unchanged.

## 3. Should the toolbar and tab bar follow the hero's colour?

Home and Library now take their accent from the hero work's colour. The toolbar and the tab bar
sit outside the page and keep the app accent, on both platforms.

- **A.** Keep it: chrome in the app accent.
- **B.** The toolbar and tab bar follow the hero's colour too, on Home and Library.

Until answered: A.

## 4. iOS's folder sync was changed (T-357): keep it?

You asked for the two apps to be fully interoperable on one folder. The audit found four ways
the **iOS** app could delete another device's files from a shared folder, so iOS was changed too
(`91f3930f` on `claude/polish-loop`, `ef120853` on `integrate/cloud-redesign`, not pushed):

- An automatic upload now reads the folder first. It used to write a manifest that did not list
  what another device had added, and a later sync then deleted that device's EPUB.
- A folder with files and no manifest is no longer treated as empty.
- A manifest whose date cannot be read no longer allows deleting.
- EPUBs are found whether their name is in capitals or lowercase (the old question 4, option A).
- A manifest cut short by an interrupted write is repaired instead of failing every sync after.

Tested: the nine iOS suites that sync a folder (73 tests), lint, and a macOS build. **Not tried
on an iPhone or with a real cloud provider.**

- **A.** Keep it (my recommendation: each change only ever keeps more files).
- **B.** Revert it, and accept that a shared folder is not safe.

Until answered: the change stays on the two local branches.

## 5. Which cloud storage should a shared folder use?

The apps do not talk to any cloud service. Each one reads and writes a folder that the system's
file picker hands it, and a storage app keeps that folder in step with the cloud. Whether that
works depends on the storage app, and I could not test any: the emulators stay in airplane mode
and the phones are yours.

- **Google Drive:** from what I could find, Drive's Android app does not let another app pick a
  folder, so Kudos on Android cannot use a Drive folder directly. Not checked on a device.
- **On iOS** it depends on the storage app: some let another app pick a folder, some do not.

- **A.** You try it: pick one storage app that offers a folder on both phones, and tell me what
  the pickers allow. I then test the apps against what you find.
- **B.** Build a direct Google Drive connection into both apps. A large piece of work, with a
  Google sign-in.
- **C.** Support only folders a separate sync tool mirrors (on Android, a folder on the phone that
  another app keeps in step with the cloud).

Until answered: both apps sync a folder correctly as files; which cloud is unproven.

## 6. Two devices syncing in the same minute

Each app now stops, or declines to delete, when it sees the folder changed under it. Neither can
see a change that has not reached it yet, so two devices that sync at the same moment can still
write over each other's manifest. Nothing is deleted when that happens, and the next sync of
each device puts its records back, but for a while the folder lists less than it holds.

- **A.** Accept it (my recommendation for now): the window is seconds, and nothing is lost.
- **B.** Design a safer scheme, such as one manifest per device. That is a change to the folder's
  format, on both apps, and older versions of the apps would not understand it.

Until answered: A.

## 7. Deletions an iPhone and an Android phone do not tell each other about

Two things, both found by the audit:

- **Pairing.** A device takes another's deletions only after the two are paired. iPhones on one
  Apple account pair by themselves; an Android phone never does. Until you pair an iPhone and an
  Android phone both ways, each ignores what the other deletes, and a deleted work comes back.
  Android's page now says so. iOS's page still says only "for a different account, scan its QR
  code". **Should iOS's text mention Android?**
- **Saved links, highlights, and works taken out of a queue or collection.** When one device
  deletes a saved AO3 link or a highlight, or takes a work out of a queue or a collection, the
  other device keeps its copy and puts it back in the folder. The first device ignores it, so
  the two disagree for good. Both apps behave this way today, iPhone to iPhone as well. (A
  deleted work, queue or collection does travel; so do saved searches and reading history.)
  **Should both apps remove their copy when a paired device deletes one?** Codex has written
  the queue part for Android; it waits for this answer.

Until answered: unchanged on both.

## 8. Three places where Android is deliberately stricter or iOS would have to change

- **A later deletion of the same record.** iOS lets a later signed deletion replace the one it
  holds even when the work's AO3 number or address differs. Android (Codex's change) refuses
  then, so a paired device cannot swap a deletion for one that covers less. Keep Android
  stricter, or match iOS?
- **Dates from the future.** Android does not let a record's date be later than its backup's
  date. iOS takes the date as written, so one stale backup with a wrong date can block real
  edits on iOS for good. The fix belongs on iOS. May I make it?
- **Sizes.** iOS accepts an EPUB of up to 1 GB in a backup. Android stops at 128 MB, and reads a
  whole backup into memory. A very large library restores on iOS and fails on Android. Raising
  Android's limit needs the restore rewritten to read from disk. Worth doing now?

Until answered: Android stricter, iOS unchanged, limits unchanged.

## 9. Two things Android's Backup page has that iOS's does not

The Backup page is now drawn as iOS's. Two things on it are Android's own, and I kept both
rather than remove anything without you:

- **Two blocks of technical notes** under the footer ("Export writes ZIP packages at manifest
  v8…", "AO3 cookies, CSRF tokens, and session files are excluded…"). iOS shows one plain
  paragraph.
- **The pairing section** ("Deletion signing"). iOS has it only on the Sync Folder page; Android
  shows the same section on both pages.

- **A.** Remove both from the Backup page, to match iOS.
- **B.** Keep them.

Until answered: the notes are kept. **Update 2026-12-22 (row A-050, DATA-12):** the pairing
section now sits only on the Sync Folder page, as on iOS, because the Sync Folder and Devices pages
were rebuilt to iOS's layout. So half of this question is settled to A; only the two blocks of
technical notes remain, and they are still on the Backup page.

## 10. An emptied section on the Library's front page (both apps)

Turn on a filter that hides every work in a section, and the Library's front page says, for
that section, "You haven't saved any works for later. Add a work to Saved for Later to see it
here." That is not true: the works are there, hidden by the filter. **iOS says the same**, so
Android was left saying it too. Inside a section's own list both apps now show the proper card
("Nothing matches this filter", how many works are hidden, which filter to drop).

- **A.** On both apps, an emptied section on the front page says its works are hidden by the
  filters.
- **B.** Leave both as they are.

Until answered: B.

## 11. Which design rule governs Android: the June Material documents, or the iOS redesign?

Two sets of instructions in the repository pull in different directions.

- **The June documents** (`docs/contracts/KUDOS_ANDROID_INTERFACE_GUIDELINES.md`,
  `ANDROID_MATERIAL_HIG_TRANSLATION.md`, `CROSS_PLATFORM_UI_BRIDGE.md`, all dated 2026-06-27):
  keep iOS's behaviour and order of information, but draw it with Material 3's own parts: a
  standard bottom navigation bar, standard top app bars, Material cards and chips, Material
  text sizes. They list "literal iOS visual clones", "Apple tab bar visuals" and
  "Apple-specific translucency" as things to avoid. They do not mention Material You by name,
  or colours taken from the wallpaper.
- **This lane's mission** (October): complete redesign parity with iOS, each screen checked
  against the iOS screen and its artboard.

What the app does today follows the mission, not the June documents: a floating glass tab bar
with a separate Search circle, no Material top app bar anywhere (29 files use the redesign's
header instead), the redesign's panels in 31 files against Material cards in 8, no colours from
the wallpaper, and most text set to explicit sizes. Screens "still in the old Material design"
have been treated as faults and converted. The June documents also ask for a line in every
Android brief telling the agent to read them; this lane's briefs have not carried it.

Where the two agree, the lane already complies: Search is a separate action and not a fifth
tab, filters and sorts open as bottom sheets, confirmations are dialogs, AO3's rating and
warnings stay visible on cards, system Back and text size are honoured.

- **A.** The redesign governs (as now). The June documents get a note at the top saying the
  redesign replaced their visual rules, and their behaviour rules stay.
- **B.** The June documents govern. The redesigned chrome (tab bar, headers, panels) goes back
  to Material 3 parts, keeping the redesign's layout and content. This is a large change to
  work already landed.
- **C.** A mix you name: for example Material's bottom bar and top bars, the redesign's
  everything else; or colours from the wallpaper as an option in Appearance.

**Answered 2026-10-04: a mix.** "while i want the Kudos app to feel like one cohesive product
across platforms, i also don't want android to look like an attempt to clone iOS. let's give
Android native feeling tab bar and chrome buttons". Done on 2026-10-05: a Material navigation
bar and Material icon buttons; everything else as the redesign has it. A picture of before and
after is at `~/kudos-tools/out/android-native-chrome-before-after.png`. Question 12 holds what
that left open.

## 12. After the native tab bar and buttons: three things to say yes or no to

- **The reader's controls** (the round back and menu buttons, the title capsule, the page card)
  are still drawn as glass, iOS's way. Make them Android's too? Until answered: left as they
  are.
- **Search is the fifth tab**, and its page now keeps the bar like the other four. The June
  documents wanted Search as a separate action instead (a floating button, or an icon at the
  top of each tab). Until answered: a tab.
- **The bar stays in place when a list scrolls.** iOS's shrinks to one button to give the list
  room; Material allows a bar that slides away on the way down and returns on the way up. Until
  answered: it stays.

## 13. The collection moderation screen: three things

Built on 2026-10-05 to match iOS's (Account › Collections › a collection you maintain › Manage ›
Moderation). It has never been run against AO3 on either app.

- **A question before sending.** iOS sends the staged changes when Submit is tapped. Android
  first asks "Submit N staged changes to AO3?". The staged changes can remove a work from a
  collection, and Android's Submit is a small tick in the top corner. Keep the question on
  Android, add it to iOS too, or drop it? Until answered: Android asks, iOS does not.
- **One request per item.** Both apps send one request for each item you changed, one after
  another. AO3's own page sends them all in one. One would be lighter on AO3 and either all or
  none would go through. Change both apps to send one? Until answered: one per item, as iOS.
- **After AO3 refuses one.** Android reads the list again so it shows what AO3 took before the
  refusal; iOS leaves the list as it was until you refresh. Make iOS do the same? Until
  answered: they differ.

## 14. The collection form: two things iOS does that Android now copies

Built on 2026-10-05 (Account › Collections › "+", and a collection's Manage › Collection
Settings). Never run against AO3 on either app.

- **"Header image alt text".** Both apps show this field and let you type in it, and neither
  sends it to AO3 (as far as I can tell AO3's form has no such field). Remove the row from both
  apps? Until answered: shown on both, sent by neither.
- **After creating a collection.** The form stays open, still titled "New collection", with
  the message that it was created. A second tap on Create Collection asks AO3 to create it
  again (AO3 refuses, because the name is now taken). Should the form close, or turn into the
  edit form, after a successful create? Until answered: it stays open, as iOS.

## 15. The Maintainers screen: "Invite as" does nothing on iOS

iOS's Maintainers screen lets you choose "Invite as: Moderator / Owner" before sending an
invitation, and then sends the same request whichever you chose (AO3's invitation takes only a
username). Android's screen, being built on 2026-10-05, copies that. Remove the choice from
both apps, or keep it? Until answered: shown on both, with no effect on either.

## 16. Challenge Settings reads every assignment page on iOS

Found on 2026-10-05 while briefing the Android screen. On a gift exchange you maintain, opening
Challenge Settings on iOS reads the challenge form, the collection's profile, the first and
last page of sign-ups, and then **every page** of the Complete, Open and Defaults assignment
lists, one after another, with no upper limit, to show three numbers (matched, unmatched,
defaults and pinch hits). A large exchange is dozens of signed-in page reads for one screen.

`docs/AO3_NETWORKING_POLICY.md` lists every multi-page read the app may make (the Collections
filter with its 25-page cap, Favorites Authors, the Inbox, Subscriptions' chapter counts).
This one is not on the list.

- **A.** Neither app reads assignment pages on this screen: the counts go, the row still opens
  Assignments. (What Android will do until you answer.)
- **B.** Both apps read only the first and last page of each list (at most six reads): matched
  and unmatched stay exact; "defaults and pinch hits" loses the pinch-hit part.
- **C.** Keep iOS's walk, give it a cap as the Collections filter has, and add it to the
  policy; Android then copies it.

Until answered: iOS unchanged; Android as A.

## 17. Saving a work on iOS leaves out some of what AO3's own page would send

Found on 2026-10-05 while building Android's work form (the full table, row by row, opens
`briefs/3bb-result.md`). All of it is read from iOS's code. **None of it has been tried
against AO3**, so whether anything is actually lost on a real work is not known.

When you save a work in a browser, the browser sends back every field on AO3's page. iOS
sends the fields it knows, plus the page's hidden fields (one of each name). The differences
that could matter:

1. **Co-creators and other hidden lists.** If AO3's page carries a hidden list (the work's
   co-creators, "collections to remove", or any list AO3 adds later), iOS does not send it
   back. Whether AO3 then keeps a co-creator is the thing nobody has tried.
2. **Fields the app does not know.** A field AO3 adds to the form next year is not sent back.
3. **A posted work's date** is not sent when the form has no chapter text on it.
4. **A list with nothing chosen** (language, work skin, the inspired-by work's language): a
   browser sends the first line, iOS sends nothing, which for a skin means "remove it". AO3's
   pages today start these lists with a blank line or mark the current choice, so this does
   not happen now.

Android's form keeps every field AO3 served and sends back, untouched, whatever iOS does not
handle (DECISIONS, 2026-10-05). Android cannot save a work yet.

- **A.** Bring iOS in line with Android: Save sends back every served field the app did not
  change, and takes the first line of a list with nothing chosen. Tested against saved pages,
  then tried once by you on a draft of your own before it ships.
- **B.** Leave iOS as it is. Android stays the more careful of the two.
- **C.** Try first: save a co-authored draft from the iPhone and look at it on AO3; decide
  after.

Until answered: iOS unchanged. Android, once it can save, sends everything back.

## 18. A backup holding a deletion marker of a kind this app does not know: fail, or skip it? (2026-10-08)

Found by audit A3. When Android merges a backup or a sync folder and meets a deletion marker
whose kind it does not recognise, it stops and applies nothing from that file. A security
test pins this (`BackupRestoreSecurityTest`, "M2b"). iOS skips that one marker and restores
the rest.

It cannot happen today: both apps write the same kinds. It would happen the day one app
ships a new kind before the other knows it: from then on every Android sync would fail until
Android was updated.

- **A (recommended).** Follow iOS: skip a marker of an unknown kind, restore the rest, and
  still refuse a blank kind. A skipped marker means one deletion from the other device is
  not applied here, which is the safe side.
- **B.** Keep Android as it is, and treat a new kind of marker as a change that needs both
  apps released together.

Until answered: Android unchanged (B).

**Decided A — Claude, 2026-11-25, for owner review.** The premise "cannot happen today" stopped being true: iOS now writes `followedTag` and `tagAlias` markers (and T-530 adds `queueSource`), so every Android import of such an iOS backup or sync folder failed. Android now skips a non-blank unknown kind and still refuses a blank one (`BackupMergeService` tombstone loop; `BackupRestoreSecurityTest.testM2b_MergeRejectsBlankAndSkipsUnknownTombstone`). Reverse: restore the throw and the old test.

## 19. In Dark and OLED, text in the accent colour is too dark to read (both apps) (2026-10-08)

Found by audit A6. The default accent is AO3 red (`#990000`). Both apps use it unchanged for
text and icons: on Android every Settings action row ("Export Backup…", "Import Backup…",
"Rename"), on iOS every tinted button and link. On a dark panel that is a contrast of about
1.8 to 1; text needs 4.5 to 1 to be read comfortably. Screens built on a subject palette are
fine: the palette already lightens its accent for dark themes, for exactly this reason
(`SubjectSurface.swift`: "a very dark accent as label text on a dark wash is unreadable").

iOS has the place for the fix and leaves it empty: `SubjectPalette.controlColor(_:on:)`
returns the colour as given. Android copies it.

- **A (recommended).** In Dark and OLED, text and icons in the accent colour are lightened
  until they reach 4.5 to 1 against the page, keeping the hue; fills (a filled button, a
  switch) keep the colour exactly as chosen. One function on each app.
- **B.** Leave it: the accent is the reader's choice, and a lighter accent can be picked in
  Settings.
- **C.** Change only the default accent in Dark and OLED to a lighter red, and leave a
  chosen colour alone.

Until answered: iOS unchanged. On Android the action rows (Settings, and the new forms'
buttons) now use the palette's accent, which is readable on every theme and keeps the
chosen hue; about forty other places still use the raw accent for text or an icon.

**Answered 2026-10-20: A, on both apps.** iOS T-419 (`AccentInk.swift`, 93 files) and Android
(`KudosTokens.accentInk`, `Color.readableOn`): accent text and icons step toward white until
4.5 to 1 against the page in Dark and OLED; fills keep the chosen colour.

## 20. (withdrawn) Hide mode and a search of your own library

Not a question after all: iOS's own code says Hide mode filters a work out before any row
is drawn, and Home does so. Search was the list that forgot. Both apps now leave a hidden
mature work out of Search's library matches until it is revealed.

## 21. A deletion does not reach a copy the other device made on its own (both apps) (2026-10-09)

Found by audit A27. When you delete something, the app writes a signed deletion record that
names the deleted row by its id. That works when both devices hold the same row (it arrived
by sync). It does not when each device made its own row for the same thing before they
synced, because a restore matches such rows by what they are (a link's address, a work in a
queue, a starred author) and each keeps its own id. The record names an id the other device
never had, so the copy there stays, and goes back to the first device at the next sync.

What is affected, on iOS and Android alike:

- a saved link both devices saved separately;
- a work both devices put in Saved for Later, or in the same queue, separately;
- a work in a collection, when each device downloaded the work itself;
- a star on an author, fandom or tag, and a fandom's "read up to here" mark, made separately;
- and one of another kind: after a work is taken out of a collection on one device, **any**
  later change to that collection on the other device keeps the work there (one clock covers
  the whole collection).

Nothing is lost by any of these: the fault is that a deleted thing comes back. Rows that
arrived by sync (the usual case once two devices are paired) are deleted correctly, and since
today that includes highlights, queue memberships and saved links (iOS T-366; Android has had
it since brief 3bs).

Fixing it means a deletion record must also say **what** was deleted (the link's address, the
work's AO3 number with the queue or collection, the starred name), and that part must be
signed like the rest or anyone who can write to the sync folder could delete rows with it.
The signature today covers the record's type, id, date, signer, and the AO3 work number and
work address when there is one. Adding to it changes what a released iOS version will accept.

- **A (recommended).** A second, additive signature form for new records that also covers
  what was deleted. A version that does not know it ignores the new part and behaves as now.
  Both apps, with tests for each kind. One piece of work on each platform.
- **B.** Only what fits the fields already signed: a saved link to a work, and a star on a
  work. Small, and leaves the rest as now.
- **C.** Leave it. A deleted thing that comes back can be deleted again on the other device.

A related choice the same audit raised: **Replace Library and a later deletion.** Replace
brings back a saved link, a search or a star you deleted after the backup was made, and the
next sync then removes it again (the deletion record is still on file). A highlight, a queue
membership, a collection or a queue deleted after the backup is not brought back at all. One
rule is wanted for all of them: either Replace also retires the deletion records its backup
contradicts and stamps what it brought back as changed now (so it survives and returns to the
other device), or Replace keeps every later deletion. **Recommended: the first**, because
Replace is the reader saying "make it like this backup".

Until answered: no change to the deletion records or to Replace on either app.

## 22. iPhone, largest text sizes: a section header stops growing at twice its size (2026-10-10)

Found by looking at the iPhone at its largest text size (AX5). A section header
("SUBSCRIPTIONS", "CONTINUE READING") grew with the text up to 3.6 times its ordinary size.
At that size its one long word no longer fits on a line beside its count and its arrows, and
it broke in the middle: "SUBSCRIPTI / ONS". Android has no such size (its text stops at
twice), so this is an iPhone question only.

- **A (what stands since T-385).** The header stops growing at twice its ordinary size
  (22pt). Its words stay whole and it stays on one line. Nothing else on the screen is
  capped: titles, rows and body text keep growing.
- **B.** Let the header grow all the way and move its count and arrows to a line under it,
  so the word has the whole width. Bigger headers, taller screens; a 13-letter word still
  only just fits on the narrowest phone.

Until answered: A. The ordinary sizes are untouched either way.

## 23. Blur mode: may a list of names, a search or a filter list say anything about a blurred work? (both apps) (2026-10-11)

Found by audit A38 (`briefs/A38-privacy-names.md`). With Hide Mature on in **Blur** mode
(the default on both apps) a Mature or Explicit work is drawn blurred, or as "Hidden mature
work", until you tap it. The rule in the code is that nothing may open it or name it until
then. Places that drew a title with no blurred card were fixed on 2026-10-11 (Add Works, a
collection's tile, Home's queue card). These three were left, because each is a choice:

1. **The Reorder screen of a collection** lists every work by title and author, blurred
   ones included (both apps). A note in the iPhone's code already calls this an open
   question for you. In Hide mode Reorder is now off until the works are shown ("Show
   Mature to Reorder"), as it already was for a queue.
2. **A search or a filter answers for a blurred work.** Type a blurred work's title into
   Search, or into a collection's filter, and its blurred card is what is left: the title
   is confirmed. (Android's own Library search already refuses: a blurred work never
   matches. Global search on both apps, and a collection's filter, do match. The decision
   of 2026-10-08 was that such a match is drawn blurred.)
3. **Filter lists and Search's "in your library" fandoms include a blurred work's fandoms
   and tags** (both apps). In Hide mode they are left out (on the iPhone since T-394).
4. **Two lists you manage things from name a mature work by title, in Blur mode and in Hide
   mode** (both apps): **Recently Deleted**, and **Settings › Reading Queues › Queue
   Storage** (the works your queues keep on the device, with their sizes). Leaving a work
   out of them in Hide mode would mean it is purged, or keeps taking space, without ever
   being seen there, unless you tap the eye first.

- **A (what stands).** Blur hides a work's face, not that it exists: the three stay as they
  are. Hide mode is the setting for someone who wants nothing shown at all.
- **B.** Blur gives nothing away either: the Reorder screen shows "Hidden mature work" on
  such a row (it can still be dragged), a blurred work never matches a search or a filter,
  and its fandoms and tags are left out of the lists, until it is revealed.
- **C.** B for the Reorder screen only (a title in plain sight), A for search and lists
  (they give away less, and hiding matches makes a work harder to find).
  For Recently Deleted and Queue Storage under C: named as now in Blur mode; in Hide mode
  a row that says "Hidden mature work" with its days left or its size, and its buttons, so
  nothing is purged or kept unseen.

Until answered: A. My recommendation is C.

## 24. Your own Works and Series pages (2026-10-12)

Android kept the profile's four tabs and your totals under the title; the iPhone shows a plain
list under your name, with fandom chips on Works.

**Answered 2026-10-20: B, match the iPhone, keeping Android's own-works totals** (brief 3fu).

## 25. Two card details (2026-10-12)

The control that unfolds a card sat before the title on Android and at the card's foot on the
iPhone; Android opened History, Bookmarks and your works lists on the Ledger card where the
iPhone opens them on Compact.

**Answered 2026-10-20: B, as the iPhone** (brief 3fu).

## 26. Short fields of a work form through a background kill (both apps) (2026-10-12)

If the phone kills Kudos in the background while a work form is open, the long text (work
text, summary, notes) is offered back from its recovery copy on both apps; the title, tags,
rating and switches are not. Android kills background apps more readily than the iPhone.

- **A (what stands).** Leave it as designed.
- **B.** Keep the short fields on the device too, on both apps (needs a rule for when AO3's
  copy changed meanwhile).

Until answered: A.

## 27. "Words per hour" on Reading Insights (both apps) (2026-10-12)

Each reading session stored its work's whole word count, so every sitting counted the whole
work however little was read (one 22-second look showed 2,977,444 words per hour).

**Answered 2026-10-20: B, count what was read in each sitting, on both apps** (iOS T-420,
Android `ReadingStatistics.wordsRead`).

## 28. A work card's day is written two ways (2026-10-12)

iOS writes "07/09/2026" (`WorkStat.displayDate`); Android, and iOS's own series and bookmark
cards, show AO3's "09 Jul 2026".

- **A (what stands).** Leave each as it is.
- **B (recommended).** AO3's own form on both: it cannot be misread as the 7th of September.

Until answered: A.

## 29. "Customize Theme…" on Android's Appearance page (2026-10-12)

It opened the accent colour's presets; on the iPhone it opens the reading-text sheet.

**Answered 2026-10-20: B, as the iPhone** (brief 3fs: the sheet with a sample page, the four
themes, Font, Bold Text, Customize, spacing, margins, Justify Text and Reset Theme).

## 30. The reader's Highlight and Add Note (2026-10-14)

The iPhone highlights at once in the last colour used, and Add Note marks the text and opens
the note editor; Android asked first in a pop-up.

**Answered 2026-10-20: B, as the iPhone** (brief 3fs; seen on the emulator).

## 31. A script inside an imported EPUB can open a link without a tap (Android) (2026-10-16)

The Android reader library reports only the address of a link, not whether it was tapped, so
Android cannot cancel script-driven navigation the way iOS does. AO3's own EPUBs carry no
scripts; an imported book might.

- **A (what stands).** Leave it.
- **B.** Ask "Open this link?" before leaving the app for any link from the reader, tapped
  or not.

Until answered: A.


## 32. Leaving a work or chapter form with unsaved edits (both apps) (2026-10-22)

Back (or Android's back swipe) from a work, chapter or tag form you have edited leaves without
asking, on both apps; the long text comes back from its recovery copy, the short fields do not
(see 26). With predictive back on Android the swipe shows the screen underneath first, so a
leave is less of a surprise, but it is still one swipe.

- **A (what stands).** Leave without asking, as both apps do now.
- **B.** Ask "Keep editing / Discard changes" when something was changed, on both apps. Codex
  built this for Android (kept on `android/agent-codex2-3gk`, not landed) because the brief
  assumed the question already existed.

Until answered: A.

## 33. A device you revoke on one phone stays trusted on your other phones (Android) (2026-10-22)

Deletion signing (Settings → Sync Folder → Deletion signing) lets two devices honour each other's
deletions once paired. When you revoke a device as stolen, iOS denylists its key and publishes
that through your Apple account, so your other iPhones and Macs stop honouring it too
(`TombstoneSigning.swift` `publishRevocationToiCloud`, `applyRemoteRevocations`). Android has no
Apple account to publish through: a revoke (stolen or retired) holds on that phone only, and
another Android phone that already paired the same device keeps applying its deletions until it
is revoked there too (audit A75 #3). Nothing else is lost: pairing, the denylist on the phone
that revoked, and re-pairing a retired device all work as on iOS.

- **A (what stands).** Revoke on each phone. The Trusted Devices list on every phone shows the
  device until it is revoked there.
- **B.** Publish revocations through the sync folder (a small signed file every device reads on
  sync), on both apps, so one revoke reaches every device that uses that folder. This is a new
  cross-device feature, and the 2026-10-04 Sync Folder decision left the Apple-account trust
  path out of Android.

Until answered: A.

## 34. A new queue or collection with a name you already use (Android) (2026-10-23)

When you create a reading queue or a local collection whose name matches one you have, Android
quietly uses the one you have (`ReadingQueueRepository.kt:260`, `WorkRepository.kt:937`): the sheet
closes as if it made a new one, and what you chose in it (colour, keep offline, tags, starting from
Saved for Later) is dropped. The iPhone makes a second queue or collection with the same name
(`ReadingQueueService.swift:166-180`). Found by Codex (A84a) and checked by the CLI session (A89).

- **A (what stands).** Android reuses the one you have.
- **B.** As the iPhone: a second one with the same name. Each has its own id, so backups and sync
  keep both apart.
- **C.** Both apps refuse the name and say it is taken.

Until answered: A. With A or C, Android should at least say so rather than close as if it made one.
