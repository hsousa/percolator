import CoreGraphics
import Foundation
import ImageIO
import PercolatorProtocol
import Testing
import UniformTypeIdentifiers
@testable import PercolatorCore

/// What fetched bytes become (#1663): judged by content, shrunk, animated GIFs whole.
@Suite(.timeLimit(.minutes(1))) struct PanelImagePictureTests {
    static func encoded(_ type: UTType, width: Int = 8, height: Int = 8, frames: Int = 1, alpha: Bool = false) throws -> Data {
        let info = alpha ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info.rawValue))
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, type.identifier as CFString, frames, nil))
        for frame in 0..<frames {
            context.setFillColor(CGColor(red: frame.isMultiple(of: 2) ? 1 : 0, green: 0.5, blue: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
            CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
        }
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    private func read(_ data: Data) throws -> (type: String, width: Int, height: Int, frames: Int) {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        return (try #require(CGImageSourceGetType(source)) as String, image.width, image.height, CGImageSourceGetCount(source))
    }

    @Test(arguments: [UTType.png, .jpeg]) func aSmallPNGOrJPEGGoesAsItIs(type: UTType) throws {
        let data = try Self.encoded(type)
        #expect(try PanelImagePicture.prepare(data) == data)
    }

    @Test func otherStillsBecomePNGOrJPEG() throws {
        #expect(try read(PanelImagePicture.prepare(Self.encoded(.heic, width: 64, height: 64))).type == UTType.jpeg.identifier)
        #expect(try read(PanelImagePicture.prepare(Self.encoded(.gif, alpha: true))).type == UTType.png.identifier)
    }

    @Test func aLargeStillIsShrunk() throws {
        let shown = try read(PanelImagePicture.prepare(Self.encoded(.png, width: 4096, height: 4096)))
        #expect(shown.width == 2048 && shown.height == 2048)
    }

    /// A long screenshot stays readable: its pixels count, not its long edge alone.
    @Test func aTallStillKeepsItsWidthReadable() throws {
        let shown = try read(PanelImagePicture.prepare(Self.encoded(.png, width: 1200, height: 8000)))
        #expect(shown.width > 780 && shown.width * shown.height <= 1 << 22)
        let small = try Self.encoded(.png, width: 600, height: 4000)
        #expect(try PanelImagePicture.prepare(small) == small)
        #expect(try read(PanelImagePicture.prepare(Self.encoded(.png, width: 20_000, height: 20))).width == 8192)
    }

    @Test func anAnimatedGIFKeepsItsFramesUnlessItsCanvasIsHuge() throws {
        let data = try Self.encoded(.gif, frames: 3)
        #expect(try PanelImagePicture.prepare(data) == data)
        #expect(try read(PanelImagePicture.prepare(Self.encoded(.gif, width: 3000, height: 2000, frames: 2))).frames == 1)
    }

    @Test func aTooLargeAnimationIsItsFirstFrame() throws {
        var data = try Self.encoded(.gif, frames: 3)
        data.append(Data(count: PanelImage.maxBytes))
        #expect(try read(PanelImagePicture.prepare(data)).frames == 1)
    }

    @Test func whatIsNoPictureIsRefused() throws {
        let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="8" height="8"><rect width="8" height="8"/></svg>"#
        for data in [Data(), Data("<html>".utf8), Data(svg.utf8), try Self.encoded(.tiff)] {
            #expect(throws: PanelImageProblem.self) { try PanelImagePicture.prepare(data) }
        }
    }

    /// A header claiming a size nobody could decode is refused by the header alone.
    @Test func ahugeCanvasIsNeverDecoded() throws {
        var data = try Self.encoded(.gif)
        data.replaceSubrange(6..<10, with: [0xff, 0xff, 0xff, 0xff])
        #expect(throws: PanelImageProblem.self) { try PanelImagePicture.prepare(data) }
    }
}
