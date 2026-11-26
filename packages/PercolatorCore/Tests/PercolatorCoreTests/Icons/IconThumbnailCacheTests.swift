import CoreGraphics
import Foundation
import ImageIO
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorCore

/// `IconThumbnailRenderer` and `IconThumbnailCache`: `project.iconImage(pixels:)` thumbnails (#133).
@Suite(.timeLimit(.minutes(1))) struct IconThumbnailCacheTests {
    static let project = ProjectID(host: HostID(rawValue: "h"), local: "p")

    /// A tiny real SVG (a red square in a 40×20 viewBox).
    static let svg = Data(
        ##"<svg xmlns="http://www.w3.org/2000/svg" width="40" height="20" viewBox="0 0 40 20"><rect width="40" height="20" fill="#ff0000"/></svg>"##.utf8)

    /// A one-page PDF of `width`×`height` points filled blue.
    static func pdf(width: Int, height: Int) -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: width, height: height)
        let consumer = CGDataConsumer(data: data as CFMutableData)!
        let context = CGContext(consumer: consumer, mediaBox: &box, nil)!
        context.beginPDFPage(nil)
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        context.fill(box)
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    /// `IconFixture.noisePNG`'s pixels re-encoded as `type` (`public.jpeg`, `public.heic`); nil when ImageIO can't write it.
    static func encoded(_ png: Data, as type: String) -> Data? {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    final class Counter: Sendable {
        let value = Mutex(0)
        func bump() { value.withLock { $0 += 1 } }
        var count: Int { value.withLock { $0 } }
    }

    func cache(_ temp: TempDir, counter: Counter? = nil, render: (@Sendable (Data, String, Int) -> Data?)? = nil) -> IconThumbnailCache {
        IconThumbnailCache(root: temp.url.appending(path: "icon-cache", directoryHint: .isDirectory)) { data, type, side in
            counter?.bump()
            return render.map { $0(data, type, side) } ?? IconThumbnailRenderer.png(from: data, type: type, side: side)
        }
    }

    // MARK: renderer

    @Test func clampsToTheNearestSizeUp() {
        #expect(IconThumbnailCache.side(for: nil) == nil)
        #expect(IconThumbnailCache.side(for: 0) == nil)
        #expect(IconThumbnailCache.side(for: -5) == nil)
        #expect(IconThumbnailCache.side(for: 1) == 64)
        #expect(IconThumbnailCache.side(for: 64) == 64)
        #expect(IconThumbnailCache.side(for: 65) == 128)
        #expect(IconThumbnailCache.side(for: 128) == 128)
        #expect(IconThumbnailCache.side(for: 192) == 256)
        #expect(IconThumbnailCache.side(for: 256) == 256)
        #expect(IconThumbnailCache.side(for: 10_000) == 256)
    }

    @Test func rendersAPNGWithinTheSideKeepingTheAspect() throws {
        let png = IconFixture.png(width: 400, height: 200)
        let out = try #require(IconThumbnailRenderer.png(from: png, type: "png", side: 128))
        let size = try #require(IconFixture.size(of: out))
        #expect(size.width == 128 && size.height == 64)
        #expect(out.starts(with: [0x89, 0x50, 0x4E, 0x47]))
    }

    @Test func neverUpscalesATinyImage() throws {
        let out = try #require(IconThumbnailRenderer.png(from: IconFixture.png(width: 8, height: 8), type: "png", side: 256))
        let size = try #require(IconFixture.size(of: out))
        #expect(size.width == 8 && size.height == 8)
    }

    @Test func rendersJPEGAndHEIC() throws {
        let noise = IconFixture.noisePNG(side: 300)
        let jpeg = try #require(Self.encoded(noise, as: "public.jpeg"))
        let out = try #require(IconThumbnailRenderer.png(from: jpeg, type: "jpeg", side: 64))
        #expect(IconFixture.size(of: out).map { [$0.width, $0.height] } == [64, 64])
        // HEIC encoding isn't available on every machine; render it when it is.
        if let heic = Self.encoded(noise, as: "public.heic") {
            let heicOut = try #require(IconThumbnailRenderer.png(from: heic, type: "heic", side: 128))
            #expect(IconFixture.size(of: heicOut).map { [$0.width, $0.height] } == [128, 128])
        }
    }

    @Test func rendersThePDFFirstPageAtTheSide() throws {
        let out = try #require(IconThumbnailRenderer.png(from: Self.pdf(width: 50, height: 100), type: "pdf", side: 256))
        let size = try #require(IconFixture.size(of: out))
        #expect(size.width == 128 && size.height == 256)
        let pixel = try #require(IconFixture.pixel(of: out, x: 64, y: 128))
        #expect(pixel[2] > 200 && pixel[0] < 50 && pixel[3] == 255)
    }

    /// The daemon is a command-line process: SVG goes through AppKit's `NSImage` there too.
    @Test func rendersARealSVGHeadless() throws {
        let out = try #require(IconThumbnailRenderer.png(from: Self.svg, type: "svg", side: 128))
        let size = try #require(IconFixture.size(of: out))
        #expect(size.width == 128 && size.height == 64)
        let pixel = try #require(IconFixture.pixel(of: out, x: 64, y: 32))
        #expect(pixel[0] > 200 && pixel[1] < 50 && pixel[3] == 255)
    }

    /// The repo's own brand art (`resources/brand`): the 1024 px PNG and the SVG shrink to the side.
    @Test func theRealBrandArtRenders() throws {
        let brand = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../../../../resources/brand").standardized
        let png = try Data(contentsOf: brand.appending(path: "Percolator-1024.png"))
        for side in [128, 256] {
            let out = try #require(IconThumbnailRenderer.png(from: png, type: "png", side: side))
            #expect(IconFixture.size(of: out)?.width == side)
            #expect(out.count * 4 < png.count)
        }
        let svg = try Data(contentsOf: brand.appending(path: "Percolator.svg"))
        let svgOut = try #require(IconThumbnailRenderer.png(from: svg, type: "svg", side: 256))
        #expect(IconFixture.size(of: svgOut).map { max($0.width, $0.height) } == 256)
    }

    @Test func garbageDoesNotRender() {
        for type in ["png", "jpeg", "heic", "pdf", "svg", "gif"] {
            #expect(IconThumbnailRenderer.png(from: Data("nope".utf8), type: type, side: 64) == nil, "\(type)")
        }
    }

    // MARK: cache

    @Test func nilPixelsAnswersTheOriginalUnchanged() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let counter = Counter()
        let original = ProjectIconImage(data: IconFixture.noisePNG(side: 300), type: "png", token: "a.png:1:2")
        #expect(cache(temp, counter: counter).thumbnail(of: original, source: "a.png", project: Self.project, pixels: nil) == original)
        #expect(cache(temp, counter: counter).thumbnail(of: original, source: "a.png", project: Self.project, pixels: 0) == original)
        #expect(counter.count == 0)
        #expect(!FileManager.default.fileExists(atPath: temp.url.appending(path: "icon-cache").path))
    }

    @Test func aThumbnailIsCachedAndTheSecondRequestHitsIt() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let counter = Counter()
        let cache = cache(temp, counter: counter)
        let original = ProjectIconImage(data: IconFixture.noisePNG(side: 512), type: "png", token: "a.png:1:2")
        let first = cache.thumbnail(of: original, source: "a.png", project: Self.project, pixels: 100)
        #expect(first.type == "png" && first.token == original.token)
        #expect(IconFixture.size(of: first.data).map { [$0.width, $0.height] } == [128, 128])
        #expect(first.data.count < original.data.count)
        let second = cache.thumbnail(of: original, source: "a.png", project: Self.project, pixels: 128)
        #expect(second == first)
        #expect(counter.count == 1)
        // Another size is another entry.
        _ = cache.thumbnail(of: original, source: "a.png", project: Self.project, pixels: 256)
        #expect(counter.count == 2)
        let folder = cache.directory(for: Self.project)
        #expect(folder.lastPathComponent == "h%3Ap")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 2)
    }

    @Test func aNewTokenReRendersAndEvictsTheOldEntriesOfThatSourceOnly() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let counter = Counter()
        let cache = cache(temp, counter: counter)
        let noise = IconFixture.noisePNG(side: 300)
        _ = cache.thumbnail(of: ProjectIconImage(data: noise, type: "png", token: "a.png:1:1"), source: "a.png", project: Self.project, pixels: 64)
        _ = cache.thumbnail(of: ProjectIconImage(data: noise, type: "png", token: "a.png:1:1"), source: "a.png", project: Self.project, pixels: 128)
        _ = cache.thumbnail(of: ProjectIconImage(data: noise, type: "png", token: "b.png:1:1"), source: "b.png", project: Self.project, pixels: 64)
        let folder = cache.directory(for: Self.project)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 3)
        _ = cache.thumbnail(of: ProjectIconImage(data: noise, type: "png", token: "a.png:2:1"), source: "a.png", project: Self.project, pixels: 64)
        #expect(counter.count == 4)
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        #expect(names.count == 2)
        let newA = IconThumbnailCache.entryName(source: "a.png", token: "a.png:2:1", side: 64)
        let b = IconThumbnailCache.entryName(source: "b.png", token: "b.png:1:1", side: 64)
        #expect(names == [newA, b].sorted())
    }

    @Test func aCorruptOrMissingEntryRegenerates() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let counter = Counter()
        let cache = cache(temp, counter: counter)
        let original = ProjectIconImage(data: IconFixture.noisePNG(side: 300), type: "png", token: "a.png:1:2")
        let first = cache.thumbnail(of: original, source: "a.png", project: Self.project, pixels: 64)
        let entry = cache.directory(for: Self.project).appending(path: IconThumbnailCache.entryName(source: "a.png", token: original.token, side: 64))
        try Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3]).write(to: entry)
        #expect(cache.thumbnail(of: original, source: "a.png", project: Self.project, pixels: 64) == first)
        try FileManager.default.removeItem(at: entry)
        #expect(cache.thumbnail(of: original, source: "a.png", project: Self.project, pixels: 64) == first)
        #expect(counter.count == 3)
    }

    @Test func aFailedRenderOrALargerThumbnailAnswersTheOriginal() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let svg = ProjectIconImage(data: Data("<svg/>".utf8), type: "svg", token: "s.svg:1:6")
        #expect(cache(temp) { _, _, _ in nil }.thumbnail(of: svg, source: "s.svg", project: Self.project, pixels: 64) == svg)
        // A tiny bitmap beats its thumbnail.
        let tiny = ProjectIconImage(data: Data([1, 2]), type: "png", token: "t.png:1:2")
        let larger = cache(temp) { _, _, _ in Data([1, 2, 3]) }
        #expect(larger.thumbnail(of: tiny, source: "t.png", project: Self.project, pixels: 256) == tiny)
    }

    /// iOS decodes no SVG (#990): a sized request answers the PNG even when the source is smaller.
    @Test(arguments: ["svg", "pdf"])
    func aSmallVectorSourceIsStillAnsweredAsAPNG(type: String) throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let original = ProjectIconImage(data: Data([1, 2]), type: type, token: "v.\(type):1:2")
        let larger = cache(temp) { _, _, _ in Data([3, 4, 5]) }
        let answer = larger.thumbnail(of: original, source: "v.\(type)", project: Self.project, pixels: 256)
        #expect(answer == ProjectIconImage(data: Data([3, 4, 5]), type: "png", token: original.token))
    }

    @Test func anUnwritableCacheStillAnswersAThumbnail() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        // A file where the cache folder should be.
        try Data("x".utf8).write(to: temp.url.appending(path: "icon-cache"))
        let counter = Counter()
        let original = ProjectIconImage(data: IconFixture.noisePNG(side: 300), type: "png", token: "a.png:1:2")
        let answer = cache(temp, counter: counter).thumbnail(of: original, source: "a.png", project: Self.project, pixels: 64)
        #expect(answer.type == "png" && IconFixture.size(of: answer.data)?.width == 64)
        _ = cache(temp, counter: counter).thumbnail(of: original, source: "a.png", project: Self.project, pixels: 64)
        #expect(counter.count == 2)
    }

    @Test func removingAProjectDeletesItsFolderOnly() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let cache = cache(temp)
        let other = ProjectID(host: HostID(rawValue: "h"), local: "q")
        let original = ProjectIconImage(data: IconFixture.noisePNG(side: 300), type: "png", token: "a.png:1:2")
        _ = cache.thumbnail(of: original, source: "a.png", project: Self.project, pixels: 64)
        _ = cache.thumbnail(of: original, source: "a.png", project: other, pixels: 64)
        cache.removeProject(Self.project)
        #expect(!FileManager.default.fileExists(atPath: cache.directory(for: Self.project).path))
        #expect(FileManager.default.fileExists(atPath: cache.directory(for: other).path))
    }

    @Test func folderNamesAreSafeAndDistinct() {
        let names = [
            ProjectID(host: HostID(rawValue: "h"), local: "p"),
            ProjectID(host: HostID(rawValue: "h:p"), local: ""),
            ProjectID(host: HostID(rawValue: ".."), local: "../x"),
        ].map(IconThumbnailCache.folderName)
        #expect(Set(names).count == 3)
        for name in names {
            #expect(!name.contains("/") && !name.hasPrefix(".") && !name.isEmpty)
        }
    }
}
