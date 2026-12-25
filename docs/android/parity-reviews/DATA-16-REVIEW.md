# Adversarial review: DATA-16 (A-062, port of iOS T-685)

Branch `claude/android-parity-data-16`, head `ac375bbd` (code at `78cda3f8`), base `60fdbb3a`.
Reviewed `git diff 60fdbb3a HEAD` against the tree, following `docs/ADVERSARIAL_REVIEW_TEMPLATE.md`.
iOS truth: `TASKS.md` T-685 and T-681, `docs/html-library/DESIGN.md` ("Backups and Folder Sync"),
`kudos-ao3-reader/Services/FolderSyncService.swift` (`removeOrphans`, `removeOrphanedOriginals`,
`coordinatedReadManifestOrBackup`, the `viewIsCurrent` sync-up) and `KudosBackup.swift`
(`fontRejectionReason`), all on `origin/claude/kudos-iphone-redesign-74f213` (`8999ca50`).
No Android SDK: code read, tests read, not run. The builder's note
`docs/android/parity-reviews/DATA-16.md` was treated as a claim.

## Verdict: LAND, with P2-1 sent to the owner before T-685 is marked done

The diff only ever deletes less and writes less than wave 2 did. I found no new way for it to
delete a file, write over a manifest or stall a folder. Both claims hold in code:

- pruning in `Works/` and `Fonts/` now deletes only files named the way this app names them;
- a missing or cut-short live manifest whose `.bak` is whole JSON that doesn't decode stops the
  run before anything is written or renamed.

The HTML copies and `HTMLOriginals/` that iOS T-681 needs to stay put are safe from Android
pruning. That is the part that unblocks T-681.

T-685 is not fully met, though. Its text, and DESIGN.md:193, also ask for the export to stop on a
corrupted v8 manifest. The builder chose to keep publishing in that case (Decision 1). The reason
given, that the run "prunes nothing", is true only for that one run. The next automatic run
prunes (P2-1). This needs an owner call, or a small follow-up row, before A-062 or T-685 is
recorded as done.

## Findings

### P2-1: "Publishes and prunes nothing" lasts one run; the second run deletes another device's EPUBs

`android/app/src/main/java/io/github/cidy02/kudos/backup/SyncRepository.kt:352-373`, `:437`,
`:579-607`, `:628-630`, `:637-642`.

**Mechanism.** The live manifest is cut short and there is no usable `.bak`. Or the folder holds
files but no manifest (`:437`).
- Run 1 imports nothing. `hasUsableFolderManifest` is false, and `readManifestJson` is null.
- It publishes a manifest built only from this device's library. `carryUnknownRecordKeys` never
  brings back records the outgoing manifest lacks (`SyncManifestPassthrough.kt:218-219`).
- `folderViewIsCurrent` is false, so `settled` is false, and `lastManifestDigest` is set to null
  (`:628`).

Run 2 reads that manifest. It is readable, but `ownManifest` is false because the stored digest
is null.
- So run 2 takes the `else` branch: `importManifest` of its own manifest is `complete`, and
  `folderViewIsCurrent = liveReadable && outcome.complete` is true (`:373`).
- `removeOrphans` then deletes every `Works/<UUID>.epub` whose work is not in this device's
  library. Those EPUBs are still "shaped like ours" under the new predicate, so DATA-16 does not
  stop this.

**Failure scenario.** Existing test `SyncRepositoryTest.nothingIsPrunedWhenTheFoldersManifestCannotBeRead`
(line 1355), run once more:
- the folder has `{ not json` and `Works/CCCCCCCC-….epub` for `WORK_REMOTE`;
- run 1 keeps `WORK_REMOTE`'s EPUB and publishes a manifest listing only `WORK_A`;
- run 2, the next lifecycle auto-sync, deletes `WORK_REMOTE`'s EPUB.

`aFolderWithFilesAndNoManifestIsWrittenToAndNothingInItIsPruned` (line 590) has the same second
run. The record of `WORK_REMOTE` is now gone from the folder's only index. If no device still has
the EPUB locally (iOS freed the download, or a third device added it), the book is lost.

DESIGN.md:193 names this exact outcome: "Android publishes its local snapshot and can delete a
remote-only EPUB. T-685 stops that export and that prune, including for a corrupted v8".

