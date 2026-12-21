#if os(macOS)
import AppKit
#endif
import CoreGraphics
import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #1522: the images a turn generated show under its reply, whether its fold is open or closed.
@MainActor @Suite(.timeLimit(.minutes(1))) struct TurnGalleryTests {
    typealias F = TurnFoldingTests

    static func call(_ id: String, width: Int = 64, height: Int = 64, running: Bool = false, failed: Bool = false,
                     path: String? = nil) -> ToolRow {
        let images = failed ? nil : [ToolResultImage(mimeType: "image/png", data: Data(id.utf8), width: width, height: height)]
        return ToolRow(id: id, name: "imageGeneration", input: .object(path.map { ["path": .string($0)] } ?? [:]),
                       result: running ? nil : ToolResult(toolUseID: id, content: "prompt \(id)", isError: failed, truncated: false,
                                                          images: images), children: [])
    }
    static func image(_ id: String, running: Bool = false, failed: Bool = false, path: String? = nil) -> TranscriptRow {
        .tool(call(id, running: running, failed: failed, path: path))
    }
    static func gallery(_ rows: [TranscriptRow]) -> TurnGallery? {
        rows.lazy.compactMap { if case .turnGallery(let gallery) = $0 { gallery } else { nil } }.first
    }

    @Test func aClosedFoldKeepsTheImagesUnderTheAnswer() throws {
        let rows = F.fold([F.prompt("u"), F.reply("early"), Self.image("a"), F.tool("x"), Self.image("b"), F.reply("r"), F.footer()])
        #expect(rows.map(\.id) == ["u", "turn-fold-u", "r", "turn-gallery-u"])
        let gallery = try #require(Self.gallery(rows))
        #expect(gallery.images.map(\.id) == ["a-0", "b-0"])
        #expect(gallery.selectedIndex == 1, "the newest")
        #expect(F.folds(rows).first?.steps == 3)
    }

    /// Opened, each call is a plain line in its place; the picture is only in the gallery.
    @Test func anOpenFoldShowsPlainLinesAndTheGalleryOnce() throws {
        let rows = F.fold([F.prompt("u"), Self.image("a"), F.reply("r"), F.tool("x"), F.footer()], open: ["turn-fold-u"])
        #expect(rows.map(\.id) == ["u", "turn-fold-u", "a", "r", "turn-gallery-u", "x"])
        let tool = try #require(rows[2].toolRows.first)
        #expect(tool.isInGallery && tool.result?.images == nil && tool.result?.content == "prompt a")
        #expect(!ToolLayout.showsGeneratedImage(tool))
        #expect(ToolSummary(tool).title == "Generated an image")
        #expect(ToolSummary.isExpandable(tool), "its prompt")
        // The flag outlives the marks a row gets, and is part of what the row draws.
        #expect(tool.withJob(nil).isInGallery && tool.marked(nil).isInGallery)
        let running = Self.call("a", running: true)
        #expect(TranscriptItem.row(.tool(running)).contentVersion != TranscriptItem.row(.tool(running.inGallery())).contentVersion)
    }

    @Test func aRunningTurnFillsInAboveItsLiveRow() throws {
        let live = TranscriptRow.toolGroup(ToolGroup(members: [.tool(F.call("l", failed: nil))], live: .init(startedAt: nil)))
        let before = F.fold([F.prompt("u"), Self.image("a", running: true), live], active: true)
        #expect(before.map(\.id) == ["u", "turn-fold-u#live", "turn-gallery-u", "l"])
        #expect(Self.gallery(before)?.images.map(\.picture) == [nil])
        // The last finished image stays large while the next generates.
        let next = F.fold([F.prompt("u"), Self.image("a"), Self.image("b", running: true), F.reply("r"), live], active: true)
        #expect(next.map(\.id) == ["u", "turn-fold-u#live", "r", "turn-gallery-u", "l"])
        #expect(Self.gallery(next)?.selectedIndex == 0)
    }

    @Test func failuresOtherToolsAndSubagentsImagesMakeNoGallery() {
        #expect(Self.gallery(F.fold([F.prompt("u"), Self.image("a", failed: true), F.reply("r")])) == nil)
        let task = TranscriptRow.tool(F.call("t", "Task", children: [Self.image("n")]))
        #expect(Self.gallery(F.fold([F.prompt("u"), task, F.tool("x"), F.reply("r")])) == nil)
        let screenshot = ToolRow(id: "s", name: "mcp__percolator__browser_screenshot", input: .null,
                                 result: ToolResult(toolUseID: "s", content: "", isError: false, truncated: false,
                                                    images: Self.call("s").result?.images), children: [])
        #expect(Self.gallery(F.fold([F.prompt("u"), .tool(screenshot), F.reply("r")])) == nil)
    }

    @Test func anImageTheReplyEmbedsIsNotRepeated() {
        let calls = [Self.call("a", path: "/h/a b.png"), Self.call("b", path: "/h/b.png")]
        func ids(_ reply: String) -> [String]? {
            TurnGallery.make(promptID: "u", calls: calls, reply: reply, isPicked: { _ in false })?.images.map(\.id)
        }
        #expect(ids("Done: ![one](</h/a b.png>)") == ["b-0"])
        #expect(ids("[a link](/h/b.png) shows nothing") == ["a-0", "b-0"])
        #expect(ids("![one](/h/a%20b.png) ![two](file:///h/b.png)") == nil)
    }

    /// Only an image the reply draws counts: one in a link, a list item or a table cell shows as its alt text.
    @Test func anImageTheReplyOnlyNamesStays() {
        let calls = [Self.call("a", path: "/h/a.png")]
        for reply in ["[![icon](/h/a.png)](/h/a.png)", "**![icon](/h/a.png)**", "- ![icon](/h/a.png)", "# ![icon](/h/a.png)",
                      "| a |\n|---|\n| ![icon](/h/a.png) |"] {
            let gallery = TurnGallery.make(promptID: "u", calls: calls, reply: reply, isPicked: { _ in false })
            #expect(gallery?.images.map(\.id) == ["a-0"], "\(reply)")
        }
    }

    /// A reply's path may be relative to the workspace or home: whole components at the end of one saved path only.
    @Test func aRelativeEmbedIsTheSavedFile() {
        func ids(_ paths: [String], _ reply: String) -> [String]? {
            let calls = paths.enumerated().map { Self.call("\($0.offset)", path: $0.element) }
            return TurnGallery.make(promptID: "u", calls: calls, reply: reply, isPicked: { _ in false })?.images.map(\.id)
        }
        #expect(ids(["/w/out/icon.png", "/w/b.png"], "![i](out/icon.png)") == ["1-0"])
        #expect(ids(["/w/out/icon.png"], "![i](./out/icon.png)") == nil)
        #expect(ids(["/Users/me/icon.png"], "![i](~/icon.png)") == nil)
        #expect(ids(["/w/myicon.png"], "![i](icon.png)") == ["0-0"])
        #expect(ids(["/w/a/icon.png", "/w/b/icon.png"], "![i](icon.png)") == ["0-0", "1-0"], "either could be meant")
        #expect(ids(["/w/a/icon.png"], "![i](/x/a/icon.png)") == ["0-0"])
    }

    @Test func eachTurnHasItsOwn() {
        let rows = F.fold([F.prompt("u"), Self.image("a"), F.reply("r"), F.prompt("v"), Self.image("b"), F.reply("s")])
        #expect(rows.map(\.id) == ["u", "turn-fold-u", "r", "turn-gallery-u", "v", "turn-fold-v", "s", "turn-gallery-v"])
    }

    // MARK: Picks

    @Test func aPickReplacesTheLastAndStaysWithItsRow() {
        let state = TranscriptRowState()
        var changes: [String] = []
        state.onChange = { changes.append($0) }
        let a = TurnGallery.pickKey(promptID: "u", imageID: "a-0"), b = TurnGallery.pickKey(promptID: "u", imageID: "b-0")
        let other = TurnGallery.pickKey(promptID: "v", imageID: "a-0")
        state.toggle(other, default: false)
        state.toggle(a, default: false)
        state.toggle(b, default: false)
        state.toggle(b, default: false)
        #expect(changes == [other, a, b], "picked again: nothing changes")
        #expect(!state.isExpanded(a, default: false) && state.isExpanded(b, default: false) && state.isExpanded(other, default: false))
        #expect(TranscriptRowState.owner(ofKey: a) == "turn-gallery-u")
        state.prune(keeping: ["turn-gallery-u"])
        #expect(state.isExpanded(b, default: false) && !state.isExpanded(other, default: false))
        #expect(TurnGallery.row(ofPickKey: "turn-gallery-u") == nil && TurnGallery.row(ofPickKey: "turn-fold-u") == nil)
    }

    /// The incremental pass follows picks and keeps the turns above; the same input is the same output.
    @Test func theIncrementalPassFollowsAPick() {
        let rows = [F.prompt("u"), Self.image("a"), Self.image("b"), F.reply("r"), F.prompt("v"), Self.image("c"), Self.image("d"),
                    F.reply("s")]
        let base = TodoCardInsertionTests.base(rows, generation: 9_400_001, changes: nil)
        let insertion = TurnFoldInsertion()
        var on: Set<String> = []
        func next() -> TranscriptRows { insertion.rows(base, isExpanded: { on.contains($0) }, isTurnActive: false) }
        let first = next()
        #expect(next().generation == first.generation)
        on.insert(TurnGallery.pickKey(promptID: "v", imageID: "c-0"))
        let picked = next()
        #expect(Array(picked) == F.fold(rows, open: on))
        #expect(picked.changes == TranscriptRowChanges(previous: first.generation, stablePrefix: 4, changed: []))
        #expect(next().generation == picked.generation)
        on = [TurnGallery.pickKey(promptID: "u", imageID: "a-0")]
        #expect(Array(next()) == F.fold(rows, open: on), "a pick gone and one in an earlier turn")
    }

    /// Picking updates the host's rows without moving the view or playing the fold's slide.
    @Test func aPickKeepsTheHeightAndThePin() async throws {
        typealias H = TranscriptHostCoreTests
        let (core, viewport) = H.pinnedAtBottom()
        let rows = TranscriptRows([F.prompt("u"), Self.image("a"), Self.image("b"), F.reply("r")])
        let refold = { _ = H.update(core, Array(core.foldTurns(rows, isTurnActive: false))) }
        core.onTurnFoldToggle = { refold() }
        refold()
        viewport.drain()
        let index = try #require(core.indexByID["turn-gallery-u"])
        // Laid out: the picture's height and the gap under it, no longer the estimate.
        #expect(await waitFor {
            viewport.drain()
            return core.height(ofItem: index) > TurnGalleryMetrics.stageHeight
        })
        let height = core.height(ofItem: index), pinned = core.scroller.pin.isPinned
        core.rowState.toggle(TurnGallery.pickKey(promptID: "u", imageID: "a-0"), default: false)
        viewport.drain()
        #expect(Self.gallery(Array(core.rows))?.selectedIndex == 0)
        #expect(core.height(ofItem: index) == height, "no estimate in between")
        #expect(core.scroller.pin.isPinned == pinned)
        #expect(viewport.foldSlides.isEmpty && !core.isPickingImage)
        core.close()
    }

    // MARK: Viewer

    @Test func theViewerStepsThroughTheImages() throws {
        let sources = ["a", "b", "c"].map { ImageViewerItem.Source.file("/\($0).png") }
        var item = ImageViewerItem(source: sources[1], window: nil)
        #expect(item.stepped(by: 1) == nil, "one alone")
        item.siblings = .init(sources: sources, index: 1)
        let next = try #require(item.stepped(by: 1))
        #expect(next.path == "/c.png" && next.id == item.id && next.siblings?.index == 2)
        #expect(next.stepped(by: 1) == nil)
        #expect(item.stepped(by: -1)?.name == "a.png")
    }
}

