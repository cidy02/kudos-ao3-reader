import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// Settings › Library & Sync › Import: EPUB and document import into the local
/// Library, moved as-is from the old single Settings page.
struct SettingsImportPage: View {
    @State private var isChoosingFiles = false
    @State private var isImportingEPUB = false
    @State private var epubImportProgress: String?

    var body: some View {
        SettingsPageForm(route: .importFiles) {
            EPUBImportSettingsSection(
                isImporting: isImportingEPUB,
                progressText: epubImportProgress,
                onImport: { isChoosingFiles = true }
            )
        }
        .workFileImporter(
            isPresented: $isChoosingFiles,
            isImporting: $isImportingEPUB,
            progressText: $epubImportProgress
        )
    }
}

extension View {
    /// Presents the shared work-file importer (Files picker, download-date confirmation,
    /// iCloud materialization, and import summary notice). Shared by Settings › Import and
    /// Library's first-launch empty state so both use one importer.
    func workFileImporter(
        isPresented: Binding<Bool>,
        isImporting: Binding<Bool>,
        progressText: Binding<String?>
    ) -> some View {
        modifier(WorkFileImporterModifier(
            isPresented: isPresented,
            isImporting: isImporting,
            progressText: progressText
        ))
    }
}

private struct WorkFileImporterModifier: ViewModifier {
    @Binding var isPresented: Bool
    @Binding var isImporting: Bool
    @Binding var progressText: String?

    @Environment(\.modelContext) private var context

    @State private var epubNotice: SettingsNotice?
    @State private var pendingImports: [PendingDocumentImport] = []
    @State private var showingImportConfirmation = false

    func body(content: Content) -> some View {
        content
            .fileImporter(
                isPresented: $isPresented,
                allowedContentTypes: Self.workImportContentTypes,
                allowsMultipleSelection: true
            ) { result in
                importEPUBSelection(result)
            }
            .settingsNoticeAlert($epubNotice)
            .sheet(isPresented: $showingImportConfirmation) {
                DownloadDateImportConfirmation(imports: pendingImports) { selections in
                    Task { await importEPUBs(selections) }
                }
            }
    }

    private func importEPUBSelection(_ result: Result<[URL], Error>) {
        do {
            let urls = try result.get()
            guard !urls.isEmpty else { return }
            Task { await prepareImports(urls) }
        } catch {
            guard !error.isUserCancellation else {
                return
            }
            epubNotice = SettingsNotice(
                title: "Couldn't Import EPUB",
                message: error.localizedDescription
            )
        }
    }

    @MainActor
    private func prepareImports(_ urls: [URL]) async {
        isImporting = true
        progressText = "Checking download dates…"
        defer {
            isImporting = false
            progressText = nil
        }

        var prepared: [PendingDocumentImport] = []
        for (index, url) in urls.enumerated() {
            progressText = "Checking \(index + 1) of \(urls.count)…"
            let scoped = url.startAccessingSecurityScopedResource()
            let detection = (try? await UserDocumentImport.detectDownloadDate(of: url))
                ?? DownloadDateDetection(date: Date(), source: .importTime)
            if scoped { url.stopAccessingSecurityScopedResource() }
            prepared.append(PendingDocumentImport(url: url, detection: detection))
        }
        pendingImports = prepared
        showingImportConfirmation = !prepared.isEmpty
    }

    @MainActor
    private func importEPUBs(_ imports: [SelectedDocumentImport]) async {
        isImporting = true
        progressText = nil
        defer {
            isImporting = false
            progressText = nil
        }

        // Security scope is held for the whole pass (download wait + import), not
        // just the read — a not-yet-downloaded iCloud Drive file needs access while
        // it materializes, not only once it's finally readable.
        let urls = imports.map(\.url)
        let accessedURLs = urls.filter { $0.startAccessingSecurityScopedResource() }
        defer { accessedURLs.forEach { $0.stopAccessingSecurityScopedResource() } }

        // Kick off iCloud materialization for every file up front, so files later
        // in the list are already downloading by the time their turn comes instead
        // of each one only starting once the previous file's full import finishes.
        for url in urls {
            try? FileManager.default.startDownloadingUbiquitousItem(at: url)
        }

        var summary = EPUBImportNoticeSummary()
        for (index, item) in imports.enumerated() {
            let url = item.url
            do {
                progressText = "Waiting for iCloud Drive… (\(index + 1) of \(urls.count))"
                try await waitForUbiquitousDownload(of: url)
                progressText = "Importing \(index + 1) of \(urls.count)…"
                // Accepts any supported format, converting non-EPUBs on the way in.
                let result = try await UserDocumentImport.perform(
                    url, downloadedAt: item.downloadedAt, into: context
                )
                summary.record(result.outcome, convertedFrom: result.convertedFrom)
            } catch {
                summary.recordFailure(fileName: url.lastPathComponent, message: error.localizedDescription)
            }
        }

        epubNotice = SettingsNotice(title: summary.title, message: summary.message)
    }

    private static let epubContentType: UTType = {
        UTType(filenameExtension: "epub")
            ?? UTType(importedAs: "org.idpf.epub-container", conformingTo: .data)
    }()