**Why P2 and not P1.** It needs a cut-short or missing live manifest and no usable `.bak`.
Android writes the `.bak` before it writes the live file in place (`:1021-1031`), so its own
interrupted write leaves a usable `.bak`. The realistic triggers are:
- a provider that loses or truncates files;
- a `.bak` that is too big for this device (P3-1);
- a folder whose manifest has not reached this device yet.

iOS has the same two-run chain: its sync-up stamps its own write, and the next run's
`viewIsCurrent` is true. So this is shared and existed before this diff, and the diff does not
make it worse.

**v9 amplifier (PLAUSIBLE, provider-dependent).** Once iOS writes v9, this build refuses every
run, so its library stops taking in iOS's new works. The `.bak` left in the folder is Android's
last v8 copy, since iOS never writes `manifest.json.bak` (FolderSyncService only reads it,
`:836`). Suppose the live v9 manifest is briefly not listed on Android:
- Android recovers from the stale v8 `.bak`;
- it publishes a v8 manifest through temp and rename (live missing, `:1034-1049`);
- on the next run it prunes the EPUBs of every work iOS added after going v9.

This would be proven by a SAF provider test where the live manifest disappears from the listing
while the `.bak` stays.

**Possible fix, for the owner to choose; doesn't strand a folder.** Keep publishing, but break
the chain. Remember the digest of a manifest published without a usable folder manifest. While
the live digest equals it, force `folderViewIsCurrent = false`, until a run reads a manifest this
device did not write. Alternatively, follow T-685's literal text and stop, accepting the
stranding the builder describes.

### P3-1: A `.bak` larger than this device's read limit still counts as "no manifest"

`SyncRepository.kt:722-731`, with `BackupVersion.kt:76-77`.

`decodeBackupManifestOrRefuse` wraps the read in `runCatching`. `readLimitedBytes` throws
`EntryTooLarge` above `manifestReadLimit()`, which depends on heap size: max heap / 8, kept
between 8 MiB and the format maximum. That throw becomes null, so the run behaves as if there is
no manifest and publishes from its own library, which then feeds P2-1.

On the live path the same over-limit read stops the run ("could not be read. Its files were
kept.", `:758-768`). `NEWER_MANIFEST_MESSAGE`'s own doc lists "one that lists more than this
build allows" as a reason to refuse.

**Scenario.**
- A tablet with a large heap writes a 12 MiB manifest; its next run leaves a 12 MiB `.bak`.
- On a phone whose limit is 8 MiB, the live file turns up cut short or missing.
- The phone publishes its own library, and then P2-1 follows.

Fix: treat `EntryTooLarge` on the `.bak` like the live path does (stop), and keep "unreadable"
(an IO failure) as absent.

### P3-2: Settings restore of a v9 `.kudosbackup` still says "unsafe path"; nothing is written

`android/app/src/main/java/io/github/cidy02/kudos/backup/BackupImporter.kt:204-208`,
`BackupErrors.kt:24-25`.

This is a real user-facing gap now. T-681's Settings backup is not behind the T-685 gate
(DESIGN.md:195: "Settings backup and device backup are not that gate"). A v9 archive from iOS
that holds `Works/<uuid>.html` fails with "The backup contains an unsafe path:
Works/<UUID>.html". That reads as a damaged or hostile file, not as "made by a newer version".

The data is safe: `openV2Zip` throws before `prepareForImport` (`BackupRepository.kt:265-270`).
The same importer serves a legacy root `Kudos.kudosbackup` in the sync folder, and that path is
also safe: it throws before export. Follow-up row: read the manifest version before rejecting
unknown `Works/` entries. DESIGN.md says T-685 "may" do this.

### P3-3: A newer `manifest (1).json` turns off Android pruning in that folder for good

`SyncRepository.kt:377-401`.

A v9 SAF conflict copy never decodes and is never deleted, so `folderViewIsCurrent` stays false
on every run. iOS does not fold SAF-named copies, so nothing clears it. Android's pruning then
stops for good in that folder. Deleted works' EPUBs pile up until iOS prunes them (iOS still
prunes). Nothing is lost. This was already true for any unreadable conflict copy; it is noted
here because v9 makes it likelier. The builder's decision not to refuse here is right: refusing
would strand the folder.

## Checked and holds

