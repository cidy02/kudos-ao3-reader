import Foundation
import SwiftUI

/// How the reader lays out a chapter.
enum ReadingMode: String, CaseIterable, Identifiable {
    case scroll, paged
    var id: String {
        rawValue
    }

    var title: String {
        switch self {
        case .scroll: "Scrolled"
        case .paged: "Paged"
        }
    }

    var symbol: String {
        switch self {
        case .scroll: "scroll"
        case .paged: "book.pages"
        }
    }
}

/// How a paged turn moves. Stored at `storageKey`. Raw values match
/// Readium's `PageTransition`, including curl.
enum ReaderPageTurnStyle: String, CaseIterable, Identifiable {
    case none
    case slide
    case fade
    case curl

    nonisolated static let storageKey = "readerPageTurn"
    /// Used when the key is absent or the stored string is not a case.
    static let defaultStyle = ReaderPageTurnStyle.slide
    /// None, Slide, Fast Fade, Curl. The order is the picker order.
    static let pickerCases: [ReaderPageTurnStyle] = [.none, .slide, .fade, .curl]

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: "None"
        case .slide: "Slide"
        case .fade: "Fast Fade"
        case .curl: "Curl"
        }
    }

    /// The style the reader acts on. An absent or unknown string is slide,
    /// matching the `@AppStorage` default. Does not write.
    static func stored(in defaults: UserDefaults = .standard) -> ReaderPageTurnStyle {
        guard let raw = defaults.string(forKey: storageKey) else { return defaultStyle }
        return ReaderPageTurnStyle(rawValue: raw) ?? defaultStyle
    }
}

/// Whether a directional turn (edge tap, arrow or space, `goForward` /
/// `goBackward`) asks Readium to animate.
///
/// `animated: false` forces `PageTransition.none` inside the fork, so Slide,
/// Fast Fade and Curl have to ask for animation or the preference is ignored.
/// Scroll mode is instant. Reduce Motion keeps asking for Slide only: the fork
/// resolves that request to Fast Fade, while Fast Fade and Curl stay instant.
/// Locator seeks are a different
/// path and stay unanimated at the call site — this helper is not consulted
/// for them.
enum ReaderPageTurnPolicy {
    static func animatedTransition(
        style: ReaderPageTurnStyle,
        readingMode: ReadingMode,
        reduceMotion: Bool
    ) -> Bool {
        switch style {
        case .slide:
            readingMode == .paged
        case .fade, .curl:
            readingMode == .paged && !reduceMotion
        case .none:
            false
        }
    }
}

/// A reading color theme applied to the EPUB content.
enum ReaderTheme: String, CaseIterable, Identifiable {
    case light, sepia, dark, oled
    var id: String {
        rawValue
    }

    var title: String {
        switch self {
        case .light: "Light"
        case .sepia: "Sepia"
        case .dark: "Dark"
        case .oled: "OLED"
        }
    }

    var symbol: String {
        switch self {
        case .light: "sun.max"
        case .sepia: "book.closed"
        case .dark: "moon"
        case .oled: "moon.stars.fill"
        }
    }

    /// CSS hex for the page background.
    var backgroundHex: String {
        switch self {
        case .light: "#FFFFFF"
        case .sepia: "#FBF0D9"
        case .dark: "#16161B"
        case .oled: "#000000"
        }
    }

    /// CSS hex for body text.
    var textHex: String {
        switch self {
        case .light: "#1E1E1E"
        case .sepia: "#5B4636"
        case .dark, .oled: "#CFCFD4"
        }
    }

    /// CSS hex for links.
    var linkHex: String {
        switch self {
        case .light: "#0B66C2"
        case .sepia: "#8A5A2B"
        case .dark, .oled: "#7FB0E8"
        }
    }

    /// SwiftUI color matching `backgroundHex`, for the area around the web content.
    /// The app shell's `appBaseBackground` reuses this token for Sepia, Dark and OLED
    /// rather than restating the RGB values, so the app and the reader can never
    /// drift apart into two different "dark backgrounds".
    var backgroundColor: Color {
        switch self {
        case .light: Color(white: 1.0)
        case .sepia, .dark: Color(hex: backgroundHex)!
        case .oled: .black
        }
    }

