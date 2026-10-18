import SwiftUI

/// Above an agent whose conversation runs in a terminal tab: the transcript below follows it read-only.
struct HandoffBanner: View {
    let onReturn: (() -> Void)?

    var body: some View {
        HStack(spacing: Spacing.m) {
            Image(systemName: "apple.terminal").foregroundStyle(.secondary)
            Text("Running in a terminal. This view follows it and is read-only.", bundle: .module)
            Spacer()
            if let onReturn {
                Button(action: onReturn) { Text("Return to Rendered", bundle: .module) }
                    .accessibilityIdentifier("handoff-return")
            }
        }
        .padding(.horizontal, Spacing.l)
        .padding(.vertical, Spacing.m)
        .background(.bar)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("handoff-banner")
    }
}
