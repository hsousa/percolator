import AppKit
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// `ProjectIconImages`: decoded tile images keyed by project and token, undecodable bytes remembered (#133).
@MainActor @Suite(.timeLimit(.minutes(1))) struct ProjectIconImagesTests {
    /// A real 2x2 PNG.
    static let png: Data = {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        return rep?.representation(using: .png, properties: [:]) ?? Data()
    }()

    private func project(_ local: String = UUID().uuidString) -> ProjectID { ProjectID(host: HostID(rawValue: "h"), local: local) }

    @Test func decodesAndServesTheSameImageForTheSameKey() throws {
        let owner = project()
        let first = try #require(ProjectIconImages.image(project: owner, token: "t", data: Self.png))
        #expect(ProjectIconImages.image(project: owner, token: "t", data: Self.png) === first)
    }

    /// Two projects (or hosts) can carry the same token (`logo.png:<mtime>:<size>`): each decodes its own bytes.
    @Test func theKeyIsQualifiedByTheProject() throws {
        let token = "logo.png:1:\(Self.png.count)"
        let one = try #require(ProjectIconImages.image(project: project(), token: token, data: Self.png))
        let other = try #require(ProjectIconImages.image(project: project(), token: token, data: Self.png))
        #expect(one !== other)
        #expect(ProjectIconImages.key(project: project("a"), token: token) != ProjectIconImages.key(project: project("b"), token: token))
    }

    /// A Search preview's decoded image is keyed by its path and token, apart from the tile's (a rendered `.icon`
    /// bundle and a file can share a token shape; two candidates never share an entry).
    @Test func previewKeysAreNamespacedByPath() throws {
        let owner = project()
        let one = ProjectIconPreview.imageToken(path: "a.png", token: "t")
        #expect(one != "t")
        #expect(one != ProjectIconPreview.imageToken(path: "b.png", token: "t"))
        #expect(one != ProjectIconPreview.imageToken(path: "a.png", token: "u"))
        #expect(ProjectIconPreview.image(project: owner, path: "a.png", token: "t", data: Self.png) != nil)
        #expect(ProjectIconPreview.image(project: owner, path: "x.svg", token: "t", data: Data("nope".utf8)) == nil)
        #expect(ProjectIconPreview.image(project: owner, path: "a.png", token: "t", data: nil) != nil)
        #expect(ProjectIconPreview.image(project: owner, path: "c.png", token: "t", data: nil) == nil)
    }

    /// The iOS touch tile (28 pt, up to 1.6x with Dynamic Type) asks for the thumbnail that covers it (#990).
    @Test(arguments: [
        (1.0, 3.0, 128), (1.0, 2.0, 128), (SidebarGeometry.touchMaxScale, 2.0, 128), (SidebarGeometry.touchMaxScale, 3.0, 256)
    ])
    func theTouchTileAsksForAThumbnailThatCoversIt(textScale: CGFloat, displayScale: CGFloat, pixels: Int) {
        let tile = SidebarGeometry.touch(scale: textScale).tile
        #expect(ProjectTileImage.pixels(tile: tile, displayScale: displayScale) == pixels)
    }

    @Test func aThumbnailSizeIsKeptUpToTheTilesExactPixels() {
        #expect(ProjectTileImage.pixels(tile: 64, displayScale: 2) == ProjectIconCache.tilePixels)
        #expect(ProjectTileImage.pixels(tile: 64.5, displayScale: 2) == ProjectIconCache.previewPixels)
    }

    /// The tile (128 px) and a preview (256 px) of one source are different bytes: the pixel size is part of each key.
    @Test func keysIncludeThePixelSize() throws {
        let owner = project()
        #expect(ProjectIconImages.key(project: owner, token: "t", pixels: 128) != ProjectIconImages.key(project: owner, token: "t", pixels: 256))
        #expect(ProjectIconImages.key(project: owner, token: "t") == ProjectIconImages.key(project: owner, token: "t", pixels: 128))
        let small = try #require(ProjectIconImages.image(project: owner, token: "t", pixels: 64, data: Self.png))
        #expect(ProjectIconImages.cached(project: owner, token: "t", pixels: 64) === small)
        #expect(ProjectIconImages.cached(project: owner, token: "t", pixels: 256) == nil)
        #expect(ProjectIconPreview.imageToken(path: "a.png", token: "t", pixels: 256) != ProjectIconPreview.imageToken(path: "a.png", token: "t", pixels: 64))
        #expect(ProjectIconPreview.image(project: owner, path: "p.png", token: "t", pixels: 64, data: Self.png) != nil)
        #expect(ProjectIconPreview.image(project: owner, path: "p.png", token: "t", data: nil) == nil)
    }

    /// Bytes that don't decode are nil and remembered: the token names those bytes, so they are never decoded again.
    @Test func undecodableBytesAreNilAndNotRetriedForTheKey() {
        let owner = project()
        #expect(ProjectIconImages.image(project: owner, token: "bad", data: Data("nope".utf8)) == nil)
        #expect(ProjectIconImages.isUndecodable(project: owner, token: "bad"))
        #expect(ProjectIconImages.image(project: owner, token: "bad", data: Self.png) == nil)
        #expect(ProjectIconImages.image(project: owner, token: "good", data: Self.png) != nil)
    }

    /// Entries stay until the bound is passed (an `NSCache` could drop one right after the insert, #593): a preview
    /// re-rendered without bytes (`.loading`/`.failed`) keeps its image.
    @Test func keepsDecodedImagesUpToTheBound() throws {
        let owner = project()
        #expect(ProjectIconImages.capacity >= 2 * ProjectIconCache.maxPreviews)
        let first = try #require(ProjectIconImages.image(project: owner, token: "keep", data: Self.png))
        for index in 0 ..< ProjectIconImages.capacity - 1 {
            _ = ProjectIconImages.image(project: owner, token: "fill-\(index)", data: Self.png)
        }
        #expect(ProjectIconImages.cached(project: owner, token: "keep") === first)
    }

    @Test func previewSpinsOnlyWhileLoading() {
        #expect(ProjectIconPreview.isLoading(.loading, hasImage: false))
        #expect(!ProjectIconPreview.isLoading(.failed, hasImage: false))
        #expect(!ProjectIconPreview.isLoading(.loading, hasImage: true))
        #expect(!ProjectIconPreview.isLoading(.loaded(Data()), hasImage: false))
    }
}
