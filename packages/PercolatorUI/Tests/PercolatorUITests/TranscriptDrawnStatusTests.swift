#if os(macOS)
import AppKit
import Foundation
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// #735: prompts, queued prompts, turn footers, exits, notices and the activity line in drawn cells (ADR 0014): no
/// hosting root; Retry, the spinner and attachment tiles are the cell's own native views; each row keeps the
/// accessibility ids UI tests find.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct TranscriptDrawnStatusTests {
    typealias Probe = TranscriptRenderTests.Probe
    typealias Rows = TranscriptDrawnRowsTests
    typealias Prompts = PromptRowLayoutTests

    static let context = TranscriptLayoutContext(width: 700, bodySize: TranscriptType.defaultBodySize, linkingFiles: false)
    static let width = 760.0
    static let done = TurnResult(isError: false, subtype: "success", text: nil, durationMs: 1200, costUSD: 0.5)
    static let longPrompt = (1 ... 40).map { "line \($0)" }.joined(separator: "\n")

    static func layout(_ row: TranscriptRow) throws -> RowLayout {
        let version = TranscriptItem.row(row).contentVersion
        if case .queued(let prompt, let paused) = row {
            return PromptLayout.queued(prompt, paused: paused, rowID: row.id, version: version, context: context)
        }
        return TranscriptLayoutBuilder.layout(row, version: version, context: context, pieces: TranscriptPieceCache())
    }

    // MARK: Review regressions

    /// A cell reused from a prompt for a reply keeps none of the prompt's region elements.
    @Test func aReusedCellDropsTheLastRowsRegions() throws {
        let (cell, _) = try Self.cell(Prompts.prompt(Self.longPrompt))
        #expect(!(cell.accessibilityChildren() ?? []).isEmpty)
        cell.show(try Self.layout(.text(id: "r", text: "Hello", isStreaming: false)))
        #expect(cell.accessibilityRegions.map { $0.accessibilityValue() as? String } == ["Hello"])
        #expect(cell.accessibilityRegions.allSatisfy { $0.accessibilityIdentifier()?.hasPrefix("prompt-") != true })
        #expect(cell.accessibilityChildren()?.count == 1, "the reply's one region, nothing of the prompt's")
    }

    /// A region's screen frame is where the cell draws it (the cell is flipped; screen space isn't): a click at its
    /// centre lands on the toggle.
    @Test func regionFramesAreWhereTheyDraw() throws {
        let (cell, layout) = try Self.cell(Prompts.prompt(Self.longPrompt))
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: Self.width, height: cell.frame.height + 50),
                              styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(cell)
        cell.frame.origin = CGPoint(x: 0, y: 20)
        let toggle = try #require(Self.element(cell, "prompt-show-more-p"))
        let more = try #require(layout.toggle(expanded: false))
        let inCell = more.offsetBy(dx: TranscriptDrawnCell.contentX(width: Self.width), dy: 0)
        let expected = window.convertToScreen(cell.convert(inCell, to: nil))
        let frame = toggle.accessibilityFrame()
        #expect(abs(frame.minY - expected.minY) < 0.5 && abs(frame.minX - expected.minX) < 0.5, "\(frame) vs \(expected)")
        // The point a click at the frame's centre reaches toggles the row.
        let centre = cell.convert(window.convertPoint(fromScreen: CGPoint(x: frame.midX, y: frame.midY)), from: nil)
        var toggled: [String] = []
        cell.onToggle = { key, _ in toggled.append(key) }
        #expect(cell.click(at: centre))
        #expect(toggled == ["p"])
        // Accessibility hit tests find the toggle there, the bubble around it.
        #expect((cell.accessibilityHitTest(CGPoint(x: frame.midX, y: frame.midY)) as AnyObject?) === toggle)
        let bubble = try #require(Self.element(cell, "prompt-bubble-p"))
        let inBubble = CGPoint(x: bubble.accessibilityFrame().midX, y: bubble.accessibilityFrame().maxY - 4)
        #expect((cell.accessibilityHitTest(inBubble) as AnyObject?) === bubble)
    }

    /// Attachment tiles are the cell's accessibility children themselves (their row view is no element).
    @Test func tilesAreDirectAccessibilityChildren() throws {
        let (cell, _) = try Self.cell(Prompts.prompt("x", attachments: [Prompts.attachment(1), Prompts.attachment(2)]))
        let ids = (cell.accessibilityChildren() ?? []).compactMap { ($0 as? NSView)?.accessibilityIdentifier() ?? ($0 as? NSAccessibilityElement)?.accessibilityIdentifier() }
        #expect(ids.contains("prompt-attachment-p-1") && ids.contains("prompt-attachment-p-2"), "\(ids)")
        let tile = try #require(cell.attachmentRow?.tiles.first)
        #expect((tile.accessibilityParent() as AnyObject?) === cell)
        // A hit test over a tile answers the tile.
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: cell.frame.height),
                              styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(cell)
        let centre = window.convertToScreen(tile.convert(CGRect(x: tile.bounds.midX, y: tile.bounds.midY, width: 0, height: 0),
                                                         to: nil)).origin
        #expect((cell.accessibilityHitTest(centre) as AnyObject?) === tile)
    }

    /// Layout passes keep the region elements (VoiceOver's focus stays); a new state updates them in place.
    @Test func regionElementsSurviveLayoutPasses() throws {
        let (cell, layout) = try Self.cell(Prompts.prompt(Self.longPrompt))
        let before = cell.accessibilityRegions.map(ObjectIdentifier.init)
        cell.layout()
        cell.setFrameSize(NSSize(width: Self.width + 40, height: cell.frame.height))
        cell.layout()
        cell.retry = {}
        #expect(cell.accessibilityRegions.map(ObjectIdentifier.init) == before)
        let x = TranscriptDrawnCell.contentX(width: Self.width + 40)
        let bubble = try #require(Self.element(cell, "prompt-bubble-p"))
        #expect(bubble.rectInCell.minX == x + (Prompts.bubbles(layout).first?.minX ?? 0),
                "frames follow the width")
        cell.setFrameSize(NSSize(width: Self.width + 40, height: layout.height))
        cell.show(layout, expanded: true)
        #expect(Self.element(cell, "prompt-show-more-p")?.accessibilityLabel() == "Show less")
    }

    /// A queued prompt's expansion is the prompt's (as `PromptBlock`'s), so it carries over once the prompt is sent.
    @Test func aQueuedPromptsExpansionIsThePrompts() throws {
        let prompt = QueuedPrompt(id: "q", text: Self.longPrompt, queuedAt: Date(timeIntervalSince1970: 0))
        let layout = try Self.layout(.queued(prompt, paused: false))
        #expect(layout.id == "queued-q" && layout.expansionID == "q")
        #expect(try Self.layout(Prompts.prompt("hi")).expansionID == "p")
        let cell = TranscriptDrawnCell(frame: NSRect(x: 0, y: 0, width: Self.width, height: try #require(layout.collapsedHeight)))
        var toggled: [String] = []
        cell.onToggle = { key, _ in toggled.append(key) }
        cell.show(layout)
        let more = try #require(layout.toggle(expanded: false))
        #expect(cell.click(at: CGPoint(x: TranscriptDrawnCell.contentX(width: Self.width) + more.midX, y: more.midY)))
        #expect(try #require(Self.element(cell, "prompt-show-more-q")).accessibilityPerformPress())
        #expect(toggled == ["q", "q"])
    }

    /// The fade-in waits for the cell to be in a window (made before the table adds it, it would end at once).
    @Test func theFadeInWaitsForAWindow() throws {
        let prompt = QueuedPrompt(id: "q", text: "next", queuedAt: Date(timeIntervalSince1970: 0))
        let layout = try Self.layout(.queued(prompt, paused: false))
        let cell = TranscriptDrawnCell(frame: NSRect(x: 0, y: 0, width: Self.width, height: layout.height))
        var asked = 0
        cell.onEnter = { _ in asked += 1; return true }
        cell.show(layout)
        #expect(!cell.fadingIn && asked == 0, "not in a window: nothing marked, nothing faded")
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 200), styleMask: [.borderless],
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(cell)
        #expect(cell.fadingIn && asked == 1)
        cell.removeFromSuperview()
        window.contentView?.addSubview(cell)
        #expect(asked == 1, "once per row shown")
    }

    /// The bubbles' colour (the brand's, #654) follows the cell's appearance.
    @Test func theBubblesFollowTheAppearance() throws {
        let (cell, _) = try Self.cell(.activity(TurnActivity(status: .working, startedAt: nil)))
        let bubbles = try #require(cell.bubbleMark)
        var colours: [CGColor?] = []
        for name in [NSAppearance.Name.darkAqua, .aqua] {
            let appearance = try #require(NSAppearance(named: name))
            cell.appearance = appearance
            cell.viewDidChangeEffectiveAppearance()
            var expected: CGColor?
            appearance.performAsCurrentDrawingAppearance { expected = TranscriptPalette.appKit()(.brand) }
            #expect(bubbles.mark.color == expected, "\(name)")
            colours.append(bubbles.mark.color)
        }
        #expect(colours[0] != colours[1], "a teal per appearance")
    }

    static func cell(_ row: TranscriptRow, expanded: Bool = false) throws -> (TranscriptDrawnCell, RowLayout) {
        let layout = try layout(row)
        let cell = TranscriptDrawnCell(frame: NSRect(x: 0, y: 0, width: width, height: layout.height(expanded: expanded)))
        cell.show(layout, expanded: expanded)
        return (cell, layout)
    }

    static func pixel(_ cell: TranscriptDrawnCell, at point: CGPoint) throws -> NSColor {
        let rep = try #require(cell.bitmapImageRepForCachingDisplay(in: cell.bounds))
        cell.cacheDisplay(in: cell.bounds, to: rep)
        let scale = Double(rep.pixelsWide) / Double(cell.bounds.width)
        return try #require(rep.colorAt(x: Int(point.x * scale), y: Int(point.y * scale)))
    }

    static func element(_ cell: TranscriptDrawnCell, _ id: String) -> TranscriptDrawnCell.RegionElement? {
        cell.accessibilityRegions.lazy.compactMap { $0 as? TranscriptDrawnCell.RegionElement }
            .first { $0.accessibilityIdentifier() == id }
    }

    // MARK: Table

    /// A conversation of prompts, footers, notices and an exit opens with every row drawn: no hosting root.
    @Test func statusRowsAndPromptsOpenWithoutAHostingRoot() async throws {
        let stores = TranscriptLayoutStores()
        let store = stores.store(for: Rows.agent)
        let rows: [TranscriptRow] = [
            Prompts.prompt("hello"), .text(id: "r", text: "Hi", isStreaming: false), .turn(id: "t", Self.done),
            .agentNotice(id: "n", AgentNotice(level: .warning, text: "Careful")),
            .exit(id: "x", ProcessExit(status: 1, signaled: false, message: "boom")),
        ]
        let queued = TranscriptRow.queued(QueuedPrompt(id: "q", text: "next", queuedAt: Date(timeIntervalSince1970: 0)),
                                          paused: false)
        let model = Rows.model(rows + [queued], stores: stores)
        let probe = await Probe(model)
        await Rows.settleLaidOut(probe, store)
        let coordinator = try Rows.coordinator(probe)
        #expect(coordinator.showsNoHostingRoot, "no hosting root, the queued prompt's neither (its actions: #739)")
        #expect(Set(Rows.drawnCells(probe).keys) == Set((rows + [queued]).map(\.id)))
        try Rows.expectHeightsAreLayouts(probe, rows + [queued], store: store)
        // The table's Retry reaches the exit row's button, through the surface's current closure.
        let exit = try #require(Rows.drawnCells(probe)["x"])
        let button = try #require(exit.retryButton)
        #expect(!button.isHidden)
        model.surface.follow()
        await probe.settle()
        exit.retry?()
        #expect(model.retries == 1)
        await probe.expectPinnedAndDrawn()
    }

    /// The table lets a drawn cell and its native views take a click (else it swallows the mouse-down: no toggle,
    /// Retry or tile would ever see one); never the table or a row view itself.
    @Test func theTableLetsDrawnCellsTakeClicks() async throws {
        let stores = TranscriptLayoutStores()
        let store = stores.store(for: Rows.agent)
        let attachments = [Prompts.attachment(1)]
        let rows: [TranscriptRow] = [
            Prompts.prompt(Self.longPrompt, attachments: attachments),
            .exit(id: "x", ProcessExit(status: 1, signaled: false, message: nil)),
        ]
        let probe = await Probe(Rows.model(rows, stores: stores))
        await Rows.settleLaidOut(probe, store)
        let table = try #require(probe.table as? TranscriptTableView)
        let prompt = try #require(Rows.drawnCells(probe)["p"]), exit = try #require(Rows.drawnCells(probe)["x"])
        let event = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                    windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        #expect(table.validateProposedFirstResponder(prompt, for: event))
        #expect(table.validateProposedFirstResponder(try #require(exit.retryButton), for: event))
        #expect(table.validateProposedFirstResponder(try #require(prompt.attachmentRow?.tiles.first), for: event))
        #expect(!table.validateProposedFirstResponder(table, for: event))
        let rowView = try #require(prompt.superview)
        #expect(!table.validateProposedFirstResponder(rowView, for: event))
    }

    /// The footer's cost follows the provider: the context carries it.
    @Test func theContextCarriesWhetherCostShows() async throws {
        let stores = TranscriptLayoutStores()
        let model = Rows.model([.turn(id: "t", Self.done)], stores: stores)
        let probe = await Probe(model)
        let coordinator = try Rows.coordinator(probe)
        #expect(coordinator.layoutContext.showsCost)
        model.providerInfo = ProviderInfo(id: ProviderID("codex"), displayName: "Codex", available: true, cost: false)
        await probe.settle()
        #expect(!coordinator.layoutContext.showsCost)
    }

    // MARK: Prompt

    /// A prompt's bubble is filled at its rect; the bubble is one element `prompt-bubble-<id>` over it.
    @Test func aPromptDrawsItsBubbleAndNamesIt() throws {
        let (cell, layout) = try Self.cell(Prompts.prompt("hello there"))
        let bubble = try #require(Prompts.bubbles(layout).first)
        let x = TranscriptDrawnCell.contentX(width: Self.width)
        #expect(try Self.pixel(cell, at: CGPoint(x: x + bubble.minX + 4, y: bubble.midY)).alphaComponent > 0)
        #expect(try Self.pixel(cell, at: CGPoint(x: x + bubble.minX - 20, y: bubble.midY)).alphaComponent == 0)
        #expect(cell.accessibilityRole() == .group, "a row with regions is a group of them")
        let element = try #require(Self.element(cell, "prompt-bubble-p"))
        #expect(element.accessibilityRole() == .group)
        let text = try #require(element.accessibilityChildren()?.first as? TranscriptDrawnCell.RegionElement)
        #expect(text.accessibilityRole() == .staticText)
        #expect(text.accessibilityValue() as? String == "hello there")
        #expect((text.accessibilityParent() as AnyObject?) === element)
        #expect(element.rectInCell == bubble.offsetBy(dx: x, dy: 0) && text.rectInCell == element.rectInCell)
    }

    /// A clamped prompt: Show more is a button (Collapsed) under the clamp; a press toggles; expanded it reads Show less
    /// under the whole text, and the bubble's frame grows with it.
    @Test func aClampedPromptsToggleIsAnAccessibleButton() throws {
        let row = Prompts.prompt(Self.longPrompt)
        let (cell, layout) = try Self.cell(row)
        var toggled: [String] = []
        cell.onToggle = { key, _ in toggled.append(key) }
        let toggle = try #require(Self.element(cell, "prompt-show-more-p"))
        #expect(toggle.accessibilityRole() == .button)
        #expect(toggle.accessibilityLabel() == "Show more")
        #expect(toggle.accessibilityValue() as? String == "Collapsed")
        #expect(toggle.accessibilityPerformPress())
        #expect(toggled == ["p"])
        let collapsedBubble = try #require(Self.element(cell, "prompt-bubble-p")).rectInCell
        #expect(collapsedBubble.height < 300, "the collapsed bubble's frame isn't the clipped text's")

        cell.setFrameSize(NSSize(width: Self.width, height: layout.height))
        cell.show(layout, expanded: true)
        let expanded = try #require(Self.element(cell, "prompt-show-more-p"))
        #expect(expanded.accessibilityLabel() == "Show less")
        #expect(expanded.accessibilityValue() as? String == "Expanded")
        #expect(try #require(Self.element(cell, "prompt-bubble-p")).rectInCell.height > collapsedBubble.height)
    }

    /// A click on Show more toggles (press and release on it); the expanded toggle is where Show less is.
    @Test func aClickOnShowMoreToggles() throws {
        let (cell, layout) = try Self.cell(Prompts.prompt(Self.longPrompt))
        var toggled: [String] = []
        cell.onToggle = { key, _ in toggled.append(key) }
        let x = TranscriptDrawnCell.contentX(width: Self.width)
        let more = try #require(layout.toggle(expanded: false)), less = try #require(layout.toggle(expanded: true))
        #expect(cell.click(at: CGPoint(x: x + more.midX, y: more.midY)))
        #expect(!cell.click(at: CGPoint(x: x + less.midX, y: less.midY)), "Show less isn't there while collapsed")
        cell.setFrameSize(NSSize(width: Self.width, height: layout.height))
        cell.show(layout, expanded: true)
        #expect(cell.click(at: CGPoint(x: x + less.midX, y: less.midY)))
        #expect(toggled == ["p", "p"])
    }

    /// Collapsing keeps the expanded pieces until the row is back at its collapsed height, then swaps (a wipe).
    @Test func aCollapsingPromptSwapsPiecesAtTheCollapsedHeight() throws {
        let (cell, layout) = try Self.cell(Prompts.prompt(Self.longPrompt), expanded: true)
        let clamped = try #require(layout.pieces.first { $0.clipHeight != nil })
        #expect(!cell.isShown(clamped))
        cell.show(layout, expanded: false)
        #expect(!cell.isShown(clamped), "still taller than collapsed: the expanded text shows")
        cell.setFrameSize(NSSize(width: Self.width, height: try #require(layout.collapsedHeight)))
        #expect(cell.isShown(clamped))
    }

    /// The clamped text fades out: at the clamp's bottom edge nothing of the text is drawn over the bubble.
    @Test func theClampedTextFadesOut() throws {
        // Lines of full-width ink so a text pixel is at any x.
        let text = (1 ... 40).map { _ in String(repeating: "█", count: 60) }.joined(separator: "\n")
        let (cell, layout) = try Self.cell(Prompts.prompt(text))
        let piece = try #require(layout.pieces.first { $0.clipHeight != nil })
        let x = TranscriptDrawnCell.contentX(width: Self.width) + piece.origin.x + 20
        let top = try Self.pixel(cell, at: CGPoint(x: x, y: piece.origin.y + 8))
        let bottom = try Self.pixel(cell, at: CGPoint(x: x, y: piece.origin.y + PromptBubbleMetrics.clampHeight - 1))
        #expect(top.alphaComponent > bottom.alphaComponent + 0.3, "top \(top.alphaComponent), bottom \(bottom.alphaComponent)")
    }

    // MARK: Queued

    /// A queued prompt fades in the first time it shows only (`TranscriptRowState.markEntered`), never under Reduce Motion.
    @Test func aQueuedPromptFadesInOnce() throws {
        let row = TranscriptRow.queued(QueuedPrompt(id: "q", text: "next", queuedAt: Date(timeIntervalSince1970: 0)), paused: true)
        let layout = try Self.layout(row)
        let state = TranscriptRowState()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 400), styleMask: [.borderless],
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        func shown(reduceMotion: Bool = false, onEnter: @escaping (String) -> Bool) -> TranscriptDrawnCell {
            let cell = TranscriptDrawnCell(frame: NSRect(x: 0, y: 0, width: Self.width, height: layout.height))
            cell.reduceMotion = reduceMotion
            cell.onEnter = onEnter
            window.contentView?.addSubview(cell)
            cell.show(layout)
            return cell
        }
        let cell = shown { state.markEntered($0) }
        #expect(cell.fadingIn)
        let other = shown { state.markEntered($0) }
        #expect(!other.fadingIn, "a reused or recreated cell doesn't replay it")
        let calm = shown(reduceMotion: true) { _ in true }
        #expect(!calm.fadingIn && calm.alphaValue == 1)
        let caption = try #require(Self.element(cell, "queued-caption-queued-q"))
        #expect(caption.accessibilityValue() as? String == QueuedPromptView.caption(paused: true))
    }

    // MARK: Exit

    /// Retry shows only with a retry, as a native button `agent-retry` at the row's trailing edge; a press resends.
    @Test func retryIsANativeButtonWhenOffered() throws {
        let (cell, layout) = try Self.cell(.exit(id: "x", ProcessExit(status: 9, signaled: true, message: nil)))
        #expect(cell.retryButton == nil, "no retry: no button made")
        var retried = 0
        cell.retry = { retried += 1 }
        let button = try #require(cell.retryButton)
        #expect(!button.isHidden)
        #expect(button.accessibilityIdentifier() == "agent-retry")
        let slot = try #require(layout.pieces.first?.layout.decorations.compactMap { if case .retry(let r) = $0 { r } else { nil } }.first)
        let x = TranscriptDrawnCell.contentX(width: Self.width)
        #expect(abs(button.frame.maxX - (x + slot.maxX)) < 0.5)
        button.sendAction(button.action, to: button.target)
        #expect(retried == 1)
        cell.retry = nil
        #expect(button.isHidden)
        cell.retry = { retried += 1 }
        cell.show(try Self.layout(Prompts.prompt("hi")))
        #expect(button.isHidden, "another row has no Retry")
    }

    /// A failed turn's glyph draws in error red.
    @Test func aFailedFootersGlyphIsRed() throws {
        let failed = TurnResult(isError: true, subtype: "error", text: "Boom", durationMs: nil, costUSD: nil)
        let (cell, layout) = try Self.cell(.turn(id: "t", failed))
        let piece = try #require(layout.pieces.first)
        let glyph = try #require(StatusRowLayoutTests.symbols(layout).first)
        let x = TranscriptDrawnCell.contentX(width: Self.width) + piece.origin.x
        let color = try Self.pixel(cell, at: CGPoint(x: x + glyph.rect.midX, y: piece.origin.y + glyph.rect.midY + 1))
            .usingColorSpace(.sRGB)
        let red = try #require(color)
        #expect(red.redComponent > 0.6 && red.greenComponent < 0.5, "\(red)")
    }

    // MARK: Notice

    /// A notice is one element `agent-notice` reading its level first.
    @Test func aNoticeIsOneNamedElement() throws {
        let notice = AgentNotice(level: .error, text: "Rate limited")
        let (cell, _) = try Self.cell(.agentNotice(id: "n", notice))
        let element = try #require(Self.element(cell, "agent-notice"))
        #expect(element.accessibilityValue() as? String == AgentNoticeStyle.accessibilityLabel(for: notice))
    }

    // MARK: Activity

    /// The activity line (#654): the rising bubbles in their slot, one element `turn-activity` reading plain "Working…"
    /// (never the word), the word slot from the turn's start; another row hides the bubbles.
    @Test func theActivityLineBubblesAndTellsTheTime() throws {
        let start = Date(timeIntervalSince1970: 1000)
        let row = TranscriptRow.activity(TurnActivity(status: .writing, startedAt: start))
        let layout = try Self.layout(row)
        let cell = TranscriptDrawnCell(frame: NSRect(x: 0, y: 0, width: Self.width, height: layout.height))
        cell.now = { start.addingTimeInterval(75) }
        cell.show(layout)
        let bubbles = try #require(cell.bubbleMark)
        #expect(!bubbles.isHidden && bubbles.frame.width == LineGeometry(context: Self.context).glyph)
        #expect(bubbles.mark.isAnimating)
        #expect(bubbles.hitTest(NSPoint(x: 2, y: 2)) == nil, "clicks belong to the row")
        #expect(cell.spinner == nil)
        #expect(cell.activityWordsSlot?.start == start)
        #expect(Self.element(cell, TurnActivity.rowID)?.accessibilityValue() as? String == TurnActivityRules.text(.working))
        cell.show(try Self.layout(Prompts.prompt("hi")))
        #expect(bubbles.isHidden && cell.activityWordsSlot == nil)
    }

    /// Reduce Motion: the bubbles stand still, at once.
    @Test func theBubblesStandStillUnderReduceMotion() throws {
        let layout = try Self.layout(.activity(TurnActivity(status: .working, startedAt: nil)))
        let cell = TranscriptDrawnCell(frame: NSRect(x: 0, y: 0, width: Self.width, height: layout.height))
        cell.show(layout)
        let bubbles = try #require(cell.bubbleMark)
        #expect(bubbles.mark.isAnimating)
        cell.reduceMotion = true
        #expect(!bubbles.mark.isAnimating)
        cell.reduceMotion = false
        #expect(bubbles.mark.isAnimating)
    }

    /// A tick that brings a new word crossfades the words view alone (the bubbles beside it keep rising); a tick within
    /// the word's period, or under Reduce Motion, doesn't.
    @Test func aNewWordCrossfadesIn() throws {
        let start = Date(timeIntervalSince1970: 1000)
        let layout = try Self.layout(.activity(TurnActivity(status: .working, startedAt: start)))
        let cell = TranscriptDrawnCell(frame: NSRect(x: 0, y: 0, width: Self.width, height: layout.height))
        cell.wantsLayer = true
        cell.now = { start.addingTimeInterval(TurnActivityWords.period - 1) }
        cell.show(layout)
        let words = try #require(cell.activityWords)
        #expect(!words.isHidden && words.hitTest(NSPoint(x: 2, y: 2)) == nil)
        let rep = try #require(cell.bitmapImageRepForCachingDisplay(in: cell.bounds))
        cell.cacheDisplay(in: cell.bounds, to: rep)
        #expect(words.drawnWord == "Percolating…")
        cell.tickElapsed()
        #expect(words.layer?.animation(forKey: kCATransition) == nil, "same word")
        cell.now = { start.addingTimeInterval(TurnActivityWords.period + 1) }
        cell.tickElapsed()
        #expect(words.layer?.animation(forKey: kCATransition) != nil)
        #expect(cell.layer?.animation(forKey: kCATransition) == nil, "the row and its bubbles never fade")
        words.layer?.removeAllAnimations()
        cell.reduceMotion = true
        cell.cacheDisplay(in: cell.bounds, to: rep)
        cell.now = { start.addingTimeInterval(2 * TurnActivityWords.period + 1) }
        cell.tickElapsed()
        #expect(words.layer?.animation(forKey: kCATransition) == nil)
        // Another turn's row: nothing drawn for it yet, so its first word never fades in.
        let next = start.addingTimeInterval(500)
        cell.show(try Self.layout(.activity(TurnActivity(status: .working, startedAt: next))))
        #expect(words.drawnWord == nil)
        // Another row hides the words.
        cell.show(try Self.layout(Prompts.prompt("hi")))
        #expect(words.isHidden && words.slot == nil)
    }

    /// The compacting card (#910): a bordered card (fill + border backdrops) with the title, an indeterminate bar (the
    /// cell's own view, no percentage: Claude gives none), the subtitle and the elapsed time; one `turn-activity`
    /// element reading the title; taller than the working line.
    @Test func theCompactingCardDrawsTitleBarAndTime() throws {
        let start = Date(timeIntervalSince1970: 1000)
        let card = try Self.layout(.activity(TurnActivity(status: .compacting, startedAt: start)))
        let working = try Self.layout(.activity(TurnActivity(status: .working, startedAt: start)))
        #expect(card.height > working.height)
        #expect(card.backdrops.count == 1, "#1441: an Outlined frame, no fill and no band")
        let decorations = card.pieces.flatMap(\.layout.decorations)
        #expect(decorations.contains { if case .indeterminateBar = $0 { true } else { false } })
        #expect(!decorations.contains { if case .spinner = $0 { true } else { false } })
        #expect(decorations.contains { if case .elapsed = $0 { true } else { false } })
        let cell = TranscriptDrawnCell(frame: NSRect(x: 0, y: 0, width: Self.width, height: card.height))
        cell.now = { start.addingTimeInterval(75) }
        cell.show(card)
        let bar = try #require(cell.progressBar)
        #expect(!bar.isHidden && bar.frame.height > 0)
        #expect(cell.elapsedText == "1m 15s")
        // A tick redraws only the time (out of a window nothing records it): it still reads the card's slot.
        cell.tickElapsed()
        #expect(cell.elapsedText == "1m 15s" && cell.activityWords == nil)
        #expect(Self.element(cell, TurnActivity.rowID)?.accessibilityValue() as? String == TurnActivityRules.text(.compacting))
        // The next row takes the bar away.
        cell.show(try Self.layout(Prompts.prompt("hi")))
        #expect(bar.isHidden && cell.progressBar == nil)
    }

    /// The card grows past its minimum width so the subtitle and the time slot never truncate (a narrow row still caps it).
    @Test func theCompactingCardGrowsToFitItsSubtitleAndTime() throws {
        // A larger text size (the user's setting) is what pushes the subtitle and the time past the 280pt minimum.
        let context = TranscriptLayoutContext(width: 700, bodySize: 20, linkingFiles: false)
        let row = TranscriptRow.activity(TurnActivity(status: .compacting, startedAt: Date(timeIntervalSince1970: 1000)))
        let card = TranscriptLayoutBuilder.layout(row, version: TranscriptItem.row(row).contentVersion, context: context,
                                                  pieces: TranscriptPieceCache())
        let detail = try #require(card.pieces.last?.layout.texts.first?.layout)
        #expect(detail.lines.count == 1)
        let box = try #require(card.backdrops.first?.rect)
        #expect(box.width <= context.width)
        // The 280pt minimum cut the subtitle ("Summarizing earlier mes…"): the card is wider than it now.
        #expect(box.width > TranscriptStyle.mac.card.minWidth)
        #expect(detail.lines.count == 1 && PromptLayout.inkWidth(detail) + 2 * Double(Spacing.m) < box.width)
    }

    /// A row narrower than the card caps it: the words truncate instead.
    @Test func aNarrowRowCapsTheCompactingCard() throws {
        let context = TranscriptLayoutContext(width: 250, bodySize: 20, linkingFiles: false)
        let row = TranscriptRow.activity(TurnActivity(status: .compacting, startedAt: Date(timeIntervalSince1970: 1000)))
        let card = TranscriptLayoutBuilder.layout(row, version: TranscriptItem.row(row).contentVersion, context: context,
                                                  pieces: TranscriptPieceCache())
        #expect(try #require(card.backdrops.first?.rect).width <= 250)
    }

    /// Reduce Motion: the bar stands still (a part of the track), never slides.
    @Test func theBarStandsStillUnderReduceMotion() throws {
        let layout = try Self.layout(.activity(TurnActivity(status: .compacting, startedAt: nil)))
        let cell = TranscriptDrawnCell(frame: NSRect(x: 0, y: 0, width: Self.width, height: layout.height))
        cell.reduceMotion = true
        cell.show(layout)
        #expect(try #require(cell.progressBar).isSliding == false)
        cell.reduceMotion = false
        cell.show(layout)
        #expect(try #require(cell.progressBar).isSliding)
    }

    /// The time ticks only while the cell is in a window; leaving it (or another row) stops the timer.
    @Test func theTimeTicksOnlyInAWindow() throws {
        let row = TranscriptRow.activity(TurnActivity(status: .working, startedAt: Date()))
        let (cell, _) = try Self.cell(row)
        #expect(!cell.isTicking)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 100), styleMask: [.borderless],
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(cell)
        #expect(cell.isTicking)
        cell.tickElapsed()
        cell.show(try Self.layout(Prompts.prompt("hi")))
        #expect(!cell.isTicking)
        cell.show(try Self.layout(row))
        #expect(cell.isTicking)
        cell.removeFromSuperview()
        #expect(!cell.isTicking)
    }

    /// A tick redraws where the time is: a right-aligned time (the live line's) grows leftwards from its slot, so the
    /// whole line redraws; a left-aligned one from its slot on.
    @Test func aTickRedrawsWhereTheTimeDraws() {
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 40)
        let start = Date()
        let right = ElapsedSlot(x: 360, baseline: 14, fontSize: 11, start: start, rightAligned: true)
        let left = ElapsedSlot(x: 120, baseline: 14, fontSize: 11, start: start, rightAligned: false)
        #expect(TranscriptDrawnCell.elapsedDirtyRect(right, piece: CGPoint(x: 0, y: 4), contentX: 10, bounds: bounds)
            == CGRect(x: 10, y: 4, width: 390, height: 36))
        #expect(TranscriptDrawnCell.elapsedDirtyRect(left, piece: .zero, contentX: 10, bounds: bounds)
            == CGRect(x: 130, y: 0, width: 270, height: 40))
    }

    // MARK: Attachments

    static func attachments(read: @escaping @MainActor (AttachmentID) async throws -> AttachmentData,
                            previewFile: (@MainActor (AttachmentInfo) async -> URL?)? = nil) -> TranscriptAttachments {
        TranscriptAttachments(agent: Rows.agent, previews: AttachmentPreviews { _, id in try await read(id) },
                              previewFile: previewFile)
    }

    /// Tiles are native buttons `prompt-attachment-<row>-<n>` at their slots; an image tile loads its thumbnail.
    @Test func attachmentTilesAreNativeButtonsWithThumbnails() async throws {
        let png = try FilePresentationTests.png(width: 40, height: 30)
        let image = Prompts.attachment(1), file = Prompts.attachment(2, kind: .file)
        let (cell, layout) = try Self.cell(Prompts.prompt("see [Image #1]", attachments: [image, file]))
        cell.attachments = Self.attachments { _ in AttachmentData(info: try #require(image.info), data: png) }
        let row = try #require(cell.attachmentRow)
        let (placed, slot) = try #require(Prompts.attachmentRows(layout).first)
        let x = TranscriptDrawnCell.contentX(width: Self.width)
        #expect(row.frame == slot.rect.offsetBy(dx: x + placed.origin.x, dy: placed.origin.y))
        #expect(row.tiles.map { $0.accessibilityIdentifier() } == ["prompt-attachment-p-1", "prompt-attachment-p-2"])
        #expect(row.tiles.map(\.frame) == slot.tiles.map(\.rect))
        #expect(row.tiles.allSatisfy { $0.accessibilityRole() == .button })
        #expect(row.tiles[0].toolTip == PromptAttachmentRow.help(for: try #require(image.info), missing: false))
        #expect(await waitUntil { row.tiles[0].thumbnail != nil })
        #expect(row.tiles[1].thumbnail == nil, "a file has no thumbnail")
        #expect(row.tiles.allSatisfy { tile in cell.accessibilityChildren()?.contains { ($0 as? NSView) === tile } == true })
    }

    /// The host no longer has it: the tile turns missing and can't open.
    @Test func aMissingAttachmentCantOpen() async throws {
        let image = Prompts.attachment(1)
        var opened = 0
        let (cell, _) = try Self.cell(Prompts.prompt("x", attachments: [image]))
        cell.attachments = Self.attachments(read: { _ in throw ProtocolError(code: .attachmentNotFound, message: "gone") },
                                            previewFile: { _ in opened += 1; return nil })
        let tile = try #require(cell.attachmentRow?.tiles.first)
        #expect(await waitUntil { tile.isMissing })
        #expect(!tile.isInteractive)
        #expect(tile.face == .placeholder(AttachmentTile.warningSymbol))
        tile.open()
        #expect(opened == 0)
    }

    /// A click resolves the stored file for Quick Look; without a preview source nothing opens.
    @Test func aTileClickResolvesItsFile() async throws {
        let image = Prompts.attachment(1)
        var asked: [AttachmentID] = []
        let (cell, _) = try Self.cell(Prompts.prompt("x", attachments: [image]))
        cell.attachments = Self.attachments(read: { _ in throw ProtocolError(code: .attachmentTooLarge, message: "big") },
                                            previewFile: { info in asked.append(info.id); return nil })
        let tile = try #require(cell.attachmentRow?.tiles.first)
        #expect(tile.isInteractive)
        #expect(tile.accessibilityPerformPress())
        #expect(await waitUntil { asked == [image.id] })
        cell.attachments = Self.attachments(read: { _ in throw ProtocolError(code: .attachmentTooLarge, message: "big") })
        #expect(!tile.isInteractive)
    }

    /// Every tile face draws ink where it should: an image's thumbnail, an icon placeholder, a file chip's document
    /// glyph, a missing image's warning; the badge over an image's corner.
    @Test func tileFacesDraw() async throws {
        func ink(_ tile: TranscriptAttachmentTileView, at point: CGPoint) throws -> NSColor {
            let rep = try #require(tile.bitmapImageRepForCachingDisplay(in: tile.bounds))
            tile.cacheDisplay(in: tile.bounds, to: rep)
            let scale = Double(rep.pixelsWide) / Double(tile.bounds.width)
            return try #require(rep.colorAt(x: Int(point.x * scale), y: Int(point.y * scale)))
        }
        let png = try FilePresentationTests.png(width: 40, height: 30)
        let image = Prompts.attachment(1)
        let side = PromptBubbleMetrics.attachmentRowHeight
        let thumb = TranscriptAttachmentTileView(attachment: image, rowID: "p")
        thumb.frame = CGRect(x: 0, y: 0, width: side, height: side)
        #expect(thumb.face == .placeholder("photo"), "no source: an icon")
        #expect(try ink(thumb, at: CGPoint(x: 4, y: 4)).alphaComponent > 0, "the placeholder card")
        let info = try #require(image.info)
        thumb.source = Self.attachments { _ in AttachmentData(info: info, data: png) }
        #expect(await waitUntil { thumb.thumbnail != nil })
        #expect(thumb.face == .thumbnail)
        #expect(try ink(thumb, at: CGPoint(x: side - 6, y: 6)).alphaComponent > 0.9, "the picture fills the tile")
        #expect(try ink(thumb, at: CGPoint(x: 8, y: side - 6)).alphaComponent > 0.5, "the badge at the corner")

        let file = Prompts.attachment(2, kind: .file)
        let chip = TranscriptAttachmentTileView(attachment: file, rowID: "p")
        chip.frame = CGRect(x: 0, y: 0, width: Double(AttachmentTile.fileChipWidth), height: side)
        #expect(chip.face == .file("doc"))
        #expect(try ink(chip, at: CGPoint(x: 25, y: side / 2)).alphaComponent > 0.5, "the document glyph")
        let missing = TranscriptAttachmentTileView(attachment: Prompts.attachment(3), rowID: "p")
        missing.frame = thumb.frame
        missing.source = Self.attachments { _ in throw ProtocolError(code: .attachmentNotFound, message: "gone") }
        #expect(await waitUntil { missing.isMissing })
        #expect(missing.toolTip?.hasSuffix("No longer available") == true)
        #expect(try ink(missing, at: CGPoint(x: side / 2, y: side / 2)).alphaComponent > 0, "the warning")
        let missingFile = TranscriptAttachmentTileView(attachment: file, rowID: "p")
        missingFile.frame = chip.frame
        missingFile.source = Self.attachments { _ in throw ProtocolError(code: .attachmentNotFound, message: "gone") }
        #expect(missingFile.thumbnail == nil && !missingFile.isMissing, "a file loads nothing")
        _ = try ink(missingFile, at: CGPoint(x: 25, y: side / 2))
    }

    /// An image tile draws a hairline separator edge (#948): a white picture in light mode and a placeholder in dark mode
    /// both differ at the rim from just inside it.
    @Test func anImageTileDrawsItsEdge() async throws {
        func white(_ size: Int) throws -> Data {
            let context = try #require(CGContext(
                data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: size, height: size))
            let data = NSMutableData()
            let destination = try #require(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
            CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
            #expect(CGImageDestinationFinalize(destination))
            return data as Data
        }
        func rim(_ tile: TranscriptAttachmentTileView, _ name: NSAppearance.Name) throws -> (edge: NSColor, inside: NSColor) {
            let appearance = try #require(NSAppearance(named: name))
            tile.appearance = appearance
            let rep = try #require(tile.bitmapImageRepForCachingDisplay(in: tile.bounds))
            appearance.performAsCurrentDrawingAppearance { tile.cacheDisplay(in: tile.bounds, to: rep) }
            let scale = Double(rep.pixelsWide) / Double(tile.bounds.width)
            let mid = Int(tile.bounds.width / 2 * scale)
            let edge = try #require(rep.colorAt(x: mid, y: 0))
            let inside = try #require(rep.colorAt(x: mid, y: Int(4 * scale)))
            return (edge.usingColorSpace(.deviceRGB) ?? edge, inside.usingColorSpace(.deviceRGB) ?? inside)
        }
        let side = PromptBubbleMetrics.attachmentRowHeight
        let image = Prompts.attachment(1)
        let info = try #require(image.info)
        let data = try white(64)
        let tile = TranscriptAttachmentTileView(attachment: image, rowID: "p")
        tile.frame = CGRect(x: 0, y: 0, width: side, height: side)
        tile.source = Self.attachments { _ in AttachmentData(info: info, data: data) }
        #expect(await waitUntil { tile.thumbnail != nil })
        let light = try rim(tile, .aqua)
        #expect(light.inside.redComponent > 0.99, "the picture is white inside")
        #expect(light.edge.alphaComponent > 0.99 && light.edge.redComponent > 0.5, "the rim is opaque ink, not a hole")
        #expect(light.edge.redComponent < light.inside.redComponent - 0.02, "a white picture is outlined in light mode")

        let placeholder = TranscriptAttachmentTileView(attachment: Prompts.attachment(2), rowID: "p")
        placeholder.frame = tile.frame
        let dark = try rim(placeholder, .darkAqua)
        #expect(dark.edge.alphaComponent > dark.inside.alphaComponent + 0.05, "the dark-mode edge sits over the fill: \(dark)")
    }

    /// A click resolves the file, makes the tile the first responder and shows Quick Look with it as the controller,
    /// which hands the panel its one item; ending control forgets it.
    @Test func aTileControlsQuickLook() async throws {
        let image = Prompts.attachment(1)
        let url = URL(fileURLWithPath: "/tmp/preview.png")
        var presented = 0
        let present = TranscriptAttachmentTileView.presentPreview
        TranscriptAttachmentTileView.presentPreview = { presented += 1 }
        defer { TranscriptAttachmentTileView.presentPreview = present }
        let tile = TranscriptAttachmentTileView(attachment: image, rowID: "p")
        tile.frame = CGRect(x: 0, y: 0, width: 56, height: 56)
        tile.source = Self.attachments(read: { _ in throw ProtocolError(code: .attachmentTooLarge, message: "big") },
                                       previewFile: { _ in url })
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.borderless],
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(tile)
        #expect(!tile.acceptsPreviewPanelControl(nil))
        tile.open()
        #expect(await waitUntil { presented == 1 })
        #expect(tile.acceptsFirstResponder && tile.acceptsPreviewPanelControl(nil))
        #expect(window.firstResponder === tile)
        #expect(tile.numberOfPreviewItems(in: nil) == 1)
        #expect((tile.previewPanel(nil, previewItemAt: 0) as? URL) == url)
        tile.beginPreviewPanelControl(nil)
        tile.endPreviewPanelControl(nil)
        #expect(tile.numberOfPreviewItems(in: nil) == 0 && !tile.acceptsPreviewPanelControl(nil))
        // Mouse down + up on the tile opens it too.
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: CGPoint(x: 10, y: 10), modifierFlags: [], timestamp: 0,
                                            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                                            pressure: 1))
        }
        tile.mouseDown(with: try event(.leftMouseDown))
        tile.mouseUp(with: try event(.leftMouseUp))
        #expect(await waitUntil { presented == 2 })
    }

    /// Records whether `row` was already hidden, or `tile` already out of it, when focus left the tile.
    private final class FocusWindow: TestWindow {
        weak var tile: TranscriptAttachmentTileView?
        weak var row: NSView?
        var leftWhileShown: [Bool] = []

        override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
            if let tile, firstResponder === tile, responder !== tile {
                leftWhileShown.append(row?.isHidden == false && row.map(tile.isDescendant) == true)
            }
            return super.makeFirstResponder(responder)
        }
    }

    /// Quick Look leaves its tile focused. Hiding a focused view makes AppKit search the window for the next key view,
    /// which reads SwiftUI's graph: inside the transcript's update that never returned. The tile gives focus up first,
    /// whether the next row has no attachments or others.
    @Test(arguments: [[], [Prompts.attachment(9)]]) func aFocusedTileGivesUpFocusBeforeItsRowChanges(next: [PromptAttachment]) async throws {
        var presented = 0
        let present = TranscriptAttachmentTileView.presentPreview
        TranscriptAttachmentTileView.presentPreview = { presented += 1 }
        defer { TranscriptAttachmentTileView.presentPreview = present }
        let (cell, _) = try Self.cell(Prompts.prompt("x", attachments: [Prompts.attachment(1)]))
        cell.attachments = Self.attachments(read: { _ in throw ProtocolError(code: .attachmentTooLarge, message: "big") },
                                            previewFile: { _ in URL(fileURLWithPath: "/tmp/preview.png") })
        let window = FocusWindow(width: 800, height: 400)
        defer { window.close() }
        window.contentView?.addSubview(cell)
        let row = try #require(cell.attachmentRow), tile = try #require(row.tiles.first)
        (window.tile, window.row) = (tile, row)
        tile.open()
        #expect(await waitUntil { presented == 1 })
        try #require(window.firstResponder === tile)

        cell.show(try Self.layout(Prompts.prompt("other", attachments: next)))
        #expect(row.isHidden == next.isEmpty)
        #expect(window.leftWhileShown == [true])
        #expect(window.firstResponder === window)
    }

    /// Many tiles scroll in the row; showing the same attachments again keeps the tiles (and their thumbnails).
    @Test func aRowKeepsItsTilesForTheSameAttachments() throws {
        let attachments = (1 ... 6).map { Prompts.attachment($0, kind: .file) }
        let (cell, _) = try Self.cell(Prompts.prompt("", attachments: attachments))
        let row = try #require(cell.attachmentRow)
        let tiles = row.tiles.map(ObjectIdentifier.init)
        #expect(try #require(row.slot).scrolls)
        cell.show(try Self.layout(Prompts.prompt("other", attachments: attachments)))
        #expect(row.tiles.map(ObjectIdentifier.init) == tiles)
        cell.show(try Self.layout(Prompts.prompt("x", attachments: [Prompts.attachment(9)])))
        try #require(row.tiles.count == 1)
        #expect(ObjectIdentifier(row.tiles[0]) != tiles[0])
    }

    /// Token runs draw their wash; the time draws in its slot.
    @Test func tokenWashesAndTheTimeDraw() throws {
        let (cell, layout) = try Self.cell(Prompts.prompt("see [Image #1] now", attachments: [Prompts.attachment(1)]))
        let piece = try #require(layout.pieces.first)
        let text = try #require(piece.layout.texts.first)
        let token = try #require(text.layout.tokens.first)
        let x = TranscriptDrawnCell.contentX(width: Self.width) + piece.origin.x + text.origin.x
        let y = piece.origin.y + text.origin.y
        #expect(try Self.pixel(cell, at: CGPoint(x: x + token.minX + 1, y: y + token.minY + 1)).alphaComponent > 0)

        let start = Date(timeIntervalSince1970: 1000)
        let activity = try Self.layout(.activity(TurnActivity(status: .writing, startedAt: start)))
        let clock = TranscriptDrawnCell(frame: NSRect(x: 0, y: 0, width: Self.width, height: activity.height))
        clock.now = { start.addingTimeInterval(75) }
        clock.show(activity)
        let slot = try #require(clock.activityWordsSlot)
        let origin = try #require(activity.pieces.first).origin
        let base = CGPoint(x: TranscriptDrawnCell.contentX(width: Self.width) + origin.x + slot.x, y: origin.y + slot.baseline)
        let inked = try (0 ..< 40).contains { dx in
            try Self.pixel(clock, at: CGPoint(x: base.x + Double(dx), y: base.y - 3)).alphaComponent > 0
        }
        #expect(inked, "the word draws in its slot")
    }

    /// The hosted exit row (until #742) says what the drawn one says.
    @Test func theHostedExitRowSharesItsWords() {
        let exit = ProcessExit(status: 2, signaled: false, message: "trace")
        let row = ExitRow(exit: exit, retry: {})
        #expect(row.title == ExitRowText.title(exit) && row.message == "trace")
        let agentExit = AgentExit(reason: .launchFailed, message: nil, at: Date(timeIntervalSince1970: 0))
        #expect(ExitRow(exit: agentExit, retry: nil).title == ExitRowText.title(agentExit))
        let host = NSHostingView(rootView: row.frame(width: 500))
        #expect(host.fittingSize.height > 0)
    }

    /// A queued prompt's block draws dimmed as one group: its bubble lighter than a sent prompt's.
    @Test func aQueuedBlockDrawsDimmed() throws {
        let queued = QueuedPrompt(id: "p", text: "hello there", queuedAt: Date(timeIntervalSince1970: 0))
        let (dimmed, layout) = try Self.cell(.queued(queued, paused: false))
        let (sent, _) = try Self.cell(Prompts.prompt("hello there"))
        let bubble = try #require(Prompts.bubbles(layout).first)
        let point = CGPoint(x: TranscriptDrawnCell.contentX(width: Self.width) + bubble.minX + 4, y: bubble.midY)
        let faded = try Self.pixel(dimmed, at: point).alphaComponent, full = try Self.pixel(sent, at: point).alphaComponent
        #expect(faded > 0 && faded < full, "queued \(faded), sent \(full)")
    }

    /// A queued prompt's tiles are dimmed with its block.
    @Test func queuedTilesAreDimmed() throws {
        let prompt = QueuedPrompt(id: "q", text: "x", queuedAt: Date(timeIntervalSince1970: 0), attachments: [Prompts.attachment(1)])
        let (cell, _) = try Self.cell(.queued(prompt, paused: false))
        #expect(cell.attachmentRow.map { Double($0.alphaValue) } == QueuedPromptView.opacity)
        #expect(cell.attachmentRow?.tiles.first?.accessibilityIdentifier() == "prompt-attachment-q-1")
    }
}
#endif
