import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// A project's own mark (its symbol, tint or image) leading a palette row that names the project, in place of the generic
/// folder. Built from `Project`; drawn by `PaletteProjectMarkView`.
public struct PaletteProjectMark: Equatable, Sendable {
    public let project: ProjectID
    /// The connection the project was read from: its `HostID` isn't unique across hosts, so the image is asked by this.
    public let host: HostRef
    public let icon: ProjectIcon
    public let tint: String?

    public init(_ project: Project, host: HostRef) {
        self.host = host
        self.project = project.id
        icon = ProjectIcon(resolved: project.settings?.effectiveIcon)
        tint = ProjectTint.shown(project.settings)
    }
}

/// A host's icon cache, for an image icon's bytes; nil = none known (the tile falls back to the default glyph).
public struct PaletteProjectIcons: Sendable {
    private let cache: @MainActor @Sendable (HostRef) -> ProjectIconCache?

    public init(_ cache: @escaping @MainActor @Sendable (HostRef) -> ProjectIconCache?) { self.cache = cache }

    @MainActor public func callAsFunction(_ host: HostRef) -> ProjectIconCache? { cache(host) }

    public static let none = PaletteProjectIcons { _ in nil }
}

extension EnvironmentValues {
    /// Set by each app's palette host.
    @Entry public var paletteProjectIcons: PaletteProjectIcons = .none
}

/// The project's tile at palette-row size. Decorative: the row's title names the project.
public struct PaletteProjectMarkView: View {
    let mark: PaletteProjectMark
    let size: CGFloat
    @Environment(\.paletteProjectIcons) private var icons

    public init(mark: PaletteProjectMark, size: CGFloat) {
        self.mark = mark
        self.size = size
    }

    public var body: some View {
        var geometry = SidebarGeometry.mac
        geometry.tile = size
        geometry.tileCornerRadius = size * 0.25
        geometry.tileSymbolSize = size * 0.55
        var image: ProjectTileImage?
        if case .image(let token) = mark.icon, let data = icons(mark.host)?.image(for: mark.project, token: token) {
            image = ProjectTileImage(project: mark.project, data: data)
        }
        return ProjectTile(icon: mark.icon, tint: mark.tint, image: image)
            .environment(\.sidebarGeometry, geometry)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
