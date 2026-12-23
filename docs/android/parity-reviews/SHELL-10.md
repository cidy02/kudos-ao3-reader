# SHELL-10: Adaptive launcher icon and launch screen (A-051)

Branch `claude/android-parity-shell-10`, cut from `claude/android-parity-wave2` at 2cbb1c51.

## What changed

- **Launcher icon.** The plain vector (`@drawable/ic_kudos_mark` used as icon and round icon) is
  replaced by an adaptive icon, `res/mipmap-anydpi/ic_launcher.xml` and `ic_launcher_round.xml`:
  - background `@color/ic_launcher_background`, white: `Kudos.icon`'s `fill` (solid white);
  - foreground `drawable/ic_launcher_foreground.xml`: the three Icon Composer layers of
    `kudos-ao3-reader/Kudos.icon` (bookmark, red book with its spine stripe, white heart), with the
    layer positions from its `icon.json` and the colours of the repo's flat rendering,
    `Design/IconComposer/AppIconArt-composite.svg` (light appearance), including that file's soft
    contact shadow. The SVG paths are copied as they are; the book's two `<rect>`s are written as
    paths. iOS's 1024-point icon is placed in the middle 72 dp of the 108 dp canvas (viewport 1536,
    offset 256), so the art keeps iOS's proportions inside any mask and stays in the 66 dp safe
    circle (the farthest point, the bookmark's corner, is at about 28 dp from the centre);
  - monochrome `drawable/ic_launcher_monochrome.xml` (themed icons, Android 13+): the silhouette of
    the same three shapes, the heart cut out of the book (even-odd fill). The layer transforms are
    applied to the points by hand, because the cut-out needs the book and the heart in one path. No
    shadow, no stripe.
  minSdk is 26, so no bitmap fallbacks are needed and the folder has no `-v26` qualifier.
- **In-app mark.** `drawable/ic_kudos_mark.xml` is now iOS's `AppIconArt`: the same layers on the
  white ground in iOS's 1024-point space. Welcome (`WelcomeHeader`, 96 dp, corner 24, as iOS
  `WelcomeView`) already drew this drawable; the `TODO(SHELL-10)` SHELL-7 left there is resolved. About's
  identity panel now shows it too, in place of Material's `Book` glyph (60 dp, corner 13.5, soft
  shadow, as iOS `AboutView.identity`). The undo-copies root in the system file picker
  (`KudosSafetyDocumentsProvider`) uses the same drawable and so shows the new art.
- **Launch screen.** `androidx.core:core-splashscreen:1.2.0` (Apache-2.0, added to the catalogue
  and to `third_party_notices.txt` entry 15). `MainActivity` starts on `Theme.Kudos.Starting`
  (parent `Theme.SplashScreen`) and calls `installSplashScreen()` before `super.onCreate`, which
  switches to `Theme.Kudos`. Only MainActivity gets the launch theme; the application theme stays
  `Theme.Kudos`. The launch screen's ground is `@color/kudos_launch_background`: white, and black
  in `values-night`, like iOS's generated launch screen (`UILaunchScreen_Generation`, the system
  background). Android always shows an icon there; it shows the launcher foreground without an icon
  background, which is what the library advises below API 31 (an adaptive icon is cropped there).
  The status bar matches the ground below API 31 (`statusBarColor`, `windowLightStatusBar` from
  `bools.xml` / `values-night/bools.xml`).
- **Launch screen hold.** KudosApp composes an empty `Box` until the saved AO3 session is read
  (at most two seconds) and the first-run state has loaded, and until now the bare window showed
  through it (light grey from `Theme.Material.Light`, also in dark mode). `LaunchSplashHold` keeps
  the launch screen up until KudosApp reports a first page (`onFirstPageReady`, a `SideEffect` in
  three places: the first page, the debug catalogue and the first-run demo preview), and never
  longer than 2.5 seconds after it was installed.

iOS files followed: `kudos-ao3-reader/Kudos.icon/icon.json` and `Assets/*.svg` (the app icon,
`ASSETCATALOG_COMPILER_APPICON_NAME = Kudos`), `Design/IconComposer/AppIconArt-composite.svg` and
`kudos-ao3-reader/Assets.xcassets/AppIconArt.imageset` (the flat art iOS shows in Welcome and
About), `Features/Onboarding/WelcomeView.swift`, `Settings/AboutView.swift`, and the launch screen
settings in `AO3_App_OpenSource.xcodeproj/project.pbxproj`. `Design/AppIcon.svg` and the
`Design/IconComposer/kudos_*.svg` files are older drafts that the current icon does not use; they
were not followed.

## Tests added

iOS has no tests for its icon or launch screen, so none are mirrored.

- `app/LauncherIconArtTest` (JVM): the foreground and the mark carry the same layer block; the
  bookmark and heart paths are the `Kudos.icon` SVG paths, and the book paths are its rects; group
  scale and translation equal `icon.json`'s positions; colours are the composite's; both adaptive
  icons have background, foreground and monochrome; the manifest uses the mipmaps and gives only
  MainActivity the launch theme; the monochrome points are the iOS points under the layer
  transforms (heart number by number, book and bookmark corners) and stay inside the safe circle;
  the launch theme's attributes and day/night colours.
- `app/LauncherIconResourcesTest` (Robolectric, API 34): both mipmaps inflate as
  `AdaptiveIconDrawable` with a monochrome layer; the mark and layers inflate at 108 dp; the launch
  theme resolves `postSplashScreenTheme` to `Theme.Kudos` and its icon to the foreground; the
  launch background is white, and black with the `night` qualifier.
- `app/LaunchSplashHoldTest` (JVM): kept until released, released at the limit without a page,
  release is final, the default limit outlasts KudosApp's two-second session wait.

