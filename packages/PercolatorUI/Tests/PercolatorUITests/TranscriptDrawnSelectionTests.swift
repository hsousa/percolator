#if os(macOS)
import AppKit
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #740: selecting text in drawn rows (ADR 0014). A press on no control selects (drag, double-click a word, triple-click a
/// paragraph, shift-click extends), the cell takes focus only once text is selected, Copy and Select All work from it,
/// and the selection is the table's: it survives cell reuse and scrolling, and copies with its row off screen.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct TranscriptDrawnSelectionTests {
    typealias Status = TranscriptDrawnStatusTests
    typealias Rows = TranscriptDrawnRowsTests
    typealias Probe = TranscriptRenderTests.Probe

    final class Copied {
        var strings: [String] = []
    }

    /// A cell for `row` in its own window (events need one), writing Copy into `copied`.
    static func windowed(_ row: TranscriptRow, copied: Copied) throws -> (TranscriptDrawnCell, NSWindow) {
        let (cell, _) = try Status.cell(row)
        let window = NSWindow(contentRect: cell.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = cell
        cell.pasteboard = MessagePasteboard { copied.strings.append($0) }
        return (cell, window)
    }

    static func event(_ type: NSEvent.EventType, at point: CGPoint, in cell: TranscriptDrawnCell, clicks: Int = 1,
                      modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(with: type, location: cell.convert(point, to: nil), modifierFlags: modifiers,
                                        timestamp: 0, windowNumber: cell.window?.windowNumber ?? 0, context: nil,
                                        eventNumber: 0, clickCount: clicks, pressure: 1))
    }

    /// Just inside the leading edge of character `offset` of the cell's text `index` (the caret before it), in cell
    /// coordinates.
    static func point(_ cell: TranscriptDrawnCell, text index: Int = 0, offset: Int) throws -> CGPoint {
        let map = try #require(cell.textMap)
        let shown = try #require(map.shown.first { $0.index == index })
        let rect = try #require(shown.text.layout.rects(for: NSRange(location: offset, length: 1)).first)
        let x = TranscriptDrawnCell.contentX(width: Double(cell.bounds.width))
        return CGPoint(x: x + shown.origin.x + rect.minX + 1, y: shown.origin.y + rect.midY)
    }

    static func drag(_ cell: TranscriptDrawnCell, from start: CGPoint, to end: CGPoint) throws {
        cell.mouseDown(with: try event(.leftMouseDown, at: start, in: cell))
        cell.mouseDragged(with: try event(.leftMouseDragged, at: end, in: cell))
        cell.mouseUp(with: try event(.leftMouseUp, at: end, in: cell))
    }

    /// Pixels `view` draws (not clear).
    static func ink(_ view: NSView) throws -> Int {
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        var ink = 0
        for y in stride(from: 0, to: rep.pixelsHigh, by: 2) {
            for x in stride(from: 0, to: rep.pixelsWide, by: 2) where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.05 {
                ink += 1
            }
        }
        return ink
    }

    static let reply = TranscriptRow.text(id: "reply", text: "Hello brave new world", isStreaming: false)

    // MARK: Mouse

    @Test func aDragSelectsTakesFocusAndCopies() throws {
        let copied = Copied()
        let (cell, window) = try Self.windowed(Self.reply, copied: copied)
        defer { window.close() }
        try Self.drag(cell, from: Self.point(cell, offset: 6), to: Self.point(cell, offset: 15))
        #expect(cell.selectedText == "brave new")
        #expect(!cell.selectionHighlights.isEmpty)
        #expect(window.firstResponder === cell)
        cell.copy(nil)
        #expect(copied.strings == ["brave new"])
    }

    @Test func aPlainClickSelectsNothingAndLeavesFocusAlone() throws {
        let copied = Copied()
        let (cell, window) = try Self.windowed(Self.reply, copied: copied)
        defer { window.close() }
        let field = NSTextField(frame: .zero)
        cell.addSubview(field)
        window.makeFirstResponder(field)
        let responder = window.firstResponder
        let point = try Self.point(cell, offset: 3)
        cell.mouseDown(with: try Self.event(.leftMouseDown, at: point, in: cell))
        cell.mouseUp(with: try Self.event(.leftMouseUp, at: point, in: cell))
        #expect(cell.selection == nil)
        #expect(window.firstResponder === responder)
        #expect(!cell.acceptsFirstResponder)
        // With nothing selected Copy writes nothing.
        cell.copy(nil)
        #expect(copied.strings.isEmpty)
        #expect(!cell.validateUserInterfaceItem(NSMenuItem(title: "Copy", action: #selector(TranscriptDrawnCell.copy(_:)),
                                                           keyEquivalent: "")))
    }

    @Test func aPlainClickClearsTheSelection() throws {
        let (cell, window) = try Self.windowed(Self.reply, copied: Copied())
        defer { window.close() }
        try Self.drag(cell, from: Self.point(cell, offset: 0), to: Self.point(cell, offset: 4))
        #expect(cell.selection != nil)
        let point = try Self.point(cell, offset: 10)
        cell.mouseDown(with: try Self.event(.leftMouseDown, at: point, in: cell))
        cell.mouseUp(with: try Self.event(.leftMouseUp, at: point, in: cell))
        #expect(cell.selection == nil)
    }

    @Test func doubleAndTripleClicksSelectAWordAndAParagraph() throws {
        let (cell, window) = try Self.windowed(Self.reply, copied: Copied())
        defer { window.close() }
        let point = try Self.point(cell, offset: 8)
        cell.mouseDown(with: try Self.event(.leftMouseDown, at: point, in: cell, clicks: 2))
        cell.mouseUp(with: try Self.event(.leftMouseUp, at: point, in: cell, clicks: 2))
        #expect(cell.selectedText == "brave")
        cell.mouseDown(with: try Self.event(.leftMouseDown, at: point, in: cell, clicks: 3))
        cell.mouseUp(with: try Self.event(.leftMouseUp, at: point, in: cell, clicks: 3))
        #expect(cell.selectedText == "Hello brave new world")
    }

    @Test func aShiftClickExtendsFromTheAnchor() throws {
        let (cell, window) = try Self.windowed(Self.reply, copied: Copied())
        defer { window.close() }
        try Self.drag(cell, from: Self.point(cell, offset: 6), to: Self.point(cell, offset: 11))
        let end = try Self.point(cell, offset: 19)
        cell.mouseDown(with: try Self.event(.leftMouseDown, at: end, in: cell, modifiers: .shift))
        cell.mouseUp(with: try Self.event(.leftMouseUp, at: end, in: cell, modifiers: .shift))
        #expect(cell.selectedText == "brave new wor")
    }

    @Test func aDoubleClickOnALinkSelectsItsWordAndOpensNothingAgain() throws {
        let (cell, window) = try Self.windowed(TranscriptDrawnLinkTests.reply, copied: Copied())
        defer { window.close() }
        var opened: [URL] = []
        cell.openLink = { url, _ in opened.append(url) }
        let point = TranscriptDrawnLinkTests.centre(try TranscriptDrawnLinkTests.linkRect(cell))
        cell.mouseDown(with: try Self.event(.leftMouseDown, at: point, in: cell))
        cell.mouseUp(with: try Self.event(.leftMouseUp, at: point, in: cell))
        #expect(opened.count == 1, "a click on a link opens it")
        #expect(cell.selection == nil, "and selects nothing")
        cell.mouseDown(with: try Self.event(.leftMouseDown, at: point, in: cell, clicks: 2))
        cell.mouseUp(with: try Self.event(.leftMouseUp, at: point, in: cell, clicks: 2))
        #expect(opened.count == 1)
        #expect(cell.selectedText == "docs" || cell.selectedText == "the")
    }

    @Test func selectAllSelectsTheWholeRow() throws {
        let copied = Copied()
        let (cell, window) = try Self.windowed(.text(id: "r", text: "First\n\n- one\n- two", isStreaming: false), copied: copied)
        defer { window.close() }
        cell.selectAll(nil)
        cell.copy(nil)
        let marker = try #require(cell.textMap?.texts.first { $0.separator == "\n\n" }).layout.string.string
        #expect(copied.strings == ["First\n\n\(marker) one\n\(marker) two"])
        #expect(window.firstResponder === cell)
    }

    @Test func theContextMenuOffersCopyWhileTheRowHoldsASelection() throws {
        let copied = Copied()
        let (cell, window) = try Self.windowed(Self.reply, copied: copied)
        defer { window.close() }
        let point = try Self.point(cell, offset: 2)
        #expect(cell.contextMenu(at: point) == nil)
        try Self.drag(cell, from: Self.point(cell, offset: 0), to: Self.point(cell, offset: 5))
        let menu = try #require(cell.contextMenu(at: point))
        let item = try #require(menu.items.first)
        #expect(item.title == "Copy")
        TranscriptDrawnCell.MenuAction.perform(item)
        #expect(copied.strings == ["Hello"])
    }

    /// A wide code block's highlight is drawn by its clip view, in its content's coordinates.
    @Test func aClipsHighlightIsItsClipViews() throws {
        let code = String(repeating: "abcdefghij", count: 30)
        let (cell, window) = try Self.windowed(.text(id: "c", text: "```\n\(code)\n```", isStreaming: false), copied: Copied())
        defer { window.close() }
        let clip = try #require(TranscriptDrawnCodeTests.shownClips(cell).first)
        #expect(clip.highlights.isEmpty)
        let before = try Self.ink(clip)
        cell.selectAll(nil)
        #expect(cell.selectedText == code)
        #expect(clip.highlights.count == 1)
        #expect(try Self.ink(clip) > before, "the clip draws the highlight under its text")
        #expect(cell.selectionHighlights.isEmpty, "the cell draws none of it")
        cell.select(nil)
        #expect(clip.highlights.isEmpty)
    }

    // MARK: Table

    /// The selection is the table's: a row scrolled away (its cell reused for another row) and back shows it again, and
    /// Copy writes it meanwhile.
    @Test func theSelectionSurvivesCellReuseAndScrolling() async throws {
        let stores = TranscriptLayoutStores()
        let rows = Rows.proseRows(60)
        let copied = Copied()
        let model = Rows.model(rows, stores: stores)
        // The surface's pasteboard (`MessageActionContext`): Copy writes there.
        model.pasteboard = MessagePasteboard { copied.strings.append($0) }
        let probe = await Probe(model)
        await Rows.settleLaidOut(probe, stores.store(for: Rows.agent))
        await probe.scrollToTop()
        let coordinator = try Rows.coordinator(probe)
        let cell = try #require(Rows.drawnCells(probe)["row-0"])
        try #require(cell.selectionController === coordinator.textSelection)
        cell.selectAll(nil)
        let selection = try #require(coordinator.textSelection.selection)
        #expect(selection.row == "row-0")
        // Focus elsewhere: the table never recycles the row view holding the first responder.
        probe.window.makeFirstResponder(nil)
        await probe.scrollToBottom()
        #expect(Rows.drawnCells(probe)["row-0"] == nil, "\(Rows.drawnCells(probe).keys.sorted())")
        #expect(Rows.drawnCells(probe).values.allSatisfy { $0.selection == nil }, "reused cells show no other row's selection")
        #expect(coordinator.textSelection.copy())
        #expect(copied.strings.count == 1 && copied.strings.first?.hasPrefix("Step 0") == true)
        await probe.scrollToTop()
        let back = try #require(Rows.drawnCells(probe)["row-0"])
        #expect(back.selection == selection)
        #expect(!back.selectionHighlights.isEmpty)
    }

    /// A drag in a table's cell selects through the table's controller.
    @Test func aDragInATableSelectsThroughItsController() async throws {
        let stores = TranscriptLayoutStores()
        let probe = await Probe(Rows.model(Rows.proseRows(2), stores: stores))
        await Rows.settleLaidOut(probe, stores.store(for: Rows.agent))
        let coordinator = try Rows.coordinator(probe)
        let cell = try #require(Rows.drawnCells(probe)["row-1"])
        // The row's heading and paragraph ("Step 1 …").
        let text = try #require(cell.textMap?.texts.firstIndex { $0.layout.string.string.hasPrefix("Step") })
        try Self.drag(cell, from: Self.point(cell, text: text, offset: 0), to: Self.point(cell, text: text, offset: 4))
        #expect(coordinator.textSelection.copiedText == "Step")
        #expect(cell.selection == coordinator.textSelection.selection)
    }

    /// Selecting in one row clears the highlight of another.
    @Test func oneSelectionPerTable() async throws {
        let stores = TranscriptLayoutStores()
        let probe = await Probe(Rows.model(Rows.proseRows(3), stores: stores))
        await Rows.settleLaidOut(probe, stores.store(for: Rows.agent))
        let cells = Rows.drawnCells(probe)
        let first = try #require(cells["row-0"]), second = try #require(cells["row-1"])
        first.selectAll(nil)
        #expect(first.selection != nil)
        second.selectAll(nil)
        #expect(first.selection == nil)
        #expect(second.selection?.row == "row-1")
    }

    /// A row that goes drops the selection.
    @Test func aRemovedRowDropsTheSelection() async throws {
        let stores = TranscriptLayoutStores()
        let rows = Rows.proseRows(3)
        let probe = await Probe(Rows.model(rows, stores: stores))
        await Rows.settleLaidOut(probe, stores.store(for: Rows.agent))
        let coordinator = try Rows.coordinator(probe)
        try #require(Rows.drawnCells(probe)["row-1"]).selectAll(nil)
        #expect(coordinator.textSelection.selection?.row == "row-1")
        probe.model.rows = [rows[0], rows[2]]
        await Rows.settleLaidOut(probe, stores.store(for: Rows.agent))
        #expect(coordinator.textSelection.selection == nil)
    }
}
#endif
