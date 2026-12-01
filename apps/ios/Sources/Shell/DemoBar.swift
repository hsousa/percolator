import PercolatorUI
import SwiftUI

/// Above the bottom bar while the demo host is up (#485): says this is a demo with a made-up host and leads back to
/// pairing.
struct DemoBar: View {
    let pair: () -> Void

    var body: some View {
        HStack(spacing: Spacing.m) {
            Image(systemName: "sparkles")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("Demo with a made-up host")
                .font(.subheadline.weight(.medium))
            Spacer(minLength: Spacing.s)
            Button("Pair a Host", action: pair)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .accessibilityIdentifier("demo.pair")
        }
        .padding(.horizontal, Spacing.l)
        .padding(.vertical, Spacing.s)
        .background(.bar)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("demo.bar")
    }
}
