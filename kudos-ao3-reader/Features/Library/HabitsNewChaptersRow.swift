import SwiftUI

struct HabitsNewChaptersRow: View {
    let figure: InsightsActivityFigures.NewChapters
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 10))
        layout {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "sun.max")
                    .foregroundStyle(.secondaryInk)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text("New Chapters")
                        .font(.subheadline)
                    Text("Read after posting, median of \(figure.count)")
                        .font(.caption)
                        .foregroundStyle(.secondaryInk)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            let days = figure.medianDays.formatted(.number.precision(.fractionLength(0...1)))
            Text(figure.medianDays == 1 ? "\(days) day" : "\(days) days")
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }
}
