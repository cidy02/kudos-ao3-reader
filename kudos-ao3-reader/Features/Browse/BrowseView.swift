import SwiftData
import SwiftUI

/// The AO3 website fallback: a web view with floating Liquid Glass controls that
/// captures EPUB downloads into the library and bookmarks pages. Presented from the
/// native Browse tab ("Open AO3 Website") and whenever something asks to open an AO3
/// URL (`router.open`). No longer the primary Browse experience (Part 6).
struct AO3WebBrowserView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(AppRouter.self) private var router
    @Environment(ThemeManager.self) private var themeManager
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var model = BrowserModel()
    @State private var banner: String?

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                WebView(webView: model.webView)
                    .ignoresSafeArea(edges: .bottom)
                bannerView
            }
            .navigationTitle("AO3 Website")
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
                .toolbar { browserToolbar }
                .onAppear {
                    configureImport()
                    model.applyTheme(themeManager.appTheme)
                    // Opened to a specific URL (e.g. via router.open) — load it.
                    if let url = router.pendingURL {
                        model.load(url)
                        router.pendingURL = nil
                    }
                }
                .onChange(of: themeManager.appTheme) { _, theme in
                    model.applyTheme(theme)
                }
                .onChange(of: router.pendingURL) { _, url in
                    if let url {
                        model.load(url)
                        router.pendingURL = nil
                    }
                }
        }
        .presentationDragIndicator(.visible)
    }

    // MARK: Toolbars (Safari-style, board AO3-Web.dc.html)

    @ToolbarContentBuilder
    private var browserToolbar: some ToolbarContent {
        #if os(iOS)
        ToolbarItem(placement: .principal) {
            addressField
        }

        ToolbarItem(placement: .confirmationAction) {
            Button { dismiss() } label: {
                Image(systemName: "checkmark")
            }
            .sheetConfirmStyle()
            .accessibilityLabel("Done")
        }

        ToolbarItemGroup(placement: .bottomBar) {
            Button { model.goBack() } label: {
                Image(systemName: "chevron.backward")
            }
            .disabled(!model.canGoBack)
            .accessibilityLabel("Back")

            Spacer()

            Button { model.goForward() } label: {
                Image(systemName: "chevron.forward")
            }
            .disabled(!model.canGoForward)
            .accessibilityLabel("Forward")

            Spacer()

            Button { model.reload() } label: {
                Image(systemName: "arrow.clockwise")
            }
            .accessibilityLabel("Reload")

            Spacer()

            Button { bookmarkCurrentPage() } label: {
                Image(systemName: "bookmark")
            }
            .accessibilityLabel("Add Bookmark")

            Spacer()

            Button { openInExternalBrowser() } label: {
                Image(systemName: "safari")
            }
            .disabled(externalURL == nil)
            .accessibilityLabel("Open in Safari")
        }
        #else
        ToolbarItemGroup(placement: .navigation) {
            Button { model.goBack() } label: {
                Image(systemName: "chevron.backward")
            }
            .disabled(!model.canGoBack)
            .accessibilityLabel("Back")

            Button { model.goForward() } label: {
                Image(systemName: "chevron.forward")
            }
            .disabled(!model.canGoForward)
            .accessibilityLabel("Forward")
        }

        ToolbarItem(placement: .principal) {
            addressField
        }

        ToolbarItemGroup(placement: .primaryAction) {
            Button { bookmarkCurrentPage() } label: {
                Image(systemName: "bookmark")
            }
            .accessibilityLabel("Add Bookmark")

            Button { openInExternalBrowser() } label: {
                Image(systemName: "safari")
            }
            .disabled(externalURL == nil)
            .accessibilityLabel("Open in Browser")
        }

        ToolbarItem(placement: .confirmationAction) {
            Button { dismiss() } label: {
                Image(systemName: "checkmark")
            }
            .sheetConfirmStyle()
            .accessibilityLabel("Done")
        }
        #endif
    }

    /// The Safari-like address/search field, built on the shared `GlassFieldBar`.
    private var addressField: some View {
        GlassFieldBar(
            text: $model.urlString,
            placeholder: "Search AO3 or enter a URL",
            submitLabel: .go,
            onSubmit: {
                model.loadFromAddressBar()
            }
        ) {
            Image(systemName: model.isLoading ? "arrow.trianglehead.clockwise" : "magnifyingglass")
                .font(.caption)
                .foregroundStyle(.secondaryInk)
                .symbolEffect(.rotate, isActive: model.isLoading)
        } trailing: {
            Button {
                model.reload()
            } label: {
                Image(systemName: "arrow.clockwise").font(.caption)
            }
            .accessibilityLabel("Reload")
            .buttonStyle(.plain)
            .foregroundStyle(.secondaryInk)
        }
    }

    // MARK: Banner

    @ViewBuilder
    private var bannerView: some View {
        if let banner {
            Text(banner)
                .font(.callout.weight(.medium))
                .padding(.horizontal, 18)
                .padding(.vertical, 11)
                .glassEffect(.regular, in: .capsule)
                .padding(.bottom, 16)
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    // MARK: Actions

    private func configureImport() {
        let context = context
        model.onImport = { fileURL, source in
            Task {
                do {
                    let work = try await importEPUB(fileURL, source: source, importSource: .browse, into: context)
                    show("Saved “\(work.title)” to Library")
                } catch {
                    show("Couldn't save EPUB.")
                }
            }
        }
    }

    /// The current page URL eligible for `BrowserThemeStyle.openOutside` (http/https
    /// only, never in demo mode).
    static func externalBrowserURL(
        currentURL: URL?,
        addressBarText: String,
        isDemo: Bool = BrowserThemeStyle.demoIsActive
    ) -> URL? {
        guard !isDemo else { return nil }
        let candidate = currentURL ?? URL(string: addressBarText.trimmingCharacters(in: .whitespacesAndNewlines))
        guard let url = candidate,
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host() != nil
        else { return nil }
        return url
    }

    private var externalURL: URL? {
        Self.externalBrowserURL(currentURL: model.currentBookmark?.url, addressBarText: model.urlString)
    }

    private func openInExternalBrowser() {
        guard let url = externalURL else { return }
        BrowserThemeStyle.openOutside(url)
    }

    private func bookmarkCurrentPage() {
        guard let candidate = model.currentBookmark else { return }
        context.insert(Bookmark(title: candidate.title, urlString: candidate.url.absoluteString))
        try? context.save()
        show("Bookmarked “\(candidate.title)”")
    }

    private func show(_ message: String) {
        withAnimationUnlessReduced(reduceMotion: reduceMotion) { banner = message }
        Task {
            try? await Task.sleep(for: .seconds(2.5))
            withAnimationUnlessReduced(reduceMotion: reduceMotion) { banner = nil }
        }
    }
}
