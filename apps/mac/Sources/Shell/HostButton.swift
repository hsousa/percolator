import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The host row at the bottom of the sidebar footer: the host this window shows, its status and the other hosts'
/// activity (the name area opens a popover to switch hosts or manage them), plus add-host and host-settings buttons.
struct HostFooterRow: View {
    let scene: SceneModel
    @Environment(AppModel.self) private var app
    @Environment(\.openSettings) private var openSettings
    @State private var showsPopover = false

    var body: some View {
        if let model = HostButtonModel(hosts: app.hosts, selected: scene.selectedHost) {
            HStack(spacing: Spacing.s) {
                Button { showsPopover = true } label: { nameRow(model) }
                    .buttonStyle(.plain)
                    .help("Switch host")
                    .accessibilityIdentifier("host-button")
                    .accessibilityValue(model.title)
                    .popover(isPresented: $showsPopover, arrowEdge: .top) { popover(model) }
                Button("Add Host", systemImage: "plus") { scene.showsAddHost = true }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Add a host")
                    .accessibilityIdentifier("host-add-button")
                Button("Host Settings", systemImage: "gearshape") {
                    app.settingsHost = scene.selectedHost
                    app.settingsTab = .accounts
                    openSettings()
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Host settings")
                .accessibilityIdentifier("host-settings-button")
            }
            .padding(.horizontal, Spacing.l)
            .padding(.vertical, Spacing.m)
        }
    }

    private func nameRow(_ model: HostButtonModel) -> some View {
        HStack(spacing: Spacing.m) {
            dot(model.dot)
            Text(verbatim: model.title).fontWeight(.semibold).lineLimit(1)
            ActivityBadge(activity: model.badge)
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }

    private func popover(_ model: HostButtonModel) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            ForEach(model.rows) { row in
                Button {
                    scene.selectHost(row.ref)
                    showsPopover = false
                } label: {
                    rowLabel(row)
                }
                .buttonStyle(.plain)
                // The popover opens with its first row focused: its ring read as a selection ring around the current
                // host (the checkmark already marks that one).
                .focusEffectDisabled()
                .accessibilityIdentifier("host-row-\(row.name)")
                .accessibilityValue(row.isSelected ? "selected" : "")
            }
            Divider().padding(.vertical, Spacing.xs)
            Button("Add Host…", systemImage: "plus") {
                showsPopover = false
                scene.showsAddHost = true
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("host-add")
            Button("Manage Hosts…", systemImage: "gearshape") {
                showsPopover = false
                app.settingsTab = .hosts
                openSettings()
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("host-manage")
        }
        .padding(Spacing.l)
        .frame(minWidth: 240)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("host-popover")
    }

    private func rowLabel(_ row: HostButtonModel.Row) -> some View {
        HStack(spacing: Spacing.m) {
            dot(row.dot)
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: row.name).fontWeight(row.isSelected ? .semibold : .regular)
                if let caption = row.caption {
                    Text(caption).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: Spacing.l)
            ActivityBadge(activity: HostActivity(waiting: row.waiting, unread: row.unread))
            Image(systemName: "checkmark").opacity(row.isSelected ? 1 : 0).accessibilityHidden(!row.isSelected)
        }
        .padding(.vertical, Spacing.xs)
        .contentShape(Rectangle())
    }

    private func dot(_ dot: StatusDot) -> some View {
        Circle().fill(dot.color).frame(width: 8, height: 8).accessibilityLabel(Text(dot.label))
    }
}

/// Waiting (orange) and unread (tint) counts; nothing when both are zero.
private struct ActivityBadge: View {
    let activity: HostActivity

    var body: some View {
        HStack(spacing: Spacing.xs) {
            if activity.waiting > 0 {
                count(activity.waiting, color: .statusWaiting, label: "waiting")
            }
            if activity.unread > 0 {
                count(activity.unread, color: .accentColor, label: "unread")
            }
        }
    }

    private func count(_ value: Int, color: Color, label: String) -> some View {
        Text(verbatim: "\(value)")
            .font(.caption2.weight(.semibold).monospacedDigit())
            .foregroundStyle(.white)
            .padding(.horizontal, Spacing.s)
            .padding(.vertical, 1)
            .background(color, in: Capsule())
            .accessibilityLabel(Text("\(value) \(label)"))
    }
}
