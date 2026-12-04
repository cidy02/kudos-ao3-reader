import SwiftData
import SwiftUI

struct ExternalImportResultView: View {
    let notice: ExternalFileImport.Notice
    let onDone: () -> Void
    let onRead: (ExternalImportReaderRequest) -> Void

    @Environment(\.modelContext) private var context
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(PrivacyGate.self) private var gate
    @Environment(ThemeManager.self) private var theme
    @AppStorage("hideMatureContent") private var hideMature = true
    @AppStorage("matureContentMode") private var mode: MaturePrivacyMode = .obscure

    private var work: SavedWork? {
        guard let id = notice.workID else { return nil }
        var descriptor = FetchDescriptor<SavedWork>(predicate: #Predicate { $0.id == id && !$0.isPendingDeletion })
        descriptor.fetchLimit = 1
        return (try? context.fetch(descriptor))?.first
    }

    private func concealed(_ work: SavedWork) -> Bool {
        gate.isConcealed(work, enabled: hideMature) || needsUnratedFileCover(work)
    }

    private func needsUnratedFileCover(_ work: SavedWork) -> Bool {
        hideMature && PrivacyGate.isBlankRating(work.rating) && !gate.isRevealed(work)
    }

    var body: some View {
        let work = work
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 12) {
                    if notice.workID != nil {
                        Image(systemName: "checkmark.circle")
                            .font(.largeTitle)
                            .foregroundStyle(theme.appTheme.statusSuccessColor)
                            .accessibilityHidden(true)
                    }
                    Text(notice.title)
                        .font(.title3.bold())
                        .accessibilityAddTraits(.isHeader)
                    Text(notice.message)
                        .font(.subheadline)
                        .foregroundStyle(.secondaryInk)
                    if let work { importedRow(work) }
                }
                .multilineTextAlignment(.center)
                .padding(20)
            }
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(spacing: 10) { actions(work) }
                } else {
                    HStack(spacing: 10) { actions(work) }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .appThemedScroll()
        .presentationDetents(dynamicTypeSize.isAccessibilitySize ? [.large] : [.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func importedRow(_ work: SavedWork) -> some View {
        Group {
            if needsUnratedFileCover(work) || gate.isHidden(work, enabled: hideMature, mode: mode) {
                ConcealedMatureWorkView(reveal: { gate.reveal(work) }, isRow: true)
                    .padding(12)
            } else {
                SensitiveWorkRow(
                    work: work, showsSeparator: false, contentInsets: EdgeInsets(
                        top: 10, leading: 12, bottom: 10, trailing: 12
                    ), onOpen: { readNow(work) }
                )
                .environment(\.ao3AuthorNavigationEnabled, false)
                .environment(\.workTagSearchEnabled, false)
            }
        }
        .multilineTextAlignment(.leading)
        .background(theme.appTheme.cardBackdrop, in: .rect(cornerRadius: SubjectMetrics.cornerRadius))
    }

    @ViewBuilder
    private func actions(_ work: SavedWork?) -> some View {
        Button(action: onDone) {
            Text("Done").frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.bordered)
        if let work, !concealed(work) {
            Button {
                readNow(work)
            } label: {
                Text("Read Now").frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .accentFill()
        }
    }

    private func readNow(_ work: SavedWork) {
        guard work.modelContext != nil, !work.isPendingDeletion, !concealed(work) else { return }
        onRead(ExternalImportReaderRequest(id: work.id, destination: .reader(work)))
    }
}

struct ExternalImportReaderRequest: Identifiable {
    let id: UUID
    let destination: LocalWorkDestination
}
