import SwiftUI

extension ShapeStyle where Self == Color {
    /// The default project tint (design system: Percolator crimson; asset-catalog colour with light and dark variants).
    public static var percolatorCrimson: Color { Color("PercolatorCrimson", bundle: .module) }
}

extension EnvironmentValues {
    /// The tint of the project being shown; applied with `.tint(_:)` at a session's root. Defaults to crimson.
    @Entry public var projectTint: Color = .percolatorCrimson
}