    /// SwiftUI color matching `textHex`, used by the theme swatches' sample glyph.
    var textColor: Color {
        switch self {
        case .light: Color(red: 0.118, green: 0.118, blue: 0.118)
        case .sepia, .dark, .oled: Color(hex: textHex)!
        }
    }

    /// Secondary labels in the reader's page chrome.
    var secondaryTextColor: Color? {
        switch self {
        case .light: nil
        case .sepia: Color(hex: "#7A6A58")
        case .dark, .oled: Color(hex: "#9A9AA2")
        }
    }

    /// The system color scheme this theme maps to, so SwiftUI chrome (sheets, Liquid
    /// Glass, navigation bars) adapts with the theme. Sepia is a warm light scheme;
    /// OLED is still a `.dark` scheme (just with its own true-black surfaces below).
    var colorScheme: ColorScheme {
        switch self {
        case .light, .sepia: .light
        case .dark, .oled: .dark
        }
    }

    // MARK: App-wide surface colours

    // Every non-Light theme substitutes its own app-wide surfaces here — this is the
    // one place that decides them, so every List/Form/scene background in the app
    // (via `.appThemedScroll()`/`.appThemedRows()`/`.cardList()`, or a direct
    // `appBaseBackground ?? …` fallback) reads them instead of scattering its own
    // per-theme checks. Sepia warms the system's neutral surfaces since the system
    // has no sepia scheme; Dark swaps the system's near-black default for the exact
    // `backgroundColor` above so the app shell and the reader never disagree; OLED
    // goes to true black. Light alone keeps the native system surfaces (`nil`).

    /// The recessed base behind grouped content (≈ `systemGroupedBackground`) — the
    /// screen's main background.
    var appBaseBackground: Color? {
        switch self {
        case .light: nil
        case .sepia, .dark, .oled: backgroundColor
        }
    }

    /// Raised surfaces — list/form cells, bars, popovers (≈ `secondarySystemGroupedBackground`).
    /// Kept a visible step above `appBaseBackground` in both Dark and OLED so cards
    /// stay readable against their (very dark, or true-black) backdrop.
    var appElevatedBackground: Color? {
        switch self {
        case .light: nil
        case .sepia: Color(hex: "#F1E3C5")
        case .dark: Color(hex: "#222228")
        case .oled: Color(hex: "#1C1C1E")
        }
    }

    /// Sepia's segmented switch: a track darker than the page and its cards, and
    /// the chosen part in the page's own paper, so it reads as the raised one.
    static let sepiaSegmentTrackHex = "#E4D0B0"

    /// Hairline separators on the app's themed surfaces.
    var appSeparator: Color? {
        switch self {
        case .light: nil
        case .sepia: Color(hex: "#3C280A")?.opacity(0.14)
        case .dark, .oled: Color.white.opacity(0.10)
        }
    }

    var appPrimaryInk: Color? {
        switch self {
        case .light: nil
        case .sepia: Color(hex: "#2E241B")
        case .dark, .oled: Color(hex: "#F2F2F7")
        }
    }

    var appSecondaryInk: Color? {
        switch self {
        // The system's own secondary grey is about 3.4:1 on white. This one is
        // the shade it uses under Increase Contrast: 6.0:1 on white, 5.3:1 on
        // the grouped background, 4.9:1 on a quaternary fill.
        case .light: Color(hex: "#636366")
        case .sepia: Color(hex: "#6B645A")
        case .dark, .oled: Color(hex: "#AEAEB2")
        }
    }

    /// One step off the surface a skeleton sits on. Light is the system grey,
    /// Dark `#2C2C2E`, OLED a step brighter so a block does not disappear into
    /// `#000`, Sepia mixed from the warm ink into the paper. Increase Contrast
    /// steps again: darker on paper, lighter on a dark page.
    func skeletonFillHex(increaseContrast: Bool) -> String {
        switch (self, increaseContrast) {
        case (.light, false): "#E9E9EE"
        case (.light, true): "#D1D1D6"
        case (.sepia, false): "#E4D0B0"
        case (.sepia, true): "#CDB892"
        case (.dark, false): "#2C2C2E"
        case (.dark, true): "#3A3A3C"
        case (.oled, false): "#3A3A3C"
        case (.oled, true): "#48484A"
        }
    }

