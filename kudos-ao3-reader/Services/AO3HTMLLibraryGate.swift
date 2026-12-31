import Foundation

/// Whether the app may create HTML library copies from AO3 downloads
/// (`docs/html-library/DESIGN.md`, "Format choice").
///
/// PHONE TEST BUILD ONLY (`claude/html-phone-build`). The design keeps this false
/// until the reader, Settings backup and restore, and the unrated-work cover are all
/// in the build. This branch turns it on so the owner can try HTML downloads on a
/// phone. It must not merge with `true`: a copy made here is not in Settings backups
/// or Folder Sync yet, and its reading position stays on this device. What has to be
/// true before it lands: `docs/html-library/before-landing.md`.
nonisolated enum AO3HTMLLibraryGate {
    static let isEnabled = true
}
