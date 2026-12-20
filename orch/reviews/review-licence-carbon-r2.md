You are reviewing a large licence change in Kudos, an iPhone AO3 reader app (Swift, C, TypeScript). You are an outside reviewer from another model family. Claude wrote this change and reviewed it with its own fresh-context reviewers for 19 rounds; then GPT Astra (OpenAI) and Gemini Carbon (Google) each reviewed it once and Claude fixed their findings. This is the second round of outside review, on the fixed head. The owner wants a strong independent review before it lands. Find real bugs, licence problems and inaccurate records. Do not edit any file.

## What the change is

Kudos shipped three pieces that tied it to copyleft code it doesn't own. This branch replaces them so the owner can publish on the App Store, and relicense permissively if needed, without any copyleft licence holder having a claim:
- PDF to EPUB conversion used MuPDF (AGPL-3.0). It now uses PDFium (bblanchon/pdfium-binaries, chromium/8206) plus Kudos's own clean-room C layout code (`KudosPDFLayout.c`, `KudosPDFParagraphs.c`) and an Objective-C bridge (`KudosPDFText.m`).
- Read Aloud's fallback engine used sherpa-onnx, which links eSpeak NG (GPL-3.0). It now runs Kokoro v1.0 directly on ONNX Runtime (`OnnxKokoroTTSService.swift`, `KudosKokoroOnnx.c`), with FluidAudio's English frontend (Misaki lexicon plus a BART G2P model, no eSpeak) and a voice pack Kudos builds itself (`Scripts/pack-kokoro-onnx-github-release.sh`, release `kokoro-onnx-v1_0-1`). FluidAudio's LuxTTS engine, which is derived from eSpeak output, is deleted at fetch time.
- The editor's AO3 cleaning code (`editor-core/src/clean.ts`, `sanitize.ts`, `paragraph-maker.ts`, `addressable.ts`, `words/index.ts`) and the word counter (`kudos-ao3-reader/Models/AO3WordCounter.swift`) were ports of otwarchive's GPL Ruby. They were rewritten clean-room from behaviour-only specs, tested against golden outputs recorded from AO3's own code. The shipped bundle `kudos-ao3-reader/Resources/EditorCore/editor.js` is built from editor-core.

