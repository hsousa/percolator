import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Settings > Remote's push routing (#1127), under Devices: how long without input on every Mac before the host's
/// phones get pushes (`push.awayAfterMinutes`) and whether a locked screen is away at once (`push.lockCountsAsAway`).
/// Hidden until the host publishes them. Ids `remote-push-away-after`, `remote-push-lock-away`, `remote-push-away-error`.
struct PushAwaySection: View {
    let host: HostScope
    @Environment(\.hostPaneReadOnly) private var readOnly
    @State private var editor: HostSettingEditor

    init(host: HostScope) {
        self.host = host
        let store = host.store
        _editor = State(initialValue: HostSettingEditor { key, value in try await store.setHostSetting(key, value) })
    }

    var body: some View {
        if let settings = host.store.hostSettings, let minutes = settings.pushAwayAfterMinutes {
            Section {
                Picker(PushAwayPresentation.awayAfterTitle(), selection: Binding(
                    get: { minutes }, set: { new in write(HostSettingKey.pushAwayAfterMinutes, .int(new)) })) {
                    ForEach(PushAwayPresentation.choices(current: minutes), id: \.self) { choice in
                        Text(PushAwayPresentation.minutesTitle(choice)).tag(choice)
                    }
                }
                .accessibilityIdentifier("remote-push-away-after")
                Toggle(PushAwayPresentation.lockTitle(), isOn: Binding(
                    get: { settings.pushLockCountsAsAway ?? PushAwayRules.defaultLockCountsAsAway },
                    set: { new in write(HostSettingKey.pushLockCountsAsAway, .bool(new)) }))
                    .accessibilityIdentifier("remote-push-lock-away")
            } header: {
                Text("Phone Notifications")
            } footer: {
                VStack(alignment: .leading, spacing: Spacing.xs) {
                    Text(PushAwayPresentation.footer())
                    if let message = editor.errorMessage {
                        Text(verbatim: message)
                            .foregroundStyle(.statusError)
                            .accessibilityIdentifier("remote-push-away-error")
                    }
                }
            }
            .disabled(readOnly)
            .id(editor.refreshToken)
        }
    }

    private func write(_ key: String, _ value: HostSettingValue) {
        let editor = editor, readOnly = readOnly
        Task { await editor.set(key, value, readOnly: readOnly) }
    }
}
