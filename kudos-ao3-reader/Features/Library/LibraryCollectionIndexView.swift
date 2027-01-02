import Foundation
import SwiftUI

/// The full list behind the Library Collections shelf.
struct LibraryCollectionIndexView: View {
    let collections: [WorkCollection]
    let onNew: () -> Void

    @Environment(ThemeManager.self) private var themeManager
    @Environment(\.workCardTransitionNamespace) private var zoomNamespace
    /// This visit to the page, for its rows' zoom.
    @State private var page = UUID()
    /// Collections are found by name.
    @State private var search = ""

    private var shown: [WorkCollection] {
        collections.filter { LibrarySearch.matches(name: $0.name, query: search) }
    }

    var body: some View {
        List {
            if collections.isEmpty {
                ContentUnavailableView {
                    Label(BrowseBoardCopy.emptyCollections, systemImage: "square.stack")
                } description: {
                    Text(LibrarySectionKind.collections.emptyLine)
                } actions: {
                    Button("New Collection", action: onNew)
                        .buttonStyle(.kudosPrimary)
                }
                .bareListRow()
            } else {
                ForEach(shown) { collection in
                    let route = CollectionCardRoute(collection: collection, place: .collectionsIndex(page: page))
                    NavigationLink(value: route) {
                        LibraryCollectionIndexRow(collection: collection)
                            .collectionZoomSource(route)
                    }
                    .collectionCardMenu(collection)
                    .appThemedRows()
                }
            }
        }
        .listStyle(.plain)
        .appThemedScroll()
        .subjectScreenWash(title: "Collections", palette: themeManager.scopePalette, role: .content)
        .librarySearch($search, noMatches: !collections.isEmpty && shown.isEmpty)
        .toolbar {
            ActionToolbar(items: [
                AnyView(ToolbarIconButton(title: "New Collection", systemImage: "plus", action: onNew))
            ], firstItemZoom: zoomNamespace.map { ("newCollection", $0) })
        }
    }
}

private struct LibraryCollectionIndexRow: View {
    let collection: WorkCollection

    @AppStorage("hideMatureContent") private var hideMature = true
    @AppStorage("matureContentMode") private var matureMode: MaturePrivacyMode = .obscure
    @Environment(PrivacyGate.self) private var gate
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var layout: AnyLayout {
        dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 12))
    }

    private var detail: String {
        let updated = max(collection.lastModifiedAt, collection.lastMembershipChangedAt ?? collection.lastModifiedAt)
        let updatedLabel = Calendar.current.isDateInToday(updated)
            ? "updated today"
            : updated.formatted(.dateTime.month(.abbreviated).day())
        return BrowseBoardCopy.collectionRow(
            workCount: CollectionCard.displayedCount(
                for: collection.works,
                gate: gate,
                hideMature: hideMature,
                mode: matureMode
            ),
            showsOnHome: collection.showsOnHome,
            updatedLabel: updatedLabel
        )
    }

    /// The pile's covers behind the collection's own, as on Library: newest
    /// first, and never a blurred or hidden mature one.
    private var pileBacks: [SavedWork] {
        let listed = collection.works.filter { !$0.isPendingDeletion }.sorted { $0.dateAdded > $1.dateAdded }
        return Array(LibraryWorkSwipePrivacy.actionableWorks(listed, gate: gate, hideMature: hideMature)
            .prefix(CoverStackLayout.maxBacks))
    }

    var body: some View {
        layout {
            StackedWorkCover(
                kind: .collection,
                name: collection.name,
                identity: collection.id,
                hue: collection.hue,
                pickedHex: collection.colorHex,
                backs: pileBacks,
                size: CGSize(width: 56, height: 52)
            )
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(collection.name)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.secondaryInk)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 6)
        .frame(minHeight: 56)
        .accessibilityElement(children: .combine)
    }
}
