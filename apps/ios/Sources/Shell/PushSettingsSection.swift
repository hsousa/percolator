import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Settings ▸ Notifications, push part (#1128): master switch, the device's registration problem (APNs, relay), the kind
/// groups, and one row per host (mute + what the host made of the registration). The groups and host switches also
/// choose what notifies while the app is open (#438), so they show with push off too; the host's push state only with it on. Wording: PercolatorUI
/// `PushStatusPresentation`, `NotificationKindGroup.title`. Ids `settings.push.{enabled,problem,problem.action}`,
/// `settings.push.group.<group>`, `settings.push.host-<name>` (toggle, on = not muted), `settings.push.host-status-<name>`
/// (value = the state's title), `settings.push.host-action-<name>`; the host's away settings (#1127)
/// `settings.push.host-away-<name>`, `settings.push.host-lock-<name>`, `settings.push.host-away-error-<name>`; push
/// status (#1131): `settings.push.relay` (the relay registration), per host `settings.push.host-device-<name>` (what the
/// host holds for this phone, `PushDeliveryPresentation`), `settings.push.host-test-<name>` (Send Test Notification),
/// `settings.push.host-test-result-<name>`.
struct PushSettingsSection: View {
    let push: IOSPush
    let hosts: HostsStore
    @State private var pushTests = PushTestModel()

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
            } else if push.settings.value.enabled {
                let relay = PushDeliveryPresentation.relay(
                    registeredAt: push.registration.credentials?.registeredAt, isRegistering: push.registration.isRegistering)
                Text(relay.text)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("settings.push.relay")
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
            Section {
                ForEach(hosts.remotes, id: \.ref) { host in
                    hostRow(host)
                }
            } header: {
                Text("Hosts")
            } footer: {
                if push.settings.value.enabled { Text(PushAwayPresentation.footer()) }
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
                deviceState(host: host)
                PushAwayRows(host: host)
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

    /// What the host holds for this phone and how its last push went, and a test push (#1131). Shown while the host
    /// lists this device (connected).
    @ViewBuilder
    private func deviceState(host: HostConnection) -> some View {
        if let device = host.store.currentDevice {
            let shown = PushDeliveryPresentation(device.push)
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text(shown.title)
                    .foregroundStyle(shown.isProblem ? Color.statusWaitingText : Color.secondary)
                if let detail = shown.detail {
                    Text(detail).font(.footnote).foregroundStyle(.secondary)
                }
            }
            .font(.subheadline)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("settings.push.host-device-\(host.name)")
            if shown.canTest {
                let (model, store, id) = (pushTests, host.store, device.id)
                Button(pushTests.buttonTitle(for: id)) {
                    Task { await model.send(deviceID: id) { try await store.sendPushTest(deviceID: $0) } }
                }
                .disabled(pushTests.isSending(id))
                .accessibilityIdentifier("settings.push.host-test-\(host.name)")
                if let result = pushTests.result(for: id) {
                    Text(result.text)
                        .font(.footnote)
                        .foregroundStyle(result.isProblem ? Color.statusWaitingText : Color.secondary)
                        .accessibilityIdentifier("settings.push.host-test-result-\(host.name)")
                }
            }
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

/// One host's away settings (#1127, `push.awayAfterMinutes`, `push.lockCountsAsAway`): when its Macs count as left so
/// this phone gets pushes. Shown while the host publishes them (connected); words: PercolatorUI `PushAwayPresentation`.
private struct PushAwayRows: View {
    let host: HostConnection
    @State private var errorMessage: String?

    var body: some View {
        if let settings = host.store.hostSettings, let minutes = settings.pushAwayAfterMinutes {
            Picker(PushAwayPresentation.awayAfterTitle(), selection: Binding(
                get: { minutes }, set: { write(HostSettingKey.pushAwayAfterMinutes, .int($0)) })) {
                ForEach(PushAwayPresentation.choices(current: minutes), id: \.self) { choice in
                    Text(PushAwayPresentation.minutesTitle(choice)).tag(choice)
                }
            }
            .accessibilityIdentifier("settings.push.host-away-\(host.name)")
            Toggle(PushAwayPresentation.lockTitle(), isOn: Binding(
                get: { settings.pushLockCountsAsAway ?? PushAwayRules.defaultLockCountsAsAway },
                set: { write(HostSettingKey.pushLockCountsAsAway, .bool($0)) }))
                .accessibilityIdentifier("settings.push.host-lock-\(host.name)")
            if let errorMessage {
                Text(verbatim: errorMessage)
                    .font(.footnote)
                    .foregroundStyle(Color.statusError)
                    .accessibilityIdentifier("settings.push.host-away-error-\(host.name)")
            }
        }
    }

    private func write(_ key: String, _ value: HostSettingValue) {
        let store = host.store
        Task {
            do {
                try await store.setHostSetting(key, value)
                errorMessage = nil
            } catch {
                errorMessage = ErrorMessage.text(for: error)
            }
        }
    }
}
