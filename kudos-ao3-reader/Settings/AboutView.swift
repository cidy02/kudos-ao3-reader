import SwiftUI

/// Copy shown on the `About` board (`About.dc.html`).
enum AboutBoardCopy {
    static var whatsNewItems: [String] {
        var items: [String] = []
        #if os(iOS)
        items.append("Read Aloud with natural voices that run on your iPhone.")
        items.append("iPhone Duo: two-page reading when open, one page each side in Book pose.")
        #endif
        items.append("Reading Queues remember where you left off in every work.")
        return items
    }
}

/// About Kudos, pushed from Settings and Account.
struct AboutView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(ThemeManager.self) private var themeManager
    @State private var showingBugReport = false
    @State private var showingWhatsNew = false

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                identity
                whatsNewCard
                aboutLinks
                Text("Kudos is a fan-made, open-source app. It is not affiliated with the Organization "
                    + "for Transformative Works or Archive of Our Own.")
                    .font(.footnote)
                    .foregroundStyle(.secondaryInk)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)
            }
            .padding(.horizontal, SubjectMetrics.gutter)
            .padding(.vertical, 8)
        }
        .appScreenSurface(.grouped)
        .navigationTitle("About")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .sheet(isPresented: $showingBugReport) {
            BugReportView()
                .environment(themeManager)
                .accentTint(themeManager.effectiveTint, on: themeManager.appTheme)
        }
        .sheet(isPresented: $showingWhatsNew) {
            WhatsNewView(entries: Changelog.entries) {
                Changelog.markSeen()
                showingWhatsNew = false
            }
            .environment(themeManager)
            .accentTint(themeManager.effectiveTint, on: themeManager.appTheme)
        }
    }

    private var identity: some View {
        HStack(spacing: 14) {
            Image("AppIconArt")
                .resizable()
                .scaledToFit()
                .frame(width: 60, height: 60)
                .clipShape(RoundedRectangle(cornerRadius: 13.5, style: .continuous))
                .shadow(color: .black.opacity(0.14), radius: 6, y: 3)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Kudos").font(.title2.bold())
                Text("Version \(Self.versionString)")
                    .font(.subheadline)
                    .foregroundStyle(.secondaryInk)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 4)
    }

    private var whatsNewCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                showingWhatsNew = true
            } label: {
                Text("What's New")
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(.isHeader)

            ForEach(AboutBoardCopy.whatsNewItems, id: \.self) { item in
                whatsNewBullet(item)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(themeManager.appTheme.cardSurface, in: cardShape)
    }

    private func whatsNewBullet(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Circle()
                .fill(.accentInk)
                .frame(width: 6, height: 6)
                .offset(y: -2)
                .accessibilityHidden(true)
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var aboutLinks: some View {
        VStack(spacing: 0) {
            if let issues = URL(string: AppLinks.issues) {
                Link(destination: issues) {
                    row("Help & Feedback")
                }
                rowSeparator
            }
            Button {
                showingBugReport = true
            } label: {
                row("Report a Bug")
            }
            if let repo = URL(string: AppLinks.repository) {
                rowSeparator
                Link(destination: repo) {
                    row("Source on GitHub")
                }
            }
            rowSeparator
            NavigationLink {
                LegalNoticesView(document: .gpl)
            } label: {
                row("Licence", value: "AGPL-3.0")
            }
            rowSeparator
            NavigationLink {
                components
            } label: {
                row("Open-Source Components")
            }
            rowSeparator
            NavigationLink {
                SystemLegalNoticesOverview()
            } label: {
                row("Legal Notices")
            }
        }
        .buttonStyle(.plain)
        .background(themeManager.appTheme.cardSurface, in: cardShape)
    }

    private var components: some View {
        Form {
            Section {
                creditRow(
                    "Readium Swift Toolkit", license: "BSD-3-Clause",
                    detail: "Displays downloaded works in the reader on iPhone and iPad.",
                    url: "https://github.com/readium/swift-toolkit"
                )
                creditRow(
                    "SwiftSoup", license: "MIT",
                    detail: "Reads AO3 pages so Kudos can show works.",
                    url: "https://github.com/scinfu/SwiftSoup"
                )
                creditRow(
                    "ao3_api", license: "Reference",
                    detail: "Helped guide how Kudos reads AO3 pages.",
                    url: "https://github.com/ArmindoFlores/ao3_api"
                )
            }
            .appThemedRows()
        }
        .formStyle(.grouped)
        .appThemedScroll()
        .navigationTitle("Open-Source Components")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private var cardShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: SubjectMetrics.cornerRadius, style: .continuous)
    }

    private var rowSeparator: some View {
        SubjectRowSeparator(inset: 16)
    }

    private func row(_ title: String, value: String? = nil, icon: String = "chevron.right") -> some View {
        let valueLayout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout(spacing: 8))
        return HStack(spacing: 8) {
            valueLayout {
                Text(title)
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let value {
                    Text(value).foregroundStyle(.secondaryInk)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: icon)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondaryInk)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .frame(minHeight: 46)
        .contentShape(Rectangle())
    }

    private func creditRow(_ name: String, license: String, detail: String, url: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(name).font(.body.weight(.medium))
            Text(license).font(.footnote).foregroundStyle(.secondaryInk)
            Text(detail).font(.footnote).foregroundStyle(.secondaryInk)
            if let link = URL(string: url) {
                Link(url.replacingOccurrences(of: "https://", with: ""), destination: link)
                    .font(.footnote)
            }
        }
        .padding(.vertical, 2)
    }

    /// Marketing version, build number, and — on a build made by
    /// `Scripts/build-unsigned-ipa.sh` — the commit and branch it came from.
    ///
    /// The commit matters for sideloaded builds specifically. The committed
    /// project pins `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION`, so every
    /// build called itself "1.0 (1)" and installing a newer IPA over an older
    /// one was indistinguishable from installing nothing — which is exactly the
    /// question someone testing a branch build needs answered. The build script
    /// writes `KudosBuildCommit` / `KudosBuildBranch` into the bundle; a build
    /// made any other way simply has neither, and this falls back to the pair
    /// it always showed.
    static var versionString: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        var described = "\(version) (\(build))"
        if let commit = Bundle.main.object(forInfoDictionaryKey: "KudosBuildCommit") as? String,
           !commit.isEmpty {
            described += " · \(commit)"
        }
        if let branch = Bundle.main.object(forInfoDictionaryKey: "KudosBuildBranch") as? String,
           !branch.isEmpty, branch != "main" {
            described += " · \(branch)"
        }
        return described
    }
}

