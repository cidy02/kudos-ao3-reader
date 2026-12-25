import QuickLook
import SwiftData
import SwiftUI

/// Where a work came from, what state it is in, and what can be done about it —
/// as sections of Work Details rather than a sheet of its own.
///
/// This began as `WorkStatusSheet`, presented by the card's ⓘ button. That was one
/// screen too many: Work Details is already the place that answers "what is this
/// work", so provenance belongs beside the publication and stats cards instead of in
/// a parallel surface reachable only from a carousel. The ⓘ now pushes Work Details,
/// which also makes it useful on *every* card rather than only on works that happened
/// to have a badge worth showing.
///
/// Built to the same construction as the rest of Work Details — `Section` +
/// `.cardRow()` — so it inherits that screen's chrome and theming rather than
/// carrying its own.
struct WorkProvenanceSections: View {
    let work: SavedWork
    var remote: AO3WorkSummary?
    private var privacy = WorkPresentationPrivacy()
    private var privacyTarget: WorkPrivacyTarget { .work(CanonicalWork(local: work, remote: remote)) }

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.modelContext) private var context

    @ScaledMetric(relativeTo: .subheadline) private var rowContentSize: CGFloat = 14.5

    @State private var rebuilding = false
    @State private var rebuildError: String?
    @State private var rebuilt = false
    @State private var confirmingRedundantRebuild = false
    @State private var previewingOriginal: URL?
    @State private var missingOriginalWorkID: UUID?

    private struct OriginalProbe: Equatable {
        let fileURL: URL
        let epubDigest: String
        let hasEPUB: Bool
        let hasOriginal: Bool
    }

    /// Lives in My copy (1a) only. The Library/Later/Favorite badges this used to
    /// repeat are the sheet's own strip and Status group; the preservation
    /// explanation, which nothing else says, moves under Origin.
    var body: some View {
        let candidate = WorkReconversion.candidate(for: work)
        let probe = OriginalProbe(
            fileURL: work.fileURL, epubDigest: work.epubDigest, hasEPUB: work.hasEPUB, hasOriginal: candidate != nil
        )
        originSection(probe: probe)
        conversionSection(candidate)
    }

    static func shouldShowMissingOriginal(for work: SavedWork) async -> Bool {
        if Storage.existingOriginalDocumentURL(for: work.id) != nil { return false }
        if WorkConversionRecord.read(for: work.id) != nil { return true }
        let url = work.fileURL
        return await Task.detached(priority: .utility) {
            WorkReconversion.hasConvertedPackage(at: url)
        }.value
    }

    // MARK: - Sections

    private func originSection(probe: OriginalProbe) -> some View {
        Group {
            MyCopyGroupHeader(title: "Origin")
            VStack(alignment: .leading, spacing: 8) {
                Label {
                    Text(originSentence)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: work.origin.symbolName)
                        .foregroundStyle(.secondaryInk)
                }
                if !work.sourceURL.isEmpty {
                    // Selectable and shown in full: for a work its site has deleted,
                    // this is often the only citation that still exists.
                    Text(work.sourceURL)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondaryInk)
                        .textSelection(.enabled)
                }
                if !work.origin.supportsLiveLookup {
                    Text("Kudos can't update this work's tags, stats, or availability from "
                        + "\(unreachableName). You also can't leave kudos or comments here.")
                        .font(.caption)
                        .foregroundStyle(.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let explanation = work.preservationState.explanation(origin: work.origin) {
                    Text(explanation)
                        .font(.caption)
                        .foregroundStyle(.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .font(.system(size: rowContentSize))
            .myCopyRow()
            .task(id: probe) {
                if probe.hasOriginal {
                    missingOriginalWorkID = nil
                    return
                }
                let workID = work.id
                let shouldShow = await Self.shouldShowMissingOriginal(for: work)
                if !Task.isCancelled { missingOriginalWorkID = shouldShow ? workID : nil }
            }
        }
    }

    private var missingOriginalSection: some View {
        let rowLayout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
        return Group {
            MyCopyGroupHeader(title: "Conversion")
            VStack(alignment: .leading, spacing: 10) {
                rowLayout {
                    Text("Original file")
                    Text("Not on this device")
                        .foregroundStyle(.secondaryInk)
                }
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
                Text("Import the file again to keep its original and rebuild it with the current converter.")
                    .font(.caption)
                    .foregroundStyle(.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.system(size: rowContentSize))
            .myCopyRow()
        }
    }

    @ViewBuilder
    private func conversionSection(_ candidate: WorkReconversion.Candidate?) -> some View {
        if let candidate {
            Group {
                MyCopyGroupHeader(title: "Conversion")
                VStack(alignment: .leading, spacing: 10) {
                    LabeledContent("Converted from", value: formatName(candidate.record.format))
                    // iOS names a *shared* file with a bare UUID, which tells a reader
                    // nothing, so it is omitted rather than printed.
                    if !isGeneratedName(candidate.record.originalFileName) {
                        LabeledContent("Original file", value: candidate.record.originalFileName)
                    }
                    if !candidate.isStale, !rebuilt {
                        LabeledContent("Conversion", value: "Up to date")
                    }
                    if rebuilt {
                        Label("Rebuilt with the current converter", systemImage: "checkmark.circle")
                            .font(.caption)
                            .foregroundStyle(.secondaryInk)
                    }
                    Text("The original file stays on your device, so you can rebuild this work "
                        + "without downloading it again.")
                        .font(.caption)
                        .foregroundStyle(.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)

                    // T-579: conversion is lossy (images dropped, layout reflowed), so the source is how a
                    // reader tells a conversion artefact from what the author wrote. Same preview as the reader's.
                    Button {
                        guard privacy.allows(privacyTarget) else { return }
                        previewingOriginal = Self.namedPreviewURL(
                            for: candidate.originalURL,
                            name: WorkRedownloadability.originalFile(for: work.id)?.suggestedName
                        )
                    } label: {
                        Label("View Original", systemImage: "doc.text.magnifyingglass")
                    }
                    .buttonStyle(.borderless)

                    // Always offered, never conditional on staleness. A rebuild is also
                    // how a work picks up an *importer* fix — recovered metadata, for
                    // instance — which the converter version cannot describe, so hiding
                    // the button on an up-to-date work took away the only way to apply
                    // those. An already-current work asks for confirmation instead.
                    Button {
                        if candidate.isStale {
                            Task { await rebuild() }
                        } else {
                            confirmingRedundantRebuild = true
                        }
                    } label: {
                        Label(
                            rebuilding ? "Rebuilding…" : "Rebuild from Original",
                            systemImage: "arrow.triangle.2.circlepath"
                        )
                    }
                    .buttonStyle(.borderless)
                    .disabled(rebuilding)
                    .confirmationDialog(
                        "Rebuild this work?",
                        isPresented: $confirmingRedundantRebuild,
                        titleVisibility: .visible
                    ) {
                        Button("Rebuild") { Task { await rebuild() } }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("This work already uses the latest way Kudos builds imported files, so its "
                            + "text will probably not change. If its details look wrong, rebuilding "
                            + "reads everything from the original file again.")
                    }
                    Text(candidate.isStale
                        ? "Kudos has a newer way to build this work. Rebuilding reads the original "
                            + "file again and keeps your progress, tags, and collections."
                        : "Rebuilding reads the original file again. Your progress, tags, and "
                            + "collections are kept.")
                        .font(.caption)
                        .foregroundStyle(.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.system(size: rowContentSize))
                .myCopyRow()
                .quickLookPreview(Binding(
                    get: { privacy.allows(privacyTarget) ? previewingOriginal : nil },
                    set: { previewingOriginal = $0 }
                ))
                .onChange(of: previewingOriginal) { previous, current in
                    if let previous {
                        Self.discardReplacedPreview(previous, current: current)
                    }
                }
                .alert(
                    "Couldn't Rebuild",
                    isPresented: Binding(
                        get: { rebuildError != nil },
                        set: { if !$0 { rebuildError = nil } }
                    )
                ) {
                    Button("OK", role: .cancel) { rebuildError = nil }
                } message: {
                    Text(rebuildError ?? "")
                }
            }
        } else if missingOriginalWorkID == work.id {
            missingOriginalSection
        }
    }

    /// Quick Look titles a file by its name. macOS Quick Look markup also writes that file, and a hard link
    /// shares the archived original's data, so the preview is a copy. A failed copy falls back to the stored file.
    static func namedPreviewURL(for original: URL, name: String?, in directory: URL? = nil) -> URL {
        let folder = (directory ?? FileManager.default.temporaryDirectory)
            .appendingPathComponent("original-preview-\(UUID().uuidString)", isDirectory: true)
        let named = folder.appendingPathComponent(previewName(name, for: original))
        // `..` as a path component leaves the folder. Never copy there.
        guard named.deletingLastPathComponent().standardizedFileURL.path
            == folder.standardizedFileURL.path else { return original }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: original, to: named)
            return named
        } catch {
            try? FileManager.default.removeItem(at: folder)
            return original
        }
    }

    /// Drops the previous preview copy once Quick Look leaves it. The same file under another
    /// path (`/private/var` versus `/var`) is still the open preview, so it stays.
    static func discardReplacedPreview(_ previous: URL, current: URL?) {
        let folder = previous.deletingLastPathComponent()
        guard folder.lastPathComponent.hasPrefix("original-preview-") else { return }
        if let current,
           current.resolvingSymlinksInPath().standardizedFileURL.path
           == previous.resolvingSymlinksInPath().standardizedFileURL.path {
            return
        }
        try? FileManager.default.removeItem(at: folder)
    }

    /// One path component. A recorded name is just a string from the shared file, so `.`, `..`, and
    /// separators must not be able to leave the preview folder or replace something beside it.
    private static func previewName(_ name: String?, for original: URL) -> String {
        let ext = original.pathExtension.filter { $0.isLetter || $0.isNumber }
        let fallback = ext.isEmpty ? "Original" : "Original.\(ext.prefix(12))"
        guard var base = name.map({ ($0 as NSString).lastPathComponent }),
              !base.isEmpty, base != ".", base != "..", base != "/"
        else { return fallback }
        base = String(base.unicodeScalars.filter { $0.value >= 32 && $0.value != 0x7f })
        if base.isEmpty || base == "." || base == ".." { return fallback }
        // APFS rejects names past 255 bytes. Past that, copy would fail and the preview would
        // open the archive itself. Keep the extension so Quick Look still knows the type.
        guard base.utf8.count > 240 else { return base }
        let keptExtension = (base as NSString).pathExtension.filter { $0.isLetter || $0.isNumber }
        let suffix = keptExtension.isEmpty ? "" : "." + String(keptExtension.prefix(12))
        let budget = max(240 - suffix.utf8.count, 1)
        let stem = String(decoding: (base as NSString).deletingPathExtension.utf8.prefix(budget), as: UTF8.self)
        if stem.isEmpty || stem == "." || stem == ".." { return fallback }
        return stem + suffix
    }

    // MARK: - Content

    private var originSentence: String {
        switch work.origin {
        case .archiveOfOurOwn:
            "From Archive of Our Own."
        case .importedFile:
            "This imported work doesn't include the website where it was first posted."
        case .archiveOfOurOwnMirror:
            "This work was first posted on Archive of Our Own and imported through another website."
        default:
            "Imported work, originally posted on \(work.origin.displayName)."
        }
    }

    private var unreachableName: String {
        work.origin == .importedFile ? "its source" : work.origin.displayName
    }

    private func formatName(_ raw: String) -> String {
        ImportedFileFormat(rawValue: raw)?.displayName ?? raw
    }

    private func isGeneratedName(_ name: String) -> Bool {
        UUID(uuidString: (name as NSString).deletingPathExtension) != nil
    }

    private func rebuild() async {
        guard privacy.allows(privacyTarget) else { return }
        rebuilding = true
        defer { rebuilding = false }
        do {
            try await WorkReconversion.reconvert(work, in: context)
            rebuilt = true
        } catch {
            rebuildError = UserFacingError.message(for: error)
        }
    }
}

/// My copy's group header (1a): 10pt small caps with a hairline. Shared by the
/// work detail's sheet sections and this view.
struct MyCopyGroupHeader: View {
    let title: String
    var note: String?

    var body: some View {
        // A row, not a section header: a plain list pins headers while
        // scrolling and pads them, and 1a spaces its groups 16pt apart.
        SubjectFieldLabel(text: title, style: .field, note: note, hasRule: true)
            .myCopyRow(top: 19, bottom: 5)
    }
}