- **Refusal writes nothing.** `decodeBackupManifestOrRefuse` is called only on the `else`
  branch (`:352`). That branch is the only one reachable when `!liveReadable`, because
  `ownManifest` needs `liveReadable` (`:327`). It runs before `importManifest`, the conflict loop,
  the export gate, `writeIfChanged`, `writeManifest` (temp, `.bak`, live), `foldedConflicts`
  deletion and every prefs or settings write. The only earlier write is creating `KudosLibrary/`
  when it is absent, and then there is no `.bak`. The tests `aCutShortManifestWithANewerBakStopsTheSync`
  and `aMissingManifestWithANewerBakStopsTheSync` would fail with the old
  `decodeManifestWithRawOrNull` restored: the run would publish, and the snapshot would change.
- **The new refusal strands nothing.** iOS never writes `manifest.json.bak`, and Android writes it
  only from a live manifest it could read (`:607`, `backup = …takeIf { liveReadable }`). So a v9
  `.bak` can only come from a future Android that reads v9, and that build, like iOS, can repair
  the folder. A cut-short `.bak` is still treated as absent, as iOS's `try?` does.
- **Names.**
  - Android writes `iosEpubAssetIdentifier` (UUID in capitals).
  - Builds before 2026-10-04 wrote `${work.id}.epub`. That is lowercase for Android-made ids, and
    capitals for ids taken from iOS, whose `uuidString` is capitals.
  - Both cases are pruned. A mixed-case id has no source in either app.
  - Java's lenient `UUID.fromString` ("1-1-1-1-1") is rejected by the round-trip check.
  - `.EPUB`, `(1)` copies, `.icloud` placeholders and sub-folders (newly skipped by `isFile`; a
    directory delete on SAF is recursive) are kept.
  - Fonts: both apps accept only `.ttf` and `.otf` (`CustomFontRepository.kt:129`, iOS
    `fontRejectionReason`), so `.ttc`, `.woff` and `.woff2` are kept.
- **What iOS writes now or plans is never deleted by Android.** That covers `Works/<uuid>.html`,
  `HTMLOriginals/` (never listed or touched) and `Originals/` (unchanged, matches iOS
  `removeOrphanedOriginals`). The v9 keys `hasHTML`, `htmlDigest` and `htmlOriginals` are carried
  when the manifest decodes.
- **Callers.** `removeOrphans` has two callers (`:641-642`), and `isSyncEpubFileName` and
  `isSyncFontFileName` are used only there.
- **A deleted work does not come back.** Restore paths take an EPUB only for a work a manifest
  lists (`importManifest`, lookup by name). No path scans `Works/` for unlisted `.epub` files, so
  an EPUB left unpruned cannot bring a deleted work back.
- **Tests.**
  - The pruning test fails if `isOurs` is ignored, which would delete the kept HTML, PDF and
    `(1)` files.
  - The name tests fail if mixed case or lenient UUIDs are accepted.
  - The four `SyncRepositoryTest` renames are needed: two would now fail, and two would pass for
    the wrong reason.
  - The one weakness is that no test runs a second sync after a recovery, which is how P2-1 went
    unseen.
