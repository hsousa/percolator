import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// Tool result pictures (#318): Claude's `image` blocks in a `tool_result` become small JPEG thumbnails on the
/// `ToolResult` (live and rebuilt alike); the text carries no marker for a shown picture (#855), `[image not shown]` for a skipped one, and Claude Code's image note is dropped; hostile blocks are skipped.
@Suite(.timeLimit(.minutes(1))) struct ClaudeToolResultImageTests {
    static func block(_ png: Data) -> JSONValue {
        .object(["type": .string("image"), "source": .object([
            "type": .string("base64"), "media_type": .string("image/png"), "data": .string(png.base64EncodedString()),
        ])])
    }

    @Test func anImageBlockBecomesAThumbnailWithinTheLimits() throws {
        let png = IconFixture.png(width: 1200, height: 800)
        let images = try #require(ToolResultImages.images(of: .array([.object(["type": .string("text"), "text": .string("shot")]), Self.block(png)])))
        #expect(images.count == 1)
        let image = try #require(images.first)
        #expect(image.mimeType == "image/jpeg")
        #expect(image.width == ToolResultImage.maxLongEdge)
        #expect(image.height == 427 || image.height == 426)
        #expect(image.data.count <= ToolResultImage.maxBytes)
        #expect(image.data.prefix(2) == Data([0xFF, 0xD8]))
    }

    @Test func aTallImageIsBoundedOnItsLongEdge() throws {
        let image = try #require(ToolResultImages.images(of: .array([Self.block(IconFixture.png(width: 500, height: 2000))]))?.first)
        #expect(image.height == ToolResultImage.maxLongEdge)
        #expect(image.width <= 160 && image.width >= 159)
    }

    @Test func aSmallImageIsNotEnlarged() throws {
        let image = try #require(ToolResultImages.images(of: .array([Self.block(IconFixture.png(width: 40, height: 30))]))?.first)
        #expect(image.width == 40 && image.height == 30)
    }

    @Test func hostileOrNonImageContentGivesNone() {
        let undecodable: JSONValue = .object(["type": .string("image"), "source": .object(["type": .string("base64"), "data": .string("!!!")])])
        let notAnImage: JSONValue = .object(["type": .string("image"), "source": .object(["type": .string("base64"), "data": .string(Data("hello".utf8).base64EncodedString())])])
        let byURL: JSONValue = .object(["type": .string("image"), "source": .object(["type": .string("url"), "url": .string("https://a.test/x.png")])])
        let bare: JSONValue = .object(["type": .string("image")])
        let nonString: JSONValue = .object(["type": .string("image"), "source": .object(["type": .string("base64"), "data": .number(5)])])
        for content: JSONValue in [.string("text only"), .null, .array([undecodable, notAnImage, byURL, bare, nonString]), .array([])] {
            #expect(ToolResultImages.images(of: content) == nil, "\(content)")
        }
    }

    @Test func anOversizeSourceIsSkippedWithoutDecoding() {
        let huge = String(repeating: "A", count: ToolResultImages.maxSourceBytes / 3 * 4 + 8)
        let block: JSONValue = .object(["type": .string("image"), "source": .object(["type": .string("base64"), "data": .string(huge)])])
        #expect(ToolResultImages.images(of: .array([block])) == nil)
    }

    /// A PNG that is only signature + IHDR declaring `width`x`height` (no pixel data): decoding it would be wrong or huge.
    static func headerOnlyPNG(width: UInt32, height: UInt32) -> Data {
        func be(_ value: UInt32) -> [UInt8] { (0..<4).map { UInt8((value >> (24 - 8 * UInt32($0))) & 0xFF) } }
        func crc(_ bytes: [UInt8]) -> UInt32 {
            var crc: UInt32 = 0xFFFF_FFFF
            for byte in bytes {
                crc ^= UInt32(byte)
                for _ in 0..<8 { crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB8_8320 : crc >> 1 }
            }
            return ~crc
        }
        let chunkBody = Array("IHDR".utf8) + be(width) + be(height) + [8, 2, 0, 0, 0]
        return Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + be(13) + chunkBody + be(crc(chunkBody)))
    }

    @Test func aTinyImageDeclaringHugeDimensionsIsSkippedUndecoded() {
        let clock = ContinuousClock()
        var results: [ToolResultImage?] = []
        // Each size 32 times: skipped, that costs microseconds; decoded, the 32 attempts at a 3.6 GB canvas would not
        // fit the bound.
        let sizes = Array(repeating: [(30_000, 30_000), (100_000, 10), (4097, 4096)] as [(UInt32, UInt32)], count: 32).flatMap(\.self)
        let elapsed = clock.measure {
            for (w, h) in sizes {
                results.append(ToolResultImages.thumbnail(Self.headerOnlyPNG(width: w, height: h)))
            }
        }
        #expect(results.count == sizes.count && results.allSatisfy { $0 == nil })
        #expect(elapsed < TestTiming.prompt)
        #expect(ToolResultImages.images(of: .array([Self.block(Self.headerOnlyPNG(width: 30_000, height: 30_000))])) == nil)
    }

    @Test func thePixelCapBoundaryIsInclusive() {
        #expect(ToolResultImages.maxPixels == 16 * 1024 * 1024)
        #expect(ToolResultImages.isWithinPixelLimit(width: 4096, height: 4096))
        #expect(ToolResultImages.isWithinPixelLimit(width: 8192, height: 2048))
        #expect(!ToolResultImages.isWithinPixelLimit(width: 4097, height: 4096))
        #expect(!ToolResultImages.isWithinPixelLimit(width: 8193, height: 2048))
        #expect(ToolResultImages.isWithinPixelLimit(width: ToolResultImages.maxDimension, height: 1))
        #expect(!ToolResultImages.isWithinPixelLimit(width: ToolResultImages.maxDimension + 1, height: 1))
        #expect(!ToolResultImages.isWithinPixelLimit(width: 0, height: 10))
    }

    @Test func aNormalLargeScreenshotStillThumbnails() throws {
        let image = try #require(ToolResultImages.thumbnail(IconFixture.png(width: 3000, height: 2000)))
        #expect(image.width == ToolResultImage.maxLongEdge)
    }

    @Test func aBadBlockDoesNotHideAGoodOne() throws {
        let bad: JSONValue = .object(["type": .string("image"), "source": .object(["type": .string("base64"), "data": .string("!!!")])])
        let images = try #require(ToolResultImages.images(of: .array([bad, Self.block(IconFixture.png(width: 8, height: 8))])))
        #expect(images.count == 1)
    }

    @Test func atMostFourPicturesAreKept() {
        let block = Self.block(IconFixture.png(width: 8, height: 8))
        #expect(ToolResultImages.images(of: .array(Array(repeating: block, count: 6)))?.count == ToolResultImage.maxCount)
    }

    @Test func aThumbnailOverTheByteLimitIsDropped() {
        // Noise does not compress: a 640 px noisy picture exceeds 256 KiB as a JPEG.
        let noisy = IconFixture.noisePNG(side: 640)
        #expect(ToolResultImages.thumbnail(noisy) == nil)
    }

    @Test func theAdapterCarriesThePictureOnTheToolResultWithoutAPlaceholder() throws {
        var adapter = ClaudeAdapter()
        let line = FakeLine.imageToolResult(toolUseID: "t1", text: "Screenshot of mac:b1 1200x800 pixels.", png: IconFixture.png(width: 1200, height: 800))
        let results = adapter.decode(Data(line.utf8)).compactMap { output -> ToolResult? in
            if case .event(.toolResult(let result)) = output { result } else { nil }
        }
        let result = try #require(results.first)
        #expect(result.content == "Screenshot of mac:b1 1200x800 pixels.")
        #expect(result.images?.count == 1)
        #expect(result.images?.first?.width == ToolResultImage.maxLongEdge)
    }

    @Test func aPlainTextResultHasNoImages() throws {
        var adapter = ClaudeAdapter()
        let results = adapter.decode(Data(FakeLine.toolResult(toolUseID: "t1", content: "ok").utf8)).compactMap { output -> ToolResult? in
            if case .event(.toolResult(let result)) = output { result } else { nil }
        }
        #expect(try #require(results.first).images == nil)
    }

    @Test func aConversationWithPicturesRoundTripsAndOlderDataWithoutTheFieldLoads() throws {
        let image = try #require(ToolResultImages.thumbnail(IconFixture.png(width: 100, height: 60)))
        let with = ToolResult(toolUseID: "a", content: "c", isError: false, truncated: false, images: [image])
        let without = ToolResult(toolUseID: "b", content: "c", isError: false, truncated: false)
        var conversation = Conversation()
        conversation.toolResults = ["a": with, "b": without]
        let decoded = try PercolatorJSON.decoder().decode(Conversation.self, from: PercolatorJSON.encoder().encode(conversation))
        #expect(decoded.toolResults == conversation.toolResults)
        let older = #"{"items":[],"toolResults":{"a":{"toolUseID":"a","content":"c","isError":false,"truncated":false}}}"#
        let loaded = try PercolatorJSON.decoder().decode(Conversation.self, from: Data(older.utf8))
        #expect(loaded.toolResults["a"]?.images == nil)
    }

    /// Claude Code's model-facing note after a tool picture, as recorded in a real transcript (path scrubbed).
    static let imageNote = "[Image: source: /tmp/claude/work-project/tool-results/mcp-percolator-blob-1795193485192-nu2lxc.png, original 2664x1800, displayed at 2324x1571. Multiply coordinates by 1.15 to map to original image.]"

    static func text(_ text: String) -> JSONValue { .object(["type": .string("text"), "text": .string(text)]) }

    @Test func aShownPictureLeavesNoTextAndTheNoteIsDropped() {
        let content: JSONValue = .array([Self.text("Screenshot of claudia:x 2664x1800 pixels."), Self.block(IconFixture.png(width: 40, height: 30)), Self.text(Self.imageNote)])
        let (text, images) = ClaudeAdapter.resultContent(of: content)
        #expect(text == "Screenshot of claudia:x 2664x1800 pixels.")
        #expect(images?.count == 1)
    }

    @Test func aSkippedPictureSaysItCouldNotBeShown() {
        let bad: JSONValue = .object(["type": .string("image"), "source": .object(["type": .string("base64"), "data": .string("!!!")])])
        let (text, images) = ClaudeAdapter.resultContent(of: .array([Self.text("shot"), bad, Self.text(Self.imageNote)]))
        #expect(text == "shot\n[image not shown]")
        #expect(images == nil)
    }

    @Test func picturesPastTheCapAreSaidToBeNotShown() {
        let good = Self.block(IconFixture.png(width: 8, height: 8))
        let (text, images) = ClaudeAdapter.resultContent(of: .array(Array(repeating: good, count: ToolResultImage.maxCount + 1)))
        #expect(images?.count == ToolResultImage.maxCount)
        #expect(text == "[image not shown]")
    }

    @Test func contentThatIsNeitherStringNorListHasNoTextOrPictures() {
        for content: JSONValue in [.null, .number(5), .object([:])] {
            let (text, images) = ClaudeAdapter.resultContent(of: content)
            #expect(text.isEmpty && images == nil)
        }
    }

    @Test func onlyAWholeNoteBlockIsDropped() {
        let mention = "see [Image: source: x.png] above"
        let twoLines = Self.imageNote + "\nmore"
        let (text, _) = ClaudeAdapter.resultContent(of: .array([Self.text(mention), Self.text(twoLines), Self.text("[Image: source: /a/b.png]")]))
        #expect(text == mention + "\n" + twoLines)
        #expect(ClaudeAdapter.resultContent(of: .string(Self.imageNote)).text == Self.imageNote)
    }

    @Test(arguments: [ClaudeAdapter.Mode.stream, .transcript]) func theNoteIsDroppedOnTheStreamAndHistoryPaths(mode: ClaudeAdapter.Mode) throws {
        let png = IconFixture.png(width: 400, height: 300)
        let line = #"{"type":"user","uuid":"u1","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","content":[{"type":"text","text":"Screenshot of claudia:x 2664x1800 pixels."},{"type":"image","source":{"type":"base64","media_type":"image/png","data":"\#(png.base64EncodedString())"}},{"type":"text","text":"\#(Self.imageNote)"}],"is_error":false}]}}"#
        var adapter = ClaudeAdapter(mode: mode)
        let results = adapter.decode(Data(line.utf8)).compactMap { output -> ToolResult? in
            if case .event(.toolResult(let result)) = output { result } else { nil }
        }
        let result = try #require(results.first)
        #expect(result.content == "Screenshot of claudia:x 2664x1800 pixels.")
        #expect(result.images?.count == 1)
    }

    @Test func codexImageResultsAreNotCarried() throws {
        let item = try PercolatorJSON.decoder().decode(JSONValue.self, from: Data(
            #"{"type":"mcpToolCall","id":"m","server":"percolator","tool":"browser_screenshot","arguments":{},"status":"completed","result":{"content":[{"type":"text","text":"shot"},{"type":"image","data":"AAAA","mimeType":"image/png"}]}}"#.utf8))
        let result = try #require(CodexItemMapper.toolResult(item))
        #expect(result.content == "shot\n[image]")
        #expect(result.images == nil)
    }

    /// End to end through a runner: FakeClaude answers the screenshot tool call with an image result; the conversation's
    /// tool result carries the thumbnail.
    @Test func aScreenshotToolResultReachesTheConversationAsAThumbnail() async throws {
        let f = try AgentRunnerTests.Fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue([
            "#await",
            FakeLine.initialize(sessionID: "00000000-0000-4000-8000-000000000001"),
            FakeLine.toolUse(id: "t1", name: "mcp__percolator__browser_screenshot", input: #"{"tab":"mac:b1"}"#),
            FakeLine.imageToolResult(toolUseID: "t1", text: "Screenshot of mac:b1 1200x800 pixels.", png: IconFixture.png(width: 1200, height: 800)),
            FakeLine.text("Seen", messageID: "msg_2"),
            FakeLine.result("Seen"),
        ])
        var updates = f.log.stream.makeAsyncIterator()
        try await f.start("look at the page")
        _ = await updates.collect { $0 == .turnEnded(succeeded: true) }
        let result = try #require(f.hub.conversation(AgentRunnerTests.agent).toolResults["t1"])
        #expect(result.content == "Screenshot of mac:b1 1200x800 pixels.")
        let image = try #require(result.images?.first)
        #expect(image.mimeType == "image/jpeg")
        #expect(max(image.width, image.height) == ToolResultImage.maxLongEdge)
        await f.runner.stop()
    }
}