## Decisions, and how to reverse each

1. **Launch screen colour follows the system, not the app theme.** iOS's generated launch screen
   is the system background whatever theme the app shows next, and the app's default theme is
   Light. So a dark-mode phone with Kudos on Light sees black, then the light app, as on iOS.
   Android 13+ could remember the chosen theme for the next launch
   (`SplashScreen.setSplashScreenTheme`), which iOS cannot. Reverse (or extend): add light and
   dark launch styles and call `getSplashScreen().setSplashScreenTheme(...)` on API 33+ when the
   app theme changes; or make `kudos_launch_background` a fixed colour.
2. **The splash shows the icon foreground with no icon background.** iOS shows no icon at all;
   Android cannot hide it without a transparent drawable, which would leave an empty screen
   indistinguishable from a hang. Reverse: point `windowSplashScreenAnimatedIcon` at a transparent
   drawable, or add `windowSplashScreenIconBackgroundColor` with parent
   `Theme.SplashScreen.IconBackground` for a white disc.
3. **The launch screen stays until the first page (2.5 s at most).** Android-only; iOS's first frame
   is already a page. Reverse: drop `setKeepOnScreenCondition` in `MainActivity` (and, if wanted,
   `onFirstPageReady` and `LaunchSplashHold`).
4. **Light-appearance art only.** `Kudos.icon` has a dark appearance (white heart, grey bookmark,
   no gradient) that iOS uses on a dark home screen; Android launcher icons have no dark variant,
   and the themed layer covers tinted home screens. Reverse: nothing to undo; a dark variant would
   need `mipmap-night-anydpi` with its own foreground.
5. **Colours from the composite, not converted from Display P3.** `icon.json` gives the book
   `display-p3:0.64314,0.01176,0.01176`; the repo's composite and `AppIconArt` PNGs use #A40303
   (the same numbers read as sRGB), and Android icons are sRGB. Likewise the spine stripe is the
   composite's #5C0000 at 24 %. Reverse: change the `fillColor`s in both drawables (the art test
   reads the composite).
6. **About shows the art.** About's identity panel was a Material `Book` glyph in the accent; iOS
   shows `AppIconArt` there. The panel's centred layout is unchanged (iOS lays it out in a row);
   that is About's own parity, not this package's. Reverse: put back the `Icon(Icons.Filled.Book,
   tint = tokens.accentInk, size 42.dp)` block and its import.
7. **One mark drawable, two copies of the layers.** Compose's `painterResource` reads only vector
   drawables, so the mark cannot be a layer list over the foreground; the layer block is repeated in
   `ic_kudos_mark.xml` and held equal by `LauncherIconArtTest`. Reverse: none needed.
8. **core-splashscreen 1.2.0.** The first CI run used 1.0.1; its lint report named 1.2.0 as the
   newest, so the package moved to it (it reads the icon through `appcompat-resources`, which the
   APK already carried through Readium). Reverse or change: `coreSplashscreen` in the catalogue and
   the notices line together (`ThirdPartyNoticesTest` checks the pair).

## Possible iOS bugs (not fixed)

1. **The in-app art and the home-screen icon differ slightly.** Icon Composer fills each layer with
   one solid colour, so on the home screen the book's spine stripe is drawn in the book's own red at
   24 % (barely visible), while `AppIconArt` (Welcome, About) shows a darker #5C0000 stripe; and the
   home-screen red is Display P3 while the PNG red is the same numbers in sRGB. Worth a look by eye.
2. **Stale drafts.** `Design/AppIcon.svg` (a cream-ground book with a hanging ribbon) and
   `Design/IconComposer/kudos_book_red.svg`, `kudos_bookmark_black.svg`, `kudos_heart_white.svg`
   are not the current icon's layers; someone porting from them would get the old icon. Not a bug in
   the app, but confusing.

## What I did not verify

- No local Android SDK: the drawables were never rendered by me. The paths and transforms are
  checked numerically against the iOS files (tests above, and by script), and Robolectric inflates
  them in CI, but nobody has looked at the result.
- How core-splashscreen 1.2.0's compat launch screen looks on Android 8 to 11, and its system one on
  Android 16/17 with targetSdk 37.
- How launchers that do not use adaptive icons, or that crop more than the 72 dp viewport, show it.

## Device-only checks

- Home screen: squircle, circle, rounded-square and teardrop masks; the bookmark tab must stay
  visible below the book.
- Android 13+ themed icons on: the silhouette with the heart cut out, in light and dark wallpaper
  colours.
- Cold start in dark mode, on Android 12+ and on 8–11: black launch screen with the red book, no
  light flash before the first page, status bar icons readable; same in light mode.
- First launch (Welcome) and a returning launch (Home): the launch screen leaves as the page
  appears, not 2.5 s later.
- Welcome and Settings › About: the art at 96 dp and 60 dp with rounded corners and shadow, on all
  four themes.
- Files app › Kudos undo copies root icon.

## CI

- Run 51142860055 (commit 20ec9662, core-splashscreen 1.0.1): Kokoro variant passed; the main job
  failed only on `CoverArtBackupTest` ("Sync was not marked dirty within 5 s"), which is on the
  LESSONS.md flaky list and outside this package's area; lint 0 errors, none of its warnings on
  this package's files (5,506 tests, 1 failed, 10 skipped).
- **Final run 51149972811 (commit 5adf0240): success**, both jobs (build, unit tests, lint 0 errors).
  Later commits change only this note, which the Android workflow's path filter skips.
- The repository's separate "CI" workflow (SwiftLint on macOS, iOS only) was cancelled on the first
  push and is not part of this gate.
