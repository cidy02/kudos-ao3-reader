import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Copy shown on the `Bug-Report` board (`Bug-Report.dc.html`).
enum BugReportBoardCopy {
    static func introText(fromShake: Bool, deviceName: String) -> String {
        let base = "Tell us what went wrong and we'll open a GitHub issue with the details filled in."
        guard fromShake else { return base }
        return "You shook your \(deviceName). \(base)"
    }

    static let privacyText = "No account details or reading history are sent."
}

/// A lightweight, privacy-respecting bug reporter. Reached by shaking the device
/// (iOS) or from Settings → About. Nothing is sent automatically: the user writes
/// the report, sees exactly which app/system details are attached, and submits it
/// as a prefilled GitHub issue they can review and edit first. When opened by a
/// shake, a screenshot of the moment is offered to attach.
struct BugReportView: View {
    var openedFromShake = false

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(ThemeManager.self) private var themeManager
    @State private var summary = ""

    #if os(iOS)
    /// The screen snapshot captured at shake time (nil when opened from Settings).
    var screenshot: UIImage?
    @State private var includeScreenshot = true
    #endif

    private var isShakePresentation: Bool {
        #if os(iOS)
        openedFromShake || screenshot != nil
        #else
        openedFromShake
        #endif
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(BugReportBoardCopy.introText(
                        fromShake: isShakePresentation,
                        deviceName: ThisDevice.name
                    ))
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 4)

