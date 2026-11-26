import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import PercolatorCore
import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct ImageNormalizerTests {
    static func image(width: Int, height: Int, alpha: Bool, noise: Bool) -> CGImage {
        let info = alpha ? CGImageAlphaInfo.premultipliedLast.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info)!
        if noise, let pixels = context.data?.assumingMemoryBound(to: UInt32.self) {
            var state: UInt32 = 2463534242
            for index in 0..<(width * height) {
                state ^= state << 13; state ^= state >> 17; state ^= state << 5
                pixels[index] = alpha ? state : state | 0xFF00_0000
            }
        } else {
            context.setFillColor(CGColor(red: 0, green: 0.5, blue: 1, alpha: alpha ? 0.5 : 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        return context.makeImage()!
    }

    static func write(_ image: CGImage, as type: UTType, to url: URL, orientation: Int? = nil) throws {
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
        let properties = orientation.map { [kCGImagePropertyOrientation: $0] as CFDictionary }
        CGImageDestinationAddImage(destination, image, properties)
        #expect(CGImageDestinationFinalize(destination))
    }

    static func writeGIF(_ frames: [CGImage], to url: URL) throws {
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, frames.count, nil))
        for frame in frames { CGImageDestinationAddImage(destination, frame, nil) }
        #expect(CGImageDestinationFinalize(destination))
    }

    static func pixelSize(_ data: Data) -> [Int]? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int, let height = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return [width, height]
    }

    @Test func aSmallPNGPassesThroughUnchanged() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let url = temp.url.appending(path: "a.png")
        try Self.write(Self.image(width: 10, height: 10, alpha: true, noise: false), as: .png, to: url)
        #expect(ImageNormalizer.encode(url, limits: .claude) == .init(mediaType: "image/png", data: try Data(contentsOf: url)))
        #expect(ImageNormalizer.encode(url, limits: nil)?.data == (try Data(contentsOf: url)))
    }

    @Test func aJPEGKeepsItsType() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let url = temp.url.appending(path: "a.jpg")
        try Self.write(Self.image(width: 10, height: 10, alpha: false, noise: false), as: .jpeg, to: url)
        #expect(ImageNormalizer.encode(url, limits: .claude)?.mediaType == "image/jpeg")
    }

    @Test(arguments: [UTType.tiff, UTType.heic, UTType.bmp])
    func otherFormatsBecomePNGAtFullSize(_ type: UTType) throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let url = temp.url.appending(path: "a.\(type.preferredFilenameExtension ?? "img")")
        try Self.write(Self.image(width: 20, height: 12, alpha: true, noise: false), as: type, to: url)
        for limits in [ImageNormalizer.Limits.claude, nil] {
            let encoded = try #require(ImageNormalizer.encode(url, limits: limits))
            #expect(encoded.mediaType == "image/png")
            #expect(Self.pixelSize(encoded.data) == [20, 12])
        }
    }

    @Test func claudesLongEdgeLimitDownscales() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let url = temp.url.appending(path: "wide.png")
        try Self.write(Self.image(width: 9000, height: 20, alpha: false, noise: false), as: .png, to: url)
        let encoded = try #require(ImageNormalizer.encode(url, limits: .claude))
        #expect((Self.pixelSize(encoded.data)?.max() ?? .max) <= ImageNormalizer.Limits.claude.maxLongEdge)
        // Format only: a native PNG is left alone whatever its size.
        #expect(ImageNormalizer.encode(url, limits: nil)?.data == (try Data(contentsOf: url)))
    }

    @Test func anOpaqueImageOverClaudesByteLimitBecomesAJPEGWithinIt() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let url = temp.url.appending(path: "noise.png")
        try Self.write(Self.image(width: 2000, height: 2000, alpha: false, noise: true), as: .png, to: url)
        let encoded = try #require(ImageNormalizer.encode(url, limits: .claude))
        #expect(encoded.mediaType == "image/jpeg")
        #expect(encoded.data.base64EncodedString().utf8.count <= 5_000_000)
    }

    @Test func aTransparentImageOverClaudesByteLimitStaysPNGAndShrinks() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let url = temp.url.appending(path: "alpha.png")
        try Self.write(Self.image(width: 2000, height: 2000, alpha: true, noise: true), as: .png, to: url)
        let encoded = try #require(ImageNormalizer.encode(url, limits: .claude))
        #expect(encoded.mediaType == "image/png")
        #expect(encoded.data.base64EncodedString().utf8.count <= 5_000_000)
        #expect((Self.pixelSize(encoded.data)?.first ?? .max) < 2000)
    }

    @Test func nonImagesAndMissingFilesAreNil() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let url = temp.url.appending(path: "a.txt")
        try Data("text".utf8).write(to: url)
        #expect(ImageNormalizer.encode(url, limits: .claude) == nil)
        #expect(ImageNormalizer.encode(temp.url.appending(path: "missing.png"), limits: nil) == nil)
        #expect(ImageNormalizer.compatibleFile(for: url) == nil)
    }

    @Test(arguments: [UTType.heic, UTType.tiff])
    func compatibleFileWritesAPNGSiblingOnceAndReusesIt(_ type: UTType) throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let url = temp.url.appending(path: "photo.\(type.preferredFilenameExtension ?? "img")")
        try Self.write(Self.image(width: 30, height: 20, alpha: false, noise: false), as: type, to: url)
        let converted = try #require(ImageNormalizer.compatibleFile(for: url))
        #expect(converted == temp.url.appending(path: ImageNormalizer.convertedName))
        #expect(Self.pixelSize(try Data(contentsOf: converted)) == [30, 20])
        #expect((try FileManager.default.attributesOfItem(atPath: converted.path)[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: converted.path)
        #expect(ImageNormalizer.compatibleFile(for: url) == converted)
        #expect((try FileManager.default.attributesOfItem(atPath: converted.path)[.modificationDate] as? Date) == Date(timeIntervalSince1970: 1)) // reused, not rewritten
    }

    @Test func theConvertedSiblingIsDeletedWithItsStoreEntry() async throws {
        let rig = try AttachmentStoreTests.Rig()
        defer { rig.temp.remove() }
        let source = rig.temp.url.appending(path: "photo.heic")
        try Self.write(Self.image(width: 8, height: 8, alpha: false, noise: false), as: .heic, to: source)
        let info = try await rig.put(Data(contentsOf: source), name: "photo.heic", kind: .image)
        let stored = try #require(await rig.store.fileURL(info.id, in: rig.location))
        let converted = try #require(ImageNormalizer.compatibleFile(for: stored))
        #expect(converted.lastPathComponent == ImageNormalizer.convertedName)
        #expect(FileManager.default.fileExists(atPath: converted.path))
        rig.clock.advance(AttachmentStore.unsentLifetime + 1)
        await rig.store.sweep()
        #expect(await rig.store.info(info.id, in: rig.location) == nil)
        #expect(!FileManager.default.fileExists(atPath: converted.path))
        #expect(!FileManager.default.fileExists(atPath: stored.deletingLastPathComponent().path))
    }

    @Test(arguments: [2, 6, 8])
    func compatibleFileOfARotatedNativeJPEGIsAnUprightPNGSiblingReusedOnTheNextCall(_ orientation: Int) throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let url = temp.url.appending(path: "rotated.jpg")
        try Self.write(Self.image(width: 40, height: 20, alpha: false, noise: false), as: .jpeg, to: url, orientation: orientation)
        let converted = try #require(ImageNormalizer.compatibleFile(for: url))
        #expect(converted == temp.url.appending(path: ImageNormalizer.convertedName))
        #expect(Self.pixelSize(try Data(contentsOf: converted)) == (orientation >= 5 ? [20, 40] : [40, 20]))
        #expect((try FileManager.default.attributesOfItem(atPath: converted.path)[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: converted.path)
        #expect(ImageNormalizer.compatibleFile(for: url) == converted)
        #expect((try FileManager.default.attributesOfItem(atPath: converted.path)[.modificationDate] as? Date) == Date(timeIntervalSince1970: 1))
    }

    @Test func compatibleFileOfAnUprightNativeJPEGIsTheImageItself() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let url = temp.url.appending(path: "plain.jpg")
        try Self.write(Self.image(width: 40, height: 20, alpha: false, noise: false), as: .jpeg, to: url, orientation: 1)
        #expect(ImageNormalizer.compatibleFile(for: url) == url)
        #expect(!FileManager.default.fileExists(atPath: temp.url.appending(path: ImageNormalizer.convertedName).path))
    }

    @Test func aHugeImageIsConvertedWithinTheDecodeBound() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let url = temp.url.appending(path: "huge.tiff")
        try Self.write(Self.image(width: 9000, height: 40, alpha: false, noise: false), as: .tiff, to: url)
        let converted = try #require(ImageNormalizer.compatibleFile(for: url))
        let size = try #require(Self.pixelSize(try Data(contentsOf: converted)))
        #expect(size.max() == ImageNormalizer.maxConvertedLongEdge)
        #expect(size[0] > size[1])
    }

    @Test func anOldUnversionedSiblingIsNotReused() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let url = temp.url.appending(path: "photo.heic")
        try Self.write(Self.image(width: 30, height: 20, alpha: false, noise: false), as: .heic, to: url)
        let old = temp.url.appending(path: ".converted.png")
        try Data("stale".utf8).write(to: old)
        let converted = try #require(ImageNormalizer.compatibleFile(for: url))
        #expect(ImageNormalizer.convertedName == ".converted-v1.png")
        #expect(converted == temp.url.appending(path: ".converted-v1.png"))
        #expect(Self.pixelSize(try Data(contentsOf: converted)) == [30, 20])
        #expect(try Data(contentsOf: old) == Data("stale".utf8))
    }

    @Test func compatibleFileOfANativeImageIsTheImage() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let url = temp.url.appending(path: "a.png")
        try Self.write(Self.image(width: 4, height: 4, alpha: true, noise: false), as: .png, to: url)
        #expect(ImageNormalizer.compatibleFile(for: url) == url)
        #expect(!FileManager.default.fileExists(atPath: temp.url.appending(path: ImageNormalizer.convertedName).path))
    }

    @Test func anOversizeOrientedJPEGComesOutUpright() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let url = temp.url.appending(path: "rotated.jpg")
        // Stored 9000x20 with orientation 6 (rotate 90 degrees clockwise): upright it is 20 wide and 9000 tall.
        try Self.write(Self.image(width: 9000, height: 20, alpha: false, noise: false), as: .jpeg, to: url, orientation: 6)
        let encoded = try #require(ImageNormalizer.encode(url, limits: .claude))
        let size = try #require(Self.pixelSize(encoded.data))
        #expect(size[0] < size[1])
        #expect(size[1] <= ImageNormalizer.Limits.claude.maxLongEdge)
    }

    @Test func aNativeJPEGWithinLimitsButRotatedByExifIsReencodedUpright() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let url = temp.url.appending(path: "rotated.jpg")
        try Self.write(Self.image(width: 40, height: 20, alpha: false, noise: false), as: .jpeg, to: url, orientation: 6)
        let encoded = try #require(ImageNormalizer.encode(url, limits: .claude))
        #expect(encoded.mediaType == "image/jpeg")
        #expect(Self.pixelSize(encoded.data) == [20, 40])
        #expect(encoded.data != (try Data(contentsOf: url)))
        // Orientation 1 is untouched.
        let plain = temp.url.appending(path: "plain.jpg")
        try Self.write(Self.image(width: 40, height: 20, alpha: false, noise: false), as: .jpeg, to: plain, orientation: 1)
        #expect(ImageNormalizer.encode(plain, limits: .claude)?.data == (try Data(contentsOf: plain)))
    }

    @Test func anOverLimitAnimatedGIFBecomesItsFirstFrameDeterministically() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let url = temp.url.appending(path: "anim.gif")
        try Self.writeGIF([Self.image(width: 9000, height: 20, alpha: false, noise: false), Self.image(width: 9000, height: 20, alpha: false, noise: true)], to: url)
        let first = try #require(ImageNormalizer.encode(url, limits: .claude))
        #expect(["image/png", "image/jpeg"].contains(first.mediaType))
        #expect((Self.pixelSize(first.data)?.max() ?? .max) <= ImageNormalizer.Limits.claude.maxLongEdge)
        #expect(ImageNormalizer.encode(url, limits: .claude) == first)
        // Frame 0 is flat colour: its encoding is tiny, which the noise frame's never would be.
        #expect(first.data.count < 100_000)
    }

    @Test(arguments: [UTType.tiff, UTType.heic])
    func aTransparentImageOverClaudesLimitsStaysPNG(_ type: UTType) throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let url = temp.url.appending(path: "alpha.\(type.preferredFilenameExtension ?? "img")")
        try Self.write(Self.image(width: 2000, height: 2000, alpha: true, noise: true), as: type, to: url)
        let encoded = try #require(ImageNormalizer.encode(url, limits: .claude))
        #expect(encoded.mediaType == "image/png")
        #expect(encoded.data.count <= ImageNormalizer.Limits.claude.maxEncodedBytes)
    }

    @Test func impossibleLimitsEndInNilInsteadOfLooping() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let url = temp.url.appending(path: "a.png")
        try Self.write(Self.image(width: 300, height: 300, alpha: false, noise: true), as: .png, to: url)
        #expect(ImageNormalizer.encode(url, limits: .init(maxEncodedBytes: 0, maxLongEdge: 0)) == nil)
        #expect(ImageNormalizer.encode(url, limits: .init(maxEncodedBytes: 0, maxLongEdge: 4000)) == nil)
        #expect(ImageNormalizer.encode(url, limits: .init(maxEncodedBytes: 1000, maxLongEdge: 10)) == nil)
    }

    @Test func thePerImageBudgetSharesTheTurnTotal() {
        #expect(ImageNormalizer.Limits.claude(imageCount: 1).maxEncodedBytes == 3_750_000)
        #expect(ImageNormalizer.Limits.claude(imageCount: 0).maxEncodedBytes == 3_750_000)
        #expect(ImageNormalizer.Limits.claude(imageCount: 4).maxEncodedBytes == 3_750_000)
        #expect(ImageNormalizer.Limits.claude(imageCount: 20).maxEncodedBytes == 1_200_000 / 4 * 3)
        #expect(ImageNormalizer.Limits.claude(imageCount: 20).maxLongEdge == 8000)
    }
}