    func skeletonFill(increaseContrast: Bool) -> Color {
        Color(hex: skeletonFillHex(increaseContrast: increaseContrast)) ?? Color.primary.opacity(0.12)
    }
}

/// A font choice in the reader: either a bundled system family or an imported font.
struct ReaderFontOption: Identifiable {
    let id: String
    let name: String
    /// The CSS `font-family` value to apply.
    let cssFamily: String
    /// For imported fonts, the on-disk file to embed via `@font-face`.
    let customFileURL: URL?

    var isCustom: Bool {
        customFileURL != nil
    }

    /// Built-in families available on Apple platforms.
    static let builtIns: [ReaderFontOption] = [
        .init(
            id: "system",
            name: "System",
            cssFamily: "-apple-system, system-ui, sans-serif",
            customFileURL: nil
        ),
        .init(
            id: "nyserif",
            name: "New York",
            cssFamily: "'New York', ui-serif, Georgia, serif",
            customFileURL: nil
        ),
        .init(id: "georgia", name: "Georgia", cssFamily: "Georgia, serif", customFileURL: nil),
        .init(
            id: "palatino",
            name: "Palatino",
            cssFamily: "'Palatino Linotype', Palatino, 'Book Antiqua', serif",
            customFileURL: nil
        ),
        .init(id: "times", name: "Times New Roman", cssFamily: "'Times New Roman', Times, serif", customFileURL: nil),
        .init(
            id: "helvetica",
            name: "Helvetica Neue",
            cssFamily: "'Helvetica Neue', Helvetica, Arial, sans-serif",
            customFileURL: nil
        ),
        .init(id: "avenir", name: "Avenir", cssFamily: "'Avenir Next', Avenir, sans-serif", customFileURL: nil),
        .init(id: "menlo", name: "Menlo", cssFamily: "Menlo, ui-monospace, monospace", customFileURL: nil)
    ]

    /// All selectable fonts: the built-ins followed by the user's imported fonts.
    /// Shared by the reader and Settings so both show an identical list.
    static func options(customFonts: [CustomFont]) -> [ReaderFontOption] {
        builtIns + customFonts.map {
            ReaderFontOption(id: $0.selectionID, name: $0.name, cssFamily: "serif", customFileURL: $0.fileURL)
        }
    }

    /// The font matching `id`, falling back to the system default.
    static func current(id: String, customFonts: [CustomFont]) -> ReaderFontOption {
        options(customFonts: customFonts).first { $0.id == id } ?? builtIns[0]
    }
}

/// The reader's custom typography settings (Apple Books–style "Customize Theme").
/// `bold`, `fontSizePt` and the chosen font always apply; the layout options
/// (spacing, margins, justify) only take effect while `customize` is on, mirroring
/// Apple Books' master toggle. `resolved` folds that rule in so callers can build
/// CSS unconditionally.
struct ReaderTextStyle: Equatable {
    var customize: Bool = false
    var bold: Bool = false
    /// Body text size in points. Emitted as CSS `px`, which equals points under the
    /// device-width viewport the reader injects. Always applies, independent of the
    /// Customize master toggle.
    var fontSizePt: Double = defaultFontSizePt
    /// CSS `line-height` multiplier.
    var lineHeight: Double = defaultLineHeight
    /// CSS `letter-spacing`, in em.
    var letterSpacing: Double = 0
    /// CSS `word-spacing`, in em.
    var wordSpacing: Double = 0
    /// Horizontal page margin, in points/px (shared by scrolled and paged modes).
    var margin: Double = defaultMargin
    var justify: Bool = false

    static let defaultLineHeight = 1.65
    /// Comfortable horizontal breathing room from the screen edges (px). Now that the
    /// reader injects a device-width viewport, this renders at its true size.
    nonisolated static let defaultMargin: Double = 28