/// #1522: the gallery's layout: one height whatever is selected, the strip beside or under, "+N" ends.
@MainActor @Suite(.timeLimit(.minutes(1))) struct TurnGalleryLayoutTests {
    static func context(_ width: Double, files: Bool = true) -> TranscriptLayoutContext {
        TranscriptLayoutContext(width: width, bodySize: 13, linkingFiles: files)
    }

    static func layout(_ calls: [ToolRow], picked: String? = nil, width: Double = 700, files: Bool = true) throws -> RowLayout {
        let gallery = try #require(TurnGallery.make(promptID: "u", calls: calls, reply: nil, isPicked: {
            $0 == picked.map { TurnGallery.pickKey(promptID: "u", imageID: $0) }
        }))
        return try StatusRowLayoutTests.layout(.turnGallery(gallery), context: context(width, files: files))
    }

    static func calls(_ count: Int) -> [ToolRow] { (0 ..< count).map { TurnGalleryTests.call("c\($0)") } }

    static func picture(_ row: RowLayout) -> PictureSlot? {
        row.pieces.flatMap(\.layout.decorations).lazy.compactMap { if case .picture(let slot) = $0 { slot } else { nil } }.first
    }

    static func thumbs(_ row: RowLayout) -> [AccessibleRegion] { row.regions.filter { $0.kind == .toggle } }

    @Test func oneImageIsThePictureAlone() throws {
        let row = try Self.layout([TurnGalleryTests.call("a", width: 200, height: 100)])
        let slot = try #require(Self.picture(row))
        #expect(slot.rect.size == CGSize(width: 640, height: 320) && slot.siblings == nil)
        #expect(row.height == 320 && row.folds.isEmpty)
        #expect(row.regions.map(\.id) == ["turn-gallery-picture"])
        #expect(try Self.layout([TurnGalleryTests.call("a", width: 200, height: 100)], width: 300).height == 150)
    }

    @Test(arguments: [360.0, 700.0]) func theHeightAndTheStripStayWhicheverIsSelected(width: Double) throws {
        let calls = [TurnGalleryTests.call("a", width: 200, height: 100), TurnGalleryTests.call("b", width: 100, height: 200),
                     TurnGalleryTests.call("c", running: true)]
        let rows = try ["a-0", "b-0", "c-0"].map { try Self.layout(calls, picked: $0, width: width) }
        #expect(Set(rows.map(\.height)).count == 1)
        #expect(rows.allSatisfy { Self.thumbs($0).map(\.rect) == Self.thumbs(rows[0]).map(\.rect) })
        #expect(rows.map { Self.thumbs($0).map(\.isSelected) } == [[true, false, false], [false, true, false], [false, false, true]])
        for row in rows {
            let strip = Self.thumbs(row).map(\.rect), stage = try #require(row.regions.first).rect
            #expect(strip.allSatisfy { !$0.intersects(stage) && $0.maxX <= width + 0.01 && $0.maxY <= row.height + 0.01 })
            #expect(width < 480 ? strip.allSatisfy { $0.minY >= stage.maxY } : strip.allSatisfy { $0.minX >= stage.maxX })
        }
        // The one generating: its placeholder bubbles, nothing to open.
        #expect(Self.picture(rows[2]) == nil)
        #expect(TranscriptCellPlacement.make(rows[2], expansion: [:], width: width, actions: .init()).bubbles.count == 1)
    }

    @Test func manyImagesTakeTheSameRoomAndSayHowManyMore() throws {
        #expect(try Self.layout(Self.calls(22)).height == Self.layout(Self.calls(2)).height)
        #expect(try Self.layout(Self.calls(22), width: 360).height == Self.layout(Self.calls(2), width: 360).height)
        let newest = try Self.layout(Self.calls(22))
        #expect(Self.thumbs(newest).count == 5 && StatusRowLayoutTests.texts(newest) == ["+18"])
        let middle = try Self.layout(Self.calls(22), picked: "c10-0")
        #expect(StatusRowLayoutTests.texts(middle) == ["+9", "+10"])
        #expect(Self.thumbs(middle)[2].isSelected == true)
        #expect(StatusRowLayoutTests.texts(try Self.layout(Self.calls(5))).isEmpty)
    }

    /// Picking an end cell always brings on what it hides: every image can be reached.
    @Test func theWindowReachesEveryImage() {
        for capacity in 3...6 {
            var selected = 21, reached: Set<Int> = [21]
            while let first = TurnGalleryLayout.window(count: 22, around: selected, capacity: capacity).first, first < selected {
                reached.formUnion(first ..< selected)
                selected = first
            }
            #expect(reached.count == 22, "capacity \(capacity)")
        }
        #expect(TurnGalleryLayout.window(count: 2, around: 1, capacity: 5) == 0 ..< 2)
        #expect(TurnGalleryLayout.window(count: 3, around: 2, capacity: 0) == 2 ..< 3)
    }

    /// A press on a thumbnail toggles its pick, never opens it; the large picture opens the viewer on the finished ones.
    @Test func thumbnailsPickAndThePictureOpens() throws {
        let row = try Self.layout(Self.calls(2) + [TurnGalleryTests.call("z", running: true)])
        let inset = TranscriptRowPainter.contentX(width: 760)
        for region in Self.thumbs(row) {
            let point = CGPoint(x: region.rect.midX + inset, y: region.rect.midY)
            let toggle = TranscriptCellPlacement.toggle(at: point, in: row, expansion: [:], rowExpanded: false, width: 760)
            #expect(toggle?.key == region.key)
        }
        let pictures = row.pieces.flatMap(\.layout.decorations).filter { if case .picture = $0 { true } else { false } }
        #expect(pictures.count == 1)
        let slot = try #require(Self.picture(row))
        #expect(slot.siblings?.sources.count == 2 && slot.siblings?.index == 1 && slot.siblings?.sources[1] == slot.source)
        #expect(TranscriptCellPlacement.make(row, expansion: [:], width: 760, actions: .init()).chevrons.isEmpty)
        #expect(row.height([:]) == row.height)
    }

    @Test func accessibilityNamesEachImageAndTheSelectedOne() throws {
        let row = try Self.layout(Self.calls(2))
        #expect(row.regions.map(\.id) == ["turn-gallery-picture", "turn-gallery-image-1", "turn-gallery-image-2"])
        #expect(row.regions.map(\.text) == ["Generated image 2 of 2", "Generated image 1 of 2", "Generated image 2 of 2"])
        #expect(Self.thumbs(row).map { $0.toggleValue(expanded: false) } == ["", "Selected"])
        let plain = AccessibleRegion(id: nil, rect: .zero, text: "", kind: .toggle)
        #expect(plain.toggleValue(expanded: true) == "Expanded")
        #expect(try Self.layout(Self.calls(2), files: false).regions.first?.kind == .text, "no files: nothing opens")
    }
}