    /// Everything the work importer can read. Wider than the formats T-152
    /// converts on purpose: a community copy arrives as whatever someone had, and
    /// a picker that greys the file out is a dead end, whereas letting it through
    /// produces a message naming the format and what to do about it.
    ///
    /// `.zip` matters more than it looks — forums and chat apps reject `.epub`
    /// attachments, so zipping the file is the normal way fanfic gets passed
    /// around, and `.data` catches the extensionless files Discord leaves behind.
    private static let workImportContentTypes: [UTType] = [
        epubContentType,
        .html,
        .plainText,
        .text,
        .zip,
        .pdf,
        .rtf,
        UTType(filenameExtension: "xhtml") ?? .html,
        UTType(filenameExtension: "md") ?? .plainText,
        UTType(filenameExtension: "docx") ?? .data,
        UTType(filenameExtension: "mobi") ?? .data,
        UTType(filenameExtension: "azw3") ?? .data,
        .data
    ]
}

struct EPUBImportSettingsSection: View {
    let isImporting: Bool
    let progressText: String?
    let onImport: () -> Void

    static let buttonTitle = "Import Files…"
    static let footerText = "Add EPUBs and other books from Files. They join your library like any work."

    var body: some View {
        Section {
            Button(action: onImport) {
                HStack(spacing: 12) {
                    Image(systemName: "doc.badge.plus")
                        .font(.body)
                        .foregroundStyle(.accentInk)
                        .frame(width: 22)
                        .accessibilityHidden(true)
                    Text(Self.buttonTitle)
                        .foregroundStyle(.accentInk)
                }
            }
            .disabled(isImporting)
            .accessibilityLabel("Import Files…")

            if isImporting {
                HStack(spacing: 12) {
                    ProgressView().accentFill()
                    Text(progressText ?? "Importing…")
                        .foregroundStyle(.secondaryInk)
                }
            }
        } header: {
            Text("Import")
        } footer: {
            Text(Self.footerText)
        }
    }
}

private struct EPUBImportNoticeSummary {
    var imported = 0
    var restored = 0
    var duplicates = 0
    var updatedOriginals = 0
    /// How many files were converted to EPUB on the way in, by source format, so
    /// the notice can say what happened rather than silently changing the file.
    var converted: [ImportedFileFormat: Int] = [:]
    var failures: [(fileName: String, message: String)] = []

    var title: String {
        failures.isEmpty ? "Import Complete" : "Import Finished"
    }

    var message: String {
        var parts: [String] = []
        if imported > 0 { parts.append("Imported \(imported.formatted()).") }
        if !converted.isEmpty { parts.append(conversionSentence) }
        if restored > 0 {
            parts.append("Restored \(restored.formatted()) existing Library file\(restored == 1 ? "" : "s").")
        }
        if duplicates > 0 {
            parts.append("Skipped \(duplicates.formatted()) duplicate\(duplicates == 1 ? "" : "s").")
        }
        if updatedOriginals > 0 {
            parts.append("Updated \(updatedOriginals.formatted()) original file\(updatedOriginals == 1 ? "" : "s").")
        }
        if failures.isEmpty {
            return parts.isEmpty ? "No files were selected." : parts.joined(separator: " ")
        }
        let failureText = failures.prefix(3)
            .map { "\($0.fileName): \($0.message)" }
            .joined(separator: "\n")
        let extra = failures.count > 3 ? "\n…and \(failures.count - 3) more." : ""
        return (parts.isEmpty ? "Nothing was imported." : parts.joined(separator: " "))
            + "\n\n" + failureText + extra
    }

    /// "Converted 2 from HTML, 1 from plain text." Formats are sorted by name so
    /// the sentence is stable rather than dictionary-ordered.
    private var conversionSentence: String {
        let clauses = converted
            .sorted { $0.key.displayName < $1.key.displayName }
            .map { "\($0.value.formatted()) from \($0.key.displayName)" }
        return "Converted \(clauses.joined(separator: ", ")) into readable downloads. The original file"
            + "\(converted.values.reduce(0, +) == 1 ? "" : "s") "
            + "\(converted.values.reduce(0, +) == 1 ? "was" : "were") kept."
    }

    mutating func record(_ outcome: UserEPUBImportOutcome, convertedFrom format: ImportedFileFormat? = nil) {
        switch outcome {
        case .imported:
            imported += 1
        case .restored:
            restored += 1
        case .duplicate:
            if format == nil { duplicates += 1 } else { updatedOriginals += 1 }
        }
        // Only fresh imports are included in the conversion count. A duplicate
        // can update the original while leaving the reading copy in place.
        if let format, case .imported = outcome {
            converted[format, default: 0] += 1
        }
    }

    mutating func recordFailure(fileName: String, message: String) {
        failures.append((fileName, message))
    }
}

private extension Error {
    var isUserCancellation: Bool {
        let error = self as NSError
        return error.domain == NSCocoaErrorDomain
            && error.code == CocoaError.Code.userCancelled.rawValue
    }
}