    // Slider bounds, kept here so the reader CSS and the Customize sheet agree.
    static let defaultFontSizePt: Double = 18
    static let fontSizeRange = 12.0 ... 34.0
    static let fontSizeStep = 1.0
    static let lineHeightRange = 1.2 ... 2.4
    /// Non-negative: Readium's `letterSpacing` preference rejects negative values
    /// (`ReadiumReaderStyleMapper.preferences`), so the negative half this range
    /// used to advertise could never render on iOS and is now clamped away on
    /// macOS too — a slider offering it would move and do nothing.
    static let letterSpacingRange = 0.0 ... 0.12
    static let wordSpacingRange = 0.0 ... 0.6
    static let marginRange = 8.0 ... 64.0

    /// The effective style: when Customize is off, layout options fall back to the
    /// defaults while the always-on font weight and text size are preserved.
    var resolved: ReaderTextStyle {
        guard !customize else { return self }
        return ReaderTextStyle(
            customize: false, bold: bold, fontSizePt: fontSizePt,
            lineHeight: Self.defaultLineHeight, letterSpacing: 0, wordSpacing: 0,
            margin: Self.defaultMargin, justify: false
        )
    }

    /// Updates `(customize, justify)` when the reader sheet's Justify switch is
    /// flipped while keeping the legacy Customize gate intact: turning Justify on
    /// also turns Customize on so the change takes effect immediately, while
    /// turning it off leaves Customize alone.
    nonisolated static func togglingJustify(
        to isOn: Bool,
        customize: Bool,
        justify: Bool
    ) -> (customize: Bool, justify: Bool) {
        isOn ? (customize: true, justify: true) : (customize: customize, justify: false)
    }

    /// Short summary for the "Spacing · Margins" row in `ReaderOptionsForm`
    /// (e.g. "Normal · Wide"), reflecting the effective (`resolved`) layout.
    var spacingMarginsSummary: String {
        let effective = resolved
        let spacing = if effective.lineHeight < 1.45 {
            "Tight"
        } else if effective.lineHeight <= 1.85 {
            "Normal"
        } else {
            "Loose"
        }
        let margins = if effective.margin < 20 {
            "Narrow"
        } else if effective.margin <= 36 {
            "Medium"
        } else {
            "Wide"
        }
        return "\(spacing) · \(margins)"
    }

    /// A compact identity used to detect when a re-layout is needed.
    var token: String {
        [
            customize ? "1" : "0",
            bold ? "1" : "0",
            "\(fontSizePt)",
            "\(lineHeight)",
            "\(letterSpacing)",
            "\(wordSpacing)",
            "\(margin)",
            justify ? "1" : "0"
        ].joined(separator: "|")
    }
}

