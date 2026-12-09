import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// A generated image's row (#1310): its own words, never inside a group, open once it has a picture, and its picture
/// opens the saved original.
@Suite(.timeLimit(.minutes(1))) struct ImageGenerationRowTests {
    static let picture = ToolResultImage(mimeType: "image/jpeg", data: Data([1]), width: 4, height: 4)

    static func tool(path: String? = "/h/a.png", images: Bool = true, error: Bool = false, running: Bool = false,
                     abandoned: Bool = false) -> ToolRow {
        let result = ToolResult(toolUseID: "t", content: "prompt", isError: error, truncated: false, images: images ? [picture] : nil)
        return ToolRow(id: "t", name: "imageGeneration", input: .object(path.map { ["path": .string($0)] } ?? [:]),
                       result: running || abandoned ? nil : result, children: [], isAbandoned: abandoned)
    }

    @Test func theTitleFollowsTheCall() {
        let done = ToolSummary(Self.tool())
        #expect(done.symbol == "photo")
        #expect(done.title == "Generated an image")
        #expect(ToolSummary(Self.tool(running: true)).title == "Generating an image")
        let failed = ToolSummary(Self.tool(images: false, error: true))
        #expect(failed.title == "Image generation")
        #expect(failed.trailing == "failed")
        #expect(failed.status == .failure)
        #expect(ToolSummary(Self.tool(abandoned: true)).title == "Image generation")
    }

    @Test func onlyItsPromptExpands() {
        #expect(!ToolSummary.opensExpanded(Self.tool()))
        #expect(ToolSummary.isExpandable(Self.tool()))
        // Running or abandoned: no raw input to show.
        #expect(!ToolSummary.isExpandable(Self.tool(running: true)))
        #expect(!ToolSummary.isExpandable(Self.tool(abandoned: true)))
    }

    static func layout(_ tool: ToolRow) throws -> RowLayout {
        try #require(ToolRowLayoutTests.layout(tool))
    }

    static func decorations(_ row: RowLayout) -> [PieceLayout.Decoration] {
        row.pieces.flatMap(\.layout.decorations)
    }

    @Test func whileGeneratingAPlaceholderBubbles() throws {
        let row = try Self.layout(Self.tool(running: true))
        let marks = Self.decorations(row).compactMap { if case .bubbles(let rect) = $0 { rect } else { nil } }
        #expect(marks.count == 1)
        let tile = try #require(row.backdrops.first)
        let side = CGFloat(ToolBodyMetrics.maxContentHeight)
        #expect(tile.rect.size == CGSize(width: side, height: side))
        #expect(abs(row.height - Double(tile.rect.maxY)) < 0.001, "no inset under it: the host spaces rows (#1338)")
        #expect(row.folds.isEmpty)
    }

    @Test func thePictureShowsOutsideTheFoldWhichHoldsThePrompt() throws {
        let png = try ToolRowLayoutTests.png(width: 400, height: 200)
        let result = ToolResult(toolUseID: "t", content: "the prompt", isError: false, truncated: false,
                                images: [ToolResultImage(mimeType: "image/png", data: png, width: 400, height: 200)])
        let row = try Self.layout(ToolRow(id: "t", name: "imageGeneration", input: .object([:]), result: result, children: []))
        let piece = try #require(row.pieces.first { piece in
            piece.layout.decorations.contains { if case .picture = $0 { true } else { false } }
        })
        let fold = try ToolRowLayoutTests.fold(row, "t")
        #expect(!fold.expandsByDefault)
        #expect(fold.start >= piece.origin.y + piece.layout.height)
        #expect(ToolRowLayoutTests.texts(row).contains("the prompt"))
    }

    @Test func theActivityRowStaysWhileItGenerates() {
        #expect(TurnActivityRules.status(for: [TranscriptRow.tool(Self.tool(running: true))]) == .working)
    }

    @Test func itNeverJoinsAGroupRunningOrDone() {
        for results in [[:], ["g": ToolResult(toolUseID: "g", content: "", isError: false, truncated: false)]] {
            let conversation = Conversation(items: [
                ToolGroupingTests.assistant("m", [
                    ToolGroupingTests.tool("a"), ToolGroupingTests.tool("b"), ToolGroupingTests.tool("g", "imageGeneration"),
                    ToolGroupingTests.tool("c"), ToolGroupingTests.tool("d"),
                ]),
            ], toolResults: results)
            #expect(ToolGroupingTests.grouped(conversation).map(\.id) == ["group-a", "g", "group-c"])
        }
    }

    @Test func itsPictureOpensTheSavedFile() {
        let data = Self.picture.data
        #expect(ToolFile.viewerSource(of: Self.tool(), data: data) == .saved(path: "/h/a.png", thumbnail: data))
        #expect(ToolFile.viewerSource(of: Self.tool(path: nil), data: data) == .picture(data, path: nil))
        let read = ToolRow(id: "r", name: "Read", input: .object(["file_path": .string("/s.png")]), result: nil, children: [])
        #expect(ToolFile.viewerSource(of: read, data: data) == .picture(data, path: "/s.png"))
    }

    @Test func theViewerShowsTheOriginalElseTheThumbnail() async throws {
        struct Gone: Error {}
        let source = ImageViewerItem.Source.saved(path: "/h/a.png", thumbnail: Data([1]))
        #expect(try await source.data { Data($0.utf8) } == Data("/h/a.png".utf8))
        #expect(try await source.data { _ in throw Gone() } == Data([1]))
        #expect(try await ImageViewerItem.Source.picture(Data([2]), path: "/x").data { _ in throw Gone() } == Data([2]))
        await #expect(throws: Gone.self) { try await ImageViewerItem.Source.file("/x").data { _ in throw Gone() } }
        #expect(ImageViewerItem(source: source, window: nil).path == "/h/a.png")
    }
}
