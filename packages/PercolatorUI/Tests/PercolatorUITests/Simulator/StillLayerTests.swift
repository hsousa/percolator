#if os(macOS)
import AppKit
import CoreGraphics
import Foundation
import ImageIO
import PercolatorClient
import Testing
@testable import PercolatorUI

/// The still over the video (#1521).
@MainActor @Suite(.timeLimit(.minutes(1))) struct StillLayerTests {
    private func png(_ width: Int, _ height: Int, space: CFString = CGColorSpace.displayP3, type: String = "public.png") throws -> Data {
        let colours = try #require(CGColorSpace(name: space))
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: colours, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(try #require(CGColor(colorSpace: colours, components: [1, 0.5, 0, 1])))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, type as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    /// The decoder shows and hides in order on the main queue: what it queued before this has run.
    private func mainQueueDrained() async {
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
    }

    @Test func aStillShowsInItsOwnColoursAndFollowsTheVideoLayer() async throws {
        let decoder = LaneDecoder()
        let layer = decoder.stillHost
        layer.frame = CGRect(x: 0, y: 0, width: 100, height: 50)
        #expect(layer.still.isHidden)
        let prepared = try #require(await decoder.prepareStill(BrowserStill(width: 8, height: 4, png: try png(8, 4))))
        #expect(layer.still.isHidden, "ready, not shown")
        await decoder.showStill(prepared)
        await mainQueueDrained()
        #expect(!layer.still.isHidden)
        let image = try #require(layer.still.contents) as! CGImage
        #expect(image.width == 8 && image.height == 4)
        #expect(image.colorSpace?.name == CGColorSpace.displayP3)
        #expect(layer.still.frame == layer.bounds)
        layer.frame = CGRect(x: 5, y: 5, width: 300, height: 150)
        layer.layoutIfNeeded()
        #expect(layer.still.frame == CGRect(x: 0, y: 0, width: 300, height: 150))
        await decoder.hideStill()
        await mainQueueDrained()
        #expect(layer.still.isHidden)
        #expect(layer.still.contents == nil, "its memory goes too")
    }

    @Test func onlyAWholePngOfTheSaidSizeIsUsed() async throws {
        let good = try png(8, 4)
        #expect(StillImage.decode(BrowserStill(width: 8, height: 4, png: good)) != nil)
        #expect(StillImage.decode(BrowserStill(width: 8, height: 5, png: good)) == nil)
        #expect(StillImage.decode(BrowserStill(width: 0, height: 0, png: good)) == nil)
        #expect(StillImage.decode(BrowserStill(width: 60_000, height: 60_000, png: good)) == nil)
        #expect(StillImage.decode(BrowserStill(width: 8, height: 4, png: Data("nonsense".utf8))) == nil)
        #expect(StillImage.decode(BrowserStill(width: 8, height: 4, png: Data())) == nil)
        #expect(StillImage.decode(BrowserStill(width: 8, height: 4, png: try png(8, 4, type: "public.jpeg"))) == nil)
        let decoder = LaneDecoder()
        #expect(await decoder.prepareStill(BrowserStill(width: 8, height: 4, png: good.prefix(good.count / 2))) == nil)
    }
}
#endif
