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
        PopoverMenu(showsChecks: true) {
            ForEach(model.rows) { row in
                Button {
                    scene.selectHost(row.ref)
                    showsPopover = false
                } label: {
                    MenuRowLabel(Text(verbatim: row.name), detail: row.caption.map { Text($0) }, isChecked: row.isSelected) {
                        dot(row.dot)
                    } trailing: {
                        ActivityBadge(activity: HostActivity(waiting: row.waiting, unread: row.unread))
                    }
                }
                // The popover opens with its first row focused: its ring read as a selection ring around the current
                // host (the checkmark already marks that one).
                .focusEffectDisabled()
                .accessibilityIdentifier("host-row-\(row.name)")
                .accessibilityValue(row.isSelected ? "selected" : "")
            }
            MenuSeparator()
            if offersNewSpace {
                action("New Space…", systemImage: "square.stack", id: "host-new-space") {
                    scene.spaceForm = SpaceFormRequest(mode: .create)
                }
                MenuSeparator()
            }
            action("Host Settings…", systemImage: "gearshape", id: "host-settings") {
                app.settingsHost = scene.selectedHost
                app.settingsTab = .accounts
                openSettings()
            }
            action("Add Host…", systemImage: "plus", id: "host-add") { scene.showsAddHost = true }
            action("Manage Hosts…", systemImage: "desktopcomputer", id: "host-manage") {
                app.settingsTab = .hosts
                openSettings()
            }
        }
        .buttonStyle(.menuRow)
        .frame(minWidth: 240)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("host-popover")
    }

    private func action(_ title: LocalizedStringKey, systemImage: String, id: String, perform: @escaping () -> Void) -> some View {
        Button {
            showsPopover = false
            perform()
        } label: {
            MenuRowLabel(Text(title), systemImage: systemImage)
        }
        .accessibilityIdentifier(id)
    }

    private func dot(_ dot: StatusDot) -> some View {
        Circle().fill(dot.color).frame(width: 8, height: 8).accessibilityLabel(Text(dot.label))
    }
}

/// Waiting (orange) and unread (tint) counts; nothing when both are zero.
private struct ActivityBadge: View {
    let activity: HostActivity
    @Environment(\.menuRowHighlighted) private var highlighted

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
            // Inverted in a lit menu row: the unread badge is the accent colour itself.
            .foregroundStyle(highlighted ? color : .white)
            .padding(.horizontal, Spacing.s)
            .padding(.vertical, 1)
            .background(highlighted ? .white : color, in: Capsule())
            .accessibilityLabel(Text("\(value) \(label)"))
    }
}
