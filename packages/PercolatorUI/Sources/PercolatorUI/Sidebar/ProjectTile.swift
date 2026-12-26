#if os(macOS)
import AppKit
#else
import UIKit
#endif
import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// What a project's tile shows. `.image` is the project's own image (#133), named by the cache token; the tile draws
/// it once the host passes its bytes (`ProjectTile(image:)`), else it is the default tile.
public enum ProjectIcon: Equatable, Sendable {
    case symbol(String)
    case emoji(String)
    /// A token naming the project's image (#133).
    case image(String)
    case `default`

    /// The daemon's resolved icon as the tile's; nil (none resolved) is the default glyph.
    public init(resolved: ResolvedProjectIcon?) {
        switch resolved {
        case .symbol(let name): self = .symbol(name)
        case .emoji(let emoji): self = EmojiRule.isValid(emoji) ? .emoji(emoji) : .default
        case .image(_, let token): self = .image(token)
        case nil: self = .default
        }
    }

    /// What the tile shows, for the sidebar tile's accessibility value: `symbol:<name>`, `emoji:<emoji>`, `image` or `default`.
    public var accessibilityValue: String {
        switch self {
        case .symbol(let name): "symbol:\(name)"
        case .emoji(let emoji): "emoji:\(emoji)"
        case .image: "image"
        case .default: "default"
        }
    }
}

/// How a project tile looks. Pure, so it is tested without drawing. Selection never changes it.
struct ProjectTileStyle: Equatable, Sendable {
    static let defaultSymbol = "folder.fill"

    enum Fill: Equatable, Sendable {
        /// The project's tint (`#RRGGBB`, drawn with `ProjectTint.color(hex:)`).
        case tint(String)
        case gray
        /// A light wash of the tint (nil: neutral) behind an emoji, which keeps its own colours.
        case wash(String?)
        /// The image's own colours.
        case image
    }
    enum Glyph: Equatable, Sendable { case symbol(String), emoji(String), image(String) }

    let fill: Fill
    let glyph: Glyph
    let glyphIsWhite: Bool

