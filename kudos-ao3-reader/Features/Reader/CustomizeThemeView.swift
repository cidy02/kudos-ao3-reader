#if os(iOS)
import SwiftData
import SwiftUI
import WebKit

/// An Apple Books–style "Customize Theme" sheet (iOS only). A live sample at the
/// top reflects every change in real time; below it are the text controls (font,
/// bold) and the accessibility/layout options gated by a master "Customize" toggle.
/// All values persist via `@AppStorage` and feed the same CSS the reader injects,
/// so what you see here is exactly what the reader renders.
struct CustomizeThemeView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(ThemeManager.self) private var themeManager
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Query(sort: \CustomFont.dateAdded) private var customFonts: [CustomFont]

    /// The reader's effective theme (mirrors the app theme while linked). Selecting a
    /// swatch writes through here, so when linked it re-themes the whole app too.
    private var theme: ReaderTheme {
        themeManager.readerTheme
    }

    /// Preset page, or the paper colour from the well beside the swatches.
    private var page: ReaderPageColors {
        themeManager.readerPage
    }

    @AppStorage("readerFontID") private var fontID: String = "system"
    @AppStorage("readerCustomize") private var customize = false
    @AppStorage("readerBoldText") private var boldText = false
    @AppStorage("readerFontPt") private var fontSizePt: Double = ReaderTextStyle.defaultFontSizePt
    @AppStorage("readerLineHeight") private var lineHeight: Double = ReaderTextStyle.defaultLineHeight
    @AppStorage("readerLetterSpacing") private var letterSpacing: Double = 0
    @AppStorage("readerWordSpacing") private var wordSpacing: Double = 0
    @AppStorage("readerMargin") private var pageMargin: Double = ReaderTextStyle.defaultMargin
    @AppStorage("readerJustify") private var justify = false

    /// The sheet's full height, so the preview can scale to a generous fraction of it.
    @State private var sheetHeight: CGFloat = 0

    private var fontOptions: [ReaderFontOption] {
        ReaderFontOption.options(customFonts: customFonts)
    }

    private var currentFont: ReaderFontOption {
        ReaderFontOption.current(id: fontID, customFonts: customFonts)
    }

    private var style: ReaderTextStyle {
        ReaderTextStyle(
            customize: customize, bold: boldText, fontSizePt: fontSizePt,
            lineHeight: lineHeight, letterSpacing: letterSpacing, wordSpacing: wordSpacing,
            margin: pageMargin, justify: justify
        )
    }

    private var css: String {
        ReaderStylesheet.css(
            theme: theme,
            font: currentFont,
            style: style,
            pageBackgroundHex: page.backgroundHex,
            pageTextHex: page.textHex
        )
    }

    var body: some View {
        NavigationStack {
            Form {
                // Group so .appThemedRows() reaches every section's rows — it doesn't
                // propagate from the Form container, only from a Group/Section/ForEach.
                Group {
                    Section("Text") {
                        Picker(selection: $fontID) {
                            ForEach(fontOptions) { Text($0.name).tag($0.id) }
                        } label: {
                            ReaderSettingLabel(title: "Font", systemImage: "textformat")
                        }
                        .pickerStyle(.navigationLink)

                        Toggle(isOn: $boldText) {
                            ReaderSettingLabel(title: "Bold Text", systemImage: "bold")
                        }
                        .accentFill()

                        Toggle(isOn: $justify) {
                            ReaderSettingLabel(title: "Justify Text", systemImage: "text.justify")
                        }
                        .accentFill()
                    }

                    Section {
                        // Hand-rolled rather than the shared `ReduceMotion` helpers:
                        // this animates through a *Binding*, and both helpers are
                        // shaped for the other two forms (a `withAnimation` call
                        // site and a `.animation(_:value:)` modifier). SwiftUI's
                        // own `Binding.animation(_:)` already takes an optional, so
                        // passing nil is the documented way to opt out.
                        Toggle(
                            isOn: $customize.animation(reduceMotion ? nil : .easeInOut(duration: 0.2))
                        ) {
                            ReaderSettingLabel(title: "Customize", systemImage: "slider.horizontal.3")
                        }
                        .accentFill()

                        Group {
                            sliderRow("Line Spacing", icon: "arrow.up.and.down.text.horizontal",
                                      value: $lineHeight, range: ReaderTextStyle.lineHeightRange,
                                      valueLabel: String(format: "%.2f", lineHeight))
                            sliderRow("Character Spacing", icon: "textformat.abc",
                                      value: $letterSpacing, range: ReaderTextStyle.letterSpacingRange)
                            sliderRow("Word Spacing", icon: "line.3.horizontal",
                                      value: $wordSpacing, range: ReaderTextStyle.wordSpacingRange)
                            sliderRow("Margins", icon: "rectangle.inset.filled",
                                      value: $pageMargin, range: ReaderTextStyle.marginRange)
                        }
                        .disabled(!customize)
                    } header: {
                        Text("Accessibility & Layout")
                    } footer: {
                        Text("Turn Customize off to use comfortable spacing and margins. "
                            + "Your Bold Text, Justify Text, and font choices still apply.")
                    }

                    Section {
                        Button(role: .destructive, action: reset) {
                            Label("Reset to \(theme.title)", systemImage: "arrow.counterclockwise")
                        }
                    }
                }
                .appThemedRows()
            }
            .safeAreaInset(edge: .top) { previewHeader }
            .appThemedScroll()
            .navigationTitle("Customize Theme")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button { dismiss() } label: {
                        Image(systemName: "checkmark")
                    }
                    .sheetConfirmStyle()
                    .accessibilityLabel("Done")
                }
            }
        }
        // Measure the full sheet so the preview can size to a device-responsive
        // fraction of it (independent of the inset, so there's no layout feedback).
        .background {
            Color.clear.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { sheetHeight = $0 }
        }
        // The sheet's chrome (Liquid Glass, grouped backgrounds, controls) follows
        // the selected reader theme — dark in Dark, light in Light/Sepia.
        .preferredColorScheme(page.colorScheme)
        .accentTint(themeManager.effectiveTint, on: themeManager.readerChromeTheme)
    }

    // MARK: Pinned live preview + theme swatches

    private var previewHeader: some View {
        // A large, device-responsive preview so several lines of sample text are
        // visible at once; clamped to stay sensible on small and large screens.
        let previewHeight = min(max(sheetHeight * 0.42, 240), 380)
        return VStack(spacing: 14) {
            ThemePreview(css: css)
                .frame(height: previewHeight)
                .background(page.background)
                // Fade the last lines into the page colour so longer samples read as
                // continuing rather than being abruptly cut at the bottom edge.
                .overlay(alignment: .bottom) {
                    LinearGradient(
                        colors: [page.background.opacity(0), page.background],
                        startPoint: .top, endPoint: .bottom
                    )
                    .frame(height: 36)
                    .allowsHitTesting(false)
                }
                .clipShape(RoundedRectangle(cornerRadius: SubjectMetrics.cornerRadius, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: SubjectMetrics.cornerRadius, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08))
                }
                .shadow(color: .black.opacity(0.06), radius: 8, y: 2)

            // Top-aligned, so a swatch whose name took two lines doesn't sit lower than the rest.
            HStack(alignment: .top, spacing: 12) {
                ForEach(ReaderTheme.allCases) { swatch($0) }
                customPaperWell
            }
        }
        .padding(.horizontal, SubjectMetrics.gutter)
        .padding(.top, 10)
        .padding(.bottom, 14)
        // Warm base under Sepia (matches the themed Form); system grouped otherwise.
        .background(themeManager.appTheme.appBaseBackground ?? Color(.systemGroupedBackground))
    }

    private func swatch(_ option: ReaderTheme) -> some View {
        // A custom paper is the selection; the preset it was picked on top of is not.
        let selected = !page.isCustom && option == theme
        return Button {
            themeManager.readerTheme = option
        } label: {
            VStack(spacing: 7) {
                ZStack(alignment: .topTrailing) {
                    ZStack {
                        Circle().fill(option.backgroundColor)
                        Text("Aa")
                            .font(.system(size: 18, weight: .semibold, design: .serif))
                            .foregroundStyle(option.textColor)
                            .accessibilityHidden(true)
                    }
                    .frame(width: 54, height: 54)
                    .overlay {
                        Circle().strokeBorder(
                            selected ? themeManager.effectiveTint : Color.primary.opacity(0.12),
                            lineWidth: selected ? 3 : 1
                        )
                    }
                    // A non-color selection cue — the accent ring alone doesn't
                    // read for color-vision-deficient users. Laid out normally
                    // (no `.offset`), so it stays inside the swatch's own bounds
                    // and can't be clipped by the row or spill onto a neighbour.
                    // Palette rendering fills the badge's circle with the accent
                    // colour, so it needs no backing shape — the hardcoded white
                    // one it used to have read as a bright ring in Dark/OLED.
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 16))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, themeManager.effectiveTint)
                    }
                }
                // Keeps the badge from crowding the neighbouring swatch.
                .padding(4)
                Text(option.title)
                    .font(.caption2.weight(selected ? .semibold : .regular))
                    .foregroundStyle(selected ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondaryInk))
                    // A quarter of the row: at the largest sizes a name broke mid-word ("Ligh/t").
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(option.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// The row's last swatch: any page colour. Stored as `#RRGGBB` on the reader
    /// only. Choosing a preset (here or in Settings) clears it.
    private var customPaperWell: some View {
        let selected = page.isCustom
        return VStack(spacing: 7) {
            ZStack(alignment: .topTrailing) {
                CustomColorWell(
                    label: "More colours",
                    current: selected ? page.background : nil,
                    fallback: theme.backgroundColor,
                    selectionRing: selected ? themeManager.effectiveTint : nil,
                    size: 54,
                    onPick: { themeManager.readerCustomPaperHex = $0.hexString }
                )
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 16))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, themeManager.effectiveTint)
                        .accessibilityHidden(true)
                        .allowsHitTesting(false)
                }
            }
            .padding(4)
            Text("More")
                .font(.caption2.weight(selected ? .semibold : .regular))
                .foregroundStyle(selected ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondaryInk))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: Sliders

    /// A labelled slider, Apple Books–style: a descriptive icon and title on top
    /// (with an optional value readout, e.g. Line Spacing "1.45"), slider below.
    private func sliderRow(_ title: String, icon: String, value: Binding<Double>,
                           range: ClosedRange<Double>, valueLabel: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                ReaderSettingLabel(title: title, systemImage: icon)
                    .font(.subheadline)
                Spacer()
                if let valueLabel {
                    Text(valueLabel)
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondaryInk)
                }
            }
            .foregroundStyle(customize ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondaryInk))
            Slider(value: value, in: range)
                // VoiceOver otherwise announces an anonymous slider with a raw
                // percentage of the range, which can contradict the visible
                // "1.45"-style readout — give it the same label/value TextSizeSlider
                // already uses (Text Size, next door).
                .accessibilityLabel(title)
                .accessibilityValue(valueLabel ?? String(format: "%.2f", value.wrappedValue))
        }
        .padding(.vertical, 2)
    }

    private func reset() {
        // Text Size is a separate primary control now, so Reset Theme leaves it
        // alone. A custom paper is part of this sheet, so Reset clears it and
        // the preset shows again. The four theme cases themselves are unchanged.
        withAnimationUnlessReduced(.easeInOut(duration: 0.2), reduceMotion: reduceMotion) {
            themeManager.readerCustomPaperHex = nil
            customize = false
            boldText = false
            fontID = "system"
            lineHeight = ReaderTextStyle.defaultLineHeight
            letterSpacing = 0
            wordSpacing = 0
            pageMargin = ReaderTextStyle.defaultMargin
            justify = false
        }
    }
}

