# WRITE-3: editor-core on Android (asset pipeline, licences, bridge fixtures)

Package: WRITE-3 (`docs/android/PARITY_AUDIT.md`, branch `claude/android-parity-audit`).
Branch: `claude/android-parity-write-3`.

## Stacking: WRITE-3 lands after NOTICES

This branch is cut from `claude/android-parity-notices` (6971147e), not from the merge branch,
because the NOTICES package rebuilt About, added `res/raw/third_party_notices.txt`,
`ThirdPartyNoticesTest` and check-invariants rule 6, and the editor bundle's notices go into
that structure. `claude/android-parity-merge` (5382dde4) was then merged in with a normal
merge commit (29fd661f), so the unit tests compile on CI. **Merge NOTICES first, then this
branch.** On its own, this branch's diff against the merge branch also contains all of NOTICES.

## What changed and why

iOS files followed:

- `editor-core/scripts/bundle.ts`: the bundle's four files (`FILES`), the bundle version
  (`package version + 12 hex of the JS`) and the notices file it writes.
- `kudos-ao3-reader/Features/Writing/RichEditorWebView.swift`: `RichEditorBundleLocation`
  (entry file, CSP), `RichEditorNavigationPolicy.safeRelativePath` (path rules) and
  `RichEditorURLSchemeHandler` (served MIME types, `Cache-Control: no-store` and CSP headers).
- `RichEditorBridge.swift` (`RichEditorBridgeProtocol.bridgeVersion`/`schemaVersion`, the
  `RichEditorEvent` cases), `RichEditorCommandMapping.swift` and `Editor/EditorCommands.swift`
  (the command vocabulary), `KudosTests/RichEditorBridgeFixtureTests.swift`,
  `KudosTests/RichEditorBridgeAndHostTests.swift`, `Settings/LegalNoticesView.swift`.

Android changes:

- **Asset pipeline.** `app/build.gradle.kts` gains a `copyEditorCoreBundle` task
  (`CopyEditorCoreBundle`), registered with `androidComponents.onVariants` as a generated
  assets directory. It copies the committed bundle in
  `kudos-ao3-reader/Resources/EditorCore/` (`editor.html`, `editor.css`, `editor.js`,
  `THIRD-PARTY-NOTICES.txt`) and `editor-core/NOTICE` into `assets/editor/`, and fails the
  build with "run `npm run bundle` in editor-core/" if a bundle file is missing or empty.
  - `editor-core/dist/` is git-ignored and never committed, but `npm run bundle` copies its
    output into the iOS resources, and those **are** committed. So the Android build copies
    the same committed bytes the iPhone app ships and needs no npm. **No CI step was added**
    to `.github/workflows/android.yml`.
  - `editor-core/scripts/bundle.ts` is **unchanged**, so the iOS output is untouched.
- **`androidx.webkit` 1.15.0** is in `libs.versions.toml` and an `implementation` of the app.
  It was already on the release classpath at 1.15.0 through Readium, so pinning it changes no
  resolved version. Licence confirmed from its POM: the NOTICES package's
  `thirdPartyLicenceReport` (which reads each module's POM `<licenses>`) printed, in Android run
  49205005525, `MODULE androidx.webkit:webkit:1.15.0 :: The Apache Software License, Version 2.0`,
  with `META-INF/androidx/webkit/webkit/LICENSE.txt` in the artifact.
- **`writing/rich/RichEditorAssets.kt`** (new):
  - `BRIDGE_VERSION = 1`, `SCHEMA_VERSION = 1` (iOS `RichEditorBridgeProtocol`).
  - `ENTRY_URL = https://appassets.androidplatform.net/editor/editor.html`, the
    `WebViewAssetLoader` reserved origin, in place of iOS's `kudos-editor://editor/editor.html`.
  - `CONTENT_SECURITY_POLICY`, iOS's §11 policy, byte for byte.
  - `SERVED_TYPES` (iOS `allowedMIMETypes`, with the charset moved to the encoding argument
    `WebResourceResponse` takes) and `safeRelativePath` (iOS's segment rules: no `.`/`..`,
    no hidden names, no empty segments, no backslash or NUL).
  - `createAssetLoader(context)`: https only, one path handler for `/editor/`. The handler
    (`RichEditorPathHandler`) sends iOS's `no-store` and CSP headers, and answers **404**, not
    null, for a refused, unserved or missing path, so nothing falls through to the network.
    The two notices files sit in `assets/editor/` but are not a served type.
  - `readNotices(assets)`: `editor-core/NOTICE`, a rule, then the bundle's notices.
- **About.** Legal Notices gains a **Rich Text Editor Notices** row under Third-Party
  Notices, which opens a document page (same monospaced, selectable layout) with
  `editor-core/NOTICE` and the bundle's `THIRD-PARTY-NOTICES.txt`. `AboutDocument.resource`
  became nullable; the editor entry reads assets instead of a raw resource.
- **Notices.** `res/raw/third_party_notices.txt`:
  - entry 15 (Other AndroidX libraries) gains `Maven: androidx.webkit:webkit:1.15.0`, and
    webkit leaves its Transitive list;
  - new entry **26. Rich Text editor: ProseMirror, parse5 and entities** (MIT and
    BSD-2-Clause) names editor-core as Kudos's own AGPL code with the otwarchive GPL-2.0-or-later
    derivation, lists each bundled package as a `Bundled:` line with version and licence, and
    the copyright holders, and points to the full licence texts in Rich Text Editor Notices.
  - About › Open-Source Components gains the matching row (before ao3_api), and "Other
    AndroidX libraries" now mentions WebKit.
- **check-invariants rule 7**: the four bundle files and `editor-core/NOTICE` exist and are
  non-empty, and the notices file has `Bundled:` lines.

## Tests

- `writing/rich/RichEditorAssetsTest.kt` (JVM, 8 tests): the bundle holds exactly
  `bundle.ts`'s four files; the bridge and schema versions in `editor.js` (found through the
  minified configure reply and the frozen `KudosEditor` global) equal the Kotlin constants; the
  bundle version is `package.json`'s version plus a 12-hex hash and matches the notices' first
  line; `editor.html` carries the CSP and loads only served, present files; the origin is
  `WebViewAssetLoader.DEFAULT_DOMAIN`; the path and type rules; and the `Bundled:` lines equal
  the bundle notices' headings, so the app notices can't drift from `editor.js`. Mirrors iOS
  `bundledEditorPageResolvesAndEnforcesSecurityPolicy`,
  `navigationPolicyAllowsOnlyKudosEditorBundleURLs` (path rules) and
  `schemeHandlerServesAllowedBundleAssetsAndBlocksTraversalAndDisallowedTypes` (types).
