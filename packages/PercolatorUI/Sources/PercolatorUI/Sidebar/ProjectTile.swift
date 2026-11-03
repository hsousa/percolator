import AppKit
import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// What a project's tile shows. `.image` is the project's own image (#133), named by the cache token; the tile draws
/// it once the host passes its bytes (`ProjectTile(image:)`), else it is the default tile.
public enum ProjectIcon: Equatable, Sendable {
    case symbol(String)
    /// A token naming the project's image (#133).
    case image(String)
    case `default`

    /// The daemon's resolved icon as the tile's; nil (none resolved) is the default glyph.
    public init(resolved: ResolvedProjectIcon?) {
        switch resolved {
        case .symbol(let name): self = .symbol(name)
        case .image(_, let token): self = .image(token)
        case nil: self = .default
        }
    }

    /// What the tile shows, for the sidebar tile's accessibility value: `symbol:<name>`, `image` or `default`.
    public var accessibilityValue: String {
        switch self {
        case .symbol(let name): "symbol:\(name)"
        case .image: "image"
        case .default: "default"
        }
    }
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

    init(icon: ProjectIcon, tint: String?, selected: Bool, hasImage: Bool = false) {
        switch icon {
        case .image(let token) where hasImage:
            fill = .image
            glyph = .image(token)
            glyphIsWhite = false
            ring = selected
        case .symbol, .default, .image:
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

/// Image bytes for a tile, the project they belong to and the thumbnail size they were asked at (`ProjectIconImages`
/// keys by project, pixels and token).
public struct ProjectTileImage: Equatable, Sendable {
    public var project: ProjectID
    public var data: Data
    public var pixels: Int

    public init(project: ProjectID, data: Data, pixels: Int = ProjectIconCache.tilePixels) {
        self.project = project
        self.data = data
        self.pixels = pixels
    }
}

/// Decoded project images, one per (host-qualified project, thumbnail pixels, token): a token names the source within a
/// project and the pixel size the daemon-rendered thumbnail, so a redraw never decodes again; two projects or hosts may
/// share a token (`logo.png:<mtime>:<size>`). Bytes that don't
/// decode are remembered too (bounded), so a bad image isn't decoded on every redraw.
@MainActor
enum ProjectIconImages {
    private static let cache = NSCache<NSString, NSImage>()
    private static var undecodable: Set<String> = []
    private static let maxUndecodable = 256

    static func key(project: ProjectID, token: String, pixels: Int = ProjectIconCache.tilePixels) -> String { "\(project)\n\(pixels)\n\(token)" }

    static func isUndecodable(project: ProjectID, token: String, pixels: Int = ProjectIconCache.tilePixels) -> Bool {
        undecodable.contains(key(project: project, token: token, pixels: pixels))
    }

    /// The image already decoded for `token` of `project` at `pixels`, if any.
    static func cached(project: ProjectID, token: String, pixels: Int = ProjectIconCache.tilePixels) -> NSImage? {
        cache.object(forKey: key(project: project, token: token, pixels: pixels) as NSString)
    }

    /// The image for `token` of `project`, decoded from `data` on first use; nil when the bytes don't decode (PDF and
    /// SVG included).
    static func image(project: ProjectID, token: String, pixels: Int = ProjectIconCache.tilePixels, data: Data) -> NSImage? {
        let key = key(project: project, token: token, pixels: pixels)
        if let cached = cache.object(forKey: key as NSString) { return cached }
        guard !undecodable.contains(key) else { return nil }
        guard let image = NSImage(data: data), image.isValid else {
            if undecodable.count >= maxUndecodable { undecodable.removeAll() }
            undecodable.insert(key)
            return nil
        }
        cache.setObject(image, forKey: key as NSString)
        return image
    }
}

/// The project's 30pt tile: tinted (or gray) with a white glyph; selected, translucent white; an image keeps its
/// colours (aspect fill, clipped to the tile, hairline edge) and gets a white ring when selected. Without image bytes
/// (loading, removed, failed) an `.image` icon is the default tile. Decorative.
public struct ProjectTile: View {
    private let style: ProjectTileStyle
    private let image: NSImage?
    private let accessibilityID: String?
    private let accessibilityText: String

    /// `accessibilityID` makes the tile an element of its own (value = `ProjectIcon.accessibilityValue`); nil keeps it hidden.
    @MainActor
    public init(icon: ProjectIcon, tint: String?, selected: Bool, image tileImage: ProjectTileImage? = nil, accessibilityID: String? = nil) {
        self.accessibilityID = accessibilityID
        accessibilityText = icon.accessibilityValue
        if case .image(let token) = icon, let tileImage {
            image = ProjectIconImages.image(project: tileImage.project, token: token, pixels: tileImage.pixels, data: tileImage.data)
        } else {
            image = nil
        }
        style = ProjectTileStyle(icon: icon, tint: tint, selected: selected, hasImage: image != nil)
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: SidebarMetrics.tileCornerRadius, style: .continuous)
        content
            .frame(width: SidebarMetrics.tile, height: SidebarMetrics.tile)
            .background(fill, in: shape)
            .clipShape(shape)
            .overlay {
                if image != nil { shape.strokeBorder(.separator, lineWidth: SidebarMetrics.tileHairline) }
            }
            .overlay {
                shape.strokeBorder(.white, lineWidth: SidebarMetrics.tileRing).opacity(style.ring ? 1 : 0)
            }
            .modifier(TileAccessibility(identifier: accessibilityID, value: accessibilityText))
    }

    @ViewBuilder private var content: some View {
        if let image {
            // One scale: the thumbnail's pixels straight to the tile, high-quality downsampling.
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fill)
                .frame(width: SidebarMetrics.tile, height: SidebarMetrics.tile)
        } else if case .symbol(let name) = style.glyph {
            Image(systemName: name)
                .font(.body.weight(.semibold))
                .foregroundStyle(style.glyphIsWhite ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
        }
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

private struct TileAccessibility: ViewModifier {
    let identifier: String?
    let value: String

    func body(content: Content) -> some View {
        if let identifier {
            // An `.ignore` element is an AXGroup, whose value XCUITest reads as "": static text exposes it (as the
            // header's leaf, `SidebarRowLeaf`).
            content
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text("Project icon", bundle: #bundle))
                .accessibilityIdentifier(identifier)
                .accessibilityValue(Text(verbatim: value))
                .accessibilityAddTraits(.isStaticText)
        } else {
            content.accessibilityHidden(true)
        }
    }
}
