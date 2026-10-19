import SwiftUI

extension ShapeStyle where Self == Color {
    /// The default project tint (design system: Percolator crimson; asset-catalog colour with light and dark variants).
    public static var percolatorCrimson: Color { Color("PercolatorCrimson", bundle: .module) }
}

extension EnvironmentValues {
    /// The tint of the project being shown; applied with `.tint(_:)` at a session's root. Defaults to crimson.
    @Entry public var projectTint: Color = .percolatorCrimson
}

extension ShapeStyle where Self == Color {
    /// Added lines in a diff (used at low opacity behind a `+` gutter; never the only cue).
    public static var diffAdded: Color { Color("DiffAdded", bundle: .module) }
    /// Removed lines in a diff (used at low opacity behind a `−` gutter; never the only cue).
    public static var diffRemoved: Color { Color("DiffRemoved", bundle: .module) }
}

extension ShapeStyle where Self == Color {
    /// Status that needs the person's attention (waiting on them, an account to sign in again or re-pin). A fixed system
    /// colour, never tinted (design system: status colours).
    public static var statusWaiting: Color { .orange }
}
