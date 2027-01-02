import SwiftUI

/// 1ad's All / WIP pills, each with its count (`completionPillCounts`), for the
/// front of Reading Now's filter rail on Home and in Library. Neither is
/// selected while the panel has set Complete.
struct LibraryCompletionPills: View {
    @Environment(PrivacyGate.self) private var gate
    @AppStorage("hideMatureContent") private var hideMature = true

    @Binding var filters: LibraryFilters
    let works: [SavedWork]
    var safeFilters: LibraryFilters?

    var body: some View {
        let selection = safeFilters ?? filters.keepingUncoveredWorkFacets(in: works, gate: gate, hideMature: hideMature)
        let counts = selection.completionPillCounts(in: works, gate: gate, hideMature: hideMature)
        // The rail's own spacing. A stack, so the two share one glide.
        HStack(spacing: 7) {
            pill("All \(counts.all)", .any)
            pill("WIP \(counts.wip)", .inProgress)
        }
        .pillGlideRow(selection: filters.completion)
    }

    private func pill(_ text: String, _ completion: AO3SearchFilters.Completion) -> some View {
        let isSelected = filters.completion == completion
        return Button {
            filters.completion = completion
        } label: {
            LibraryGlidePill(text: text, isSelected: isSelected)
        }
        .buttonStyle(.plain)
        .pillHitTarget()
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}
