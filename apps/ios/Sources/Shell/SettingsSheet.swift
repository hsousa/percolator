import PercolatorClient
import PercolatorProtocol
import SwiftUI

struct SettingsSheet: View {
    let hosts: HostsStore
    let flavor: AppFlavor
    /// The section to show first (`IOSSettingsSection`: a palette Settings row, #1082); nil = the top.
    var section: IOSSettingsSection?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                form
                    .onAppear { if let section { proxy.scrollTo(section, anchor: .top) } }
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

    private var form: some View {
        Form {
            Section("Hosts") {
                LabeledContent("Paired Hosts", value: hosts.hosts.isEmpty ? "None" : "\(hosts.hosts.count)")
                    // On a row, not the `Section`: the scroll target of a palette Settings row.
                    .id(IOSSettingsSection.hosts)
            }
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
