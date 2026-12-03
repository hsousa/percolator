import CoreGraphics
import Testing
@testable import PercolatorUI

/// #479: a reply's file image as the drawn iOS cell exposes it (the Mac's `configureImage`): loaded = a button named as
/// the image, unreadable = an "Image unavailable" note, loading = no element.
@Suite(.timeLimit(.minutes(1))) struct InlineImageAccessibilityTests {
    static let slot = InlineImageSlot(rect: CGRect(x: 0, y: 0, width: 240, height: 160), path: "shot.png", caption: "Screenshot")

    static func image() throws -> CGImage {
        let context = try #require(CGContext(
            data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        return try #require(context.makeImage())
    }

    @Test func aLoadedImageIsAButtonNamedAsTheImage() throws {
        let element = try #require(InlineImageAccessibility(slot: Self.slot, thumbnail: .image(try Self.image())))
        #expect(element == InlineImageAccessibility(id: "inline-image-shot.png", label: "Screenshot", value: nil, isButton: true))
    }

    @Test func anUnreadableImageIsANote() throws {
        let element = try #require(InlineImageAccessibility(slot: Self.slot, thumbnail: .unavailable))
        #expect(element == InlineImageAccessibility(id: "inline-image-unavailable", label: nil, value: "Image unavailable", isButton: false))
    }

    @Test func aLoadingImageHasNoElement() {
        #expect(InlineImageAccessibility(slot: Self.slot, thumbnail: .loading) == nil)
        #expect(InlineImageAccessibility(slot: Self.slot, thumbnail: nil) == nil)
    }
}
