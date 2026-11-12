import PercolatorClient
import PercolatorProtocol
import SwiftUI

struct SettingsSheet: View {
    let hosts: HostsStore
    let flavor: AppFlavor
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Hosts") {
                    LabeledContent("Paired Hosts", value: hosts.hosts.isEmpty ? "None" : "\(hosts.hosts.count)")
                }
                Section {
                    LabeledContent("Version", value: AppVersion.main().display)
                    LabeledContent("Build", value: flavor.build.rawValue)
                    LabeledContent("Protocol", value: "\(ProtocolVersion.current)")
                } header: {
                    Text("About")
                } footer: {
                    Text("Pairs with hosts running \(flavor.macAppName) at protocol \(ProtocolVersion.current).")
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
}
