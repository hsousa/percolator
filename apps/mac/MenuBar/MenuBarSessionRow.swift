import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// One waiting or running session (#210): project tile, "<project> · <session>", the meta line, a status glyph.
/// A button that opens the session in the app. Id `menu-bar-row-<session id>`; its label is name, state and meta.
struct MenuBarSessionRow: View {
    let label: String
    let parts: (project: String, session: String?)
    let presentation: MenuBarRowPresentation
    let icon: PercolatorUI.ProjectIcon
    let tint: String?
    let action: () -> Void
    let id: SessionID

    var body: some View {
        Button(action: action) {
            RowContent(parts: parts, presentation: presentation, icon: icon, tint: tint)
        }
        .buttonStyle(.menuRow)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(presentation.accessibilityLabel(name: label))
        .accessibilityIdentifier("menu-bar-row-\(id.description)")
    }
}

private struct RowContent: View {
    let parts: (project: String, session: String?)
    let presentation: MenuBarRowPresentation
    let icon: PercolatorUI.ProjectIcon
    let tint: String?

    var body: some View {
        HStack(spacing: Spacing.m) {
            ProjectTile(icon: icon, tint: tint)
                .scaleEffect(0.8)
                .frame(width: 24, height: 24)
            VStack(alignment: .leading, spacing: 0) {
                Text("\(Text(parts.project))\(Text(parts.session.map { " · \($0)" } ?? "").foregroundStyle(.menuSecondary))")
                    .lineLimit(1)
                Text(presentation.meta).font(.caption).lineLimit(1)
                    .foregroundStyle(.menuSecondary)
            }
            Spacer(minLength: Spacing.s)
            glyph
        }
    }

    @ViewBuilder private var glyph: some View {
        switch presentation.status {
        case .waiting:
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(.menuTint(.orange))
        case .running:
            ProgressView().controlSize(.mini).scaleEffect(0.8).frame(width: 14, height: 14)
        }
    }
}
