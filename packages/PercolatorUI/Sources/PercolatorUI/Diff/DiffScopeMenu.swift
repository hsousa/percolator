import PercolatorProtocol
import SwiftUI

/// The Diff tab's scope menu (#1154): Session, Uncommitted, then the session's commits (newest first), the current one
/// checked. Items come from `DiffScopeMenuModel`.
struct DiffScopeMenu: View {
    static let maxWidth: CGFloat = 240

    @Binding var choice: DiffScopeChoice
    let commits: [DiffCommit]
    let truncated: Bool
    let offersSession: Bool

    var body: some View {
        Menu {
            ForEach(DiffScopeMenuModel.items(commits: commits, truncated: truncated, offersSession: offersSession)) { item in
                if item.startsCommits { Divider() }
                Toggle(isOn: Binding(get: { choice == item.choice }, set: { if $0 { choice = item.choice } })) {
                    Text(verbatim: item.title)
                }
                .accessibilityIdentifier(DiffScopeMenuModel.identifier(for: item.choice))
            }
            if let note = DiffScopeMenuModel.truncationNote(truncated: truncated) {
                Text(verbatim: note)
            }
        } label: {
            Text(verbatim: DiffScopeMenuModel.title(for: choice, commits: commits))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        // A long commit subject is cut, never pushes the bar's counts out.
        .frame(maxWidth: Self.maxWidth, alignment: .leading)
        .help(Text("Choose what the diff shows", bundle: .module))
        .accessibilityIdentifier("diff-scope-menu")
    }
}