Records: `docs/cleanroom/README.md` (start here), `docs/cleanroom/specs/`, the process records and writer logs in `docs/cleanroom/`, `docs/cleanroom/review-rounds-record.md`, `docs/cleanroom/tts-licences.md`, `docs/PDF_ENGINE_PDFIUM.md`, and `docs/cleanroom/REVIEW-LATER.md` (known open items: don't report those again unless you find them worse than recorded).

## Where it is

Repo on this Mac: ~/Kudos_App/redesign (GitHub cidy02/kudos-ao3-reader). The branch is checked out, detached, in ~/Kudos_App/lanes/review-licence-carbon-r2 at commit HEADSHA (branch claude/rd-license-cleanroom). Check: `git -C ~/Kudos_App/lanes/review-licence-carbon-r2 rev-parse --short HEAD` must start with HEADSHA. If the folder is missing, stop and say so.

The change is everything from the merge base 15010da4d to HEADSHA. Work inside ~/Kudos_App/lanes/review-licence-carbon-r2.

## The earlier outside reviews and their fixes

- GPT Astra reviewed 15010da4d..0a41a7ac2 (19 findings, HOLD). Commit 4735dc64c (round 20) fixed them; `docs/cleanroom/REVIEW-LATER.md` section "Outside review: GPT Astra (2026-12-18)" records what was fixed and left open (items 112 to 117).
- Gemini Carbon reviewed 15010da4d..4735dc64c (9 findings, HOLD; main one: PDF layout out-of-memory became empty pages instead of failing the import). Commit 709c95542 (round 21) fixed them; REVIEW-LATER.md records what was fixed and left open.
- Round 22 (commit(s) after 709c95542): the round 21 per-chunk Read Aloud speed read in `OnnxKokoroTTSService.swift` did not compile (main-actor `currentSpeed` read off the main actor) and was fixed on the Mac.
- This head now compiles: `work/build-check.sh` BUILD OK and `work/rgate.sh` were run on it on the Mac (results in ~/Kudos_App/work/out/, read-only for you).

Review the whole range, not only the fix commits, but check each round 20, 21 and 22 fix closely: did it fix the problem, did it break something, does its test fail without it. Use `git diff 0a41a7ac2..HEAD` and `git diff 4735dc64c..HEAD` with the same excludes as below (judge changes to the excluded files from those files at HEAD). You were the Carbon reviewer before if your earlier review file ~/Kudos_App/work/out/review-licence-carbon.md exists: re-check your own findings first and say for each whether it is closed.

## Clean-room rules for you (strict)

The rewrite only stays clean if reviewers don't carry copyleft code into it either. So:
- Never open MuPDF's or eSpeak NG's source, headers or docs, or otwarchive's code (its LICENSE file is fine). Never run `editor-core/test/golden/generate/fetch-upstream.sh`, and never open anything under `editor-core/test/golden/generate/upstream/`.
- Never view the old versions of the rewritten files: no diff, `git show`, `git log -p` or blame that shows their content before this branch. Read these at HEAD only: `editor-core/src/clean.ts`, `sanitize.ts`, `paragraph-maker.ts`, `addressable.ts`, `editor-core/src/words/index.ts`, `kudos-ao3-reader/Models/AO3WordCounter.swift`, `kudos-ao3-reader/Resources/EditorCore/editor.js`. Don't open the deleted `KudosMuPDF.m`, `KudosMuPDF.h` (now renamed `KudosPDFText.h`: read it at HEAD), `Scripts/build-mupdf.sh` or `docs/PDF_ENGINE_MUPDF.md` in any form.
- Don't read the git history of `kudos-ao3-reader/Reading/` or `docs/`: read the files there at HEAD.
- Never open archiveofourown.org or any AO3 page. Invent every example.

So use the diff with those paths left out, and read the rest whole:

```
cd ~/Kudos_App/lanes/review-licence-carbon-r2
git diff --stat 15010da4d..HEAD
git diff 15010da4d..HEAD -- . \
  ':(exclude)editor-core/src/clean.ts' ':(exclude)editor-core/src/sanitize.ts' \
  ':(exclude)editor-core/src/paragraph-maker.ts' ':(exclude)editor-core/src/addressable.ts' \
  ':(exclude)editor-core/src/words/index.ts' ':(exclude)kudos-ao3-reader/Models/AO3WordCounter.swift' \
  ':(exclude)kudos-ao3-reader/Resources/EditorCore/editor.js' ':(exclude)editor-core/test/golden/generate/upstream' \
  ':(exclude)kudos-ao3-reader/Reading' ':(exclude)docs' ':(exclude)Scripts/build-mupdf.sh'
git diff --name-status 15010da4d..HEAD -- kudos-ao3-reader/Reading docs   # then read those files at HEAD
```

## What to check

1. **Licences (not legal advice; say so).** At HEAD, is anything copyleft still linked, bundled, fetched or vendored by the iOS app (search the project file, `Package.resolved`, `Scripts/`, the CI workflows and the app sources for MuPDF, eSpeak, sherpa, GPL, AGPL, LGPL, MPL use)? Are the dependencies the records name the ones the build actually uses, at the pinned versions and hashes? Are `kudos-ao3-reader/Legal/ThirdPartyNotices.txt`, `kudos-ao3-reader/Resources/EditorCore/THIRD-PARTY-NOTICES.txt`, `editor-core/NOTICE` and the About screen complete and accurate for what ships (PDFium and what its binary bundles, ONNX Runtime and every component built into its static library, FluidAudio and what it compiles in, the Kokoro model, voices, lexicon and G2P model)? Eigen is MPL-2.0 header-only inside ONNX Runtime: is the way the records handle it sound?
2. **ONNX Runtime source.** The pin was deliberately left as it is for now (REVIEW-LATER item 112). iOS links ONNX Runtime 1.27.1 from csukuangfj/onnxruntime-libs, a third-party repackaging built by that repository's CI, not a Microsoft-published binary. Android uses Microsoft's official `onnxruntime-android` 1.32.0. The owner wants both on Microsoft's official builds at one version. Assess the risk of the current iOS choice (supply chain, licence notices, reproducibility) and what moving to Microsoft's official Swift package would take (which version, which product, what changes in the project file and the C bridge). Claude found no 1.32.0 release of `microsoft/onnxruntime-swift-package-manager` (newest it saw was 1.24.2) but could not open GitHub live: if you can see the package's tags or releases locally or from what you know, say what you know and how sure you are, without using the network. Report it as a finding with a recommendation.
3. **Voice pack.** `Scripts/pack-kokoro-onnx-github-release.{sh,py}` must reproduce the pinned SHA-256 in `KokoroModelConfiguration.swift` byte for byte from SHA-pinned GitHub inputs only (no Hugging Face). Check the download, verification and unpacking path in `TTSDownloadManager.swift` against hostile or corrupt archives (zip slip, symlinks, sizes, partial downloads, resume, disk full), the migration away from the old sherpa v0.19 pack, and that every Read Aloud feature still works on both engines (Core ML on iOS 27+, ONNX on iOS 26). Android builds its own pack of the same model (`git show origin/claude/android-parity-wave2:android/Scripts/build-kokoro-v1-pack.sh`, read-only; already fetched); the owner wants one shared pack. Astra said the iOS pack cannot serve Android as is (REVIEW-LATER item 113): check that assessment and the smallest shared release it proposes.
4. **PDF engine.** `KudosPDFLayout.c`, `KudosPDFParagraphs.c` and `KudosPDFText.m` take untrusted PDFs. Look for memory errors, integer overflow, unchecked allocation, unbounded loops or recursion, quadratic time on large pages, NaN and infinity handling, and Objective-C bridge mistakes (ownership, threading, cancellation, errors). Then check the behaviour against `docs/PDF_ENGINE_PDFIUM.md`: where the code and the document disagree, or a rule is likely to misfire on ordinary books (scene breaks, paragraph joins, hyphens, dialogue, verse, right-to-left text, columns), report it with a concrete page description. Check `Scripts/fetch-pdfium.sh` (pinning and hash checks), the Xcode project changes, `.github/workflows/pdf-layout.yml`, and that `PDFWorkConverter.swift` and `PDFParagraphRepair.swift` still give users every feature they had.
5. **Read Aloud engine.** `OnnxKokoroTTSService.swift` and `KudosKokoroOnnx.c`: tensor shapes and lifetimes, threading, cancellation, memory, error paths, phoneme budget limits, and parity with the Core ML engine's behaviour. `Scripts/fetch-fluidaudio.sh` and `Scripts/fluidaudio-kudos.patch`: is all of LuxTTS really gone from what is compiled and shipped?
6. **Editor and word counter.** Read the five editor files and `AO3WordCounter.swift` at HEAD against `docs/cleanroom/specs/editor-v2-spec.md` and `word-counter-spec.md`. The editor runs pasted and downloaded HTML in a WKWebView: look hard for sanitizer bypasses (scripts, event handlers, `javascript:` and `data:` URLs, SVG and MathML, CSS, entity tricks, nesting and depth limits). Check that `editor.js` is what `editor-core/scripts/bundle.ts` builds from these sources (without building it: look for the new sources' function names and messages in the bundle), and that the goldens and tests really pin the rules.
7. **Records.** Do the clean-room records agree with each other and with the code: the file lists, who saw what, the review rounds, the "Not fixed" items? Is any claim in them stronger than the evidence shown?
8. **Tests and scripts.** Tests that would still pass if their rule were deleted; coverage lost with removed tests; `Scripts/verify.sh`, `Scripts/build-unsigned-ipa.sh`, `Scripts/notarize-macos.sh` and the CI workflows after the change.

You may run read-only commands (git, grep, find, reading files). Do not build, run tests or scripts, use the network, or open archiveofourown.org.

## Report

Use the finding format in ~/Kudos_App/work/briefs/review-preamble.md. If you can't read it: one finding per entry, tagged [P0|P1|P2][class][new|old], where class is one of licence, security, crash, correctness, records, tests, build; new means introduced by this branch and old means it was already there. Each finding gives a scenario (a concrete input or situation), evidence (file:line), the smallest fix, and your confidence. P0: ships copyleft code, a security hole, data loss or a crash on ordinary input. P1: a wrong result users will see, a false or missing licence notice, a broken build path. P2: the rest. Only new P0 and P1 findings hold the landing. Put the ONNX Runtime and shared voice pack assessments (points 2 and 3) in their own sections after the findings.

Save the review to ~/Kudos_App/work/out/review-licence-carbon-r2.md (if you can't write files, put it in your reply), ending with a line VERDICT: LAND or VERDICT: HOLD.
