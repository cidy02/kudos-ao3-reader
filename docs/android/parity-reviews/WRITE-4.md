# WRITE-4: DraftSession and the Rich Text host (E5)

Package: WRITE-4 (`docs/android/PARITY_AUDIT.md`, branch `claude/android-parity-audit`).
Branch: `claude/android-parity-write-4`, cut from `claude/android-parity-wave2` (46b2d918),
which already holds WRITE-1 (local manuscript store) and WRITE-3 (`RichEditorAssets`).

This is a **first part** of an XL package: the session, the hand-off state machine, the
WebView host, the pre-warm pool, the beta flag and the switch in the text editor, all
unit-tested. What is left is listed under "Not done" at the end.

## What changed and why

iOS files followed:

- `Features/Writing/Editor/DraftSession.swift`, `DraftSession+Handoff.swift`,
  `DraftSession+Checkpoints.swift` (the whole session).
- `Features/Writing/RichEditorBridge.swift` (protocol, calls, results, events, errors,
  timeouts, loss report and its copy), `RichEditorHost.swift`, `RichEditorWebView.swift`
  (navigation gate), `RichEditorPrewarmPool.swift`, `RichEditorCommandMapping.swift`
  (tag to page command), `WritingTextEditor.swift` and `WritingTextEditor+RichMode.swift`
  (switch bar, alerts, close and leave paths), `WritingNativeTextView.swift`
  (`WritingTextController` as `DraftSourceBridge`), `WritingRecoveryWriter.swift`
  (`writeSwitchCheckMismatch`), `WritingCheckpoint.swift`
  (`consumeSequenceForManualCheckpoint`), `Settings/SettingsHubView.swift` (the Writing
  section and its search terms).
- `docs/WRITING_EDITOR_ARCHITECTURE.md` §5 to §11.

Android changes (all under `android/app/src/main/java/io/github/cidy02/kudos/`):

- **`writing/DraftSession.kt` (new).** A port of iOS `DraftSession`, which is main-thread
  confined and Compose-observable. It covers:
  - The owner, the displayed mode and the monotonic revision.
  - The four-state hand-off machine with a `handoffToken` that drops stale continuations.
  - HTML → Rich Text: freeze, commit the IME composition, then checkpoint (I4). Next comes
    configure with a version check, then the warm preload or a cold `load` with the 100 ms
    "Switching to Rich Text…" transition. Then the §7.11 `verifySwitch`, the §6.9 loss
    confirmation, and finally activate and focus.
  - Rich Text → HTML: freeze, then snapshot. The R1 no-op round trip puts the source bytes
    back verbatim and keeps the warm page. After an edit, `verifySwitch` runs, then the
    checkpoint, then the field's text is replaced with its undo history cleared (U2).
  - Failures: the two-failure rule, and a version mismatch, which turns Rich Text off for
    the rest of the session.
  - Renderer death (§7.8): HTML gets back the last checkpoint, a warning shows when there
    were unsaved Rich Text edits, and a 60 s cooldown starts.
  - Switch-check mismatches write both recovery copies and show the iOS message.
  - Checkpoints (§8): idle 1.5 s and a 20 s ceiling. Explicit commits finish the
    composition; background and memory checkpoints don't. Recovery writes are chained in
    order, and word recounts are fenced.
  - Preload policy W2–W4 (`shouldPreload`).
  - Undo, Redo and formatting go to whichever side owns the text (U1).
  - Every message string is copied from iOS.
- **`writing/rich/RichEditorBridge.kt` (new).** Bridge v1 types: calls, results, events,
  errors, timeouts, the loss report with its copy, theme and appearance, and the
  `RichEditorBridgeTransport` interface.
  - Calls are posted as JSON `{id, name, args}` with `WebViewCompat.postWebMessage`. Page
    text never goes into script source.
  - Replies `{id, ok, result|error}` and events `{type, ...}` come back on the `kudosNative`
    web message listener.
- **`writing/rich/RichEditorCallRouter.kt` (new).** Matches replies to calls by id, applies
  the per-call timeouts and fails every call still in flight when the page dies. It is pure
  Kotlin, so it is unit-tested.
- **`writing/rich/RichEditorHost.kt` (new).** The WebView host:
  - It loads only `RichEditorAssets.ENTRY_URL` through the WRITE-3 asset loader. Every
    other request gets an empty 404, and every navigation is refused.
  - Messages are accepted only from the asset origin and only in the main frame.
  - `onRenderProcessGone` returns true and reports the death to the session. The WebView is
    rebuilt when next needed.
  - The WebView sits in a stable `FrameLayout` that Compose shows through `AndroidView`, so
    recomposition never recreates it. A `MutableContextWrapper` lets a page warmed on the
    application context move to the screen's context.
  - Rich Text is unavailable when the WebView lacks `WEB_MESSAGE_LISTENER` or
    `POST_WEB_MESSAGE`.
