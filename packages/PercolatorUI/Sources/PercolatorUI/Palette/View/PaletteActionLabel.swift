import PercolatorClient
import SwiftUI

/// One row of the ⌘K list, on both platforms: provider mark or symbol, title over its subtitle, and the current pick's check.
public struct PaletteActionLabel: View {
    let action: PaletteAction
    @Environment(\.paletteGeometry) private var geometry

    public init(action: PaletteAction) {
        self.action = action
    }

    public var body: some View {
        HStack(spacing: Spacing.m) {
            if let mark = action.projectMark {
                PaletteProjectMarkView(mark: mark, size: geometry.symbolWidth - 2).frame(width: geometry.symbolWidth)
            } else if let icon = action.providerIcon {
                ProviderMark(icon: icon, size: 18, tinted: true).frame(width: 18)
            } else if let symbol = action.symbol {
                Image(systemName: symbol).frame(width: 18)
            }
            VStack(alignment: .leading, spacing: Spacing.xxs) {
                Text(action.title).lineLimit(1)
                if let subtitle = action.subtitle {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer(minLength: 0)
            if action.isChecked {
                Image(systemName: "checkmark").accessibilityHidden(true)  // the row's selected trait carries it
            }
        }
    }
}
