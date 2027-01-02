import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// The repositories used with an agent, each with a checkbox (#1728), in place of the browser's folders. Add Project's Add
/// button adds the selected ones.
struct SuggestedRepositoriesView: View {
    let suggestions: SuggestedRepositories
    let hostName: String
    let idPrefix: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(SuggestedRepositoriesText.title(suggestions.repositories, name: suggestions.providerName))
                .fontWeight(.semibold)
                .lineLimit(2)
                .padding(.horizontal, Spacing.m)
                .padding(.vertical, Spacing.s)
                .accessibilityIdentifier("\(idPrefix)-used-title")
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Spacing.m) {
                    ForEach(suggestions.repositories, id: \.path, content: row)
                    if suggestions.hasUnchecked { unchecked }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Spacing.m)
            }
            .overlay {
                if suggestions.repositories.isEmpty, !suggestions.hasUnchecked {
                    ContentUnavailableView(paletteText("No Other Repositories"), systemImage: "clock").emptyStateFill()
                }
            }
        }
    }

    private func row(_ repository: UsedRepository) -> some View {
        let path = HostBrowserModel.displayPath(repository.path, home: suggestions.home)
        let detail = SuggestedRepositoriesText.detail(repository, now: .now, name: suggestions.providerName)
        return Toggle(isOn: Binding(get: { suggestions.isSelected(repository) }, set: { suggestions.select(repository, $0) })) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: repository.name).lineLimit(1).truncationMode(.middle)
                Group {
                    Text(verbatim: path).lineLimit(1).truncationMode(.middle)
                    Text(verbatim: detail)
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .viewedToggleStyle(layout: .standard)
        .accessibilityLabel(Text(verbatim: "\(repository.name), \(path), \(detail)"))
        .accessibilityIdentifier("\(idPrefix)-used-\(repository.path)")
    }

    private var unchecked: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            Text(SuggestedRepositoriesText.unchecked(hostName: hostName))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("\(idPrefix)-used-unchecked")
            HStack(spacing: Spacing.s) {
                Button(paletteText("Look There Too")) { Task { await suggestions.lookInGuarded() } }
                    .linkButtonStyle()
                    .disabled(suggestions.isLooking)
                    .accessibilityIdentifier("\(idPrefix)-used-look")
                if suggestions.isLooking { ProgressView().controlSize(.small) }
            }
        }
    }
}
