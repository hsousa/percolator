import SwiftUI

/// What the + buttons do in this window (#1428): the host opens its palette in the Open… scope
/// (`OpenPalettePlugin.scope`), the chip on `destination` (a region's own +, #1509, aims at that region; the toolbar's
/// at Auto). Nil in the environment: no Open… entry.
public struct OpenTabPalette: Sendable {
    private let open: @MainActor @Sendable (PaletteDestination) -> Void

    public init(_ open: @escaping @MainActor @Sendable (PaletteDestination) -> Void) {
        self.open = open
    }

    @MainActor public func callAsFunction(_ destination: PaletteDestination = .auto) { open(destination) }
}

extension EnvironmentValues {
    @Entry public var openTabPalette: OpenTabPalette?
}
