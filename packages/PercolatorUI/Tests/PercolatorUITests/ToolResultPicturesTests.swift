#if os(macOS)
import AppKit
import CoreGraphics
import Foundation
import ImageIO
import PercolatorProtocol
import SwiftUI
import Testing
import UniformTypeIdentifiers

@testable import PercolatorUI

/// Tool result pictures in the transcript (#318): decoded from `ToolResult.images`, drawn in the tool row above its text;
/// a screenshot row with a picture opens expanded.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct ToolResultPicturesTests {
    static func jpeg(width: Int, height: Int) -> Data {
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        let data = NSMutableData()
        if let image = context?.makeImage(), let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) {
            CGImageDestinationAddImage(destination, image, nil)
            CGImageDestinationFinalize(destination)
        }
        return data as Data
    }

    static func screenshotRow(images: [ToolResultImage]?, name: String = "mcp__percolator__browser_screenshot") -> ToolRow {
        let result = ToolResult(toolUseID: "t", content: "Screenshot of mac:b1 640x400 pixels.\n[image]", isError: false, truncated: false, images: images)
        return ToolRow(id: "t", name: name, input: .object(["tab": .string("mac:b1")]), result: result, children: [])
    }

    @Test func picturesDecodeAndBadOnesAreSkipped() {
        let good = ToolResultImage(mimeType: "image/jpeg", data: Self.jpeg(width: 64, height: 40), width: 64, height: 40)
        let bad = ToolResultImage(mimeType: "image/jpeg", data: Data([1, 2, 3]), width: 1, height: 1)
        let row = Self.screenshotRow(images: [good, bad])
        let images = ToolResultPictures.images(of: row.result!)
        #expect(images.count == 1)
        #expect(images.first?.width == 64)
        #expect(ToolResultPictures.images(of: Self.screenshotRow(images: nil).result!).isEmpty)
        #expect(ToolResultPictures.images(of: Self.screenshotRow(images: []).result!).isEmpty)
    }

    @Test func repeatedEvaluationDecodesEachPictureOnce() {
        let picture = ToolResultImage(mimeType: "image/jpeg", data: Self.jpeg(width: 50, height: 30), width: 50, height: 30)
        let result = Self.screenshotRow(images: [picture]).result!
        let before = ToolResultPictures.decodeCount
        for _ in 0..<5 { #expect(ToolResultPictures.images(of: result).count == 1) }
        #expect(ToolResultPictures.decodeCount == before + 1)
        // Rendering and measuring the body reuses the cached decode too.
        let host = NSHostingView(rootView: ToolBody(tool: Self.screenshotRow(images: [picture])).frame(width: 500))
        _ = host.fittingSize
        #expect(ToolResultPictures.decodeCount == before + 1)
    }

    @Test func picturesSharingALongPrefixDoNotShareACacheEntry() {
        let base = Self.jpeg(width: 40, height: 30)
        let first = ToolResultImage(mimeType: "image/jpeg", data: base + Data(repeating: 1, count: 64), width: 40, height: 30)
        let second = ToolResultImage(mimeType: "image/jpeg", data: base + Data(repeating: 2, count: 64), width: 40, height: 30)
        let before = ToolResultPictures.decodeCount
        _ = ToolResultPictures.images(of: ToolResult(toolUseID: "prefix", content: "", isError: false, truncated: false, images: [first]))
        _ = ToolResultPictures.images(of: ToolResult(toolUseID: "prefix", content: "", isError: false, truncated: false, images: [second]))
        #expect(ToolResultPictures.decodeCount == before + 2)
    }

    /// #639: a hit needs no hash of the bytes, also when equal bytes arrive in a fresh `Data` (a re-decoded event); two
    /// pictures of one result keep their own entries.
    @Test func equalBytesInAFreshCopyHitAndEachPictureOfAResultIsCachedApart() {
        let images = [
            ToolResultImage(mimeType: "image/jpeg", data: Self.jpeg(width: 30, height: 20), width: 30, height: 20),
            ToolResultImage(mimeType: "image/jpeg", data: Self.jpeg(width: 20, height: 30), width: 20, height: 30),
        ]
        let result = ToolResult(toolUseID: "copy", content: "", isError: false, truncated: false, images: images)
        let before = ToolResultPictures.decodeCount
        #expect(ToolResultPictures.images(of: result).map(\.width) == [30, 20])
        #expect(ToolResultPictures.images(of: result).map(\.width) == [30, 20])
        let copies = images.map {
            ToolResultImage(mimeType: $0.mimeType, data: Data(Array($0.data)), width: $0.width, height: $0.height)
        }
        let copied = ToolResult(toolUseID: "copy", content: "", isError: false, truncated: false, images: copies)
        let comparisons = ToolResultPictures.byteComparisons
        #expect(ToolResultPictures.images(of: copied).map(\.width) == [30, 20])
        #expect(ToolResultPictures.byteComparisons == comparisons + 2)
        // The cache now holds the copies' storage: later passes are pointer checks.
        #expect(ToolResultPictures.images(of: copied).map(\.width) == [30, 20])
        #expect(ToolResultPictures.byteComparisons == comparisons + 2)
        #expect(ToolResultPictures.decodeCount == before + 2)
    }

    @Test func aScreenshotRowWithAPictureOpensExpandedAndOneWithoutDoesnt() {
        let picture = ToolResultImage(mimeType: "image/jpeg", data: Self.jpeg(width: 64, height: 40), width: 64, height: 40)
        #expect(ToolSummary(Self.screenshotRow(images: [picture])).expandsByDefault)
        #expect(!ToolSummary(Self.screenshotRow(images: nil)).expandsByDefault)
        #expect(!ToolSummary(Self.screenshotRow(images: [picture], name: "mcp__percolator__browser_click")).expandsByDefault)
    }

    @Test func theToolBodyDrawsThePictureAboveTheText() {
        let picture = ToolResultImage(mimeType: "image/jpeg", data: Self.jpeg(width: 640, height: 400), width: 640, height: 400)
        let with = NSHostingView(rootView: ToolBody(tool: Self.screenshotRow(images: [picture])).frame(width: 500))
        let without = NSHostingView(rootView: ToolBody(tool: Self.screenshotRow(images: nil)).frame(width: 500))
        #expect(with.fittingSize.height >= without.fittingSize.height + 100, "\(with.fittingSize) vs \(without.fittingSize)")
    }
}
#endif
