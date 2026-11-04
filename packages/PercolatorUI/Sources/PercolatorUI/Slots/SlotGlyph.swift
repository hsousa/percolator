import PercolatorClient
import SwiftUI

/// A session's place in the build/test queue as a bare symbol: hammer = running, hourglass = queued (`SlotChipPresentation`).
/// Quiet (secondary, never accent or a status colour) and independent of selection. The detail (`Queued · 2nd`,
/// `Running · 3m`) lives in the row's help and accessibility label (`SidebarRowText`); the glyph itself is hidden from
/// accessibility but keeps its id `session-slot`.
struct SlotGlyph: View {
    let status: SlotStatus

    var body: some View {
        Image(systemName: SlotChipPresentation(status: status, now: .now).symbol)
            .font(.caption)
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
            .accessibilityIdentifier("session-slot")
    }
}
