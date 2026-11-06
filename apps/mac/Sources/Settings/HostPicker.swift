import PercolatorClient
import PercolatorUI
import SwiftUI

/// What the Settings host picker lists: This Mac and every remote with its connection dot and state caption, the
/// shown one checked. Same mapping as the host popover (`HostButtonModel`).
@MainActor
struct HostPickerModel {
    struct Row: Identifiable, Equatable {
        let ref: HostRef
        let name: String
        let dot: StatusDot
        let caption: String?
        let isSelected: Bool
        var id: HostRef { ref }
        /// `settings-host-<name>`, as the host popover's `host-row-<name>`. Names are not unique (only a duplicate URL is
        /// refused): two hosts with one name share the id, and a UI test's `firstMatch` takes the first.
        var accessibilityID: String { "settings-host-\(name)" }
    }

    let rows: [Row]

    /// The row the picker shows closed (nil only without hosts).
    var shown: Row? { rows.first(where: \.isSelected) ?? rows.first }

    /// `selected` is `AppModel.settingsHost` (nil = This Mac).
    init(hosts: HostsStore, selected: HostRef?) {
        let shownRef = selected ?? .local
        rows = hosts.hosts.map { connection in
            let state = HostStateModel(connection)
            return Row(
                ref: connection.ref, name: connection.name, dot: HostButtonModel.dot(for: state),
                caption: HostButtonModel.caption(for: state), isSelected: connection.ref == shownRef
            )
        }
    }
}

/// The first row of the Settings sidebar's Host group: a menu of hosts; the pick is remembered (`AppModel.settingsHost`).
struct HostPicker: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let model = HostPickerModel(hosts: app.hosts, selected: app.settingsHost)
        Menu {
            ForEach(model.rows) { row in
                Button {
                    app.settingsHost = row.ref
                } label: {
                    Text(verbatim: row.caption.map { "\(row.name) (\($0))" } ?? row.name)
                    if row.isSelected { Image(systemName: "checkmark") }
                }
                .accessibilityIdentifier(row.accessibilityID)
            }
        } label: {
            HStack(spacing: Spacing.m) {
                if let shown = model.shown {
                    Circle().fill(shown.dot.color).frame(width: 8, height: 8).accessibilityLabel(Text(shown.dot.label))
                    Text(verbatim: shown.name).fontWeight(.semibold).lineLimit(1)
                }
            }
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.visible)
        .fixedSize()
        .accessibilityLabel(Text("Host"))
        .accessibilityValue(Text(verbatim: model.shown?.name ?? ""))
        .accessibilityIdentifier("settings-host-picker")
    }
}
