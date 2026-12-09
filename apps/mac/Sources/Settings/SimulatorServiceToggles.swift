import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The simulator service rows (#1323) for Settings > Build Queue (host defaults) and a project's settings (overrides):
/// one toggle per group, its subgroups behind a disclosure, each with its effect, memory, where its value comes from and
/// Reset. Ids: `sim-service-<id>` (toggle), `-origin`, `-reset`, `-subgroups`. Rows come from `SimulatorServicesPresentation`.
struct SimulatorServiceToggles: View {
    let groups: [SimulatorServicesPresentation.Group]
    let editable: Bool
    let resetTitle: String
    let set: (String, Bool) -> Void
    let reset: (String) -> Void
    @State private var expanded: Set<String> = []

    var body: some View {
        ForEach(groups) { group in
            row(group.row)
            if !group.subgroups.isEmpty {
                DisclosureGroup(isExpanded: Binding(
                    get: { expanded.contains(group.id) },
                    set: { open in if open { expanded.insert(group.id) } else { expanded.remove(group.id) } }
                )) {
                    ForEach(group.subgroups) { row($0) }
                } label: {
                    Text(verbatim: group.partsTitle)
                }
                .accessibilityIdentifier("\(group.row.accessibilityID)-subgroups")
            }
        }
    }

    private func row(_ row: SimulatorServicesPresentation.Row) -> some View {
        Toggle(isOn: Binding(get: { row.running }, set: { set(row.id, $0) })) {
            Text(verbatim: row.name)
        }
        .disabled(!editable)
        .accessibilityIdentifier(row.accessibilityID)
        .settingDetail {
            Text(verbatim: row.effect)
            // Keyed by its text: a grouped Form's accessibility copy would otherwise keep the first value.
            Text(verbatim: row.facts)
                .accessibilityIdentifier("\(row.accessibilityID)-origin")
                .id(row.facts)
            ForEach(row.suggestions, id: \.self) { suggestion in
                Label(String(localized: "Suggested by \(suggestion)"), systemImage: "lightbulb")
            }
            if let drift = row.drift { Label(drift, systemImage: "exclamationmark.triangle") }
            if row.canReset {
                Button(resetTitle) { reset(row.id) }
                    .buttonStyle(.link)
                    .disabled(!editable)
                    .accessibilityIdentifier("\(row.accessibilityID)-reset")
            }
        }
    }
}
