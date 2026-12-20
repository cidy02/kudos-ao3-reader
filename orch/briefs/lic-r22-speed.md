Risk: high
Areas: speech
Suites: (writer: name the OnnxKokoroTTSService / speech suites you touch)
# License r22: the round 21 Read Aloud speed fix does not compile
Lane: ~/Kudos_App/lanes/ios/rd-license-build, branch lic-r22 (created from claude/rd-license-cleanroom 709c95542). No TASKS.md row: this brief is the spec of record. Never commit to main, never push.

## The bug
work/build-check.sh on 709c95542 (2026-12-20):
kudos-ao3-reader/Features/ReaderReadium/OnnxKokoroTTSService.swift:165:79: error: main actor-isolated property 'currentSpeed' can not be referenced from a nonisolated context
The project is main-actor by default; currentSpeed (declared ~line 78) is main-actor; the new synthesis() closure (lines ~161-166, round 21) reads it off the main actor. Round 21 fixed outside-review finding "Carbon 5": speed was captured once per chapter (prefetch ~269-275 too) while silences used live speed; CoreMLKokoroTTSService reads speed per utterance (~201-206, 242).

## Fix
1. Keep the round 21 behaviour: speed is read when each chunk request is dispatched, in the priming and the steady-state loops, so a speed change mid-chapter applies to the next chunk.
2. Make that read legal under strict concurrency without blocking synthesis on the main thread for long: e.g. `await MainActor.run { currentSpeed }` at dispatch, or a nonisolated lock-protected mirror (Mutex / OSAllocatedUnfairLock) written wherever currentSpeed is set. Follow whatever pattern CoreMLKokoroTTSService already uses if it fits.
3. Touch only this file unless a second is unavoidable; say why if so.

## Tests
- build-check.sh until BUILD OK (app AND test target compile).
- Add a Swift Testing test in KudosTests/ that goes through the code the service runs and fails if the per-chunk speed read is reverted to a once-per-chapter capture, if that is possible offline without a model; otherwise say exactly why not.

## Never
- Clean-room: never view pre-branch versions (diff, git show, log -p, blame) of editor-core/src/{clean,sanitize,paragraph-maker,addressable}.ts, editor-core/src/words/index.ts, kudos-ao3-reader/Models/AO3WordCounter.swift, kudos-ao3-reader/Resources/EditorCore/editor.js; never open MuPDF, eSpeak NG or otwarchive source; never run editor-core/test/golden/generate/fetch-upstream.sh or open its upstream/ folder.
- No AO3 contact. No project.pbxproj edits. Don't push.

## Hand back
file:line of the change; the test and the production line whose deletion makes it fail; build-check result; anything you could not verify.