#if os(macOS)
/// #1522: the gallery in the Mac's drawn cell: a click on a thumbnail picks, one on the large picture opens the viewer.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct TurnGalleryCellTests {
    typealias L = TurnGalleryLayoutTests

    /// Every image starts at the text's edge, and is cut to its rounded border (a white one shows on a dark window).
    @Test func picturesAreLeadingAndRounded() throws {
        let wide = TurnGalleryTests.call("wide", width: 200, height: 100)
        let row = try L.layout([wide] + L.calls(2))
        #expect(try #require(row.regions.first).rect.minX == 0)
        let slots = row.pieces.flatMap { $0.layout.decorations }.compactMap { decoration -> PictureSlot? in
            switch decoration {
            case .picture(let slot), .thumbnail(let slot, _): slot
            default: nil
            }
        }
        #expect(slots.count == 4 && slots.allSatisfy { $0.cornerRadius > 0 })
        let side = 40
        let white = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
                                                  samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB,
                                                  bytesPerRow: 0, bitsPerPixel: 0)?.representation(using: .png, properties: [:]))
        let slot = PictureSlot(rect: .zero, picture: ToolResultImage(mimeType: "image/png", data: white, width: side, height: side),
                               slot: "turn-gallery-rounded|0", source: .picture(white, path: "/a.png"), id: "",
                               cornerRadius: try #require(slots.first).cornerRadius)
        let context = try #require(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        TranscriptRowPainter.drawPicture(slot, in: CGRect(x: 0, y: 0, width: side, height: side), context: context)
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        #expect(pixels[3] == 0, "a corner is cut")
        #expect(pixels[(side / 2 * side + side / 2) * 4 + 3] == 255, "the middle is drawn")
    }

    @Test func clicksPickAndOpen() throws {
        let row = try L.layout(L.calls(3))
        let cell = TranscriptDrawnToolTests.cell(row)
        let files = TranscriptFiles(session: SessionID(host: HostID(rawValue: "h"), local: "s"), thumbnails: TranscriptThumbnails(),
                                    open: { _ in }, read: { _ in Data() })
        cell.files = files
        var toggled: [String] = []
        cell.onToggle = { key, _ in toggled.append(key) }
        let first = try #require(L.thumbs(row).first)
        #expect(cell.click(at: TranscriptDrawnToolTests.point(first.rect, in: cell)))
        #expect(toggled == [first.key] && files.viewing == nil)
        let picture = try #require(row.regions.first)
        #expect(cell.click(at: TranscriptDrawnToolTests.point(picture.rect, in: cell)))
        #expect(files.viewing?.siblings?.index == 2 && files.viewing?.siblings?.sources.count == 3)
        let values = cell.accessibilityRegions.map { $0.accessibilityValue() as? String }
        #expect(values == [nil, "", "", "Selected"])
    }
}
#endif