    init(icon: ProjectIcon, tint: String?, hasImage: Bool = false) {
        switch icon {
        case .image(let token) where hasImage:
            fill = .image
            glyph = .image(token)
            glyphIsWhite = false
        case .emoji(let emoji):
            fill = .wash(tint.flatMap { ProjectTint.isDefault($0) ? nil : $0 })
            glyph = .emoji(emoji)
            glyphIsWhite = false
        case .symbol, .default, .image:
            if case .symbol(let name) = icon { glyph = .symbol(name) } else { glyph = .symbol(Self.defaultSymbol) }
            if let tint, !ProjectTint.isDefault(tint) {
                fill = .tint(tint)
            } else {
                fill = .gray
            }
            glyphIsWhite = true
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

    /// The thumbnail size to ask for, for a `tile`-point tile on a `displayScale` screen: the tiles' one while it
    /// covers the tile's pixels, else the previews'. Two sizes only, so a text size change rarely fetches again.
    public static func pixels(tile: CGFloat, displayScale: CGFloat) -> Int {
        tile * displayScale <= CGFloat(ProjectIconCache.tilePixels) ? ProjectIconCache.tilePixels : ProjectIconCache.previewPixels
    }
}

/// Decoded project images, one per (host-qualified project, thumbnail pixels, token): a token names the source within a
/// project and the pixel size the daemon-rendered thumbnail, so a redraw never decodes again; two projects or hosts may
/// share a token (`logo.png:<mtime>:<size>`). Bytes that don't
/// decode are remembered too (bounded), so a bad image isn't decoded on every redraw. Images are kept up to `capacity`
/// (LRU, never `NSCache`: it may evict right after an insert, #593): room for every tile plus a full picker grid.
@MainActor
enum ProjectIconImages {
    static let capacity = 256
    private static var cache = DecodedImageLRU<PlatformImage>(capacity: capacity)
    private static var undecodable: Set<String> = []
    private static let maxUndecodable = 256

    static func key(project: ProjectID, token: String, pixels: Int = ProjectIconCache.tilePixels) -> String { "\(project)\n\(pixels)\n\(token)" }

    static func isUndecodable(project: ProjectID, token: String, pixels: Int = ProjectIconCache.tilePixels) -> Bool {
        undecodable.contains(key(project: project, token: token, pixels: pixels))
    }

    /// The image already decoded for `token` of `project` at `pixels`, if any.
    static func cached(project: ProjectID, token: String, pixels: Int = ProjectIconCache.tilePixels) -> PlatformImage? {
        cache.value(for: key(project: project, token: token, pixels: pixels))
    }

    /// The image for `token` of `project`, decoded from `data` on first use; nil when the bytes don't decode (PDF and
    /// SVG included).
    static func image(project: ProjectID, token: String, pixels: Int = ProjectIconCache.tilePixels, data: Data) -> PlatformImage? {
        let key = key(project: project, token: token, pixels: pixels)
        if let cached = cache.value(for: key) { return cached }
        guard !undecodable.contains(key) else { return nil }
        guard let image = Self.decode(data) else {
            if undecodable.count >= maxUndecodable { undecodable.removeAll() }
            undecodable.insert(key)
            return nil
        }
        cache.insert(image, for: key)
        return image
    }

    private static func decode(_ data: Data) -> PlatformImage? {
        #if os(macOS)
        guard let image = NSImage(data: data), image.isValid else { return nil }
        return image
        #else
        UIImage(data: data)
        #endif
    }
}

/// The project's tile (`sidebarGeometry.tile`): tinted (or gray) with a white glyph; an emoji keeps its colours on a wash of the tint; an image keeps its colours
/// (aspect fill, clipped to the tile, hairline edge). Without image bytes (loading, removed,
/// failed) an `.image` icon is the default tile. Decorative.
public struct ProjectTile: View {
    private let style: ProjectTileStyle
    private let image: PlatformImage?
    private let accessibilityID: String?
    private let accessibilityText: String
    @Environment(\.sidebarGeometry) private var geometry

    /// `accessibilityID` makes the tile an element of its own (value = `ProjectIcon.accessibilityValue`); nil keeps it hidden.
    @MainActor
    public init(icon: ProjectIcon, tint: String?, image tileImage: ProjectTileImage? = nil, accessibilityID: String? = nil) {
        self.accessibilityID = accessibilityID
        accessibilityText = icon.accessibilityValue
        if case .image(let token) = icon, let tileImage {
            image = ProjectIconImages.image(project: tileImage.project, token: token, pixels: tileImage.pixels, data: tileImage.data)
        } else {
            image = nil
        }
        style = ProjectTileStyle(icon: icon, tint: tint, hasImage: image != nil)
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: geometry.tileCornerRadius, style: .continuous)
        content
            .frame(width: geometry.tile, height: geometry.tile)
            .background(fill, in: shape)
            .clipShape(shape)
            .overlay {
                if image != nil { shape.strokeBorder(.separator, lineWidth: SidebarMetrics.tileHairline) }
            }
            .modifier(TileAccessibility(identifier: accessibilityID, value: accessibilityText))
    }

    @ViewBuilder private var content: some View {
        if let image {
            // One scale: the thumbnail's pixels straight to the tile, high-quality downsampling.
            Image(platformImage: image)
                .resizable()
                .interpolation(.high)
                .scaledToFill()
                .frame(width: geometry.tile, height: geometry.tile)
        } else if case .symbol(let name) = style.glyph {
            Image(systemName: name)
                .font((geometry.tileSymbolSize.map { Font.system(size: $0) } ?? .body).weight(.semibold))
                .foregroundStyle(style.glyphIsWhite ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
        } else if case .emoji(let emoji) = style.glyph {
            Text(verbatim: emoji).font(.system(size: geometry.tile * 0.6)).fixedSize()
        }
    }

    private var fill: AnyShapeStyle {
        switch style.fill {
        case .tint(let hex): AnyShapeStyle(ProjectTint.color(hex: hex))
        case .gray: AnyShapeStyle(Color.gray)
        case .wash(let hex?): AnyShapeStyle(ProjectTint.color(hex: hex).opacity(0.25))
        case .wash(nil): AnyShapeStyle(.quaternary)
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
