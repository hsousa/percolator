import AppKit
import Foundation
import PercolatorProtocol
import Testing
@testable import Percolator_Dev

@MainActor
@Suite(.timeLimit(.minutes(1))) struct TabFaviconTests {
    /// A 1x1 PNG.
    static let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!

    @Test func aValidPNGDecodesAndRepeatsComeFromTheCache() throws {
        let image = try #require(TabFavicon.image(Self.png))
        #expect(image.size.width > 0)
        #expect(TabFavicon.image(Self.png) === image)
    }

    @Test func anythingElseKeepsTheGlobe() {
        // PNG signature, garbage after it: passes the wire check, fails to decode.
        #expect(TabFavicon.image(Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3])) == nil)
        // A decodable image that isn't a PNG (a TIFF) is refused before decoding.
        let tiff = NSImage(size: NSSize(width: 2, height: 2), flipped: false) { _ in true }.tiffRepresentation ?? Data()
        #expect(NSImage(data: tiff) != nil, "the TIFF itself decodes")
        #expect(TabFavicon.image(tiff) == nil)
        #expect(TabFavicon.image(Data()) == nil)
    }
}
