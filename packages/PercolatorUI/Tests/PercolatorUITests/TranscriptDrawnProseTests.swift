#if os(macOS)
import AppKit
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #734: thoughts and file images in drawn cells (ADR 0014). A thought's two heights come from one layout (toggling
/// lays nothing out); an image's thumbnail is fetched by the cell and lands in its fixed slot.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct TranscriptDrawnProseTests {
    typealias Probe = TranscriptRenderTests.Probe
    typealias Rows = TranscriptDrawnRowsTests

    static let thought = TranscriptRow.thinking(id: "t", text: "I should read the file first.\nThen edit it.", isStreaming: false)

    static func probe(_ rows: [TranscriptRow], files: TranscriptFiles? = nil) async -> (Probe, TranscriptLayoutStore) {
        let stores = TranscriptLayoutStores()
        let model = Rows.model(rows, stores: stores)
        model.files = files
        let probe = await Probe(model)
        let store = stores.store(for: Rows.agent)
        await Rows.settleLaidOut(probe, store)
        return (probe, store)
    }

    static func rowHeight(_ probe: Probe, _ id: String) throws -> Double {
        let coordinator = try #require(probe.coordinator)
        let table = try #require(probe.table)
        return Double(table.rect(ofRow: try #require(coordinator.tableRow(forID: id))).height)
    }

    // MARK: Thinking

    @Test func aThoughtIsDrawnCollapsedAndTogglesWithoutALayout() async throws {
        let rows = Rows.proseRows(3) + [Self.thought]
        let (probe, store) = await Self.probe(rows)
        let coordinator = try #require(probe.coordinator)
        coordinator.reduceMotionOverride = false
        let layout = try #require(store.layout(for: Self.thought, in: coordinator.layoutContext))
        let collapsed = try #require(layout.collapsedHeight)
        let cell = try #require(Rows.drawnCells(probe)["t"])
        #expect(coordinator.counters.cellsMade == 0, "no hosting root for a thought")
        #expect(abs(try Self.rowHeight(probe, "t") - collapsed) < 0.5)
        #expect(!cell.isExpanded)

        let requests = coordinator.counters.layoutRequests, animations = coordinator.counters.heightAnimations
        coordinator.rowState.toggle("t", default: false)
        await probe.settle()
        #expect(abs(try Self.rowHeight(probe, "t") - layout.height) < 0.5)
        #expect(Rows.drawnCells(probe)["t"]?.isExpanded == true)
        #expect(Rows.drawnCells(probe)["t"]?.chevronAnimated == true, "the chevron turns animated (no Reduce Motion)")
        #expect(coordinator.counters.layoutRequests == requests, "a toggle lays nothing out")
        #expect(coordinator.counters.heightAnimations == animations + 1, "the height change animates")
        #expect(coordinator.counters.measurements == 0)

        coordinator.rowState.toggle("t", default: false)
        await probe.settle()
        #expect(abs(try Self.rowHeight(probe, "t") - collapsed) < 0.5)
        #expect(Rows.drawnCells(probe)["t"]?.isExpanded == false)
        await probe.expectPinnedAndDrawn()
    }

    /// A click on the label (or chevron) toggles; one on the thought itself doesn't.
    @Test func aClickOnTheLabelToggles() async throws {
        let (probe, store) = await Self.probe([Self.thought])
        let coordinator = try #require(probe.coordinator)
        let layout = try #require(store.layout(for: Self.thought, in: coordinator.layoutContext))
        let cell = try #require(Rows.drawnCells(probe)["t"])
        let x = TranscriptDrawnCell.contentX(width: Double(cell.bounds.width))
        let toggle = try #require(layout.toggle)
        #expect(cell.click(at: CGPoint(x: x + Double(toggle.midX), y: Double(toggle.midY))))
        #expect(coordinator.rowState.isExpanded("t", default: false))
        await probe.settle()
        let body = try #require(layout.pieces.last)
        #expect(!(Rows.drawnCells(probe)["t"]?.click(at: CGPoint(x: x + 30, y: Double(body.origin.y) + 4)) ?? true))
        #expect(coordinator.rowState.isExpanded("t", default: false))
        #expect(!cell.click(at: CGPoint(x: 1, y: Double(toggle.midY))), "left of the content column")
    }

    /// The expansion lives in the row state: a reload (cell reuse) shows the thought expanded at its full height.
    @Test func anExpandedThoughtSurvivesCellReuse() async throws {
        let rows = Rows.proseRows(3) + [Self.thought]
        let (probe, store) = await Self.probe(rows)
        let coordinator = try #require(probe.coordinator)
        let layout = try #require(store.layout(for: Self.thought, in: coordinator.layoutContext))
        coordinator.rowState.setExpanded("t", true)
        await probe.settle()
        probe.table?.reloadData()
        await probe.settle()
        #expect(Rows.drawnCells(probe)["t"]?.isExpanded == true)
        #expect(abs(try Self.rowHeight(probe, "t") - layout.height) < 0.5)
    }

    /// A drawn thought: collapsed, its thought isn't drawn (the cell clips nothing visible past the label); expanded,
    /// the bar beside it is.
    @Test func anExpandedThoughtDrawsItsBar() throws {
        let context = TranscriptLayoutContext(width: 700, bodySize: TranscriptType.defaultBodySize, linkingFiles: false)
        let layout = try #require(TranscriptLayoutBuilder.layout(Self.thought, version: 1, context: context, pieces: TranscriptPieceCache()))
        let body = try #require(layout.pieces.last)
        let bar = try #require(body.layout.decorations.first.flatMap { if case .thoughtBar(let rect) = $0 { rect } else { nil } })
        let cell = TranscriptDrawnCell(frame: NSRect(x: 0, y: 0, width: 760, height: layout.height))
        func barInk(expanded: Bool) throws -> Double {
            cell.show(layout, expanded: expanded)
            let rep = try #require(cell.bitmapImageRepForCachingDisplay(in: cell.bounds))
            cell.cacheDisplay(in: cell.bounds, to: rep)
            let scale = Double(rep.pixelsWide) / 760
            let x = (TranscriptDrawnCell.contentX(width: 760) + body.origin.x + bar.midX) * scale
            return Double(try #require(rep.colorAt(x: Int(x), y: Int((body.origin.y + bar.midY) * scale))).alphaComponent)
        }
        #expect(try barInk(expanded: true) > 0)
        // Collapsing: the row shrinks over the thought (a wipe, clipped), never a blank that shrinks.
        #expect(try barInk(expanded: false) > 0, "the thought shows until the row has shrunk past it")
        #expect(cell.drawsExpandedPieces)
        cell.setFrameSize(NSSize(width: 760, height: try #require(layout.collapsedHeight)))
        #expect(!cell.drawsExpandedPieces, "collapsed: the thought isn't drawn")
        cell.show(layout, expanded: true)
        #expect(cell.drawsExpandedPieces, "expanding: drawn at once, revealed as the row grows")
    }

    /// The chevron turns with the expansion, animated unless Reduce Motion; collapsed it points right.
    @Test func theChevronTurnsWithTheExpansion() throws {
        let layout = try Self.layout(Self.thought, linkingFiles: false)
        let cell = TranscriptDrawnCell(frame: NSRect(x: 0, y: 0, width: 760, height: layout.height))
        cell.show(layout)
        #expect(cell.chevronAngle == 0)
        cell.show(layout, expanded: true, animated: true)
        #expect(cell.chevronAngle == 90)
        #expect(cell.chevronAnimated)
        cell.show(layout, expanded: false, animated: false)
        #expect(cell.chevronAngle == 0)
        #expect(!cell.chevronAnimated)
        cell.show(try Self.layout(.thinking(id: "e", text: "", isStreaming: false), linkingFiles: false))
        #expect(cell.chevronAngle == nil, "a thought without text has no chevron")
    }

    /// A thought is a disclosure for accessibility: its label, Expanded/Collapsed, a press toggles; the thought's text
    /// is read while expanded.
    @Test func aThoughtIsAnAccessibleDisclosure() throws {
        let layout = try Self.layout(Self.thought, linkingFiles: false)
        let cell = TranscriptDrawnCell(frame: NSRect(x: 0, y: 0, width: 760, height: layout.height))
        var toggled: [String] = []
        cell.onToggle = { key, _ in toggled.append(key) }
        cell.show(layout)
        #expect(cell.accessibilityRole() == .button)
        #expect(cell.accessibilityLabel() == "Thought")
        #expect(cell.accessibilityValue() as? String == "Collapsed")
        #expect(cell.accessibilityPerformPress())
        #expect(toggled == ["t"])
        cell.show(layout, expanded: true)
        #expect(cell.accessibilityValue() as? String == "Expanded")
        #expect(cell.accessibilityLabel()?.contains("Then edit it.") == true)

        let reply = try Self.layout(.text(id: "r", text: "Hello", isStreaming: false), linkingFiles: false)
        cell.show(reply)
        #expect(cell.accessibilityRole() == .staticText)
        #expect(cell.accessibilityValue() as? String == "Hello")
        #expect(!cell.accessibilityPerformPress())
        #expect(toggled == ["t"])
    }

    // MARK: File images

    static func files(read: @escaping @MainActor (String) async throws -> Data) -> TranscriptFiles {
        TranscriptFiles(session: SessionID(host: HostID(rawValue: "h"), local: "s"), thumbnails: TranscriptThumbnails(),
                        open: { _ in }, read: read)
    }

    static func imageReply(_ id: String = "img", path: String = "/tmp/a.png") -> TranscriptRow {
        .text(id: id, text: "Look:\n\n![shot](\(path))", isStreaming: false)
    }

    /// The image row is drawn at once with its slot; the cell fetches the thumbnail and draws it in the slot.
    @Test func aFileImageDrawsItsThumbnailOnceItLands() async throws {
        let png = try FilePresentationTests.png(width: 40, height: 30)
        let files = Self.files { _ in png }
        let (probe, store) = await Self.probe([Self.imageReply()], files: files)
        let coordinator = try #require(probe.coordinator)
        let layout = try #require(store.layout(for: Self.imageReply(), in: coordinator.layoutContext))
        #expect(coordinator.counters.cellsMade == 0)
        #expect(abs(try Self.rowHeight(probe, "img") - layout.height) < 0.5)
        let cell = try #require(Rows.drawnCells(probe)["img"])
        await probe.settle { cell.thumbnail(for: "/tmp/a.png") != .loading }
        #expect(cell.thumbnail(for: "/tmp/a.png")?.isImage == true)
        #expect(abs(try Self.rowHeight(probe, "img") - layout.height) < 0.5, "the slot holds the height")
    }

    /// A thumbnail that can't be read is unavailable inside the same slot: the row's height never moves.
    @Test func anUnreadableImageKeepsItsSlot() async throws {
        struct Unreadable: Error {}
        let files = Self.files { _ in throw Unreadable() }
        let (probe, store) = await Self.probe([Self.imageReply()], files: files)
        let coordinator = try #require(probe.coordinator)
        let layout = try #require(store.layout(for: Self.imageReply(), in: coordinator.layoutContext))
        let cell = try #require(Rows.drawnCells(probe)["img"])
        await probe.settle { cell.thumbnail(for: "/tmp/a.png") != .loading }
        #expect(cell.thumbnail(for: "/tmp/a.png") == .unavailable)
        #expect(abs(try Self.rowHeight(probe, "img") - layout.height) < 0.5)
    }

    /// A cell reused for another row before its thumbnail lands never shows that thumbnail.
    @Test func aReusedCellDropsTheThumbnailItWasFetching() async throws {
        let png = try FilePresentationTests.png(width: 40, height: 30)
        let (gate, open) = AsyncStream<Void>.makeStream()
        let files = Self.files { path in
            if path == "/tmp/slow.png" { for await _ in gate { break } }
            return png
        }
        let context = TranscriptLayoutContext(width: 700, bodySize: TranscriptType.defaultBodySize, linkingFiles: true)
        func layout(_ row: TranscriptRow) throws -> RowLayout {
            try #require(TranscriptLayoutBuilder.layout(row, version: 1, context: context, pieces: TranscriptPieceCache()))
        }
        let cell = TranscriptDrawnCell(frame: NSRect(x: 0, y: 0, width: 760, height: 300))
        cell.files = files
        cell.show(try layout(Self.imageReply("slow", path: "/tmp/slow.png")))
        #expect(cell.thumbnail(for: "/tmp/slow.png") == .loading)
        cell.show(try layout(Self.imageReply("fast", path: "/tmp/fast.png")))
        #expect(cell.thumbnail(for: "/tmp/slow.png") == nil)
        open.yield()
        #expect(await waitUntil { cell.thumbnail(for: "/tmp/fast.png")?.isImage == true })
        await runMainLoop(for: 0.05)
        #expect(cell.thumbnail(for: "/tmp/slow.png") == nil, "the old row's thumbnail never lands here")
        #expect(cell.rowLayout?.id == "fast")
    }

    static func layout(_ row: TranscriptRow, linkingFiles: Bool = true) throws -> RowLayout {
        let context = TranscriptLayoutContext(width: 700, bodySize: TranscriptType.defaultBodySize, linkingFiles: linkingFiles)
        return try #require(TranscriptLayoutBuilder.layout(row, version: 1, context: context, pieces: TranscriptPieceCache()))
    }

    /// No `TranscriptFiles` (nothing to read through): the image is unavailable at once, nothing loads.
    @Test func anImageWithoutFilesIsUnavailable() throws {
        let cell = TranscriptDrawnCell(frame: NSRect(x: 0, y: 0, width: 760, height: 300))
        cell.show(try Self.layout(Self.imageReply()))
        #expect(cell.thumbnail(for: "/tmp/a.png") == .unavailable)
    }

    /// A thumbnail already cached (the row shown before, another cell) draws at once: no load.
    @Test func aCachedThumbnailDrawsAtOnce() async throws {
        let png = try FilePresentationTests.png(width: 40, height: 30)
        var reads = 0
        let files = Self.files { _ in
            reads += 1
            return png
        }
        let layout = try Self.layout(Self.imageReply())
        let first = TranscriptDrawnCell(frame: NSRect(x: 0, y: 0, width: 760, height: 300))
        first.files = files
        first.show(layout)
        #expect(await waitUntil { first.thumbnail(for: "/tmp/a.png")?.isImage == true })
        let second = TranscriptDrawnCell(frame: NSRect(x: 0, y: 0, width: 760, height: 300))
        second.files = files
        second.show(layout)
        #expect(second.thumbnail(for: "/tmp/a.png")?.isImage == true)
        #expect(reads == 1)
    }

    /// Other `TranscriptFiles` (the surface's changed) while the row stays: its thumbnails load again through them;
    /// the same files set again loads nothing.
    @Test func newFilesReloadTheShownRowsThumbnails() async throws {
        struct Unreadable: Error {}
        let png = try FilePresentationTests.png(width: 40, height: 30)
        let cell = TranscriptDrawnCell(frame: NSRect(x: 0, y: 0, width: 760, height: 300))
        let failing = Self.files { _ in throw Unreadable() }
        cell.files = failing
        cell.show(try Self.layout(Self.imageReply()))
        #expect(await waitUntil { cell.thumbnail(for: "/tmp/a.png") == .unavailable })
        cell.files = failing
        #expect(cell.thumbnail(for: "/tmp/a.png") == .unavailable, "same files: nothing reloads")
        cell.files = Self.files { _ in png }
        #expect(await waitUntil { cell.thumbnail(for: "/tmp/a.png")?.isImage == true })
        #expect(cell.pendingThumbnailLoads == 0, "finished loads are dropped")
    }

    /// The toggle acts on a press and release on it; a press elsewhere toggles nothing.
    @Test func mouseDownAndUpOnTheToggleToggle() throws {
        let layout = try Self.layout(Self.thought, linkingFiles: false)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: layout.height), styleMask: [.borderless],
                              backing: .buffered, defer: true)
        defer { window.close() }
        window.isReleasedWhenClosed = false
        let cell = TranscriptDrawnCell(frame: NSRect(x: 0, y: 0, width: 760, height: layout.height))
        window.contentView?.addSubview(cell)
        var toggled: [String] = []
        cell.onToggle = { key, _ in toggled.append(key) }
        cell.show(layout)
        let toggle = try #require(layout.toggle)
        func press(_ point: CGPoint) throws {
            let location = cell.convert(point, to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try #require(NSEvent.mouseEvent(
                    with: type, location: location, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
                if type == .leftMouseDown { cell.mouseDown(with: event) } else { cell.mouseUp(with: event) }
            }
        }
        let x = TranscriptDrawnCell.contentX(width: 760)
        try press(CGPoint(x: x + Double(toggle.midX), y: Double(toggle.midY)))
        #expect(toggled == ["t"])
        try press(CGPoint(x: x + 30, y: layout.height - 2))
        #expect(toggled == ["t"], "a press off the toggle")
    }

    /// A rule is drawn across the row at its place.
    @Test func aDrawnRuleDrawsItsLine() throws {
        let layout = try Self.layout(.text(id: "rule", text: "above\n\n---\n\nbelow", isStreaming: false), linkingFiles: false)
        try #require(layout.pieces.count == 3)
        let piece = layout.pieces[1]
        let cell = TranscriptDrawnCell(frame: NSRect(x: 0, y: 0, width: 760, height: layout.height))
        cell.show(layout)
        let rep = try #require(cell.bitmapImageRepForCachingDisplay(in: cell.bounds))
        cell.cacheDisplay(in: cell.bounds, to: rep)
        let scale = Double(rep.pixelsWide) / 760
        let x = (TranscriptDrawnCell.contentX(width: 760) + 300) * scale
        let color = try #require(rep.colorAt(x: Int(x), y: Int((piece.origin.y + 0.5) * scale)))
        #expect(color.alphaComponent > 0, "no rule drawn")
    }

    // MARK: Colours

    /// Colours as the SwiftUI cells draw them: chips at the primary colour's chip opacity, quote bars secondary at half,
    /// links in the accent colour, rules the separator.
    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func decorationColoursMatchTheSwiftUICells(_ appearance: NSAppearance.Name) throws {
        let appearance = try #require(NSAppearance(named: appearance))
        func same(_ lhs: NSColor, _ rhs: NSColor) -> Bool {
            var equal = false
            appearance.performAsCurrentDrawingAppearance { equal = lhs.cgColor == rhs.cgColor }
            return equal
        }
        #expect(same(TranscriptDrawnCell.chipColor, NSColor.labelColor.withAlphaComponent(ChipRects.opacity)))
        #expect(same(TranscriptDrawnCell.quoteBarColor, NSColor.secondaryLabelColor.withAlphaComponent(0.5)))
        #expect(same(TranscriptDrawnCell.color(.link), .controlAccentColor))
        #expect(same(TranscriptDrawnCell.ruleColor, .separatorColor))
        #expect(same(TranscriptDrawnCell.thoughtBarColor, .quaternaryLabelColor))
    }
}
#endif