private struct SystemLegalNoticesOverview: View {
    var body: some View {
        Form {
            Group {
                Section("Kudos") {
                    if let url = URL(string: AppLinks.repository) {
                        Link(destination: url) {
                            HStack {
                                noticeRow("Kudos", detail: "AGPL-3.0 · source on GitHub", symbol: "heart")
                                Spacer(minLength: 8)
                                Image(systemName: "arrow.up.right")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(.secondaryInk)
                                    .accessibilityHidden(true)
                            }
                        }
                    }
                }

                Section("Open-source parts") {
                    noticeRow("Readium Swift Toolkit", detail: "BSD-3-Clause")
                    noticeRow("SwiftSoup", detail: "MIT")
                    noticeRow("FluidAudio", detail: "Apache-2.0")
                    noticeRow("Kokoro TTS voices", detail: "Apache-2.0")
                    noticeRow("PDFium", detail: "BSD-3-Clause and Apache-2.0")
                    noticeRow("ONNX Runtime", detail: "MIT")
                    noticeRow("ProseMirror", detail: "MIT")
                    noticeRow("OpenDyslexic font", detail: "CC BY 3.0 · Abelardo Gonzalez")
                    noticeRow("Mail reader (Rust crates)", detail: "MIT, Apache-2.0, ISC, MPL-2.0 and others")
                    NavigationLink {
                        LegalNoticesView(document: .thirdParty)
                    } label: {
                        Text("Third-Party Notices")
                    }
                }

                Section("AO3") {
                    noticeRow("Not affiliated with the OTW",
                              detail: "Kudos is an independent reader for Archive of Our Own",
                              symbol: "info.circle")
                }
            }
            .appThemedRows()
        }
        .formStyle(.grouped)
        .appThemedScroll()
        .navigationTitle("Legal Notices")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private func noticeRow(
        _ title: String, detail: String, symbol: String = "chevron.left.forwardslash.chevron.right"
    ) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(.accentInk)
                .frame(width: 24)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(.primary)
                Text(detail).font(.footnote).foregroundStyle(.secondaryInk)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}
