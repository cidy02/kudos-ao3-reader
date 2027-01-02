import SwiftData
import SwiftUI

/// The + on Home and Library: one short menu of the ways to add something.
enum LibraryAddAction: CaseIterable, Identifiable {
    case newCollection
    case newQueue
    case importFiles

    var id: Self { self }

    var title: String {
        switch self {
        case .newCollection: "New Collection"
        case .newQueue: "New Queue"
        case .importFiles: "Import Files…"
        }
    }

    var systemImage: String {
        switch self {
        case .newCollection: "rectangle.stack.badge.plus"
        case .newQueue: "text.badge.plus"
        case .importFiles: "square.and.arrow.down"
        }
    }

    /// Home leads with New Queue, which its + made before; Library with New Collection.
    static func menuOrder(queueFirst: Bool) -> [Self] {
        queueFirst ? [.newQueue, .newCollection, .importFiles] : [.newCollection, .newQueue, .importFiles]
    }
}

struct LibraryAddMenu: View {
    var queueFirst: Bool
    var isImporting: Bool
    var perform: (LibraryAddAction) -> Void

    var body: some View {
        Menu {
            ForEach(LibraryAddAction.menuOrder(queueFirst: queueFirst)) { action in
                Button(action.title, systemImage: action.systemImage) {
                    perform(action)
                }
                .disabled(action == .importFiles && isImporting)
                // The items read as plain commands; the + itself keeps the accent.
                .tint(Color.primary)
            }
        } label: {
            if isImporting {
                ProgressView()
                    .accessibilityLabel("Importing files")
            } else {
                Label("Add", systemImage: "plus")
                    .labelStyle(.iconOnly)
            }
        }
    }
}

/// Saving a queue made from the New Queue sheet, for every host of that sheet.
enum NewQueueSaving {
    /// False means the queue did not save: the sheet stays open and says so.
    static func create(
        named name: String,
        hue: Double?,
        options: NewQueueOptions,
        in context: ModelContext
    ) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        _ = ReadingQueueService.createQueue(
            id: options.draftID,
            named: trimmed,
            hue: hue,
            colorHex: options.colorHex,
            keepsWorksOffline: options.keepsWorksOffline,
            seededFrom: options.seed,
            tagNames: options.tagNames,
            seedWorkIDs: options.seedWorkIDs,
            smartRulesJSON: options.isSmart ? options.smartRulesJSON : nil,
            in: context
        )
        // `createQueue` saved best-effort; this asks whether that stuck (a no-op when it
        // did). Unsaved, the half-made queue is dropped so a second Create can't make two.
        guard context.saveBestEffort(reason: "Saving reading queue failed") else {
            context.rollback()
            return false
        }
        return true
    }
}

extension View {
    /// The New Queue sheet for a screen that has no queue sheet of its own.
    func newQueueSheet(_ ask: Binding<SheetAsk>) -> some View {
        modifier(NewQueueSheetModifier(ask: ask))
    }
}

private struct NewQueueSheetModifier: ViewModifier {
    @Binding var ask: SheetAsk
    @Environment(\.modelContext) private var context
    @State private var name = ""
    @State private var hue: Double?

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $ask.isPresented, onDismiss: clear) {
                NewReadingQueueSheet(
                    name: $name,
                    hue: $hue,
                    onCreate: create,
                    onCancel: { ask.isPresented = false }
                )
                .sheetOriginDestination(ask.origin)
            }
    }

    private func create(_ options: NewQueueOptions) -> Bool {
        guard NewQueueSaving.create(named: name, hue: hue, options: options, in: context) else { return false }
        ask.isPresented = false
        return true
    }

    private func clear() {
        name = ""
        hue = nil
    }
}
