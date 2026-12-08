import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import PercolatorProtocol

/// #271: the shared resize rule (`ImageResizer`) and the preset's wire/config value (`ImageSizePreset`).
@Suite(.timeLimit(.minutes(1))) struct ImageSizingTests {
    /// A `width` x `height` image encoded as `type`, with `properties` (EXIF, GPS, orientation) on frame 0; `frames` > 1
    /// makes an animated one.
    static func image(_ width: Int, _ height: Int, type: UTType = .png, alpha: Bool = false, frames: Int = 1,
                      properties: [CFString: Any] = [:]) -> Data {
        let info = alpha ? CGImageAlphaInfo.premultipliedLast.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info)!
        context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: alpha ? 0.5 : 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width / 3, height: height / 5))
        let picture = context.makeImage()!
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, frames, nil)!
        for _ in 0..<frames { CGImageDestinationAddImage(destination, picture, properties as CFDictionary) }
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    static func properties(_ data: Data) -> [CFString: Any] {
        let source = CGImageSourceCreateWithData(data as CFData, nil)!
        return CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
    }

    @Test func presetsFitTheLongEdgeAndOriginalKeepsTheImage() {
        #expect(ImageSizePreset.allCases.map(\.longEdge) == [nil, 2048, 1568, 1024])
        #expect(ImageSizePreset.standard == .large)
        let png = Self.image(3024, 1964)
        #expect(ImageResizer.resize(.data(png), to: .original) == nil)
        let all = ImageResizer.resizeAll(.data(png))
        #expect(Set(all.keys) == [.large, .medium, .small])
        #expect(all[.large].map { [$0.width, $0.height] } == [2048, 1330])
        #expect(all[.medium].map { [$0.width, $0.height] } == [1568, 1018])
        #expect(all[.small].map { [$0.width, $0.height] } == [1024, 665])
        for resized in all.values {
            #expect(resized.mimeType == "image/png")
            #expect(ImageResizer.probe(.data(resized.data)) == ImageResizer.Probe(width: resized.width, height: resized.height, resizable: true))
            #expect(resized.data.count < png.count)
        }
    }

    @Test func anImageWithinTheEdgeIsNeverUpscaledOrReencoded() {
        let png = Self.image(1200, 800)
        #expect(ImageResizer.resize(.data(png), to: .large) == nil)
        #expect(ImageResizer.resize(.data(png), to: .medium) == nil)
        #expect(ImageResizer.resize(.data(png), to: .small)?.width == 1024)
        let small = ImageResizer.fitted(width: 10, height: 20, longEdge: 1024)
        #expect(small.width == 10 && small.height == 20)
        let wide = ImageResizer.fitted(width: 4000, height: 1, longEdge: 1024)
        #expect(wide.width == 1024 && wide.height == 1)
    }

    @Test func formatsFollowTheSource() throws {
        let jpeg = try #require(ImageResizer.resize(.data(Self.image(3000, 2000, type: .jpeg)), to: .small))
        #expect(jpeg.mimeType == "image/jpeg")
        let opaqueTIFF = try #require(ImageResizer.resize(.data(Self.image(3000, 2000, type: .tiff)), to: .small))
        #expect(opaqueTIFF.mimeType == "image/jpeg")
        let alphaTIFF = try #require(ImageResizer.resize(.data(Self.image(3000, 2000, type: .tiff, alpha: true)), to: .small))
        #expect(alphaTIFF.mimeType == "image/png")
        #expect(Self.properties(alphaTIFF.data)[kCGImagePropertyHasAlpha] as? Bool == true)
    }

    @Test func orientationIsAppliedAndMetadataKept() throws {
        let gps: [CFString: Any] = [kCGImagePropertyGPSLatitude: 38.7, kCGImagePropertyGPSLatitudeRef: "N"]
        let exif: [CFString: Any] = [kCGImagePropertyExifUserComment: "kept"]
        let jpeg = Self.image(3000, 2000, type: .jpeg, properties: [
            kCGImagePropertyOrientation: 6, kCGImagePropertyGPSDictionary: gps, kCGImagePropertyExifDictionary: exif,
        ])
        #expect(ImageResizer.probe(.data(jpeg)) == ImageResizer.Probe(width: 2000, height: 3000, resizable: true))
        let resized = try #require(ImageResizer.resize(.data(jpeg), to: .small))
        #expect(resized.width == 683 && resized.height == 1024)
        let props = Self.properties(resized.data)
        #expect((props[kCGImagePropertyOrientation] as? Int ?? 1) == 1)
        #expect(props[kCGImagePropertyPixelWidth] as? Int == 683)
        let keptGPS = try #require(props[kCGImagePropertyGPSDictionary] as? [CFString: Any])
        #expect(keptGPS[kCGImagePropertyGPSLatitude] as? Double == 38.7)
        let keptExif = try #require(props[kCGImagePropertyExifDictionary] as? [CFString: Any])
        #expect(keptExif[kCGImagePropertyExifUserComment] as? String == "kept")
        #expect(keptExif[kCGImagePropertyExifPixelXDimension] as? Int == 683)
    }

    @Test func animatedImagesPDFsAndNonImagesAreLeftAlone() throws {
        let gif = Self.image(3000, 2000, type: .gif, frames: 2)
        #expect(ImageResizer.probe(.data(gif))?.resizable == false)
        #expect(ImageResizer.resizeAll(.data(gif)).isEmpty)
        let pdf = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 3000, height: 2000)
        let context = try #require(CGContext(consumer: CGDataConsumer(data: pdf)!, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        context.endPDFPage()
        context.closePDF()
        #expect(ImageResizer.probe(.data(pdf as Data)) == nil)
        #expect(ImageResizer.resizeAll(.data(pdf as Data)).isEmpty)
        #expect(ImageResizer.probe(.data(Data("not an image".utf8))) == nil)
        #expect(ImageResizer.resizeAll(.data(Data())).isEmpty)
    }

    @Test func aFileReadsLikeItsBytes() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "image-sizing-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: file) }
        try Self.image(3024, 1964).write(to: file)
        #expect(ImageResizer.resize(.file(file), to: .medium)?.width == 1568)
        #expect(ImageResizer.resize(.file(file.appending(path: "missing")), to: .medium) == nil)
    }

    @Test func aResizedFileTakesItsNewTypesExtension() {
        #expect(ImageResizer.fileName("scan.tiff", for: "image/jpeg") == "scan.jpeg")
        #expect(ImageResizer.fileName("a.jpg", for: "image/jpeg") == "a.jpg")
        #expect(ImageResizer.fileName("noext", for: "image/png") == "noext.png")
        #expect(ImageResizer.fileName("a.png", for: "application/x-unknown-thing") == "a.png")
    }

    @Test func aBoundedJPEGFitsTheEdgeAndTheBytesShrinkingWhenItMust() throws {
        let source = Self.image(1200, 600)
        let roomy = try #require(ImageResizer.jpeg(.data(source), longEdge: 640, maxBytes: 256 * 1024))
        #expect(roomy.mimeType == "image/jpeg" && roomy.width == 640 && roomy.height == 320)
        let small = try #require(ImageResizer.jpeg(.data(Self.image(30, 60)), longEdge: 640, maxBytes: 256 * 1024))
        #expect(small.width == 30 && small.height == 60, "never enlarged")
        // Too tight for the full edge at any quality: a smaller picture.
        let tight = try #require(ImageResizer.jpeg(.data(source), longEdge: 640, maxBytes: 3000))
        #expect(tight.data.count <= 3000 && tight.width < 640)
        #expect(ImageResizer.jpeg(.data(source), longEdge: 640, maxBytes: 10) == nil, "never fits")
        #expect(ImageResizer.jpeg(.data(Data("text".utf8)), longEdge: 640, maxBytes: 1000) == nil)
    }

    @Test func presetWireValuesAndUnknownOnes() throws {
        #expect(String(decoding: try PercolatorJSON.encoder().encode(ImageSizePreset.medium), as: UTF8.self) == #""medium""#)
        #expect(try PercolatorJSON.decoder().decode(ImageSizePreset.self, from: Data(#""huge""#.utf8)) == .original)
        #expect(ImageSizePreset(setting: "small") == .small)
        #expect(ImageSizePreset(setting: "huge") == nil)
        #expect(ImageSizePreset(setting: nil) == nil)
    }
}
