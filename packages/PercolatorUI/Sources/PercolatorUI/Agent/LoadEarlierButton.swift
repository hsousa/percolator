import SwiftUI

/// The top of a transcript whose older items are still on the daemon. Disabled while a page loads.
struct LoadEarlierButton: View {
    let isLoading: Bool
    let action: () -> Void

    var body: some View {
        HStack(spacing: Spacing.s) {
            Button(action: action) {
                Label { Text("Load earlier", bundle: .module) } icon: { Image(systemName: "arrow.up") }
            }
            .buttonStyle(.bordered).controlSize(.small)
            .disabled(isLoading)
            .accessibilityIdentifier("load-earlier")
            if isLoading { ProgressView().controlSize(.small) }
        }
        .frame(maxWidth: .infinity)
    }
}
