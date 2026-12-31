# Before the HTML library lands

`AO3HTMLLibraryGate.isEnabled` is `true` only on the phone test build
(`claude/html-phone-build`, and audit or test merges that include it). It turns on
HTML copies everywhere: downloads, the HTML reader, the copy menu, and the switch to
HTML when AO3 answers an EPUB Update with HTML.

It may land as `true` only when all of these hold:

1. **Backups carry HTML copies.** A Settings backup includes each HTML file, its
   reading place (`htmlReader.progress.<uuid>`), its chapter count
   (`htmlReader.chapters.<uuid>`) and the copy choice
   (`htmlReader.opensHTML.<uuid>`), and a restore (merge and replace) brings them
   back to the right work. Built 2026-12-28 (`KudosBackupHTMLCopies`, `HTML/` in
   `docs/KUDOSBACKUP_FORMAT.md`), pictures included.
2. **Folder Sync carries them**, or Settings says plainly on every device that HTML
   copies and their places stay on the device that made them. Since 2026-12-28 the
   Sync Folder page says so on every device.
3. **A copy's chapter count travels with it.** After a restore or sync,
   `knownChapterCount` must not say chapters were seen that no copy on this device
   holds (see round 24 in `phone-build-reviews.md`). Since round 43 each HTML copy keeps
   its own count (`htmlReader.chapters.<uuid>`) and "new chapters" uses it, and since
   2026-12-28 a backup carries that count. Folder Sync carries neither.
4. **The HTML reader reaches parity** for what a switched work loses: highlights,
   bookmarks and Read Aloud. Done on iPhone and iPad (`claude/html-reader-parity`: an HTML
   copy opens in the EPUB reader); on the Mac the copy menu stays the way to the EPUB.
5. **macOS keeps the reading place** in the HTML reader and applies Text Size, or
   the gate is off on macOS. Built on `claude/html-reader-parity` (round 5), with the
   author's formatting; nobody has tried it on a Mac yet.
6. **The Mac builds the branch and every test passes**, including the tests marked
   unrun in this branch.
7. **Outside review is clean** (Codex, Gemini), after the fresh-context rounds.
8. **The owner says yes** to landing it.

Until then, keep the gate `true` only on test builds.
