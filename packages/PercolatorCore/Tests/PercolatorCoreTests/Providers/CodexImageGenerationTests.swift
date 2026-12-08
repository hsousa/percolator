import CoreGraphics
import Foundation
import ImageIO
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// Codex's `imageGeneration` item (#1310): the picture as a thumbnail on the tool result, never the base64 in the input.
@Suite(.timeLimit(.minutes(1))) struct CodexImageGenerationTests {
    static func item(_ fields: [String: JSONValue]) -> JSONValue {
        .object(["type": .string("imageGeneration"), "id": .string("ig"), "status": .string("completed")]
            .merging(fields) { _, new in new })
    }

    static var png: Data { IconFixture.png(width: 1200, height: 800) }

    @Test func theInlinePictureBecomesAThumbnailAndTheInputKeepsOnlyPathAndPrompt() throws {
        let item = Self.item([
            "result": .string(Self.png.base64EncodedString()), "savedPath": .string("/h/.codex/generated_images/t/a.png"),
            "revisedPrompt": .string("Six icons"),
        ])
        let use = try #require(CodexItemMapper.toolUse(item))
        #expect(use.input == .object(["path": .string("/h/.codex/generated_images/t/a.png"), "revisedPrompt": .string("Six icons")]))
        let result = try #require(CodexItemMapper.toolResult(item))
        #expect(!result.isError)
        #expect(result.content == "Six icons")
        #expect(result.images?.map(\.width) == [ToolResultImage.maxLongEdge])
    }

    @Test func withoutInlineBytesTheSavedFileIsThumbnailed() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let file = temp.url.appending(path: "a.png")
        try Self.png.write(to: file)
        for fields: [String: JSONValue] in [[:], ["result": .string("")], ["fileId": .string("f1")]] {
            let result = try #require(CodexItemMapper.toolResult(Self.item(fields.merging(["savedPath": .string(file.path)]) { _, new in new })))
            #expect(result.images?.count == 1, "\(fields)")
        }
    }

    @Test func aPictureThatCannotBeShownSaysSo() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let link = temp.url.appending(path: "link.png")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: temp.url.appending(path: "none.png"))
        let cases: [[String: JSONValue]] = [
            ["result": .string("!!!")], ["savedPath": .string(temp.url.path)], ["savedPath": .string(link.path)],
            ["savedPath": .string("relative.png")], [:],
        ]
        for fields in cases {
            let result = try #require(CodexItemMapper.toolResult(Self.item(fields)))
            #expect(result.images == nil, "\(fields)")
            #expect(result.content == "[image not shown]", "\(fields)")
        }
    }

    /// JPEG has no alpha: a transparent background is flattened onto white, never black.
    @Test func aTransparentBackgroundBecomesWhite() throws {
        let png = IconFixture.png(width: 16, height: 16, color: (0, 0, 0, 0))
        let result = try #require(CodexItemMapper.toolResult(Self.item(["result": .string(png.base64EncodedString())])))
        let data = try #require(result.images?.first?.data)
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = try #require(CGContext(
            data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        #expect(pixel.prefix(3).allSatisfy { $0 > 240 }, "\(pixel)")
    }

    @Test func aUsageLimitFailureIsAnError() throws {
        let item = Self.item(["status": .string("failed"), "result": .string(""), "failure": .object([
            "type": .string("usageLimitExceeded"), "limitId": .string("images"),
        ])])
        let result = try #require(CodexItemMapper.toolResult(item))
        #expect(result.isError)
        #expect(result.content == "Image generation usage limit reached")
        #expect(result.images == nil)
    }

    @Test func anUnknownFailureIsAnErrorNamingItsType() throws {
        let result = try #require(CodexItemMapper.toolResult(Self.item(["failure": .object(["type": .string("somethingNew")])])))
        #expect(result.isError)
        #expect(result.content == "Image generation failed (somethingNew)")
    }
}