- `writing/rich/RichEditorAssetLoaderTest.kt` (Robolectric, 5 tests): the APK's merged assets
  equal the committed bundle and NOTICE byte for byte (this is the Gradle pipeline's proof);
  the loader serves the entry page and JS/CSS with the CSP and `no-store`; notices, hidden and
  missing files answer 404; traversal is never served; http, other hosts and other paths are
  not the loader's; About's Rich Text Editor Notices document holds both notices.
- `writing/rich/RichEditorBridgeFixtureTests.kt` (JVM, 4 tests) reads
  `editor-core/test/bridge-fixtures/bridge.json` **in place**, found by walking up from the
  working directory as WRITE-2's `AO3WordCounterGoldenTests` does
  (`EditorCoreRepository.kt`). It mirrors iOS `RichEditorBridgeFixtureTests`: versions;
  every call is named with args and exactly one of result/error, and the page answered every
  call iOS requires; every event is a `RichEditorEvent` case and every toolbar value an iOS
  enum raw value; every command id maps to the page name and attributes iOS's
  `RichEditorCommandMapping` sends, and the id sets match both ways.
- `ThirdPartyNoticesTest` (NOTICES) still passes with the new Maven line, entry and row.

Run locally with Kotlin 2.0.21 and JUnit 4.13.2 against small stubs for the four Android
classes: RichEditorAssetsTest and RichEditorBridgeFixtureTests 12 of 12 pass,
ThirdPartyNoticesTest 10 of 10. The Robolectric class runs only in CI.

## Decisions, and how to reverse each

1. **Gradle copy from the committed iOS resources**, not a change to `bundle.ts` and not a
   checked-in Android copy. One set of bytes, no npm. To reverse, add an Android destination to
   `bundle.ts`'s copy step (keeping the iOS output identical), commit
   `android/app/src/main/assets/editor/`, and delete the task and `androidComponents` block.
   Note: the Android workflow's path filter is `android/**`, so a bundle-only change (iOS
   resources or `editor-core/`) does not start an Android run. Adding
   `kudos-ao3-reader/Resources/EditorCore/**`, `editor-core/NOTICE` and
   `editor-core/test/bridge-fixtures/**` to its `paths` would; left to the owner, since this
   package changes only `android/`.
2. **NOTICE is packaged as `assets/editor/NOTICE`** beside the bundle, as iOS keeps
   `THIRD-PARTY-NOTICES.txt` in `Resources/EditorCore/`. Neither is served to the page.
3. **About shows the editor notices; iOS does not.** iOS ships
   `Resources/EditorCore/THIRD-PARTY-NOTICES.txt` but `LegalNoticesView` never shows it, and
   its `ThirdPartyNotices.txt` has no ProseMirror, parse5 or entities entries (audit
   07-writing, possible iOS gap 3). The scope asks Android to show both. **iOS change to
   consider** (not made): a Rich Text Editor Notices row in `SystemLegalNoticesOverview`, and
   the editor packages in `Legal/ThirdPartyNotices.txt`. Legal Notices' Open-source parts list
   stays iOS's (no new name row); only the link row is new. To reverse, remove the row, the
   page and `AboutDocument.EditorNotices`.
4. **One combined page** (NOTICE, then the bundle notices) rather than two rows. Reverse by
   splitting `readNotices`.
5. **The app notices list the bundled packages but point to the bundle file for their licence
   texts** rather than copying 13 MIT/BSD texts into `third_party_notices.txt`. Both files ship
   and About shows both; the `Bundled:` lines are tested against the bundle. Reverse by pasting
   the texts into entry 26.
6. **404 for a refused path** where iOS fails the scheme task: `WebViewAssetLoader` treats null
   as "not mine", which would let the WebView try the network.
7. **No Kotlin bridge types or command mapping yet.** WRITE-4 builds the host and bridge, WRITE-5
   the Format commands. The fixture test writes iOS's mapping out as expectations; WRITE-4
   should build them from its mapping instead, and add iOS's mirror test (the splices rebuild
   the last snapshot's HTML), which needs `HTMLMirrorDocument`.
8. **`androidx.webkit` pinned at 1.15.0**, the version already resolved, not the newest. Change
   the `webkit` version and the notices Maven line together (the test enforces it).

## What I could not check

- The WebView itself: nothing loads the page yet (WRITE-4). Whether Android System WebView
  applies the CSP header and meta tag as WKWebView does, and whether `editor.js` (built for
  `chrome120`) runs on the WebView of a minSdk 26 device without updates, are device checks.
- Lint on the new code beyond CI's counts (the report artifact can't be read here).

**Needs a real phone:** About › Legal Notices › Rich Text Editor Notices opens, scrolls and
selects text on every theme; system and toolbar Back from it.

## CI

See below.
