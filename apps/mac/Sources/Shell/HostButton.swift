import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The host this window shows, at the top of the sidebar (#1580): its status and how many sessions wait on the other hosts.
/// Its popover switches hosts and holds New Space, the host's settings, Add Host and Manage Hosts.
struct HostRow: View {
    let scene: SceneModel
    let host: HostScope
    @Environment(AppModel.self) private var app
    @Environment(\.openSettings) private var openSettings
    @State private var showsPopover = false
    @State private var hovering = false

    static let height: CGFloat = 32

    var body: some View {
        if let model = HostButtonModel(hosts: app.hosts, selected: scene.selectedHost) {
            Button { showsPopover = true } label: { nameRow(model) }
                .buttonStyle(.plain)
                .onHover { hovering = $0 }
                .help("Switch host, or add a space")
                .accessibilityIdentifier("host-button")
                .accessibilityValue(model.title)
                .popover(isPresented: $showsPopover, arrowEdge: .bottom) { popover(model) }
                .padding(.horizontal, Spacing.m)
        }
    }

    /// New Space needs a connected daemon that knows spaces.
    private var offersNewSpace: Bool {
        !HostStateModel(host.connection).replacesContent && host.store.supportsSpaces
    }

    private func nameRow(_ model: HostButtonModel) -> some View {
        HStack(spacing: Spacing.m) {
            dot(model.dot)
            Text(verbatim: model.title).fontWeight(.semibold).lineLimit(1)
            Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary).accessibilityHidden(true)
            Spacer(minLength: 0)
            ActivityBadge(activity: HostActivity(waiting: model.badge.waiting))
                .help("Sessions waiting for you on other hosts")
        }
        .padding(.horizontal, Spacing.m)
        .frame(height: Self.height)
        .background(Color.primary.opacity(hovering || showsPopover ? 0.055 : 0), in: .rect(cornerRadius: 8))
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
            if offersNewSpace {
                Button("New Space…", systemImage: "square.stack") {
                    showsPopover = false
                    scene.spaceForm = SpaceFormRequest(mode: .create)
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("host-new-space")
                Divider().padding(.vertical, Spacing.xs)
            }
            Button("Host Settings…", systemImage: "gearshape") {
                showsPopover = false
                app.settingsHost = scene.selectedHost
                app.settingsTab = .accounts
                openSettings()
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("host-settings")
            Button("Add Host…", systemImage: "plus") {
                showsPopover = false
                scene.showsAddHost = true
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("host-add")
            Button("Manage Hosts…", systemImage: "desktopcomputer") {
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
