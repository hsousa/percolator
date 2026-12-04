import SwiftUI

/// The read-only line a client that can't control the daemon (iOS, #1248) shows while a drain holds new work
/// (`DaemonRestartPresentation.holdingNotice`): prompts sent now wait for the restart. A full-width bar for a safe-area
/// inset. Place it outside any container id: an id on the container replaces this one's (iOS `sessions.list`).
public struct DaemonHoldingNotice: View {
    let text: String

    public init(_ text: String) {
        self.text = text
    }

    public var body: some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "clock.arrow.circlepath")
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .padding(.horizontal, Spacing.l)
        .padding(.vertical, Spacing.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.bar)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("daemon-holding-notice")
    }
}
