import SwiftUI

/// One Recent runs row (#707 Mac Settings > Build queue, #708 iOS Build Queue sheet): exit glyph, title and lane, state
/// and age trailing; tapping opens the run's timeline (`action`). Id `build-queue-run-<job>`.
public struct SlotRecentRunRow: View {
    private let row: SlotRecentRunPresentation
    private let action: () -> Void

    public init(_ row: SlotRecentRunPresentation, action: @escaping () -> Void) {
        self.row = row
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: Spacing.m) {
                Image(systemName: row.symbol).foregroundStyle(row.isFailure ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                    .frame(width: 16)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: row.title).lineLimit(1).truncationMode(.middle)
                    Text(verbatim: row.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: Spacing.s)
                VStack(alignment: .trailing, spacing: 1) {
                    Text(verbatim: row.state).font(.caption).multilineTextAlignment(.trailing)
                    if let when = row.when { Text(verbatim: when).font(.caption).foregroundStyle(.secondary) }
                }
                .monospacedDigit()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(Text("Show this run's output and progress", bundle: #bundle))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: row.accessibilityLabel))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier(row.accessibilityID)
    }
}
