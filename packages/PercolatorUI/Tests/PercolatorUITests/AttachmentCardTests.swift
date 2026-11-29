import Foundation
import ImageIO
import SwiftUI
import PercolatorClient
import PercolatorProtocol
import Testing
import UniformTypeIdentifiers

@testable import PercolatorUI

/// #1074: the strip tile's two lines and its remove badge.
@Suite(.timeLimit(.minutes(1))) struct AttachmentCardTests {
    static let image = UploadImage(
        original: .init(width: 3024, height: 1964, bytes: 2_100_000),
        resized: [.large: .init(width: 2048, height: 1330, bytes: 610_000), .small: .init(width: 1024, height: 665, bytes: nil)])
    static let thumbnail = PixelSize(width: 3024, height: 1964)

    static func item(kind: AttachmentKind = .image, ready: Bool = true, imageSize: ImageSizePreset? = nil) -> ComposerAttachments.Item {
        var draft = ComposerAttachments()
        var item = draft.add(name: "Queue.swift", kind: kind, size: 2_100_000, token: UploadToken(), imageSize: imageSize).item!
        if ready {
            item.state = .ready
            item.info = AttachmentInfo(id: AttachmentID(hashing: Data([1])), name: "Queue.swift", kind: kind, mimeType: "x/y", size: 6144)
        }
        return item
    }

    static func bytes(_ count: Int64) -> String { ByteCountFormatter.string(fromByteCount: count, countStyle: .file) }

    static func text(
        _ item: ComposerAttachments.Item, style: AttachmentChip.Style = .plain, image: UploadImage? = nil, thumbnail: PixelSize? = nil
    ) -> AttachmentCardText {
        AttachmentCardText(item: item, style: style, image: image, thumbnail: thumbnail)
    }

    @Test func anImageIsNamedByItsTokenAndShowsPixelsAndSize() {
        let text = Self.text(Self.item(), thumbnail: Self.thumbnail)
        #expect(text.title == "Image #1" && text.symbol == nil)
        #expect(text.detail == "3024 × 1964 · \(Self.bytes(6144))")
    }

    @Test func anImageWithoutKnownPixelsShowsItsSizeAlone() {
        #expect(Self.text(Self.item()).detail == Self.bytes(6144))
    }

    @Test func aFileShowsItsNameAndSize() {
        let text = Self.text(Self.item(kind: .file), thumbnail: Self.thumbnail)
        #expect(text.title == "File #1")
        #expect(text.detail == "Queue.swift · \(Self.bytes(6144))")
    }

    @Test func detachedAndFailedItemsCarryASymbol() {
        #expect(Self.text(Self.item(), style: .detached).symbol == AttachmentTile.warningSymbol)
        #expect(Self.text(Self.item(), style: .error).symbol == "exclamationmark.circle.fill")
    }

    @Test func aResizedUploadShowsWhatItSends() {
        let item = Self.item(ready: false, imageSize: .large)
        let text = Self.text(item, image: Self.image, thumbnail: Self.thumbnail)
        #expect(text.detail == "2048 × 1330 · \(Self.bytes(610_000))")
    }

    /// Not encoded yet: the original's size would describe bytes that are never sent.
    @Test func anUnmeasuredPresetShowsNoSize() {
        let item = Self.item(ready: false, imageSize: .small)
        #expect(Self.text(item, image: Self.image, thumbnail: Self.thumbnail).detail == "1024 × 665")
    }

    @Test func theTooltipNamesTheSizeTheCardShows() {
        let chip = AttachmentChip(item: Self.item(ready: false, imageSize: .large), placement: .placed, image: Self.image)
        #expect(chip.tooltip.split(separator: "\n").contains(Substring(Self.bytes(610_000))), "\(chip.tooltip)")
    }

    /// A resized stored image's old thumbnail measure says nothing about the new copy.
    @Test func measuredPixelsBelongToTheCopyTheyCameFrom() {
        let item = Self.item()
        let measured = MeasuredPixels(info: item.info?.id, size: Self.thumbnail)
        #expect(measured.size(for: item) == Self.thumbnail)
        var other = item
        other.info = nil
        #expect(measured.size(for: other) == nil)
    }

    /// EXIF orientations 5...8 turn the picture a quarter: its size is the upright one, as the upload measures it.
    @Test(arguments: [(1, 40, 30), (3, 40, 30), (6, 30, 40), (8, 30, 40)])
    func pixelSizeIsUpright(orientation: Int, width: Int, height: Int) throws {
        let context = try #require(CGContext(
            data: nil, width: 40, height: 30, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(
            destination, try #require(context.makeImage()), [kCGImagePropertyOrientation: orientation] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        #expect(PixelSize.of(data as Data) == PixelSize(width: width, height: height))
    }

    @Test func sentPixelsPreferTheUploadsMeasure() {
        func sent(_ preset: ImageSizePreset?, _ image: UploadImage?, _ thumbnail: PixelSize?) -> PixelSize? {
            AttachmentCardText.sentPixels(item: Self.item(imageSize: preset), image: image, thumbnail: thumbnail)
        }
        #expect(sent(.large, Self.image, Self.thumbnail) == PixelSize(width: 2048, height: 1330))
        // A preset that leaves the image as it is, and no preset at all: the original.
        #expect(sent(.medium, Self.image, nil) == Self.thumbnail)
        #expect(sent(nil, Self.image, nil) == Self.thumbnail)
        // A stored or restored image has no upload: its thumbnail knows.
        #expect(sent(.large, nil, Self.thumbnail) == Self.thumbnail)
        #expect(sent(.large, nil, nil) == nil)
    }

    /// The card's size when offered more room than it needs.
    @MainActor private static func size(_ item: ComposerAttachments.Item, style: AttachmentChip.Style = .plain) -> CGSize {
        let card = AttachmentCard(agent: AgentID(host: HostID(rawValue: "h"), local: "a"), item: item, style: style, image: nil)
        return NSHostingController(rootView: card).sizeThatFits(in: CGSize(width: 900, height: 300))
    }

    /// #584: the upload spinner never grows the tile.
    @MainActor @Test(arguments: [AttachmentKind.file, .image])
    func anUploadingCardKeepsItsHeight(kind: AttachmentKind) {
        var item = Self.item(kind: kind)
        item.state = .uploading(0.5)
        #expect(abs(Self.size(item).height - AttachmentCard.height) < 0.5)
    }

    /// Every face (warning icons, state symbols) draws at the same height.
    @MainActor @Test(arguments: [AttachmentKind.file, .image], [AttachmentChip.Style.detached, .error])
    func aMarkedCardKeepsItsHeight(kind: AttachmentKind, style: AttachmentChip.Style) {
        var item = Self.item(kind: kind)
        if style == .error { item.state = .missing }
        #expect(abs(Self.size(item, style: style).height - AttachmentCard.height) < 0.5)
    }

    @MainActor @Test func aLongNameIsCappedNotStretched() {
        var item = Self.item(kind: .file)
        item.info?.name = String(repeating: "very-long-name-", count: 20) + ".swift"
        let width = Self.size(item).width
        let most = AttachmentCard.thumbnailSide + AttachmentCard.maxTextWidth + AttachmentCard.inset * 2 + Spacing.s * 2
        #expect(width <= most + 0.5, "\(width) > \(most)")
        #expect(width > AttachmentCard.maxTextWidth, "\(width)")
    }

    @Test func removeShowsOnHoverAndAlwaysWithoutAPointer() {
        #expect(!AttachmentCardText.showsRemove(hovering: false, hasPointer: true))
        #expect(AttachmentCardText.showsRemove(hovering: true, hasPointer: true))
        #expect(AttachmentCardText.showsRemove(hovering: false, hasPointer: false))
    }
}
