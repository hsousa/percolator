import PercolatorProtocol
import SwiftUI

/// What a project's tile shows. `.image` is the project's own image (#133, not built yet: it draws the default glyph
/// until then, but already gets the image's selected treatment).
public enum ProjectIcon: Equatable, Sendable {
    case symbol(String)
    /// A token naming the project's image (#133).
    case image(String)
    case `default`
}

/// How a project tile looks. Pure, so the selected and unselected treatments are tested without drawing.
struct ProjectTileStyle: Equatable, Sendable {
    static let defaultSymbol = "folder.fill"

    enum Fill: Equatable, Sendable {
        /// The project's tint (`#RRGGBB`, drawn with `ProjectTint.color(hex:)`).
        case tint(String)
        case gray
        case translucentWhite
        /// The image's own colours.
        case image
    }
    enum Glyph: Equatable, Sendable { case symbol(String), image(String) }

    let fill: Fill
    let glyph: Glyph
    let glyphIsWhite: Bool
    let ring: Bool

    init(icon: ProjectIcon, tint: String?, selected: Bool) {
        switch icon {
        case .image(let token):
            fill = .image
            glyph = .image(token)
            glyphIsWhite = false
            ring = selected
        case .symbol, .default:
            if case .symbol(let name) = icon { glyph = .symbol(name) } else { glyph = .symbol(Self.defaultSymbol) }
            if selected {
                fill = .translucentWhite
            } else if let tint, !ProjectTint.isDefault(tint) {
                fill = .tint(tint)
            } else {
                fill = .gray
            }
            glyphIsWhite = true
            ring = false
        }
    }
}

/// The project's 30pt tile: tinted (or gray) with a white glyph; selected, translucent white; an image keeps its
/// colours and gets a white ring when selected. Decorative.
public struct ProjectTile: View {
    private let style: ProjectTileStyle

    public init(icon: ProjectIcon, tint: String?, selected: Bool) {
        style = ProjectTileStyle(icon: icon, tint: tint, selected: selected)
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: SidebarMetrics.tileCornerRadius, style: .continuous)
        glyph
            .frame(width: SidebarMetrics.tile, height: SidebarMetrics.tile)
            .background(fill, in: shape)
            .overlay {
                shape.strokeBorder(.white, lineWidth: SidebarMetrics.tileRing).opacity(style.ring ? 1 : 0)
            }
            .accessibilityHidden(true)
    }

    private var glyph: some View {
        // Images (#133) aren't loaded yet: the default glyph stands in, in the primary colour on the gray tile.
        let name: String
        switch style.glyph {
        case .symbol(let symbol): name = symbol
        case .image: name = ProjectTileStyle.defaultSymbol
        }
        return Image(systemName: name)
            .font(.body.weight(.semibold))
            .foregroundStyle(style.glyphIsWhite ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
    }

    private var fill: AnyShapeStyle {
        switch style.fill {
        case .tint(let hex): AnyShapeStyle(ProjectTint.color(hex: hex))
        case .gray: AnyShapeStyle(Color.gray)
        case .translucentWhite: AnyShapeStyle(Color.white.opacity(SidebarMetrics.selectedTileOpacity))
        case .image: AnyShapeStyle(.quaternary)
        }
    }
}
