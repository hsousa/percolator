import SwiftUI

struct JumpToLatestPill: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label { Text("Jump to latest", bundle: .module) } icon: { Image(systemName: "arrow.down") }
        }
        .buttonStyle(.borderedProminent).controlSize(.small).clipShape(.capsule)
        .accessibilityIdentifier("jump-to-latest")
    }
}
