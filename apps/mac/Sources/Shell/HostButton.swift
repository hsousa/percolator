import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// A host's connection at a glance (the host button and its popover rows).
enum StatusDot: Equatable, Sendable {
    case connected, connecting, offline
    /// The person has to act (approve, re-trust, update) or look (a duplicate host id).
    case attention

    var color: Color {
        switch self {
        case .connected: .green
        case .connecting: .secondary
        case .offline: .gray
        case .attention: .statusWaiting
        }
    }

    var label: String {
        switch self {
        case .connected: String(localized: "Connected")
        case .connecting: String(localized: "Connecting")
        case .offline: String(localized: "Offline")
        case .attention: String(localized: "Needs attention")
        }
    }
}

/// What the sidebar's host button and its popover show: the selected host, the other hosts' activity, a row per host.
@MainActor
struct HostButtonModel {
    struct Row: Identifiable, Equatable {
        let ref: HostRef
        let name: String
        let dot: StatusDot
        let waiting: Int
        let unread: Int
        /// Why the host isn't simply connected (nil when it is).
        let caption: String?
        let isSelected: Bool
        var id: HostRef { ref }
    }

    /// The only place the rule lives: every call site asks this. Always shown once there is a host (This Mac alone
    /// included: its popover then lists This Mac, Add Host… and Manage Hosts…).
    static func showsHostButton(hostCount: Int) -> Bool { hostCount >= 1 }

    let isVisible: Bool
    let title: String
    let dot: StatusDot
    /// Waiting and unread sessions on every host but the selected one.
    let badge: HostActivity
    let rows: [Row]

    /// `selected` is the window's host; one that is no longer known reads as This Mac (as the window falls back).
    init(hosts: HostsStore, selected: HostRef) {
        let shown = hosts.connection(for: selected) ?? hosts.local! // the Mac app always has This Mac
        isVisible = Self.showsHostButton(hostCount: hosts.hosts.count)
        title = shown.name
        dot = Self.dot(for: Self.state(of: shown))
        badge = hosts.activity(excluding: shown.ref)
        rows = hosts.hosts.map { connection in
            let state = Self.state(of: connection)
            let activity = connection.activity
            return Row(
                ref: connection.ref, name: connection.name, dot: Self.dot(for: state), waiting: activity.waiting,
                unread: activity.unread, caption: Self.caption(for: state), isSelected: connection.ref == shown.ref
            )
        }
    }

    /// Every host (This Mac included) through the same mapping as the state view.
    private static func state(of connection: HostConnection) -> HostStateModel {
        HostStateModel.make(
            status: connection.status, connection: connection.store.connection, name: connection.name,
            hostIDConflict: connection.hostIDConflict
        )
    }

    static func dot(for state: HostStateModel) -> StatusDot {
        switch state {
        case .none: .connected
        case .offline(let attempt, _): attempt == 0 ? .connecting : .offline
        case .awaitingApproval, .pairingDenied, .pairingExpired, .hostKeyChanged, .notAuthorized, .versionMismatch,
             .codeMismatch, .hostIDConflict: .attention
        }
    }

    // Exhaustive, one case per state: a lookup, not branching.
    static func caption(for state: HostStateModel) -> String? {
        switch state {
        case .none: nil
        case .offline(0, _): String(localized: "connecting…")
        case .offline: String(localized: "offline")
        case .awaitingApproval: String(localized: "awaiting approval")
        case .pairingDenied: String(localized: "pairing denied")
        case .pairingExpired: String(localized: "pairing expired")
        case .hostKeyChanged: String(localized: "identity changed")
        case .notAuthorized: String(localized: "not authorized")
        case .versionMismatch: String(localized: "needs an update")
        case .codeMismatch: String(localized: "codes didn't match")
        case .hostIDConflict: String(localized: "duplicate host id")
        }
    }
}

/// The host row at the bottom of the sidebar footer: the host this window shows, its status and the other hosts'
/// activity (the name area opens a popover to switch hosts or manage them), plus add-host and host-settings buttons.
struct HostFooterRow: View {
    let scene: SceneModel
    @Environment(AppModel.self) private var app
    @Environment(\.openSettings) private var openSettings
    @State private var showsPopover = false

    var body: some View {
        let model = HostButtonModel(hosts: app.hosts, selected: scene.selectedHost)
        if model.isVisible {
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
