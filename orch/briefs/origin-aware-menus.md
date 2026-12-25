# Kudos iPhone Reader: origin-aware menus, sheets and dialogs

Implementation brief for an iOS coding agent. Behaviour first, then a code map. Design proposed Dec 21, 2026, updated Dec 22 with the Kudos agent group's consensus (pachat-ui-consensus.md). Dec 24, 8:54 PM ET: Yan asked for the UI improvements across the app in one test build, so build it for that (ui-test-build.md). Yan has not signed off the design itself; that comes after trying it, and nothing lands before then.

Design source: Kudos PRIMARY design board, page "Origin-aware menus · for approval" (a live demo plus three notes), and the demo page "Origin-aware menus · Kudos" it embeds. Surveyed against GitHub `claude/kudos-iphone-redesign-74f213` at 8eb0e17 (Dec 20); the Mac may be ahead, so re-check each site before changing it.

Goal: anything that opens from a control visibly grows out of that control, and shrinks back into it when it closes, as iOS 26 does for its own menus. Use Apple's own transitions wherever they exist; build custom motion only where Kudos already draws its own overlay. No new dependency.

## 0. Reference motion: Claude Duet (Yan's screen recording, Dec 22)
Yan named Claude Duet's iPhone app as the model for this work. In the recording, the Plugins panel opens from a small button at the top right of the chat. Read from stills at 30 fps; timings are approximate:
- Open: the button tints on press, then about 0.1 s later the panel appears as a tall, narrow rounded card right under the button and grows left and down to full screen in about 0.17 s. Its real contents are visible and scaled the whole way, not faded in afterwards. A soft spring settles the last few points over about 0.15 s. The screen behind stays visible and isn't dimmed during the grow.
- Close: the panel shrinks a little while its contents dim and fade out (about 0.1 s), then the empty dark glass shape keeps shrinking back into the same button (about 0.25 s more), so the last thing you see is the shape folding into the control.
- What this means for this brief: prefer the system zoom and Liquid Glass morph with contents visible during the grow, over a scale with contents fading in late. On close, fade contents first and let the shell fold into its button. Keep it quick: about 0.2 s to open and 0.3 s to close.

## 1. Leave alone (already origin-aware)
- Every SwiftUI `Menu`, `.contextMenu`, menu-style `Picker`, `ShareLink`, and the editor's `UIMenu` edit-menu commands. iOS 26 grows these out of their source and anchors them near edges. Do not replace any with a custom popover.
- The iPhone reader ••• fan (`ReaderPhoneFanMenu`): Liquid Glass morph via `GlassEffectContainer` + `glassEffectID`, spring `response 0.44, dampingFraction 0.88`. Keep as is.
- Work cards zooming into their screen (`WorkCardZoomTransition`) and the Read Aloud mini player growing into the reader (`ContentView`, `speechPlayer`).
- Toasts and banners that rise from the bottom (`ActionToast`, `QueueAddedToast`, Browse/Preferences banners). They are not menus.
- The Duo/iPad Account inspector sliding from the trailing edge. It is an edge panel, and edge motion is right for it.

## 2. Sheets opened by a control grow out of it
- A sheet presented because the reader tapped a visible control uses the system zoom: `matchedTransitionSource(id:in:)` on the control (or its `ToolbarItem`), `.navigationTransition(.zoom(sourceID:in:))` on the sheet's root view. Dismiss (Done, swipe down, tap outside a detent) shrinks it back into the same control; that is the system's behaviour once paired.
- Detents stay exactly as they are today. Only the entrance and exit change.
- When the control that asked has gone by the time the sheet opens (a `Menu` row, a reader fan pill, a context-menu row), the source is the button that opened that menu: the ••• or the card's button. For the reader fan: the fan folds into ••• first (as today), then the sheet grows out of •••. One motion each, never two at once.
- A sheet with no control behind it keeps today's rise from the bottom: onboarding, sync onboarding, sign-in and web login, import results, bug report from a shake, anything opened by a link or a notification.
- One shared helper, modelled on `WorkCardZoomTransition`: a namespace in the environment per presenting screen, `.sheetOrigin(id)` on the control and `.sheetOriginDestination(id)` on the sheet; both no-op when the namespace is missing, so an unconverted site keeps a plain sheet instead of breaking.

First sites (most visible first):
1. Account, from the profile button on Home (`router.isPresentingAccount`, `ContentView`).
2. Reader panel sheet (Contents, Bookmarks & Notes, Themes & Settings) from the reader's ••• (`ReadiumReaderView`, `readerPanelBinding`); Read Aloud settings from the Read Aloud control that was long-pressed (or ••• when it came from the fan).
3. Search: Save Search from its button (`SearchView`, both save dialogs).
4. Library and queues: New Collection, Edit Shelves (`LibraryView`), New Queue (`HomeView`, `ReadingQueueBrowser`), Queue tags, Add works, Edit queue.
5. Work Detail: Add to Collection, Add to Queue, My Copy, EPUB export, date editors, Stopped, series prompt (`WorkDetailView`); source is the button or the ••• whose menu row asked.
6. Writing: editor link, notes, beta reading and post sheets (`ChapterEditorScreen`), Format panel's link and image forms (`FormatPanel`).
Then only other sheets with a clear visible origin and destination. Settings screens and long forms stay normal sheets that rise from the bottom (agent group, Dec 22), so expect a selected set, not most of the ~150 sites.