- **`writing/rich/RichEditorPrewarmPool.kt` (new).** Keeps one hidden warm host while a
  Writing form is on screen and the flag is on (§9.3). The editor claims that host. A
  memory warning (`onTrimMemory` ≥ `RUNNING_LOW`, or `onLowMemory`) drops it and starts a
  60 s cooldown. `RichEditorPrewarmEffect()` is added to `WritingChapterFormScreen` and
  `WritingWorkFormScreen`, where iOS has `.richEditorPrewarm`.
- **`writing/rich/RichEditorFeatureFlag.kt` (new).** Holds the storage key
  `experimentalRichTextEditorEnabled`. The switch shows only when the flag is on and the
  field is `content`, as iOS `showsRichTextSwitch` does.
- **`writing/WritingEditorSession.kt`.** Rebuilt around `DraftSession`, with the same
  constructor and public API, so existing callers and tests are unchanged.
  - New: `draft`, `isRichMode`, `richTransport`, `commitForDone()`, and the
    `richTransportFactory` and `isRichPreloadEnabled` arguments.
  - `finish()` in Rich Text commits the page, waits for writes, then tears down. In HTML it
    stays the synchronous flush.
- **`writing/WritingNativeTextField.kt`** now implements `DraftSourceBridge`:
  - `isFrozen` is an `InputFilter` that keeps the old text, so the keyboard stays up.
  - `replaceForModeHandoff` clears undo; `restore` is undoable; `focus` shows the keyboard.
  - Undo, Redo and insert do nothing while frozen.
- **`writing/WritingMarkup.kt`.** `richCommand(element)` and `linkCommand(url)` map the tag
  bar's tags to page commands, following iOS `AO3MarkupTag.richCommand`.
- **`writing/WritingTextEditorScreen.kt`.**
  - The Rich Text / HTML switch (`SubjectSegmentedControl`, "Editor mode") sits under the
    title, with the iOS captions for unavailable Rich Text and a "What changed" link.
  - The Rich Text page layer is kept mounted and hidden when not in use, and the switching
    overlay shows over it.
  - Alerts copied from iOS: "Switch to Rich Text?" (Switch Anyway / Cancel), the "Rich Text"
    notice, and "What Changed".
  - Done, Preview on AO3 and Delete chapter wait for the page's commit in Rich Text.
  - Preview and Paste as plain text are off in Rich Text. Undo and Redo go through the
    session, and both are off during a hand-off.
  - The page's theme, appearance and background follow the app's.
  - Lifecycle and memory callbacks now go to `handleSceneInactiveOrBackground`,
    `handleSceneActive` and `handleMemoryWarning`.
- **`network/ao3/writing/recovery/`.** `WritingCheckpointScheduler`
  gets `consumeSequenceForManualCheckpoint()`. `WritingRecoveryWriter`'s IO gets
  `writeSwitchCheckMismatch` (`<prefix>.mismatch-<UUID>-leaving.json` / `-candidate.json`,
  with the same original digest).
- **Settings.** `SettingsRepository` gets `experimentalRichTextEditorEnabled` (default
  false).
  - The flag is device-local: it is not part of `KudosSettings` or `snapshot()`, so
    `replaceAll` and backups leave it alone, and the app has `allowBackup="false"`.
  - `SettingsHubScreen` gets a "Writing" section with the "Rich Text editor (beta)" toggle.
    It shows when the search is empty or matches iOS's Writing search terms.

## Tests added

All in `android/app/src/test/java/io/github/cidy02/kudos/writing/`, with the iOS test
named in a comment on each:

- `DraftSessionHandoffTests.kt`:
  - `DraftSessionHandoffTests`: the 7 iOS tests in `DraftSessionHandoffTests.swift`, plus an
    Android test that formatting goes to the page only while Rich Text owns the text.
  - `DraftSessionFailureAndSwitchCheckTests`: the 8 iOS tests.
- `DraftSessionCheckpointTests.kt`: the first 7 iOS `DraftSessionCheckpointTests`, the
  `draftSessionPreloadPolicyFollowsW2W3AndW4` test from
  `RichEditorPrewarmAndMirrorTests.swift`, and an Android test of Restore while in Rich
  Text.
- `DraftSessionTestDoubles.kt`: ports of iOS `FakeSourceEditor`, `FakeRichTransport` and
  `makeDraftRecoveryStore`.
- `rich/RichEditorBridgeTests.kt`:
  - `RichEditorBridgeTests`: message encoding, timeouts, the reply and event decoders, the
    loss report copy and the feature flag (from `RichEditorBridgeAndHostTests.swift`).
  - `RichEditorCallRouterTests`: reply by id, timeout, fail all, refused post.
  - `RichEditorBridgeFixtureDecodingTests`: every call result and every event in the
    editor-core fixtures decodes, the argument shapes match, and every tag-bar command is
    one the page knows.
- `rich/RichEditorPrewarmPoolTests.kt`: the iOS pool test, dropping the warm page when the
  flag is off, and `RichEditorFeatureFlagStorageTests` (default off, survives
  `replaceAll`).
- `WritingRichModeSessionTests.kt` (Robolectric, real field):
  - The frozen field refuses edits, and the hand-off clears undo.
  - Focus shows the field again.
  - A full round trip with `commitForDone`.
  - `finish()` in Rich Text commits before teardown.
  - The summary field returns `Unavailable`.