/// Builds the stylesheet injected into the reader's web view for the current settings.
enum ReaderStylesheet {
    static func css(
        theme: ReaderTheme,
        font: ReaderFontOption,
        style: ReaderTextStyle = ReaderTextStyle(),
        pageBackgroundHex: String? = nil,
        pageTextHex: String? = nil
    ) -> String {
        var fontFace = ""
        var family = font.cssFamily

        if let url = font.customFileURL, let data = try? Data(contentsOf: url) {
            let base64 = data.base64EncodedString()
            let format = url.pathExtension.lowercased() == "otf" ? "opentype" : "truetype"
            let mime = url.pathExtension.lowercased() == "otf" ? "font/otf" : "font/ttf"
            fontFace = """
            @font-face { font-family: 'ReaderUserFont'; font-display: swap; \
            src: url(data:\(mime);base64,\(base64)) format('\(format)'); }
            """
            family = "'ReaderUserFont', \(font.cssFamily)"
        }

        let resolvedStyle = style.resolved

        // Optional rules are emitted only when they actually change something, so a
        // non-customized reader produces the same CSS as before (this keeps macOS and
        // the default iOS look untouched, and never overrides an EPUB's own alignment
        // or letter-spacing unless the user asked for it).
        let blockSelectors = "body, p, div, li, blockquote, td, th"
        var blockRules = ""
        if resolvedStyle.justify {
            blockRules += "text-align: justify !important; -webkit-hyphens: auto; hyphens: auto;"
        }
        // Readium (iOS) only accepts non-negative letter-spacing (see
        // ReadiumReaderStyleMapper.preferences); clamp the same way here so a
        // shared persisted `readerLetterSpacing` value can't render differently
        // across platforms (UI-9). `letterSpacingRange` is now non-negative too,
        // so this guard's only remaining job is a value that never came from a
        // slider: `KudosBackupSettings` restores `readerLetterSpacing` as a raw
        // `Double` with no range validation, so a legacy or hand-edited backup
        // can still carry the old negative half.
        let clampedLetterSpacing = max(0, resolvedStyle.letterSpacing)
        if clampedLetterSpacing != 0 {
            blockRules += "letter-spacing: \(clampedLetterSpacing)em !important;"
        }
        if resolvedStyle.wordSpacing != 0 {
            blockRules += "word-spacing: \(resolvedStyle.wordSpacing)em !important;"
        }
        let blockRule = blockRules.isEmpty ? "" : "\(blockSelectors) { \(blockRules) }"

        // Bold is applied via !important so an EPUB's own `font-weight: normal` on
        // paragraphs can't win; headings and <strong> keep their own heavier weight.
        let boldRule = resolvedStyle.bold
            ? "p, div, span, li, blockquote, td, th, a { font-weight: 600 !important; }"
            : ""

        // Absolute body text size in px (== points under the injected device-width
        // viewport), set by the Text Size control.
        let fontSize = Int(resolvedStyle.fontSizePt.rounded())
        let marginPx = Int(resolvedStyle.margin)
        // A paper colour from the theme well replaces the preset's page and body
        // text. Links follow the paper's luminance so a light paper on Dark does
        // not keep night links; a hex that is the preset's own page keeps that
        // preset (Sepia stays Sepia).
        let backgroundHex = pageBackgroundHex ?? theme.backgroundHex
        let textHex = pageTextHex ?? theme.textHex
        let linkHex = ReaderPageColors.appearanceTheme(
            preset: theme, backgroundHex: pageBackgroundHex
        ).linkHex

        return """
        \(fontFace)
        html, body {
            background-color: \(backgroundHex) !important;
            color: \(textHex) !important;
        }
        body {
            font-family: \(family) !important;
            line-height: \(resolvedStyle.lineHeight);
            /* !important so the Text Size scale beats calibre EPUBs' `.calibre`
               class rule on <body> (a class selector outranks `body` on specificity,
               which otherwise pins the size to 1em and ignores the setting). The
               paged layout never sets font-size inline, so there's no conflict. */
            font-size: \(fontSize)px !important;
            max-width: 42em;
            margin: 0 auto;
            /* The layout script overrides the top/bottom padding with the device's
               fixed safe-area insets (the web view runs full-screen); this is the
               base used before the script runs. */
            padding: 1.4em \(marginPx)px 7em;
            -webkit-text-size-adjust: 100%;
        }
        /* Beat calibre EPUBs' `.calibre { padding-left/right: 0; margin: 0 5pt }` — a
           class selector outranks `body`, which otherwise pins the Margins setting to
           zero in scrolled mode. `body[class]` (0,1,1) wins over `.calibre` (0,1,0),
           and it's not !important, so the paged layout's inline padding still wins. */
        body[class] {
            padding-left: \(marginPx)px;
            padding-right: \(marginPx)px;
            margin-left: auto;
            margin-right: auto;
        }
        /* Universal, not an enumerated tag list: AO3's Summary/Notes/End Notes
           blocks (`<blockquote class="userstuff">`) carry the site's own
           `.userstuff { font-family: serif }` rule, and author notes commonly
           use legacy inline-formatting tags (`<i>`, `<b>`, `<u>`) that weren't
           in the old list — those don't reliably inherit past the browser's
           own user-agent default for that tag. `*` with `!important` closes
           every such gap in one rule instead of chasing tags one at a time. */
        * {
            color: \(textHex) !important;
            font-family: \(family) !important;
        }
        p, div, span, li, h1, h2, h3, h4, h5, h6, blockquote, td, th, em, strong, a {
            /* Only break a "word" when it can't fit on a line by itself (long URLs),
               so the content can't overflow horizontally. `overflow-wrap: break-word`
               leaves normal words intact — unlike `word-break`, which split words
               mid-character as a side effect. */
            overflow-wrap: break-word;
        }
        \(blockRule)
        \(boldRule)
        a { color: \(linkHex) !important; text-decoration: none; }
        img, svg { max-width: 100% !important; height: auto !important; }
        hr { border-color: \(textHex); opacity: 0.25; }
        """
    }