## 3. Questions asked by a button open from that button
- A `confirmationDialog` that a specific button asked (Delete Queue in a ••• menu, Clear data, Leave challenge) attaches to that button's view, so iOS 26 draws it as a list anchored to the button rather than at the bottom of the screen. Where today it hangs off a list or container through an item binding, move the modifier to the button, or to the toolbar item that holds the menu.
- `destructiveConfirmation(style: .dialog)` callers: pass the anchor through so the helper attaches to the source view.
- Keep `.alert` (centred) for deletes started by a swipe or a press-and-hold menu: there is no button left to point at. `deleteConfirmation` and `destructiveConfirmation(style: .alert)` stay as they are.
- Text, roles and order of buttons do not change.

## 4. Duo settings panel grows out of Aa
- Today `ReaderDuoSettingsPanel` and its scrim fade in place (`.transition(.opacity)`).
- New: the panel grows out of the Aa button in the action group and shrinks back into it on Done, scrim tap or the escape gesture. Use the fan's spring (`response 0.44, dampingFraction 0.88`). Preferred build: give Aa and the panel's glass one `glassEffectID` inside a `GlassEffectContainer`, as the fan does; if the panel's form content can't sit in glass, use a matched-geometry container for the outline plus a scale from 0.6 with the anchor at Aa's centre (in the panel's own coordinates, clamped to its bounds), with contents visible and scaling with it, as in the Duet reference (section 0). On close, contents fade first and the outline folds back into Aa.
- Placement does not change (`ReaderDuoSettingsPanelPlacement`): left rail, right rail and the portrait top bar each grow from wherever Aa is, including right-to-left.
- The scrim keeps its fade, timed with the panel.
- Aa shows its pressed state (accent tint, as `isOn`) while the panel is open.

## 5. Motion, shared with the skeleton handoff
- Grow and shrink: spring `response 0.44, dampingFraction 0.88`. Open and close use the same curve.
- Reduce Motion: no scaling or movement; a 0.15 s ease-out cross-fade, the same Reduce Motion fade as `skeleton-handoff.md`. System zooms already do the right thing under Reduce Motion; check that the custom Duo panel does too (`withAnimationUnlessReduced`). If the two briefs land together, put the spring and the 0.15 s fade in one shared place so both read the same values.
- Never chain two animations the reader has to wait through: the fan folds while the sheet starts.

## 6. Access, edges, themes, large text
- VoiceOver: focus lands on the first element of what opened (a sheet's title or Done; the panel's header), and returns to the source control when it closes (`@AccessibilityFocusState`). The fan already does this; match it.
- Near a screen edge: system menus and sheets place themselves. For the Duo panel, the existing placement keeps it on screen; only the growth anchor moves.
- Themes (Light, Sepia, Dark, OLED, custom paper): the moving shape uses the destination's own background or glass, so nothing flashes a different colour mid-motion.
- Largest accessibility text: no change to layout. Sheets and the fan already scroll; the motion must not clip or truncate text at any size.

## 7. Android
Same rules with Compose's own tools, no new dependency: `SharedTransitionLayout` / `sharedBounds` for a sheet or panel growing from its button, `DropdownMenu` and `ExposedDropdownMenuBox` (already anchored), and the Material motion spring for grow and shrink. Reduce Motion follows the system "Remove animations" setting.

## Code map (at 8eb0e17)
- System menus: about 65 `Menu`, about 30 `.contextMenu` sites, `UIMenu` in `Features/Writing/RichEditorNativeCommands.swift`.
- Fan: `Features/ReaderReadium/ReaderFanMenu.swift` (`ReaderPhoneFanMenu`, `morph`).
- Zoom precedent: `UIComponents/WorkCardZoomTransition.swift`; `App/ContentView.swift` (`speechPlayerZoom`).
- Sheets: about 150 `.sheet` sites; heaviest files `App/ContentView.swift`, `Features/WorkDetail/WorkDetailView.swift`, `Features/ReaderReadium/ReadiumReaderView.swift`, `Features/Comments/CommentsView.swift`, `Features/Writing/Editor/ChapterEditorScreen.swift`, `Features/Library/ReadingQueueBrowser.swift`.
- Dialogs: about 40 `.confirmationDialog` sites in about 29 files; helpers in `UIComponents/DeleteConfirmation.swift`.
- Duo panel: `Features/ReaderReadium/ReaderDuoChrome.swift` (`ReaderDuoSettingsPanel`, `ReaderDuoPanelScrim`, `ReaderDuoActionGroup`), layers in `ReadiumReaderView.swift` (`duoSettingsScrimLayer`, `duoSettingsPanelLayer`).
- Reduce Motion helpers: `UIComponents/ReduceMotion.swift`.

## Checks before calling it done
- Home: profile button opens Account growing out of the button; Done and swipe down shrink it back into the button.
- Reader: ••• then Themes & Settings: fan folds into •••, sheet grows out of •••, closes back into •••. Same for Contents and Bookmarks & Notes.
- A queue's ••• then Delete Queue: the question opens from that ••• button, not the bottom of the screen. A swipe delete still shows the centred alert.
- Duo (rail left, rail right, portrait top bar, right-to-left): settings grow out of Aa and shrink back into it; Aa lit while open.
- Sign-in, onboarding and import results still rise from the bottom.
- Reduce Motion on: every one of the above cross-fades, nothing scales.
- VoiceOver: focus moves in on open and returns to the button on close.
- Light, Sepia, Dark, OLED; largest accessibility text; a 320 pt-wide window; landscape.