Not ported: the rest of `DraftSessionCheckpointTests` (the §7.10 mirror),
`DraftSessionFormatCommandTests` (WRITE-5's Format panel), the host tests that need
WKWebView, and the mirror tests.

## Decisions, and how to reverse each

1. **The tag bar stays in Rich Text** and sends page commands (`richCommand`). iOS shows a
   keys bar there instead, which is WRITE-5 / N3. To reverse, hide the tag bar when
   `isRichMode` is true once WRITE-5 adds the keys bar.
2. **Appearance values.** `contentSizeCategory` is `"android"`, `increaseContrast` is
   always false, and bold text comes from `fontWeightAdjustment` on API 31+. Android has no
   content size categories or increased-contrast flag that map one to one. To reverse,
   change `richEditorAppearance()` in `WritingTextEditorScreen.kt`.
3. **The page font is the serif stack** (`ui-serif, Georgia, serif`), 15.5 px times the
   font scale, line height 1.62. The theme's link colour is `palette.controlInk`. To
   reverse, change `RichEditorTheme.DEFAULT_*` and `richEditorTheme()`.
4. **No non-persistent website data store.** Android WebView has no per-view equivalent.
   The CSP from WRITE-3, the 404 for every non-asset request and the navigation block stand
   in for it. To reverse, use a separate data directory with `setDataDirectorySuffix`.
   That is process-wide, so it means a separate process.
5. **Loss report decoding is lenient:** missing arrays become empty, as Swift's optional
   decoding does. To reverse, remove the defaults in `RichEditorLossReport`.
6. **The warm page loads detached** on the application context and is never added to the
   window until the editor claims it. The editor then mounts `host.container` hidden in
   place. iOS mounts the warm view at 1×1 with opacity 0 behind the Writing form
   (`RichEditorPrewarmModifier`), so WebKit doesn't throttle the load. To reverse, have
   `RichEditorPrewarmEffect` show `pool.warmHost`'s container in a 1×1, alpha 0,
   accessibility-hidden `AndroidView`. `RichEditorPrewarmPool.onWarmHostChanged` is already
   there for that mount to follow the slot.
7. **Back in Rich Text leaves at once** and commits in the session's own scope, as iOS
   teardown does. Done waits for the commit. To reverse, make `leave` call `close {}` in
   Rich Text.
8. **The Writing section in Settings has only the Rich Text toggle.** Start Writing, the
   goal row and the section footer belong to other packages (WRITE-7). The audit named
   `settings/SettingsPages.kt`, but the iOS row is in the hub, so it went in
   `SettingsHubScreen.kt`. To reverse, move the row.
9. **A second Done tap in Rich Text is ignored** while the page commits (`isClosing`), so
   the screen isn't finished twice. iOS has no such guard. To reverse, remove `isClosing`.
10. **Renderer-death cooldown redraw.** `isRichAvailable` reads a `cooldownTick` that bumps
    when the 60 s cooldown ends, so the switch turns back on by itself. iOS redraws on the
    next state change. To reverse, drop `cooldownTick`.

## Possible iOS bugs (not fixed)

- `WritingRecoveryWriter.writeSwitchCheckMismatch` saves both copies with the store's
  normal save, which prunes old files around the new one. With four or more other copies,
  the pruning can delete the live session copy. Android mirrors this behaviour. A fix would
  exempt `.mismatch-` files from pruning, or prune by session.

## Device-only checks (not run; no device or emulator here)

- Gboard suggestions, glide typing and voice typing in Rich Text.
- Japanese and Chinese composition across a switch: the composition is committed before
  the freeze.
- The keyboard staying up through a hand-off, and showing on programmatic focus (`focus()`
  and `focusWebView()`).
- Killing the renderer mid-typing (`adb shell am crash` on the WebView renderer, or
  chrome://crash): HTML should get back the last checkpoint and show the warning, and
  Rich Text should stay off for 60 s.
- Whether a detached warm WebView finishes loading before it is attached (decision 6).
- TalkBack: the hidden page layer is `NO_HIDE_DESCENDANTS`; the "Editor mode" switch.
- B1/B2 typing latency, the §9.2 HTML-mode gate on a Pixel 6a with the 510,000-character
  fixture, and B9–B11. None of these was measured, so the E5 row is not updated.

## Not done

- The §7.10 HTML mirror and tap-to-place caret (`setMirror`, `MirrorBlocks`, `CaretRect`
  are decoded and ignored).
- Annotations, TK markers and name chips (WRITE-6). Their events are decoded and ignored.
- `replaceText` (beta), `FormatCommand`, the Format panel and the keys bar (WRITE-5).
- The N2, N3, N6, N7 and N8 native-feel items (`RichEditorBridge+NativeFeel.swift`,
  `RichEditorNativeCommands.swift`, `RichEditorScrolling.swift`).
- Journal persistence (E4). `journal` events are accepted and dropped, as on iOS today.
- Paste as HTML, and showing the paste report (`lastPaste` is recorded but not shown).
- The B1 gate measurement and the device-only checks above.

## CI

See the final run below.
