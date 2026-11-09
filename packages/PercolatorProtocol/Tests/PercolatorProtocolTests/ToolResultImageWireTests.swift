import Foundation
import Testing
@testable import PercolatorProtocol

/// 76 (#318): `ToolResult.images`, the daemon's thumbnails of a tool result's pictures. Tolerant: a malformed list decodes
/// as nil (the result kept), oversize pictures are dropped, more than `maxCount` cut.
@Suite(.timeLimit(.minutes(1))) struct ToolResultImageWireTests {
    static let image = ToolResultImage(mimeType: "image/jpeg", data: Data([0xFF, 0xD8, 0xFF]), width: 640, height: 400)
    static let base = #""toolUseID":"t","content":"c","isError":false,"truncated":false"#

    private func roundTrip<T: Codable>(_ value: T) throws -> T {
        try PercolatorJSON.decoder().decode(T.self, from: PercolatorJSON.encoder().encode(value))
    }

    private func decode(_ raw: String) throws -> ToolResult {
        try PercolatorJSON.decoder().decode(ToolResult.self, from: Data(raw.utf8))
    }

    @Test func aResultWithImagesRoundTripsAndOneWithoutLeavesTheKeyOut() throws {
        let result = ToolResult(toolUseID: "t", content: "c", isError: false, truncated: false, images: [Self.image])
        #expect(try roundTrip(result) == result)
        let plain = ToolResult(toolUseID: "t", content: "c", isError: false, truncated: false)
        #expect(String(decoding: try PercolatorJSON.encoder().encode(plain), as: UTF8.self)
            == #"{"content":"c","isError":false,"toolUseID":"t","truncated":false}"#)
    }

    @Test func malformedImagesDecodeAsNilAndKeepTheResult() throws {
        for bad in [#""x""#, "5", #"[{"mimeType":"image/png"}]"#, #"[{"mimeType":"image/png","data":"!!","width":1,"height":1}]"#, "[]"] {
            let result = try decode("{\(Self.base),\"images\":\(bad)}")
            #expect(result.images == nil, "\(bad)")
            #expect(result.content == "c")
        }
        #expect(try decode("{\(Self.base)}").images == nil)
    }

    @Test func oversizeImagesAreDroppedAndExtraOnesCut() throws {
        let big = ToolResultImage(mimeType: "image/jpeg", data: Data(count: ToolResultImage.maxBytes + 1), width: 1, height: 1)
        let many = ToolResult(
            toolUseID: "t", content: "c", isError: false, truncated: false,
            images: [big] + Array(repeating: Self.image, count: ToolResultImage.maxCount + 2))
        #expect(try roundTrip(many).images == Array(repeating: Self.image, count: ToolResultImage.maxCount))
    }

    @Test func picturesWithOutOfRangeDimensionsAreDropped() throws {
        let edge = ToolResultImage.maxLongEdge
        let data = Data([0xFF, 0xD8, 0xFF])
        let bad = [(0, 10), (10, 0), (-5, 10), (edge + 1, 10), (10, edge + 1), (Int.max, 1)]
            .map { ToolResultImage(mimeType: "image/jpeg", data: data, width: $0.0, height: $0.1) }
        let edgeFit = ToolResultImage(mimeType: "image/jpeg", data: data, width: edge, height: 1)
        let result = ToolResult(toolUseID: "t", content: "c", isError: false, truncated: false, images: bad + [edgeFit])
        #expect(try roundTrip(result).images == [edgeFit])
        let onlyBad = ToolResult(toolUseID: "t", content: "c", isError: false, truncated: false, images: bad)
        #expect(try roundTrip(onlyBad).images == nil)
    }
}