// MARK: - Live preview web view

/// A small WKWebView that renders sample prose with the reader's stylesheet, so the
/// preview matches the real reader exactly — including justification, word spacing
/// and margins that SwiftUI's `Text` can't reproduce. CSS is swapped in place (no
/// reloads) as settings change.
private struct ThemePreview: UIViewRepresentable {
    let css: String

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> WKWebView {
        let web = WKWebView()
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.isScrollEnabled = false
        web.scrollView.backgroundColor = .clear
        web.navigationDelegate = context.coordinator
        context.coordinator.pendingCSS = css
        web.loadHTMLString(Self.sampleHTML, baseURL: nil)
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        context.coordinator.apply(css, to: web)
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var pendingCSS: String?
        private var loaded = false

        func webView(_ webView: WKWebView, didFinish _: WKNavigation!) {
            loaded = true
            if let css = pendingCSS { inject(css, into: webView) }
        }

        func apply(_ css: String, to web: WKWebView) {
            pendingCSS = css
            if loaded { inject(css, into: web) }
        }

        private func inject(_ css: String, into web: WKWebView) {
            // Trim only the reader's tall vertical padding so the sample fills the
            // card — leave the horizontal padding alone so the Margins slider shows.
            // Trim the reader's tall vertical padding AND the first element's top
            // margin (the sample's <h3>) so the preview starts snug at the top —
            // space is precious here with all the options below.
            let preview = css
                + "\nhtml, body { height: auto !important; } "
                + "body { padding-top: 0.5em !important; padding-bottom: 0.7em !important; } "
                + "body > *:first-child { margin-top: 0 !important; }"
            let base64 = Data(preview.utf8).base64EncodedString()
            web.evaluateJavaScript("""
            (function(){var id='preview-style';var s=document.getElementById(id);
            if(!s){s=document.createElement('style');s.id=id;document.head.appendChild(s);}
            s.textContent=atob('\(base64)');})();
            """)
        }
    }

    private static let sampleHTML = """
    <!doctype html>
    <html lang="en"><head>
    <meta name="viewport" content="width=device-width, initial-scale=1">
    </head><body>
    <h3>A Study in Starlight</h3>
    <p>The lantern guttered as she turned the final page, and for a moment the whole
    library seemed to lean in to listen.</p>
    <p>Outside, the rain had softened to a whisper against the glass — patient and
    unhurried, the way the best stories always are.</p>
    <p>She traced the last line with one finger, unwilling to let it end, and wondered
    how many readers before her had paused in exactly this place.</p>
    <p>Somewhere a clock counted the small hours. The words stayed with her, warm as a
    held breath, long after the candle had burned low.</p>
    <p>When at last she rose, the room felt larger than before — as though the story had
    quietly made room for one more.</p>
    </body></html>
    """
}
#endif
