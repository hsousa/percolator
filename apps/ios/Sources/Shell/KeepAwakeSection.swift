import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// A connected host's `host.keepAwake` (#714) on its settings page: the host doesn't idle-sleep while an agent works.
/// Shown while the host publishes it; words: PercolatorUI `KeepAwakePresentation`.
struct KeepAwakeSection: View {
    let host: HostConnection
    @State private var errorMessage: String?

    var body: some View {
        let settings = host.store.hostSettings
        if KeepAwakePresentation.isOffered(settings) {
            Section {
                Toggle(KeepAwakePresentation.title(), isOn: Binding(
                    get: { KeepAwakePresentation.isOn(settings) }, set: { write($0) }))
                    .accessibilityIdentifier("host-settings-keep-awake")
                if let errorMessage {
                    Text(verbatim: errorMessage)
                        .font(.footnote)
                        .foregroundStyle(Color.statusError)
                        .accessibilityIdentifier("host-settings-keep-awake-error")
                }
            } footer: {
                Text(verbatim: KeepAwakePresentation.detail())
            }
        }
    }

    private func write(_ on: Bool) {
        let store = host.store
        Task {
            do {
                try await store.setHostSetting(HostSettingKey.keepAwake, .bool(on))
                errorMessage = nil
            } catch {
                errorMessage = ErrorMessage.text(for: error)
            }
        }
    }
}
