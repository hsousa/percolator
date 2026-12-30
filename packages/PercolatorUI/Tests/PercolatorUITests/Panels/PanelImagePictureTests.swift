import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import PercolatorUI

/// Decoding and playing a remote image (#1663).
@MainActor @Suite(.timeLimit(.minutes(1))) struct PanelImagePictureTests {
    static func data(width: Int, height: Int, frames: Int = 1, orientation: Int? = nil) throws -> Data {
        let type = frames > 1 ? UTType.gif : orientation == nil ? .png : .jpeg
        let out = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(out, type.identifier as CFString, frames, nil))
        for frame in 0..<frames {
            let context = try #require(CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(CGColor(red: frame.isMultiple(of: 2) ? 1 : 0, green: 0.4, blue: 0.8, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            var properties: [CFString: Any] = [:]
            if frames > 1 { properties[kCGImagePropertyGIFDictionary] = [kCGImagePropertyGIFDelayTime: 0.02] }
            if let orientation { properties[kCGImagePropertyOrientation] = orientation }
            CGImageDestinationAddImage(destination, try #require(context.makeImage()), properties as CFDictionary)
        }
        #expect(CGImageDestinationFinalize(destination))
        return out as Data
    }

    @Test func aStillDecodesUprightAtItsOwnSize() async throws {
        let still = try #require(await PanelImagePicture.decode(try Self.data(width: 60, height: 30)))
        #expect(still.pixels == CGSize(width: 60, height: 30) && !still.isAnimated)
        let turned = try #require(await PanelImagePicture.decode(try Self.data(width: 60, height: 30, orientation: 6)))
        #expect(turned.pixels == CGSize(width: 30, height: 60))
    }

    @Test func aWideAnimationDrawsSmallerButKeepsItsSize() async throws {
        let wide = try #require(await PanelImagePicture.decode(try Self.data(width: 10_000, height: 32, frames: 2)))
        #expect(wide.isAnimated && wide.image.width == 8192 && wide.pixels.width == 10_000)
    }

    @Test func aTallStillKeepsItsWidth() async throws {
        let tall = try #require(await PanelImagePicture.decode(try Self.data(width: 700, height: 5000)))
        #expect(tall.image.width == 700 && tall.image.height == 5000)
    }

    @Test func whatIsntAPictureDecodesToNothing() async {
        #expect(await PanelImagePicture.decode(Data("<html>".utf8)) == nil)
    }

    @Test func thePlayerDrawsFramesUntilStopped() async throws {
        let player = PanelImagePlayer()
        player.play(try Self.data(width: 8, height: 8, frames: 3))
        #expect(player.isPlaying)
        #expect(await waitUntil { player.frame != nil })
        player.stop()
        let last = player.frame
        await runMainLoop(for: 0.1)
        #expect(!player.isPlaying && player.frame === last)
        player.reset()
        #expect(player.frame == nil)
    }

    @Test func aPlayerOfNoPictureDoesntPlay() {
        let player = PanelImagePlayer()
        player.play(Data("x".utf8))
        #expect(!player.isPlaying)
    }
}