                    summarySection
                    screenshotSection
                    detailsSection
                    continueButton
                    footerLinks
                }
                .padding(.horizontal, SubjectMetrics.gutter)
                .padding(.top, 4)
                .padding(.bottom, 24)
            }
            .appScreenSurface(.grouped)
            .navigationTitle("Report a Bug")
            #if !os(macOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        ToolbarIconButton(
                            title: "Cancel",
                            systemImage: "xmark",
                            tint: .primary
                        ) {
                            dismiss()
                        }
                        .labelStyle(.iconOnly)
                    }
                }
        }
        .presentationDragIndicator(.visible)
    }

    private var cardShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: SubjectMetrics.cornerRadius, style: .continuous)
    }

    private var summarySection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("What went wrong?")
                .font(.footnote)
                .foregroundStyle(.secondaryInk)
                .padding(.horizontal, 12)
                .accessibilityHidden(true)

            TextField(
                "What went wrong?",
                text: $summary,
                prompt: themeManager.appTheme.sepiaPrompt(
                    "What happened, and what did you expect instead?"),
                axis: .vertical
            )
            .lineLimit(5 ... 10)
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 120, alignment: .topLeading)
            .background(themeManager.appTheme.cardSurface, in: cardShape)
            .accessibilityLabel("What went wrong?")
        }
    }

    /// The screenshot attach UI (shake path, iOS). Because a prefilled GitHub issue
    /// URL can't carry an image, the user saves/shares the screenshot and adds it to
    /// the issue — honest, no faked attachment.
    @ViewBuilder
    private var screenshotSection: some View {
        #if os(iOS)
        if let screenshot {
            VStack(alignment: .leading, spacing: 6) {
                let layout = dynamicTypeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                    : AnyLayout(HStackLayout(alignment: .center, spacing: 12))
                layout {
                    Image(uiImage: screenshot)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 46, height: 92)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(.quaternary, lineWidth: 0.5)
                        )
                        .opacity(includeScreenshot ? 1 : 0.45)
                        .accessibilityLabel("Attached screenshot preview")

                    Toggle(isOn: $includeScreenshot) {
                        Text("Include a screenshot")
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accentFill()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(themeManager.appTheme.cardSurface, in: cardShape)

                // The toggle must not read as an attachment: the issue only says "added separately".
                if includeScreenshot {
                    Text("GitHub can't add the screenshot for you. Save it, then drag or paste it into the issue.")
                        .font(.footnote)
                        .foregroundStyle(.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 12)
                }
            }
        }
        #endif
    }

    private var detailsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Included with your report")
                .font(.footnote)
                .foregroundStyle(.secondaryInk)
                .padding(.horizontal, 12)
                .accessibilityAddTraits(.isHeader)

            VStack(spacing: 0) {
                detailRow("App version", value: AboutView.versionString)
                SubjectRowSeparator(inset: 16)
                detailRow("System", value: Self.systemInfo)
            }
            .background(themeManager.appTheme.cardSurface, in: cardShape)

            Text(BugReportBoardCopy.privacyText)
                .font(.footnote)
                .foregroundStyle(.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12)

            // The shake path never passes About's disclaimer, so it is said here too.
            Text("The AO3 team can't help with Kudos, so please don't contact them about it.")
                .font(.footnote)
                .foregroundStyle(.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12)
        }
    }

    private func detailRow(_ title: String, value: String) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            Text(title)
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(value)
                .foregroundStyle(.secondaryInk)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var continueButton: some View {
        if let url = issueURL {
            // A `Link` has no reliably-defined VoiceOver-disabled state
            // (unlike `Button`), so a real `Button` driving `openURL`
            // is used here instead — same visible label/behavior when
            // enabled, with a `.disabled()` VoiceOver users can hear (UI-2).
            Button {
                openURL(url)
            } label: {
                Text("Continue on GitHub")
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.kudosPrimaryConfirm)
            .disabled(trimmedSummary.isEmpty)
        }
    }

    private var footerLinks: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .center, spacing: 12))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 24))
        return layout {
            if let issues = URL(string: AppLinks.issues) {
                Link(destination: issues) {
                    Text("Browse Existing Issues")
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
            }
            #if os(iOS)
            if let screenshot, includeScreenshot {
                ShareLink(
                    item: Image(uiImage: screenshot),
                    preview: SharePreview("Kudos screenshot", image: Image(uiImage: screenshot))
                ) {
                    Text("Save Screenshot")
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
            }
            #endif
        }
        .font(.subheadline)
        .foregroundStyle(.accentInk)
        .frame(maxWidth: .infinity)
    }

    private var trimmedSummary: String {
        summary.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Whether a screenshot will accompany the report (drives the issue-body note).
    private var attachingScreenshot: Bool {
        #if os(iOS)
        return screenshot != nil && includeScreenshot
        #else
        return false
        #endif
    }

    /// A prefilled new-issue URL. The body includes the user's description plus the
    /// app/system details shown above — nothing more.
    private var issueURL: URL? {
        var body = """
        **What happened?**

        \(trimmedSummary)

        ---
        - App: \(AboutView.versionString)
        - System: \(Self.systemInfo)
        """
        if attachingScreenshot {
            body += "\n- Screenshot: attached below (added separately)"
        }
        return AppLinks.newIssue(title: "Bug report", body: body)
    }

    /// OS + hardware model, shaped like Android's
    /// `"Android ${RELEASE} (API ${SDK_INT}); ${MANUFACTURER} ${MODEL}"` so the two
    /// platforms are comparable in the issue tracker. Uses the `utsname` machine
    /// identifier (e.g. `iPhone14,2`) rather than `UIDevice.model` ("iPhone"/"iPad"),
    /// which does not distinguish devices.
    static var systemInfo: String {
        #if os(iOS)
        return "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion); \(machineIdentifier)"
        #else
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "macOS \(version.majorVersion).\(version.minorVersion).\(version.patchVersion); \(machineIdentifier)"
        #endif
    }

    /// Hardware machine identifier from `uname` (e.g. `iPhone14,2`, `Mac15,7`).
    /// On the iOS Simulator this is typically the host architecture (`arm64`).
    private static var machineIdentifier: String {
        var info = utsname()
        uname(&info)
        // Mirror over the fixed-size CChar tuple — avoids exclusive-access
        // conflicts with `withUnsafePointer(to: &info.machine)`.
        return Mirror(reflecting: info.machine).children.reduce(into: "") { result, child in
            guard let value = child.value as? Int8, value != 0 else { return }
            result.append(Character(UnicodeScalar(UInt8(bitPattern: value))))
        }
    }
}

/// Keep the grouped-form action's title and icon visibly disabled together.
struct BugReportContinueLabelStyle: LabelStyle {
    @Environment(\.isEnabled) private var isEnabled
    /// The disabled ink on Sepia (the theme's text brown); nil keeps the secondary grey elsewhere.
    var sepiaDisabledInk: Color?

    func makeBody(configuration: Configuration) -> some View {
        let disabledInk = sepiaDisabledInk.map(AnyShapeStyle.init) ?? AnyShapeStyle(.secondary)
        Label {
            configuration.title
                .foregroundStyle(isEnabled ? AnyShapeStyle(Color.primary) : disabledInk)
        } icon: {
            configuration.icon
                .foregroundStyle(isEnabled ? AnyShapeStyle(.tint) : disabledInk)
        }
        .labelStyle(.titleAndIcon)
    }
}
