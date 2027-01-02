import SwiftUI

/// The repositories in the folder picked, each with a checkbox, and the way to add the folder itself (#1727). In Add
/// Project's footer, whose Add button adds the selected ones.
struct RepositoryOfferView: View {
    let offer: RepositoryOffer
    let folder: String
    let isAdding: Bool
    let addFolder: @MainActor () -> Void

    /// More than this many scroll, so the folder list keeps its room.
    private static let maxUnscrolled = 8

    private var title: String { RepositoryOfferText.title(folder: folder, names: offer.names) }
    private var consequence: String { RepositoryOfferText.consequence(count: offer.names.count, isPartial: offer.isPartial) }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.s) {
                Image(systemName: "info.circle.fill").foregroundStyle(.tint)
                Text("\(Text(verbatim: title).fontWeight(.semibold)) \(Text(verbatim: consequence).foregroundStyle(.secondary))")
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            // One element with a spelled-out label, so its id and text are on the same one.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: "\(title) \(consequence)"))
            .accessibilityAddTraits(.isStaticText)
            .accessibilityIdentifier("palette-add-project-offer")
            if offer.names.count > Self.maxUnscrolled {
                ScrollView { checkboxes }.frame(height: 110)
            } else {
                checkboxes
            }
            HStack(spacing: Spacing.l) {
                Button(paletteText("Add the Folder as One Project"), action: addFolder)
                    .linkButtonStyle()
                    .accessibilityIdentifier("palette-add-project-as-one")
                if offer.names.count > 1 {
                    let selectsAll = offer.selected.count < offer.names.count
                    Button(selectsAll ? paletteText("Select All") : paletteText("Deselect All")) { offer.selectAll(selectsAll) }
                        .linkButtonStyle()
                        .accessibilityIdentifier("palette-add-project-offer-all")
                }
            }
        }
        .disabled(isAdding)
        .transition(.opacity)
    }

    private var checkboxes: some View {
        PanelWrap(spacing: Spacing.m) {
            ForEach(offer.names, id: \.self) { name in
                Toggle(isOn: Binding(get: { offer.isSelected(name) }, set: { offer.select(name, $0) })) {
                    Text(verbatim: name).lineLimit(1).truncationMode(.middle)
                }
                .viewedToggleStyle(layout: .standard)
                .accessibilityIdentifier("palette-add-project-offer-\(name)")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
