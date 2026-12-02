import SwiftUI

/// Shared floating bottom confirmation pill (board `States-Feedback`).
/// Used by both queue quick-add (`QueueAddedToast`) and undoable removals/deletes
/// (`UndoToastOverlay`) so every ephemeral feedback pill keeps one layout and
/// accessibility contract.
struct ActionToast: View {
    struct ButtonItem: Identifiable {
        let id: String
        let title: String
        let action: () -> Void
    }

    let message: String
    var dotColor: Color?
    let buttons: [ButtonItem]

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let shape = RoundedRectangle(
            cornerRadius: dynamicTypeSize.isAccessibilitySize ? 20 : 100,
            style: .continuous
        )
        Group {
            // Accessibility branch: side-by-side message + buttons clip or wrap into
            // unreadable columns at AX sizes, so stack vertically above the pills.
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    messageView
                    Actions(buttons: buttons)
                }
            } else {
                HStack(spacing: 10) {
                    messageView
                    Actions(buttons: buttons)
                }
            }
        }
        .foregroundStyle(.white)
        .padding(.leading, 18)
        .padding(.trailing, dynamicTypeSize.isAccessibilitySize ? 18 : 8)
        .padding(.vertical, 8)
        .frame(minHeight: 52)
        .background(.black.opacity(0.86), in: shape)
        .overlay {
            shape.strokeBorder(.white.opacity(0.16), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.2), radius: 14, y: 6)
        .accessibilityElement(children: .contain)
    }

    private var messageView: some View {
        HStack(spacing: 10) {
            if let dotColor {
                Circle()
                    .fill(dotColor)
                    .frame(width: 10, height: 10)
                    .accessibilityHidden(true)
            }
            Text(message)
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    static func stacksActions(_ size: DynamicTypeSize) -> Bool { size.isAccessibilitySize }

    struct Actions: View {
        let buttons: [ButtonItem]
        @Environment(\.dynamicTypeSize) private var dynamicTypeSize

        var body: some View {
            let layout = ActionToast.stacksActions(dynamicTypeSize)
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                : AnyLayout(HStackLayout(spacing: 6))
            layout {
                ForEach(buttons) { item in
                    Button(action: item.action) {
                        Text(item.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(.white.opacity(0.18), in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .minimumHitTarget()
                    .accessibilityLabel(item.title)
                }
            }
        }
    }
}

/// Shared confirmation for a work added to a queue.
struct QueueAddedToast: View {
    let queue: ReadingQueue
    let change: () -> Void
    let undo: () -> Void

    @Environment(ThemeManager.self) private var themeManager

    var body: some View {
        ActionToast(
            message: "Added to \(queue.displayName)",
            dotColor: themeManager.appTheme.carouselQueueTint(hue: queue.displayHue, pickedHex: queue.colorHex),
            buttons: [
                ActionToast.ButtonItem(id: "undo", title: "Undo", action: undo),
                ActionToast.ButtonItem(id: "change", title: "Change", action: change)
            ]
        )
    }

    /// Its own view so it reads the dynamic type size where it is drawn (a property on the toast
    /// would read the toast's environment, which a test or a preview never sets).
    var actions: some View { Actions(change: change, undo: undo) }

    static func stacksActions(_ size: DynamicTypeSize) -> Bool { ActionToast.stacksActions(size) }

    struct Actions: View {
        let change: () -> Void
        let undo: () -> Void

        var body: some View {
            ActionToast.Actions(buttons: [
                ActionToast.ButtonItem(id: "undo", title: "Undo", action: undo),
                ActionToast.ButtonItem(id: "change", title: "Change", action: change)
            ])
        }
    }
}
