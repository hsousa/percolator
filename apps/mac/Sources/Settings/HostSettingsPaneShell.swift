import SwiftUI

/// The frame shared by the host settings panes (Build queue, Session naming): a loading view while the host hasn't sent
/// its settings, else the pane's content rebuilt whenever the editor's `refreshToken` changes (controls snap back to the
/// host's values), the pane's accessibility id and the alert for the editor's error (its OK clears the message).
struct HostSettingsPaneShell<Content: View>: View {
    let paneID: String
    let loadingID: String
    let isLoading: Bool
    @Bindable var editor: HostSettingEditor
    @ViewBuilder let content: () -> Content

    var body: some View {
        Group {
            if isLoading {
                ProgressView("Loading…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityIdentifier(loadingID)
            } else {
                content().id(editor.refreshToken)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(paneID)
        .alert("Something went wrong", item: $editor.errorMessage) { _ in
            Button("OK") {}
        } message: { message in
            Text(message)
        }
    }
}
