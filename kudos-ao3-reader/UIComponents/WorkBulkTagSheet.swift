import SwiftData
import SwiftUI

/// Apply or remove your own tags across a whole selection — artboard 1af, whose
/// build note lists Tag alongside Download, Add to queue and Remove as the four
/// bulk actions that "need to accept a set rather than one work".
///
/// Tagging one work already existed, in Work Detail's My copy sheet. This is the
/// same local `SavedWork.tags` relationship applied to many, so nothing here
/// touches AO3.
///
/// A tag is shown in one of three states across the selection — on every work,
/// on some, or on none — because a bulk toggle that cannot say "some" forces the
/// reader to guess what a tap will do to the works they cannot see.
struct WorkBulkTagSheet: View {
    let works: [SavedWork]

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    private var privacy = WorkPresentationPrivacy()
    @Query(sort: \Tag.name) private var allTags: [Tag]
    @State private var newTagName = ""

    private enum Coverage {
        case all, some, none
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        TextField("New tag", text: $newTagName)
                            .onSubmit(addTypedTag)
                        Button("Add", action: addTypedTag)
                            .buttonStyle(.borderless)
                            .disabled(trimmedNewTag.isEmpty)
                    }
                } footer: {
                    Text(works.count == 1
                        ? "Your changes apply to the selected work."
                        : "Your changes apply to all \(works.count) selected works.")
                }
                .appThemedRows()

                if allTags.isEmpty {
                    Section {
                        Text("You have no tags yet. Add one above to organize your Library.")
                            .foregroundStyle(.secondaryInk)
                    }
                    .appThemedRows()
                } else {
                    Section("Your tags") {
                        ForEach(allTags) { tag in
                            row(for: tag)
                        }
                    }
                    .appThemedRows()
                }
            }
            .appThemedScroll()
            .navigationTitle("Tag")
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
        .workPrivacyBoundary(.works(works, twins: []), onConceal: { dismiss() })
        #if os(iOS)
            .modifier(ScopeSurfaceAccent())
        #endif
    }

    private func row(for tag: Tag) -> some View {
        let tagged = works.count(where: { $0.tags.contains(where: { $0.id == tag.id }) })
        let coverage = coverage(tagged: tagged)
        let detail = BrowseBoardCopy.tagCoverage(tagged: tagged, selected: works.count)
        return Button {
            toggle(tag)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: symbol(for: coverage))
                    .foregroundStyle(coverage == .none ? AnyShapeStyle(.secondaryInk) : AnyShapeStyle(.tint))
                VStack(alignment: .leading, spacing: 2) {
                    Text(tag.name)
                        .foregroundStyle(.primary)
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(.secondaryInk)
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tag.name)
        .accessibilityValue(detail)
    }

    private func symbol(for coverage: Coverage) -> String {
        switch coverage {
        case .all: "checkmark.circle.fill"
        case .some: "minus.circle.fill"
        case .none: "circle"
        }
    }

    private func coverage(tagged: Int) -> Coverage {
        if tagged == 0 { return .none }
        return tagged == works.count ? .all : .some
    }

    /// "Some" applies to the rest rather than clearing, which is the direction
    /// that cannot lose a tag the reader already put on a work.
    private func toggle(_ tag: Tag) {
        guard !works.isEmpty, privacy.allows(.works(works, twins: [])) else { return }
        let coverage = coverage(tagged: works.count { work in work.tags.contains { $0.id == tag.id } })
        if coverage == .all {
            for work in works {
                work.tags.removeAll { $0.id == tag.id }
                work.markModified()
            }
        } else {
            for work in works where !work.tags.contains(where: { $0.id == tag.id }) {
                work.tags.append(tag)
                work.markModified()
            }
        }
        context.saveBestEffort(reason: "Saving bulk tag change failed")
    }

    private var trimmedNewTag: String {
        newTagName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func addTypedTag() {
        let name = trimmedNewTag
        guard !name.isEmpty, !works.isEmpty, privacy.allows(.works(works, twins: [])) else { return }
        // Reuse an existing tag with the same name rather than creating a second
        // one: two tags reading identically would split the Library filter.
        let tag = allTags.first { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }
            ?? {
                let created = Tag(name: name)
                context.insert(created)
                return created
            }()
        for work in works where !work.tags.contains(where: { $0.id == tag.id }) {
            work.tags.append(tag)
            work.markModified()
        }
        context.saveBestEffort(reason: "Saving new tag failed")
        newTagName = ""
    }
}
