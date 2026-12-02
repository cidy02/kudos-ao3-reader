import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// Copy and symbol rows shown on the `Sync-Onboarding` board (`Sync-Onboarding.dc.html`).
enum SyncOnboardingBoardCopy {
    struct Point: Equatable {
        let symbol: String
        let title: String
        let message: String
    }

    static let points: [Point] = [
        Point(
            symbol: "folder",
            title: "Choose a folder",
            message: "Kudos keeps a second copy of your library there. In iCloud Drive, "
                + "Apple keeps it on your other devices too."
        ),
        Point(
            symbol: "wifi.slash",
            title: "Works fully offline",
            message: "Skip this and Kudos still works; nothing needs the internet."
        ),
        Point(
            symbol: "clock",
            title: "Changes take a moment",
            message: "Kudos saves the same file as a backup. Updates are not instant."
        ),
        Point(
            symbol: "ipad.and.iphone",
            title: "More than one device?",
            message: "Point each one at the same folder, then pair them in Settings."
        )
    ]
}

/// First-install Library Sync Folder onboarding, shown once after `WelcomeView` (never
/// in place of it). Optional and dismissible — Settings remains the fallback surface for
/// configuring this regardless of what the user chooses here.
struct SyncFolderOnboardingView: View {
    /// Called once the user has connected a folder or dismissed the prompt;
    /// `FolderSyncOnboardingState` records whether the dismissal is permanent.
    var onFinished: () -> Void

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.colorScheme) private var colorScheme
    @State private var choosingFolder = false
    @State private var isConnecting = false
    @State private var connectionError: String?

    private var iconBlue: Color {
        colorScheme == .dark
            ? (Color(hex: "#0A84FF") ?? .blue)
            : (Color(hex: "#007AFF") ?? .blue)
    }

    private var heroTileFill: Color {
        colorScheme == .dark
            ? iconBlue.opacity(0.18)
            : (Color(hex: "#E5F1FF") ?? iconBlue.opacity(0.12))
    }

    var body: some View {
        OnboardingScaffold(introSpacing: 30, topInset: 44, bottomInset: 8) {
            header
            introPoints
        } footer: {
            footer
        }
        .interactiveDismissDisabled(isConnecting)
        #if os(iOS)
        .presentationDetents([.large])
        #endif
        .fileImporter(
            isPresented: $choosingFolder,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            connect(result)
        }
    }

    private var header: some View {
        VStack(spacing: 18) {
            Image(systemName: "icloud.and.arrow.down")
                .font(.system(size: 36))
                .foregroundStyle(iconBlue)
                .frame(width: 64, height: 64)
                .background(
                    heroTileFill,
                    in: RoundedRectangle(cornerRadius: SubjectMetrics.cornerRadius, style: .continuous)
                )
                .accessibilityHidden(true)

            VStack(spacing: 6) {
                Text("Protect Your Library")
                    .font(.title.weight(.heavy))
                    .accessibilityAddTraits(.isHeader)
                    .multilineTextAlignment(.center)
                Text("Optional. You can set this up any time in Settings.")
                    .font(.subheadline)
                    .foregroundStyle(.secondaryInk)
                    .multilineTextAlignment(.center)
            }
        }
    }

    private var introPoints: some View {
        VStack(alignment: .leading, spacing: 22) {
            ForEach(SyncOnboardingBoardCopy.points, id: \.title) { item in
                point(item.symbol, title: item.title, message: item.message)
            }
            if let connectionError {
                OnboardingPointRow(
                    symbol: "exclamationmark.triangle", title: "Couldn't Connect", message: connectionError
                )
            }
        }
    }

    private func point(_ symbol: String, title: String, message: String) -> some View {
        OnboardingPointRow(
            symbol: symbol,
            title: title,
            message: message,
            iconWidth: 30,
            horizontalSpacing: 14,
            messageFont: .footnote,
            iconColor: iconBlue
        )
    }

    private var footer: some View {
        VStack(spacing: 12) {
            Button {
                choosingFolder = true
            } label: {
                if isConnecting {
                    ProgressView().frame(maxWidth: .infinity).accentFill()
                        .accessibilityLabel("Connecting sync folder")
                } else {
                    chooseFolderTitle
                }
            }
            .buttonStyle(.kudosPrimaryConfirm)
            .onboardingWrapsButton(at: dynamicTypeSize.isAccessibilitySize)
            .disabled(isConnecting)

            notNowButton
                .font(.body)
                .foregroundStyle(.accentInk)
                .disabled(isConnecting)

            dontRemindButton
                .buttonStyle(.plain)
                .font(.footnote)
                .foregroundStyle(.secondaryInk)
                .disabled(isConnecting)
        }
    }

    @ViewBuilder
    private var notNowButton: some View {
        if dynamicTypeSize.isAccessibilitySize {
            Button {
                dismiss(.notNow)
            } label: {
                Text("Not Now")
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            Button("Not Now") {
                dismiss(.notNow)
            }
        }
    }

    /// One line cut this to "Don't remin…" at AX5; keep wrapping at accessibility sizes.
    @ViewBuilder
    private var dontRemindButton: some View {
        if dynamicTypeSize.isAccessibilitySize {
            Button {
                dismiss(.dontRemindAgain)
            } label: {
                Text("Don’t Remind Me Again")
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.center)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
        } else {
            // Footnote-sized text, but a 44 pt target.
            Button {
                dismiss(.dontRemindAgain)
            } label: {
                Text("Don’t Remind Me Again")
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
        }
    }

    @ViewBuilder
    private var chooseFolderTitle: some View {
        let title = Text("Choose Sync Folder").font(.headline)
        if dynamicTypeSize.isAccessibilitySize {
            title
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
        } else {
            title.frame(maxWidth: .infinity)
        }
    }

    private func dismiss(_ action: FolderSyncOnboardingState.DismissalAction) {
        FolderSyncOnboardingState.apply(action)
        onFinished()
    }

    private func connect(_ result: Result<[URL], Error>) {
        guard let url = try? result.get().first else { return }
        isConnecting = true
        connectionError = nil
        Task { @MainActor in
            defer { isConnecting = false }
            do {
                try FolderSyncService.connect(to: url)
                // Matches the required first-connection flow: if a sync file already
                // exists, this merges it in before writing back; if not, it seeds the
                // folder from local state. Never destructive either way.
                _ = try await FolderSyncService.syncNow(in: modelContext)
                FolderSyncOnboardingState.recordConfigured()
                onFinished()
            } catch {
                connectionError = UserFacingError.message(for: error)
            }
        }
    }
}

/// Onboarding-state flags, kept separate from `hasCompletedOnboarding` (the existing
/// welcome-screen gate) so completing one never implies the other.
enum FolderSyncOnboardingState {
    enum DismissalAction {
        case notNow
        case dontRemindAgain
    }

    static let configuredKey = "hasConfiguredSyncFolder"
    static let permanentlyDismissedKey = "hasPermanentlyDismissedSyncFolderOnboarding"

    static func recordConfigured(defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: configuredKey)
    }

    static func apply(_ action: DismissalAction, defaults: UserDefaults = .standard) {
        switch action {
        case .notNow:
            recordDismissal(permanently: false, defaults: defaults)
        case .dontRemindAgain:
            recordDismissal(permanently: true, defaults: defaults)
        }
    }

    static func recordDismissal(permanently: Bool, defaults: UserDefaults = .standard) {
        if permanently {
            defaults.set(true, forKey: permanentlyDismissedKey)
        }
        // Otherwise: no flag changes at all, so the onboarding predicate naturally stays
        // true and the screen reappears next launch — no separate "show next launch" flag needed.
    }
}
