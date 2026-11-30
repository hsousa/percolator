import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

struct SettingsSheet: View {
    let hosts: HostsStore
    let flavor: AppFlavor
    /// Push (#1128): its settings show under Notifications; it holds the permission state too.
    let push: IOSPush?
    /// The section to show first (`IOSSettingsSection`: a palette Settings row, #1082); nil = the top.
    var section: IOSSettingsSection?
    /// `-UITesting`: no system notification state (the UI-test simulator's centre never answers, #105): shown as
    /// not determined, as the Mac shows its Null center.
    var isUITesting = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var notificationPermission: NotificationPermission?

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                form
                    .onAppear { if let section { proxy.scrollTo(section, anchor: .top) } }
                    .task { await refreshNotificationPermission() }
                    .onChange(of: scenePhase) { _, phase in
                        if phase == .active { Task { await refreshNotificationPermission() } }
                    }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(role: .confirm) { dismiss() }
                        .accessibilityIdentifier("settings.done")
                }
            }
        }
    }

    private func refreshNotificationPermission() async {
        if let push {
            await push.refreshPermission()
            notificationPermission = push.permission
        } else {
            notificationPermission = isUITesting ? .notDetermined : await NotificationPermissionSection.read()
        }
    }

    private var form: some View {
        Form {
            Section("Hosts") {
                LabeledContent("Paired Hosts", value: hosts.hosts.isEmpty ? "None" : "\(hosts.hosts.count)")
                    // On a row, not the `Section`: the scroll target of a palette Settings row.
                    .id(IOSSettingsSection.hosts)
            }
            NotificationPermissionSection(permission: notificationPermission, refresh: refreshNotificationPermission)
            if let push { PushSettingsSection(push: push, hosts: hosts) }
            Section {
                LabeledContent("Version", value: AppVersion.main().display)
                    .id(IOSSettingsSection.about)
                LabeledContent("Build", value: flavor.build.rawValue)
                LabeledContent("Protocol", value: "\(ProtocolVersion.current)")
            } header: {
                Text("About")
            } footer: {
                Text("Pairs with hosts running \(flavor.macAppName) at protocol \(ProtocolVersion.current).")
            }
        }
    }
}
