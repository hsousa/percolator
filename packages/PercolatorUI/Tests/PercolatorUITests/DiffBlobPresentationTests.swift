import CoreGraphics
import Foundation
import ImageIO
import PercolatorProtocol
import Testing
import UniformTypeIdentifiers
@testable import PercolatorUI

/// #1153: what an image card and a binary row show, from the summary entry and `diff.blob` answers.
@Suite(.timeLimit(.minutes(1))) struct DiffBlobPresentationTests {
    static let session = SessionID(host: HostID(rawValue: "h"), local: "s")

    static func png(width: Int, height: Int) throws -> Data {
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    static func blob(_ data: Data?, size: Int64, side: DiffBlobSide = .current) -> DiffBlob {
        DiffBlob(sessionID: session, path: "a.png", side: side, size: size, data: data)
    }

    @Test func imagesAreKnownByExtension() {
        for path in ["a.png", "b/c.JPG", "d.jpeg", "e.gif", "f.webp", "g.heic", "h.heif"] {
            #expect(DiffBlobPresentation.isImage(path: path), "\(path)")
        }
        for path in ["a.ttf", "b.pdf", "png", "c.png.zip", "d.svg"] {
            #expect(!DiffBlobPresentation.isImage(path: path), "\(path)")
        }
    }

    @Test func aCardShowsTheSidesTheFileHas() {
        #expect(DiffBlobPresentation.sides(for: .modified) == [.base, .current])
        #expect(DiffBlobPresentation.sides(for: .renamed) == [.base, .current])
        #expect(DiffBlobPresentation.sides(for: .added) == [.current])
        #expect(DiffBlobPresentation.sides(for: .untracked) == [.current])
        #expect(DiffBlobPresentation.sides(for: .deleted) == [.base])
        #expect(DiffBlobPresentation.title(.base) == "Before")
        #expect(DiffBlobPresentation.title(.current) == "After")
    }

    @Test func anImageSideHasItsDimensionsAndSize() throws {
        let data = try Self.png(width: 64, height: 40)
        let state = DiffBlobPresentation.state(for: Self.blob(data, size: Int64(data.count)))
        #expect(state == .image(data, width: 64, height: 40, bytes: Int64(data.count)))
        #expect(DiffBlobPresentation.caption(state) == "64 × 40 · \(DiffBlobPresentation.byteCount(Int64(data.count)))")
    }

    @Test func aSideOverTheCapIsAPlaceholderWithItsSize() {
        let state = DiffBlobPresentation.state(for: Self.blob(nil, size: 9_000_000))
        #expect(state == .tooLarge(bytes: 9_000_000))
        #expect(DiffBlobPresentation.caption(state) == "Too large to preview · \(DiffBlobPresentation.byteCount(9_000_000))")
    }

    /// The bytes decide (as the Preview tab): a `.png` holding text, or bytes ImageIO can't read, is not an image.
    @Test func bytesThatArentAnImageSaySo() {
        let text = DiffBlobPresentation.state(for: Self.blob(Data("hello".utf8), size: 5))
        #expect(text == .notImage(bytes: 5))
        #expect(DiffBlobPresentation.caption(text) == "Can't show this image · \(DiffBlobPresentation.byteCount(5))")
        // PNG magic, broken body.
        let broken = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0])
        #expect(DiffBlobPresentation.state(for: Self.blob(broken, size: 10)) == .notImage(bytes: 10))
    }

    @Test func aMissingOrFailedSideSaysSo() {
        #expect(DiffBlobPresentation.state(for: nil) == .missing)
        #expect(DiffBlobPresentation.caption(.missing) == "Not in this version")
        #expect(DiffBlobPresentation.caption(.failed("Connection lost")) == "Connection lost")
        #expect(DiffBlobPresentation.caption(.loading) == "")
    }

    @Test func aBinaryRowShowsItsSizeChange() {
        let kb = DiffBlobPresentation.byteCount
        #expect(DiffBlobPresentation.sizeChange(base: 1_000, current: 3_000) == "\(kb(1_000)) → \(kb(3_000))")
        #expect(DiffBlobPresentation.sizeChange(base: nil, current: 3_000) == "New · \(kb(3_000))")
        #expect(DiffBlobPresentation.sizeChange(base: 1_000, current: nil) == "Deleted · \(kb(1_000))")
        #expect(DiffBlobPresentation.sizeChange(base: 2_000, current: 2_000) == "\(kb(2_000)), same size")
        #expect(DiffBlobPresentation.sizeChange(base: nil, current: nil) == nil)
    }

    /// The row's wording follows the file's status: a side that failed to arrive never turns "modified" into New/Deleted.
    @Test func aBinaryRowWaitsForEverySideItsStatusHas() {
        let kb = DiffBlobPresentation.byteCount
        #expect(DiffBlobPresentation.sizeChange(for: .modified, sizes: [.current: 3_000]) == nil)
        #expect(DiffBlobPresentation.sizeChange(for: .renamed, sizes: [.base: 1_000]) == nil)
        #expect(DiffBlobPresentation.sizeChange(for: .modified, sizes: [.base: 1_000, .current: 3_000]) == "\(kb(1_000)) → \(kb(3_000))")
        #expect(DiffBlobPresentation.sizeChange(for: .untracked, sizes: [.current: 3_000]) == "New · \(kb(3_000))")
        #expect(DiffBlobPresentation.sizeChange(for: .deleted, sizes: [.base: 1_000]) == "Deleted · \(kb(1_000))")
        #expect(DiffBlobPresentation.sizeChange(for: .added, sizes: [:]) == nil)
    }
}
