import PercolatorClient
import SwiftUI

/// A session's place in the build/test queue (`SlotChipPresentation`): `Queued · 2nd` or `Running · 3m`, the full text
/// as help. Quiet in both states (secondary text and fill; only "waiting on you" is loud): the symbol tells running
/// from queued. Never a status colour. Re-reads the clock every 30 s.
/// A label, not a button: inside a row that combines its children (`SessionRow`) its label joins the row's.
struct SlotChip: View {
    let status: SlotStatus

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            chip(SlotChipPresentation(status: status, now: context.date))
        }
    }

    private func chip(_ presentation: SlotChipPresentation) -> some View {
        HStack(spacing: Spacing.xs) {
            Image(systemName: presentation.symbol)
            Text(verbatim: presentation.text).monospacedDigit().lineLimit(1)
        }
        .font(.caption.weight(.medium))
        .padding(.horizontal, Spacing.s)
        .padding(.vertical, 1)
        .background(Color.secondary.opacity(0.12), in: .capsule)
        .foregroundStyle(.secondary)
        .help(presentation.label)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(presentation.label)
        .accessibilityIdentifier("session-slot")
    }
}
