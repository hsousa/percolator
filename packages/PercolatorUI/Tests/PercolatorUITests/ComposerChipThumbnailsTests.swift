#if os(macOS)
import CoreGraphics
import Foundation
import ImageIO
import PercolatorClient
import PercolatorProtocol
import Testing
import UniformTypeIdentifiers

@testable import PercolatorUI

/// The composer chips' local thumbnails (#270): decode both source kinds, the key's membership, reuse by number + upload.
@Suite(.timeLimit(.minutes(1))) struct ComposerChipThumbnailsTests {
    static func png(side: Int) -> Data {
        let context = CGContext(
            data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        let data = NSMutableData()
        if let image = context?.makeImage(), let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) {
            CGImageDestinationAddImage(destination, image, nil)
            CGImageDestinationFinalize(destination)
        }
        return data as Data
    }

    static func image() -> CGImage {
        let context = CGContext(
            data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        return context!.makeImage()!
    }

    static func attachments(_ kinds: [AttachmentKind]) -> (ComposerAttachments, [UploadToken]) {
        var attachments = ComposerAttachments()
        let tokens = kinds.map { _ in UploadToken() }
        for (kind, token) in zip(kinds, tokens) { _ = attachments.add(name: "n", kind: kind, size: 1, token: token) }
        return (attachments, tokens)
    }

    // MARK: Decode

    @Test func decodesDataAndFileSourcesAndDownscales() throws {
        let bytes = Self.png(side: 64)
        let fromData = try #require(ComposerChipThumbnails.decode(.data(bytes, name: "a.png", mimeType: "image/png"), maxPixels: 16))
        #expect(max(fromData.width, fromData.height) <= 16)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("chip-\(UUID().uuidString).png")
        try bytes.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let fromFile = try #require(ComposerChipThumbnails.decode(.file(url), maxPixels: 16))
        #expect(max(fromFile.width, fromFile.height) <= 16)
        let full = try #require(ComposerChipThumbnails.decode(.data(bytes, name: "a.png", mimeType: "image/png"), maxPixels: 4096))
        #expect(full.width == 64, "a small image isn't enlarged")
    }

    @Test func undecodableSourcesGiveNil() {
        #expect(ComposerChipThumbnails.decode(.data(Data([1, 2, 3]), name: "a.png", mimeType: "image/png"), maxPixels: 16) == nil)
        #expect(ComposerChipThumbnails.decode(.file(URL(fileURLWithPath: "/nonexistent/none.png")), maxPixels: 16) == nil)
    }

    // MARK: Key

    @Test func keyCoversImageItemsAndFollowsTheSource() {
        let (attachments, tokens) = Self.attachments([.image, .file, .image])
        let source = UploadSource.data(Data([1]), name: "a.png", mimeType: "image/png")
        let key = ComposerChipThumbnails.key(items: attachments.items) { $0 == tokens[0] ? source : nil }
        let expected: [ComposerChipThumbnails.Key] = [
            ComposerChipThumbnails.Key(number: 1, token: tokens[0], hasSource: true),
            ComposerChipThumbnails.Key(number: 3, token: tokens[2], hasSource: false),
        ]
        #expect(key == expected)
        let after = ComposerChipThumbnails.key(items: attachments.items) { _ in source }
        #expect(after != key)
    }

    @Test func keyDiffersForAnotherDraftsImageWithTheSameNumber() {
        let (one, _) = Self.attachments([.image])
        let (two, _) = Self.attachments([.image])
        let source = UploadSource.data(Data([1]), name: "a.png", mimeType: "image/png")
        #expect(ComposerChipThumbnails.key(items: one.items) { _ in source } != ComposerChipThumbnails.key(items: two.items) { _ in source })
    }

    // MARK: Plan

    @Test func planReusesBySameNumberAndUploadOnly() {
        let (attachments, tokens) = Self.attachments([.image, .image, .file, .image])
        let source = UploadSource.data(Data([1]), name: "a.png", mimeType: "image/png")
        let sources: [UploadToken: UploadSource] = [tokens[0]: source, tokens[1]: source, tokens[2]: source]
        let existing: [Int: ComposerChipThumbnails.Entry] = [
            1: .init(token: tokens[0], image: Self.image()), // same upload: reused
            2: .init(token: UploadToken(), image: Self.image()), // another upload: decoded again
            4: .init(token: tokens[3], image: Self.image()), // no source any more: dropped
        ]
        let plan = ComposerChipThumbnails.plan(items: attachments.items, existing: existing) { sources[$0] }
        #expect(Array(plan.reused.keys) == [1])
        #expect(plan.jobs.map(\.number) == [2], "files and sourceless items are skipped")
        #expect(plan.jobs.first?.token == tokens[1])
    }
}
#endif
