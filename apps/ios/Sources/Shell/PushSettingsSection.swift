import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Settings ▸ Notifications, push part (#1128): master switch, the device's registration problem (APNs, relay), the kind
/// groups, and one row per host (mute + what the host made of the registration). The groups and host switches also
/// choose what notifies while the app is open (#438), so they show with push off too; the host's push state only with it on. Wording: PercolatorUI
/// `PushStatusPresentation`, `NotificationKindGroup.title`. Ids `settings.push.{enabled,problem,problem.action}`,
/// `settings.push.group.<group>`, `settings.push.host-<name>` (toggle, on = not muted), `settings.push.host-status-<name>`
/// (value = the state's title), `settings.push.host-action-<name>`.
struct PushSettingsSection: View {
    let push: IOSPush
    let hosts: HostsStore

    var body: some View {
        Section {
            Toggle("Push Notifications", isOn: Binding(get: { push.settings.value.enabled }, set: { push.setEnabled($0) }))
                .accessibilityIdentifier("settings.push.enabled")
            if let problem = push.deviceProblem {
                let shown = PushStatusPresentation(problem)
                statusText(shown)
                    .accessibilityIdentifier("settings.push.problem")
                if let title = shown.actionTitle {
                    Button(title) { push.perform(shown.action, hosts: hosts) }
                        .accessibilityIdentifier("settings.push.problem.action")
                }
            }
        } footer: {
            Text("Your hosts notify this iPhone while you're away, through an end-to-end encrypted relay.")
        }
        Section {
            ForEach(NotificationKindGroup.allCases, id: \.self) { group in
                Toggle(isOn: Binding(get: { push.settings.value.groups.contains(group) }, set: { push.settings.set(group, on: $0) })) {
                    VStack(alignment: .leading) {
                        Text(group.title())
                        Text(group.detail()).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .accessibilityIdentifier("settings.push.group.\(group.rawValue)")
            }
        } header: {
            Text("Notify Me About")
        } footer: {
            Text("Also while Percolator is open, for sessions you aren't looking at.")
        }
        if !hosts.remotes.isEmpty {
            Section("Hosts") {
                ForEach(hosts.remotes, id: \.ref) { host in
                    hostRow(host)
                }
            }
        }
    }

    @ViewBuilder
    private func hostRow(_ host: HostConnection) -> some View {
        if let id = host.remote?.id {
            let shown = PushStatusPresentation(.host(host.store.pushState))
            Toggle(host.name, isOn: Binding(
                get: { !push.settings.value.mutedHosts.contains(id) }, set: { push.settings.setMuted(!$0, host: id) }))
                .accessibilityIdentifier("settings.push.host-\(host.name)")
            if push.settings.value.enabled {
                pushState(shown, host: host)
            }
        }
    }

    @ViewBuilder
    private func pushState(_ shown: PushStatusPresentation, host: HostConnection) -> some View {
        statusText(shown)
            .accessibilityIdentifier("settings.push.host-status-\(host.name)")
            .accessibilityValue(shown.title)
        if let title = shown.actionTitle {
            Button(title) { push.perform(shown.action, host: host, hosts: hosts) }
                .accessibilityIdentifier("settings.push.host-action-\(host.name)")
        }
    }

    private func statusText(_ shown: PushStatusPresentation) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            Text(shown.title)
                .foregroundStyle(shown.isProblem ? Color.statusWaiting : Color.secondary)
            if let detail = shown.detail {
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
    }
}