    // Lint: existing JS bridge stays cohesive for behavior stability.
    /// JavaScript that installs the theme `<style>` and lays the chapter out for the
    /// given mode. In paged mode it builds CSS columns (`columns` per screen) and
    /// exposes `readerStep`/`readerLast` so the host can turn pages and detect
    /// chapter boundaries.
    ///
    /// The script also maintains `window.__fraction` — the normalized semantic
    /// position (content fraction at the viewport's leading edge) shared by
    /// both modes — reports it to the host (rAF-throttled in scrolled mode),
    /// re-derives the layout from it on mode switches and resizes so the
    /// reading spot survives reflow, and exposes `readerRestore(fraction)` for
    /// the host to restore a persisted position once layout is ready. Every
    /// message posted to the host carries `generation` so stale callbacks from
    /// an old chapter can be dropped (`ReaderBridgeMessage`).
    static func layoutScript( // swiftlint:disable:this function_body_length
        css: String,
        mode: ReadingMode,
        columns: Int,
        margin: Int = 28,
        safeTop: Int = 0,
        safeBottom: Int = 0,
        generation: Int = 0
    ) -> String {
        let base64 = Data(css.utf8).base64EncodedString()
        let modeJS = mode == .paged ? "paged" : "scroll"
        return """
        (function() {
            // AO3's calibre EPUBs ship no viewport meta, so WebKit lays them out at a
            // ~980px default width and scales that down to the screen — shrinking all
            // text to ~40%. Force a device-width viewport so text renders at its true
            // size (and `px` == points), which is what the Text Size control assumes.
            (function() {
                var vp = document.querySelector('meta[name=viewport]');
                if (!vp) {
                    vp = document.createElement('meta');
                    vp.setAttribute('name', 'viewport');
                    document.head.appendChild(vp);
                }
                // viewport-fit=cover exposes env(safe-area-inset-*) so the content can
                // pad itself away from the notch / home indicator. The web view fills
                // the whole screen (so toggling the chrome never resizes it and the
                // paged layout stays put); the padding keeps text out of the unsafe areas.
                vp.setAttribute('content', 'width=device-width, initial-scale=1, viewport-fit=cover');
            })();

            var id = 'reader-theme-style';
            var st = document.getElementById(id);
            if (!st) { st = document.createElement('style'); st.id = id; document.head.appendChild(st); }
            st.textContent = atob('\(base64)');

            // Some EPUBs (calibre exports of AO3 works) double-encode entities, so
            // a chapter title arrives as the literal text "Rayanne &amp; Lizzy".
            // Decode those leftovers in headings, where they're plainly artifacts.
            (function() {
                var map = { '&amp;': '&', '&lt;': '<', '&gt;': '>', '&quot;': '"', '&#39;': "'", '&apos;': "'" };
                var hs = document.querySelectorAll('h1,h2,h3,h4,h5,h6');
                for (var i = 0; i < hs.length; i++) {
                    if (hs[i].childElementCount !== 0) continue;
                    var t = hs[i].textContent;
                    var u = t.replace(/&(amp|lt|gt|quot|#39|apos);/g, function(m) { return map[m]; });
                    if (u !== t) hs[i].textContent = u;
                }
            })();

            var MODE = '\(modeJS)', COLS = \(columns), M = \(margin), GEN = \(generation);
            // Fixed device safe-area insets (notch / home indicator), passed from the
            // host. Constant regardless of the chrome, so the content never shifts when
            // the nav bar or chapter pill toggle (unlike CSS env(), which grows with
            // the nav bar).
            var ST = \(safeTop), SB = \(safeBottom);
            window.__mode = MODE;
            var b = document.body, de = document.documentElement;

            function clear() {
                ['height','columnWidth','columnGap','columnFill','overflow','overflowX','transform',
                 'paddingLeft','paddingRight','paddingTop','paddingBottom','margin','maxWidth','width','boxSizing']
                    .forEach(function(p) { b.style[p] = ''; });
                de.style.height = ''; de.style.overflow = ''; de.style.overflowX = '';
                b.scrollLeft = 0;
            }
            function count() { return Math.max(1, Math.round(b.scrollWidth / window.innerWidth)); }
            function post() {
                var info = (MODE === 'paged')
                    ? { mode: 'paged', page: (window.__page || 0) + 1, total: count(), gen: GEN }
                    : { mode: 'scroll', gen: GEN };
                try { window.webkit.messageHandlers.reader.postMessage(info); } catch (e) {}
            }
            function relayout(animate) {
                var W = window.innerWidth, total = count();
                if (window.__page > total - 1) window.__page = total - 1;
                if (window.__page < 0) window.__page = 0;
                // Keep the semantic position in step with the page so mode
                // switches / reflows can re-derive the layout from it.
                window.__fraction = (window.__page || 0) / total;
                // Page by scrolling the column container, NOT by translating it.
                // A `translateX(-page*W)` on a body whose scrollWidth grows with the
                // chapter length builds an enormous compositing layer; past a certain
                // extent WebKit stops painting its tiles and pages render blank. Native
                // scroll only tiles content near the offset, so long works stay solid.
                var x = (window.__page || 0) * W;
                // Animate page turns (Apple Books–style slide); jump instantly for
                // initial layout / resize. A retargeting smooth scroll absorbs fast
                // swipes without the double-column flash a hard jump produced.
                if (animate && b.scrollTo) {
                    try { b.scrollTo({ left: x, behavior: 'smooth' }); }
                    catch (e) { b.scrollLeft = x; }
                } else {
                    b.scrollLeft = x;
                }
                post();
            }
            function applyPaged() {
                clear();
                var W = window.innerWidth, H = window.innerHeight;
                de.style.height = '100%'; de.style.overflow = 'hidden';
                b.style.boxSizing = 'border-box';
                b.style.margin = '0';
                b.style.maxWidth = 'none';
                b.style.height = H + 'px';
                // Pad past the notch / home indicator (the web view runs full-screen
                // under them). The bottom also reserves room for the floating chapter
                // pill, so padding stays identical whether the chrome is shown or not.
                b.style.paddingTop = (M + ST) + 'px';
                b.style.paddingBottom = (M + 40 + SB) + 'px';
                // Symmetric horizontal padding is essential: it makes the content box
                // exactly (W - 2M), which equals COLS columns plus their gaps. With an
                // asymmetric padding the box is wider than the columns, so the browser
                // stretches the single column to fill it — the real page stride becomes
                // W + M while we scroll by W, and that ~M/page drift compounds until late
                // pages scroll past the content and render blank.
                b.style.paddingLeft = M + 'px';
                b.style.paddingRight = M + 'px';
                b.style.columnGap = (2 * M) + 'px';
                b.style.columnWidth = ((W - 2 * M * COLS) / COLS) + 'px';
                b.style.columnFill = 'auto';
                b.style.overflow = 'hidden';
                // Re-derive the page from the semantic fraction so mode
                // switches, style reflows, and resizes keep the reading spot
                // instead of resetting (or drifting) it.
                window.__page = pageForFraction(window.__fraction || 0, count());
                relayout(false);
            }
            function applyScroll() {
                clear();
                de.style.height = 'auto';
                // Vertical scroll only — block horizontal scroll so the chapter-change
                // swipe can't drag the page sideways.
                de.style.overflowX = 'hidden';
                b.style.overflowX = 'hidden';
                window.__page = 0;
                // Fixed safe-area top/bottom padding (full-screen web view), so the
                // content doesn't shift when the chrome toggles.
                b.style.paddingTop = 'calc(1.4em + ' + ST + 'px)';
                b.style.paddingBottom = 'calc(7em + ' + SB + 'px)';
                // Restore the semantic fraction as a scroll offset, so mode
                // switches and resizes land on the same content.
                scrollToFraction(window.__fraction || 0);
                post();
            }
            // Mirrors ReaderProgressBridge.pageIndex — keep the formulas identical.
            // Floors so a restore lands at or before the saved spot; the 1e-9
            // epsilon only absorbs float error in page/total round-trips.
            function pageForFraction(f, total) {
                f = Math.max(0, Math.min(1, f));
                return Math.min(total - 1, Math.max(0, Math.floor(f * total + 1e-9)));
            }
            function scrollToFraction(f) {
                var sh = de.scrollHeight;
                if (sh <= 0) return;
                f = Math.max(0, Math.min(1, f));
                window.scrollTo(0, Math.max(0, Math.min(f * sh, sh - window.innerHeight)));
            }

            window.readerApply = function() { if (MODE === 'paged') applyPaged(); else applyScroll(); };
            // Host-driven restore of a persisted position, run after layout is
            // ready (post-inject on chapter load).
            window.readerRestore = function(f) {
                f = Math.max(0, Math.min(1, f || 0));
                window.__fraction = f;
                if (MODE === 'paged') {
                    window.__page = pageForFraction(f, count());
                    relayout(false);
                } else {
                    scrollToFraction(f);
                }
            };
            window.readerStep = function(d) {
                if (MODE !== 'paged') return 'na';
                var total = count(), p = (window.__page || 0) + d;
                if (p < 0) return 'start';
                if (p > total - 1) return 'end';
                window.__page = p; relayout(true); return 'moved';
            };
            window.readerLast = function() { if (MODE === 'paged') { window.__page = count() - 1; relayout(false); } };

            if (!window.__readerResize) {
                window.__readerResize = true;
                // Reapply in both modes: the layout re-derives the page /
                // scroll offset from the semantic fraction, so a resize or
                // reflow preserves the reading spot instead of drifting.
                window.addEventListener('resize', function() { window.readerApply(); });
            }
            if (!window.__readerScroll) {
                window.__readerScroll = true;
                window.addEventListener('scroll', function() {
                    if (window.__mode !== 'scroll') return;
                    var doc = document.documentElement;
                    // Track + report the semantic position (rAF-throttled, like
                    // the scroll event stream itself). The host debounces its
                    // own persistence, so this only needs to be current.
                    if (doc.scrollHeight > 0) {
                        window.__fraction = Math.max(0, Math.min(1, window.scrollY / doc.scrollHeight));
                        if (!window.__progressTick) {
                            window.__progressTick = true;
                            window.requestAnimationFrame(function() {
                                window.__progressTick = false;
                                try {
                                    window.webkit.messageHandlers.reader.postMessage(
                                        { event: 'progress', fraction: window.__fraction, gen: GEN });
                                } catch (e) {}
                            });
                        }
                    }
                    var atBottom = (window.innerHeight + window.scrollY) >= (doc.scrollHeight - 4);
                    if (atBottom && !window.__atBottom) {
                        window.__atBottom = true;
                        try {
                            window.webkit.messageHandlers.reader.postMessage({ event: 'bottom', gen: GEN });
                        } catch (e) {}
                    } else if (!atBottom) {
                        window.__atBottom = false;
                    }
                }, { passive: true });
            }
            if (!window.__readerKeys) {
                window.__readerKeys = true;
                document.addEventListener('keydown', function(e) {
                    if (window.__mode !== 'paged') return;
                    if (e.key === 'ArrowRight' || e.key === 'ArrowLeft' || e.key === ' ') {
                        e.preventDefault();
                        try { window.webkit.messageHandlers.reader.postMessage({ key: e.key, gen: GEN }); } catch (_) {}
                    }
                });
            }
            window.readerApply();
            return 'ok';
        })();
        """
    }
}
