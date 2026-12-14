# For another model to review later

The owner asked (2026-12-14) to land this work on one model's best effort and to list what a second model should
review afterwards. Highest risk first. Nothing here has had a second model's review.

## Must check on the Mac first (not compiled anywhere yet)
1. `Features/ReaderReadium/OnnxKokoroTTSService.swift`, the `OnnxKokoroEngine` class (from line ~858): Swift never
   compiled; ONNX handle as `OpaquePointer`, voice style row by token count, G2P asset seeding.
2. `Scripts/fluidaudio-kudos.patch`, patch 8 (exposes FluidAudio's English frontend to the app).
3. `Features/ReaderReadium/KudosKokoroOnnx.c`: needs `<onnxruntime/onnxruntime_c_api.h>` from the OnnxRuntimeKit
   product; ran correctly on Linux against ORT 1.27.1.
4. `Reading/KudosPDFText.m` and `Services/PDFWorkConverter.swift`: Objective-C/Swift bridge to PDFium, never
   compiled (the C layout code is tested on Linux).
5. `Models/AO3WordCounter.swift`: never compiled; Python check matched 1,969 of 1,969 goldens.
6. Project file changes (`pdfium-xcodeproj.patch`, `tts-onnx-xcodeproj.patch`, both applied on this branch): Embed
   Frameworks phase for PDFium.xcframework, header path, sherpa-onnx removed, OnnxRuntimeKit added.

## Behaviour to compare
7. PDF import quality, PDFium vs MuPDF, on the private corpus (`PDFCorpusBenchmarkTests`). converterVersion 11 to
   12 re-converts every imported PDF.
8. Read Aloud on iOS 26: BART G2P Core ML on the 26.x line (guarded by `KokoroOnnxG2PHealth`), and ORT's Core ML
   provider with dynamic shapes (falls back to CPU). Listen to af_heart and a British voice.
9. Old Sherpa packs are deleted on launch and saved speaker numbers map to v1.0 voices: check one upgrade.

## Clean-room and licence questions
10. Editor v2 similarity: runs of 60+ tokens shared with the old port (attribute allowlist table, attribute escaping
    after Sanitize's MIT `clean_element`, INLINE tag list, path merge after Ruby uri's BSD `merge_path`). Judged as
    facts or permissive-sourced; a second opinion is welcome. The analysis is section 6, "Similarity check", of
    `docs/audits/editor-clean-room-record.md` on branch `claude/rd-license-editor` (commit 722c4949e). That file is
    not on this branch, and `editor-process-record.md` has no similarity section.
11. otwarchive citations (`otwarchive-citations-check.md`): densest files `Models/AO3ExtraSearchFilters.swift`,
    `Services/AO3WorkUpdateSearch.swift`, `Models/AO3Markup.swift`. Android was not checked (other lane).
12. Read Aloud data licences (`tts-licences.md`): Kokoro voices, the Misaki lexicon and the BART G2P model are
    accepted as Apache-2.0 from their repositories' licences; none has a file-level statement.
13. `Legal/ThirdPartyNotices.txt` now says AGPL-3.0-only to match LICENSE (it said GPL-3.0).

## Loose ends
14. SWCompression is no longer used by the app but is still a dependency.
15. Older docs (REDESIGN_PLAN.md, docs/reports/*, TASKS.md) still describe MuPDF and sherpa-onnx as history.

## From the adversarial review, round 1 (2026-12-14)
Three fresh-context reviewers checked the branch; their findings were fixed in the commit after 5806d2a75.
These are what was left open on purpose:
16. `KudosTests/AO3WordCounterGoldenTests.swift` finds its fixtures through `#filePath`. That works on a simulator on
    the build Mac but not on a device or on the sandboxed macOS host. Bundling the JSON as test resources would fix it.
17. PDF layout: vertical CJK (tategaki) is not handled; rotated text that is a minority on a page is dropped as page
    furniture; fallback-glyph re-insertion is limited to left-to-right lines; Hangul keeps word spaces by gap.
18. Read Aloud: the per-sentence energy envelope and diagnostics in `generateChunk` still run on the main actor;
    KokoroCastPreflight still treats the ONNX engine as having no scan frontend.
19. `docs/WRITING_EDITOR_ARCHITECTURE.md` still calls editor-core "ports" and names otwarchive functions; it must stay
    byte-identical with the Android branch, so it changes there and here together.

### Round 2 (2026-12-14)
20. LuxTTS: its espeak-derived lexicon is now left out of the build (see `tts-licences.md`), but FluidAudio's LuxTTS
    Swift code is still compiled though never called. Dropping it needs patching `TtsBackend.swift` and
    `ModelNames.swift` too.
21. Licence texts: KleidiAI's NOTICE (Apache-2.0, built into ONNX Runtime via XNNPACK) could not be fetched; the
    copyright lines of the small Rust crates inside NemoTextProcessing need `cargo tree` for text-processing-rs
    v0.3.0.
22. PDF layout, known limits after round 2: 32-bit float coordinates break lines on pages around 2e9 points wide;
    PDFium orders "ב-1990" as "ב1990-" and Kudos keeps its order; glyphs put back more than 512 characters behind
    start a new line; wide tab stops inside a line give two lines; a short line of single-letter words with no space
    glyphs can be read as letter-spaced.
23. Editor: a paste just under the 8 × 510,000-byte output cap still takes about 3 s.
24. `android/Scripts/fetch-sherpa-onnx.sh` still names the deleted `build-mupdf.sh` (Android lane).
25. SWCompression and BitByteData are still linked in project.pbxproj though nothing imports them (see item 14).
