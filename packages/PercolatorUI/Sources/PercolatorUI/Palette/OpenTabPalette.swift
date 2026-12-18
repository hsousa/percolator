import SwiftUI

/// What the + menus' Open… does in this window (#1428): the host opens its palette in the Open… scope
/// (`OpenPalettePlugin.scope`). Nil in the environment: no Open… entry.
public struct OpenTabPalette: Sendable {
    private let open: @MainActor @Sendable () -> Void

    public init(_ open: @escaping @MainActor @Sendable () -> Void) {
        self.open = open
    }

    @MainActor public func callAsFunction() { open() }
}

extension EnvironmentValues {
    @Entry public var openTabPalette: OpenTabPalette?
}