- **Docs.** `DATA_AND_PERSISTENCE_INVARIANTS.md:62-64` is still accurate. Line 62 ("A manifest
  published without reading … the prune after it deletes that device's files") describes P2-1.
  No doc statement became false.

## Caveats

- Not run. CI facts (run 51811988803: 2 failures, both on the flaky list) are the builder's, not
  checked. The new tests were not seen passing by name.
- The v9 manifest in the tests is invented: version 9, v8 shape plus HTML keys. Rerun the tests
  against iOS's own fixture when T-681 lands.
- **For iOS T-681, outside this diff.** "Until Android ships T-685" has to mean every Android
  device on the folder. A released Android build from before DATA-8 writes v8 over a v9
  manifest. A build from before DATA-16 that can read the manifest deletes `Works/<uuid>.html`
  when it prunes. iOS cannot tell which Android builds share a folder, unless it gates on the
  `exportedBy.appVersion` of Android-written manifests it has seen.
- Once iOS writes v9 to a shared folder, this build refuses every run with
  `NEWER_MANIFEST_MESSAGE`, so Folder Sync on Android stops until a v9 reader ships. That is
  intended ("older builds refuse newer backups cleanly"). Still, the board should plan the
  Android row that reads v9 next to T-681.


---

# Adversarial review, fix round 1: DATA-16 (A-062, port of iOS T-685)

Branch `claude/android-parity-data-16`, head `1d7bca00` (code at `d3238e1f`). The round-1 review was
done at `ac375bbd`. I reviewed `git diff ac375bbd HEAD` and how it interacts with
`git diff 60fdbb3a HEAD`, following `docs/ADVERSARIAL_REVIEW_TEMPLATE.md`. I treated the "Fix round 1"
section of `docs/android/parity-reviews/DATA-16.md` as a claim. I also read
`docs/DATA_AND_PERSISTENCE_INVARIANTS.md` ("Folder sync safety") and `docs/SYNC_OPERATION_MATRIX.md`.
There is no Android SDK here, so code and tests were read, not run.

## Verdict: LAND

All three round-1 findings are fixed in code. I found no new behavioural defect. The new hold only
ever keeps files out of the prune. It never adds a delete, a write to the folder or a manifest change,
and nothing reads it but the two prune calls. P3-1 stops only a case that used to publish over an
index it could not read. P3-2 refuses every archive it refused before, still before anything is
written. What is left are residual limits that were there before this round (see Caveats). None of
them is made worse by this round.

## Round-1 findings

### P2-1: the run after a recovery pruned another device's EPUBs — FIXED (CONFIRMED)

Code: `android/app/src/main/java/io/github/cidy02/kudos/backup/FolderSyncRecoveryHold.kt`, and
`SyncRepository.kt:279-282`, `:576-596`, `:652-671` and `:703-711`.

- **The recovery run is recorded.** In a run where the live manifest did not decode (cut short, or
  missing), `recoveredHold` is computed (`:576`). It holds:
  - every `Works/` name shaped like ours (`isSyncEpubFileName`) that this run's `expectedWorks`
    does not list;
  - every `Fonts/` name shaped like ours that `expectedFonts` does not list;
  - every `Originals/` work id not in `keptOriginalIds`.

  All three come from listings taken before this run writes (`:498`, `:524`, `:537`), and
  `expectedWorks` already holds `retryWorks` (`:565`).
- **The record is saved before the manifest goes out.** It is saved with every old digest plus the
  digest about to be published (`:655`), before `writeManifest` (`:656`). After the write it is
  trimmed to `{published, the digest read}` (`:660-669`).
- **Later runs keep those names.** A run that reads a live manifest under the hold (it decodes, and
  its digest is in the set) keeps those names in `removeOrphans` and `removeOrphanedOriginals`
  (`:703-711`), and records its own new digest.
- **The hold ends on the first readable live manifest whose digest is not in the set** (`:282`).
  The prefs are then cleared (`:670`).
- **Every recovery branch adds to it.** `recoveredHold` keys on `!liveReadable`, not on which source
  recovered. So a `.bak`, a conflict copy and the legacy root `Kudos.kudosbackup` branch all add what
  they did not list. The round-1 "v9 amplifier" (a stale v8 `.bak` standing in for an unlisted v9
  live) therefore no longer leads to a prune of iOS's newer EPUBs.

The round-1 failure scenario now ends differently. In
`SyncRepositoryTest.nothingIsPrunedWhenTheFoldersManifestCannotBeRead`:
- run 2 reads its own manifest;
- `holdInForce` is non-null, because the published digest was saved before the write;
- `WORK_REMOTE`'s EPUB key is in `holdAfter.works`, so `removeOrphans` keeps it.

The test now asserts this. The same holds for
`aFolderWithFilesAndNoManifestIsWrittenToAndNothingInItIsPruned`.

**Hunted, and holds:**

- **Hold ending too early: this device's own write mistaken for another device's.**
  - The publish digest is saved before the write. So a crash, or a "Sync folder changed" throw, after
    `writeManifest` (`:657-659`) leaves a superset, never a set missing the live digest.
  - A write that fails leaves an extra digest that never landed, which is harmless.
  - A write that dies after a partial in-place write leaves a cut-short live. That run is not
    readable, so `holdInForce = heldBefore` whatever the digest (`:282`), and the next recovery adds to
    the hold.
  - `writeManifest` is the only writer of `KudosLibrary/manifest.json` (checked with grep), and it
    writes exactly `manifestBytes`, whose digest is `publishedDigest`.
  - There is one `SyncRepository` (`KudosAppContainer.kt:399`) and runs are serialised by its
    `runSyncMutex`, so two runs can't interleave their prefs read-modify-write.
- **Two Android devices both in recovery.** Suppose A and B both read a missing live. Whichever
  publishes second fails `liveManifestUnchanged` (`:645`) before its save or write. Suppose instead
  each recovers in turn. Each then reads the other's manifest as foreign and ends its own hold. That
  is the documented end condition, and it matches what iOS does on reading that manifest. No case
  leaves a device holding a digest that is not its own.
- **Hold never ending.** In a folder no other device writes to, the hold lasts for good. What it keeps
  is only files that were in the folder at a recovery and that the recovery manifest did not list.
  Anything this device lists later and then deletes is pruned as before. The test covers this:
  `DELETED_HERE` is pruned under the hold. A work deleted on this device before the recovery keeps its
  EPUB in the folder for good. That is space, not data:
  - no restore path takes an EPUB for a work no manifest lists (round 1, "A deleted work does not
    come back");
  - iOS still prunes it.
- **Names and case.**
  - Works keys come from `childrenByLowercaseName`, which uses `fontFileNameKey` (NFC, lowercase).
  - Font keys use `fontFileNameKey` too.
  - `removeOrphans` maps both `expected` and the held names through `fontFileNameKey` again. That is
    idempotent for these names: EPUB names are ASCII by `isSyncEpubFileName`, and fonts are compared
    folded, as before.
  - Original ids come from `groupOriginalFiles` keys, which are `parseOriginalFileName`'s lowercase
    canonical UUIDs. Those match `normalizeIdForComparison` and the comparison inside
    `removeOrphanedOriginals`.
  - `.icloud` placeholders in `Originals/` are held by their real name, which errs toward keeping.
- **Folder key.**
  - The key is `uri.toString()` taken at run start. A folder switch mid-run throws at `:649` or `:657`
    before the post-write save. The pre-write save, if it already happened, went to the old folder's
    key, which is the right folder.
  - Disconnect and reconnect of the same tree URI keep the hold (`connect`/`disconnect` don't touch
    it). That is harmless: the next foreign manifest ends it.
- **SharedPreferences growth.**
  - Digests are capped at 2 after each write.
  - The name sets grow only on recovery runs, bounded by the folder's own listing, and are dropped
    when the hold ends.
  - A folder disconnected for good leaves one small key set behind.
  - Nothing is written on a run with no hold (`holdAfter == null`, `heldBefore == null`).
  - The app excludes all data from Auto Backup and device transfer (`res/xml/backup_rules.xml`,
    `data_extraction_rules.xml`), so a hold can't land on another phone.
- **Callers.** `FolderSyncRecoveryHold` is used only in `runSyncLocked`. `removeOrphans` and
  `removeOrphanedOriginals` still have one caller each, and the only change at those calls is a larger
  keep set.
- **Tests.** `afterARecoveryLaterRunsKeepWhatTheLostManifestListedUntilAnotherDeviceWritesOverIt`
  (`FolderSyncKeepsUnknownFilesTest.kt:342`) fails if any of these is broken:
  - `load` returns null (the next run prunes);
  - the per-run digest is not recorded (run 3 ends the hold);
  - the hold never ends (the final run expects three deletions and empty prefs);
  - the hold swallows every orphan (it expects `DELETED_HERE` to be pruned).

  Not covered by any test:
  - the pre-write save, as against post-write only;
  - keeping the read digest in the trim;
  - a provider that serves an older copy.

  None of these needs a test to be correct.

### P3-1: a `.bak` over the read limit counted as "no manifest" — FIXED (CONFIRMED)

`SyncRepository.kt:785-804`.
- `readLimitedBytes` throws `BackupError.EntryTooLarge` itself (`:1437-1438`). It is caught first and
  turned into `IOException(UNREADABLE_MANIFEST_MESSAGE)`.
- `CancellationException` is rethrown.
- Any other exception, or a null stream, is still "absent", as round 1 suggested.

The only caller is `:364`, on the `!liveReadable` branch, before any import or write. The only earlier
write is creating `KudosLibrary/`, and then there is no `.bak`.

Both new tests set the limit to the `.bak`'s size minus 1 and assert the exact message and an
unchanged folder. Either fails if the catch returns null or uses another message.

**Could this stop a folder that used to recover?** Yes, but only one where:
- the live manifest is missing or cut short;
- the `.bak` is over this device's limit. Android writes a `.bak` only from a live it could read
  (`:656`, `backup = …takeIf { liveReadable }`), so another Android device with a larger heap wrote it;
- that device never syncs again.

That is the stall the builder describes, and it is the same as for a live manifest over the limit. It
is not new damage.

### P3-2: a v9 `.kudosbackup` restored from Settings said "unsafe path" — FIXED (CONFIRMED)

`BackupImporter.kt:118-145`.
- An unknown `Works/` name (`validateWorkEntry` throws `UnsafePath`) is recorded and skipped.
- After the loop, an archive with no manifest still throws `UnsafePath`.
- If the manifest's `version` is above `BackupVersion.CURRENT`, it throws `UnsupportedVersion`.
- Anything else throws `UnsafePath`.

All three come before `decodeManifestWithRaw`, `BackupFontValidator.validate` (`:151`, the only step
that touches disk, which stages fonts in the cache) and the return. So no archive holding an unknown
`Works/` entry can yield a package, and nothing is written.

What else changed:
- Entries after the bad one are now read. Fonts are bounded by `MAX_FONT_ENTRY_BYTES` and
  `MAX_TOTAL_FONT_BYTES`; the manifest by `manifestReadLimit` and `MAX_MANIFEST_BYTES`. An attacker
  could already put those entries first, so this exposes nothing new.
- Path traversal and nested names still raise `UnsafePath`, unless the manifest claims version 9 or
  above. Then the message reads "unsupported format version". The archive is still refused, so only
  the message differs.
- `InvalidUuid` from `canonicalUuid` is not caught and still propagates as before.

Callers, all through `readPackage`:
- `BackupRepository.kt:207`, `:226` and `:251`;
- `BackupScreen.kt:115` and `:173` (previews);
- the sync folder's legacy root backup, through `importV2ZipFileReplacingStore`.

No code branches on `UnsafePath` as against `UnsupportedVersion` (grep), so only the message changes.

The first new test fails if the change is reverted. The other two guard the cases that must stay
`UnsafePath`.

### P3-3: newer `manifest (1).json` turns off pruning — left as is (accepted in round 1)

Unchanged. The hold doesn't interact with it: the prune is skipped entirely while
`folderViewIsCurrent` is false.

## New findings

None. P1: none. P2: none. P3: none.

## Caveats

- Not run. The CI facts (run 51821502247, both jobs green) are the builder's. The new tests are known
  only not to fail. Restart is simulated with a new `SyncRepository`, not a real process restart.
- **Residual, the same as before this round: other devices.** The hold protects only against this
  device's own prunes. Another device that reads the recovery manifest prunes by its own library plus
  that manifest, in the same run in which it writes over the manifest. That device may be a current
  Android build or iOS. So a file this device holds survives only if its owner, or a device that
  already knew the work, is the next to write. That is the claim as stated ("until another device
  writes over it"), and it is how iOS behaves now.
- **Residual, the same as before this round: files that land after the recovery run.** The hold is a
  snapshot of the listing at the recovery run. Suppose a sync tool delivers a `Works/` EPUB after that
  run, while the remote manifest still hasn't arrived. The next run (own manifest, hold in force)
  prunes it. This is the general "asset before manifest" window that folder sync already has with
  non-atomic providers, so it is not specific to this fix. It would be proven by a SAF test that adds
  an unlisted EPUB between the recovery run and the next one.
- **PLAUSIBLE, provider-dependent: a stale copy of this device's own manifest.** The trim keeps two
  digests. A provider that served this device's manifest from three or more writes back, as a version
  rollback, would end the hold, and that run would prune by the stale view. I know of no provider in
  the matrix that does this.
- **A moved folder.** On local storage, moving the folder and re-picking it gives a new tree URI, so
  the hold under the old key no longer applies. If that happens between a recovery and another
  device's write, the next run prunes as it did before this round. Re-picking the same folder keeps
  the key.
- **A failed prefs commit.** `edit(commit = true)` ignores the result. If the pre-write save fails
  (for example, a full disk), the recovery publishes with no hold, and the next run prunes as before
  this round. The app's other sync prefs writes have the same pattern.
- **Docs.** `docs/DATA_AND_PERSISTENCE_INVARIANTS.md:62` ("the prune after it deletes that device's
  files") now holds for iOS only, as the builder notes. It is outside `android/` and is left for the
  integration owner. No other doc statement became false.
