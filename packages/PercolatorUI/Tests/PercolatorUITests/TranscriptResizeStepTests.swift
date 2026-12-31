import AppKit
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// Rows that are only text while a divider beside the transcript is dragged (#1696, `TranscriptResizeSteps`).
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct TranscriptResizeStepTests {
    private static let words = String(repeating: "Some words that wrap over a few lines of the column. ", count: 5)

    private static func rows() -> [TranscriptRow] {
        [
            .prompt(UserMessage(id: "prompt", text: words, parentToolUseID: nil)),
            .text(id: "prose", text: words, isStreaming: false),
            .text(id: "code", text: "Before\n\n```swift\nlet a = 1\n```\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\nAfter", isStreaming: false),
            .turn(id: "turn", TurnResult(isError: false, subtype: "success", text: nil, durationMs: 60_000, costUSD: nil)),
        ]
    }

    private static func cell(_ id: String, in probe: TranscriptRenderTests.Probe) throws -> TranscriptDrawnCell {
        var found: TranscriptDrawnCell?
        probe.table?.enumerateAvailableRowViews { rowView, _ in
            if let cell = rowView.view(atColumn: 0) as? TranscriptDrawnCell, cell.rowLayout?.id == id { found = cell }
        }
        return try #require(found)
    }

    private static func probe(width: CGFloat) async throws -> TranscriptRenderTests.Probe {
        let model = TranscriptRenderTests.Model(rows(), hasMore: false)
        model.width = width
        model.frameWidth = max(width, model.frameWidth)
        return await TranscriptRenderTests.Probe(model)
    }

    @Test func aDragMovesTextAndDrawsItAgainOnlyEveryStep() async throws {
        let probe = try await Self.probe(width: 600)
        let rest = try #require(try Self.cell("prose", in: probe).rowLayout?.context.width)
        probe.model.panesResizing = true
        await probe.settle()
        for (width, expected) in [(590.0, rest - 16), (586, rest - 16), (583, rest - 32), (600, rest)] {
            probe.model.width = width
            await probe.settle()
            let prose = try Self.cell("prose", in: probe), prompt = try Self.cell("prompt", in: probe)
            let row = try #require(prompt.superview).bounds
            #expect(prose.rowLayout?.context.width == expected, "at \(width)")
            #expect(prompt.rowLayout?.context.width == expected, "at \(width)")
            #expect(prose.frame.minX == 0, "the reply keeps to the leading edge")
            #expect(abs(prompt.frame.maxX - row.maxX) < 0.5, "the prompt keeps to the divider")
            #expect(Double(prompt.frame.width) == expected + TranscriptColumn.horizontalPadding)
        }
    }

    @Test func aDragWithinAStepDrawsNoTextAgain() async throws {
        let probe = try await Self.probe(width: 600)
        probe.model.panesResizing = true
        probe.model.width = 598
        await probe.settle()
        let cells = try ["prompt", "prose", "code", "turn"].map { try Self.cell($0, in: probe) }
        let before = cells.map(\.draws)
        for width in [596.0, 594, 592, 590] {
            probe.model.width = width
            await probe.settle()
        }
        let drawn = zip(cells, before).map { $0.draws - $1 }
        #expect(drawn[0 ..< 3] == [0, 0, 0], "prompt and replies drawn \(drawn)")
        #expect(drawn[3] >= 4, "the footer follows whole, drawn \(drawn[3]) times")
    }

    /// A reply's text keeps its picture; its boxes and Copy reach the column's edge on every frame.
    @Test func aCodeBlocksBoxFollowsEveryFrameOfADrag() async throws {
        let probe = try await Self.probe(width: 600)
        let gap = try #require(try Self.edges(in: probe).copy)
        probe.model.panesResizing = true
        await probe.settle()
        for width in [593.0, 588, 580] {
            probe.model.width = width
            await probe.settle()
            let cell = try Self.cell("code", in: probe)
            #expect(cell.stretch != nil, "at \(width)")
            let edges = try Self.edges(in: probe)
            #expect(!edges.boxes.isEmpty && edges.boxes.allSatisfy { abs($0 - 24) < 0.5 }, "at \(width): \(edges.boxes)")
            #expect(try abs(#require(edges.copy) - gap) < 0.5, "Copy at \(width)")
        }
        probe.model.panesResizing = false
        await probe.settle()
        let cell = try Self.cell("code", in: probe)
        #expect(cell.stretch == nil && cell.stretchBoxes?.superview == nil && cell.stretchSymbols.allSatisfy(\.isHidden))
        #expect(try abs(#require(try Self.edges(in: probe).copy) - gap) < 0.5)
    }

    /// The room between the row's trailing edge and the code reply's frames and Copy.
    private static func edges(in probe: TranscriptRenderTests.Probe) throws -> (boxes: [CGFloat], copy: CGFloat?) {
        let cell = try cell("code", in: probe), row = try #require(cell.superview).bounds.maxX
        let boxes = cell.stretchBoxes.map { view in view.frames.filter { $0.height > 2 }.map { row - $0.maxX - view.frame.minX } } ?? []
        return (boxes, cell.copyButtons.first.map { row - $0.frame.maxX - cell.frame.minX })
    }

    /// Wider than its column, the transcript centres its rows: a drag moves them, a code block's box with its text.
    @Test func aCentredCodeBlocksBoxMovesWithItsText() async throws {
        let cap = ContentWidth.conversation
        let probe = try await Self.probe(width: cap + 200)
        probe.model.panesResizing = true
        await probe.settle()
        for room in [180.0, 140, 60, 120] {
            probe.model.width = cap + room
            await probe.settle()
            let cell = try Self.cell("code", in: probe), boxes = try #require(cell.stretchBoxes)
            #expect(Double(cell.frame.minX) == room / 2, "at \(room)")
            #expect(boxes.superview === cell.superview && boxes.frame == cell.frame, "at \(room): box \(boxes.frame), text \(cell.frame)")
        }
    }

    /// Splitting a reply for a drag looks as drawing it whole.
    @Test func aStretchedReplyLooksAsDrawnWhole() async throws {
        let probe = try await Self.probe(width: 600)
        func picture() throws -> [UInt8] {
            let row = try #require(try Self.cell("code", in: probe).superview), layer = try #require(row.layer)
            let width = Int(row.bounds.width), height = Int(row.bounds.height)
            var bytes = [UInt8](repeating: 0, count: width * height * 4)
            try bytes.withUnsafeMutableBytes { buffer in
                let context = try #require(CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                                     space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                layer.render(in: context)
            }
            return bytes
        }
        let whole = try picture()
        #expect(Set(whole).count > 8, "an empty picture")
        probe.model.panesResizing = true
        await probe.settle()
        // Back at the width it had: split, with nothing stretched.
        probe.model.width = 590
        await probe.settle()
        probe.model.width = 600
        await probe.settle()
        #expect(try Self.cell("code", in: probe).stretch == 0)
        let split = try picture()
        let differing = zip(whole, split).count { abs(Int($0) - Int($1)) > 40 }
        #expect(whole.count == split.count && differing < whole.count / 500, "\(differing) of \(whole.count) differ")
    }

    @Test(arguments: [593.0, 600.0]) func aDragsEndGivesEveryRowTheColumn(width: Double) async throws {
        let probe = try await Self.probe(width: 600)
        probe.model.panesResizing = true
        await probe.settle()
        probe.model.width = width
        await probe.settle()
        probe.model.panesResizing = false
        await probe.settle()
        for id in ["prompt", "prose", "code"] {
            let cell = try Self.cell(id, in: probe)
            #expect(cell.rowLayout?.context.width == TranscriptColumn.contentWidth(forColumn: width), "\(id)")
            #expect(cell.frame == cell.superview?.bounds, "\(id)")
        }
        #expect(probe.coordinator?.layouts.dragRest == nil)
    }

    /// Wider than its column, the transcript only moves its rows.
    @Test func aColumnAtItsCapIsMovedNotDrawnAgain() throws {
        let context = TranscriptLayoutContext(width: TranscriptColumn.contentWidth(forColumn: 2000), bodySize: 13, linkingFiles: false)
        let layout = TranscriptLayoutBuilder.layout(Self.rows()[2], version: 1, context: context, pieces: TranscriptPieceCache())
        #expect(TranscriptResizeSteps.cell(layout, rowWidth: 2000, dragging: false) == nil)
        let place = try #require(TranscriptResizeSteps.cell(layout, rowWidth: 2000, dragging: true))
        let cap = Double(ContentWidth.conversation)
        #expect(place.x == (2000 - cap) / 2)
        #expect(place.width == cap)
    }

    @Test func aStepNeverPassesTheRoomNorMovesAtRest() {
        for room in stride(from: 300.0, through: 420, by: 1.5) {
            let width = TranscriptResizeSteps.width(room: room, rest: 361.5)
            #expect(width <= room && room - width < 16)
        }
        #expect(TranscriptResizeSteps.width(room: 361.5, rest: 361.5) == 361.5)
    }

    /// Code wider than its box scrolls in a view that widens with it; a block gone during the drag takes its toggles along.
    @Test func scrollingCodeWidensWithItsBox() async throws {
        let long = "```swift\nlet a = \"" + String(repeating: "long ", count: 40) + "\"\n```"
        let model = TranscriptRenderTests.Model([.text(id: "code", text: long + "\n\nThen\n\n" + long, isStreaming: false)], hasMore: false)
        model.width = 600
        let probe = await TranscriptRenderTests.Probe(model)
        model.panesResizing = true
        model.width = 590
        await probe.settle()
        let cell = try Self.cell("code", in: probe), boxes = try #require(cell.stretchBoxes)
        let clip = try #require(cell.clipViews.first), box = try #require(boxes.frames.first)
        #expect(abs(clip.frame.maxX - (box.maxX - 1)) < 0.5, "\(clip.frame) in \(box)")
        #expect(boxes.hitTest(NSPoint(x: box.midX, y: box.midY)) == nil)
        let toggles = cell.stretchSymbols.count { !$0.isHidden }
        model.replace([.text(id: "code", text: long, isStreaming: false)], hasMore: false)
        await probe.settle()
        let shown = try Self.cell("code", in: probe)
        #expect(shown === cell && shown.stretchSymbols.count { !$0.isHidden } == toggles / 2 && toggles > 1)
    }

    // MARK: What a drag leaves

    /// A full request while the divider is held asks the replies at the step's width: they are asked again when it ends.
    @Test func rowsOutOfViewLeaveTheirStepsToo() async throws {
        let probe = try await Self.probe(width: 600)
        probe.model.panesResizing = true
        probe.model.width = 590
        await probe.settle()
        let more = (0 ..< 30).map { TranscriptRow.text(id: "more\($0)", text: Self.words, isStreaming: false) }
        probe.model.replace(more + Self.rows(), hasMore: false)
        await probe.settle()
        let coordinator = try #require(probe.coordinator)
        // The column moves within the step: nothing has the new width but the rows in view.
        probe.model.width = 587
        await probe.settle()
        coordinator.core.requestLayouts(nil)
        await probe.settle { coordinator.layoutStore.isIdle }
        probe.model.panesResizing = false
        await probe.settle { coordinator.layoutStore.isIdle }
        for index in coordinator.items.indices {
            guard case .row(let row) = coordinator.items[index] else { continue }
            #expect(coordinator.layoutStore.layout(for: row, in: coordinator.layoutContext) != nil, "\(row.id)")
        }
        #expect(coordinator.geometryMismatches() == [])
    }

    /// An agent switch in the middle of a drag forgets that heights are owed: the end notes them all the same.
    @Test func aDragsEndNotesHeightsEvenWhenNoneWereOwed() async throws {
        let probe = try await Self.probe(width: 600)
        probe.model.panesResizing = true
        probe.model.width = 585
        await probe.settle()
        let coordinator = try #require(probe.coordinator)
        coordinator.needsFullHeightNote = false
        coordinator.counters = .init()
        probe.model.panesResizing = false
        await probe.settle()
        #expect(coordinator.counters.widthNotedRows == probe.table?.numberOfRows)
        #expect(coordinator.geometryMismatches() == [])
    }

    @Test func aPromptsStripStaysUnderItsBubble() async throws {
        let probe = try await Self.probe(width: 600)
        probe.model.panesResizing = true
        for width in [600.0, 595, 588] {
            probe.model.width = width
            await probe.settle()
            let table = try #require(probe.table), coordinator = try #require(probe.coordinator)
            let overlay = try #require(coordinator.chromeOverlay)
            let strip = try #require(coordinator.chromeModel.strips.first { $0.id == "prompt" })
            let cell = try Self.cell("prompt", in: probe)
            let own = table.convert(try #require(cell.stripRect), from: cell)
            let shown = strip.frame.offsetBy(dx: table.convert(overlay.frame, from: overlay.superview).minX, dy: 0)
            #expect(abs(shown.maxX - own.maxX) < 0.6 && abs(shown.maxX - (width - 24)) < 0.6, "at \(width): \(shown), its cell's \(own)")
        }
    }

    @Test func aReusedCellStartsWhole() async throws {
        let probe = try await Self.probe(width: 600)
        probe.model.panesResizing = true
        probe.model.width = 590
        await probe.settle()
        let cell = try Self.cell("code", in: probe)
        #expect(cell.stretch != nil)
        cell.removeFromSuperview()
        #expect(cell.stretch == nil && cell.stretchBoxes?.superview == nil)
    }

    @Test func boxesTakeTheAppearanceOfTheirNextDrag() async throws {
        let probe = try await Self.probe(width: 600)
        for (name, width) in [(NSAppearance.Name.aqua, 590.0), (.darkAqua, 590)] {
            probe.window.appearance = NSAppearance(named: name)
            probe.model.panesResizing = true
            probe.model.width = width
            await probe.settle()
            let boxes = try #require(try Self.cell("code", in: probe).stretchBoxes)
            let fill = try #require(boxes.layer?.sublayers?.first?.backgroundColor)
            #expect(fill == TranscriptPalette.appKit(in: NSAppearance(named: name))(.fill(.code)), "\(name.rawValue)")
            probe.model.panesResizing = false
            probe.model.width = 600
            await probe.settle()
        }
    }

    // MARK: Parts and the store

    private static func layout(_ text: String, width: Double) -> RowLayout {
        TranscriptLayoutBuilder.layout(.text(id: "r", text: text, isStreaming: false), version: 1,
                                       context: TranscriptLayoutContext(width: width, bodySize: 13, linkingFiles: false), pieces: TranscriptPieceCache())
    }

    /// A table as wide as its grid never depended on the column, however near its edge.
    @Test func onlyWhatReachesTheEdgeStretches() throws {
        let table = "| a | b |\n|---|---|\n| 1 | 2 |"
        let wide = Self.layout(table, width: 500)
        let hugging = try #require(wide.pieces.first?.layout.decorations.compactMap { if case .border(let rect, _, _) = $0 { rect.width } else { nil } }.first)
        #expect(!wide.stretches)
        #expect(!Self.layout(table, width: hugging + 10).stretches)
        #expect(Self.layout("```swift\nlet a = 1\n```", width: 500).stretches)
        #expect(Self.layout("a\n\n---\n\nb", width: 500).stretches)
        #expect(!Self.layout(Self.words, width: 500).stretches)
    }

    private static func context(_ width: Double) -> TranscriptLayoutContext { TranscriptLayoutContext(width: width, bodySize: 13, linkingFiles: false) }

    /// Both widths of a drag's frame lay out at once, under one budget: each build here waits for the other's.
    @Test func bothWidthsOfAStepShareOneBudget() {
        let first = DispatchSemaphore(value: 0), second = DispatchSemaphore(value: 0)
        let store = TranscriptLayoutStore(nowLayout: { row, version, context, pieces in
            let (mine, other) = context.width == 500 ? (first, second) : (second, first)
            mine.signal()
            other.wait()
            return TranscriptLayoutBuilder.layout(row, version: version, context: context, pieces: pieces)
        }, nowStart: { work in Thread.detachNewThread(work) })
        let a = TranscriptRow.text(id: "a", text: "a", isStreaming: false), b = TranscriptRow.text(id: "b", text: "b", isStreaming: false)
        let built = store.layOutNow([(Self.context(500), [(a, 1)]), (Self.context(490), [(b, 1)])], budget: .seconds(20)) { _ in }
        #expect(built == ["a", "b"])
    }

    /// Two other windows at their widths: a drag keeps both of its own.
    @Test func aDragsTwoWidthsAreKeptBesideOtherWindows() {
        let store = TranscriptLayoutStore(nowStart: { work in Thread.detachNewThread(work) })
        let row = TranscriptRow.text(id: "a", text: "a", isStreaming: false), other = TranscriptRow.text(id: "b", text: "b", isStreaming: false)
        let windows = [NSObject(), NSObject(), NSObject()]
        store.layOutNow([(row, 1)], in: Self.context(300), for: windows[0], budget: .seconds(20)) { _ in }
        store.layOutNow([(row, 1)], in: Self.context(400), for: windows[1], budget: .seconds(20)) { _ in }
        store.layOutNow([(Self.context(500), [(row, 1)]), (Self.context(490), [(other, 1)])], for: windows[2], budget: .seconds(20)) { _ in }
        #expect(store.layout(id: "a", version: 1, in: Self.context(500)) != nil && store.layout(id: "b", version: 1, in: Self.context(490)) != nil)
        #expect(store.layout(id: "a", version: 1, in: Self.context(300)) != nil && store.layout(id: "a", version: 1, in: Self.context(400)) != nil)
    }
}
