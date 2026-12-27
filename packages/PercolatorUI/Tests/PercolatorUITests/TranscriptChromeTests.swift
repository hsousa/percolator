#if os(macOS)
import AppKit
import Foundation
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// #739: drawn rows' chrome (ADR 0014). One SwiftUI overlay per table (never one per row) holds the message action
/// strips of the drawn message rows in view, each at its row's strip rect (a reply's toolbar leading, a prompt's and a
/// queued prompt's trailing); the table's pointer says which row is hovered and which link the bubble names.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct TranscriptChromeTests {
    typealias Probe = TranscriptRenderTests.Probe
    typealias Rows = TranscriptDrawnRowsTests
    typealias Prompts = PromptRowLayoutTests
    typealias Links = TranscriptDrawnLinkTests

    static let queued = TranscriptRow.queued(QueuedPrompt(id: "q", text: "next", queuedAt: Date(timeIntervalSince1970: 0)), paused: false)
    static let rows: [TranscriptRow] = [Prompts.prompt("hi"), Links.reply, .thinking(id: "t", text: "hm\n\nyes", isStreaming: false), queued]

    final class Opened {
        var links: [(URL, Bool)] = []
    }

    static func probe(_ rows: [TranscriptRow] = rows, previewer: LinkPreviewer? = nil) async -> (Probe, TranscriptLayoutStore) {
        let stores = TranscriptLayoutStores()
        let model = Rows.model(rows, stores: stores)
        model.linkPreviewer = previewer
        let probe = await Probe(model)
        let store = stores.store(for: Rows.agent)
        await Rows.settleLaidOut(probe, store)
        return (probe, store)
    }

    static func previewer(_ opened: Opened) -> LinkPreviewer {
        LinkPreviewer(hostName: nil, lookup: { _ in .unavailable }, cached: { _ in nil }, open: { opened.links.append(($0, $1)) })
    }

    /// Strip frames in table coordinates, by row id.
    static func stripFrames(_ coordinator: TranscriptTableCoordinator) throws -> [String: CGRect] {
        let overlay = try #require(coordinator.chromeOverlay)
        let table = try #require(coordinator.tableView)
        let origin = table.convert(overlay.frame.origin, from: overlay.superview)
        return Dictionary(uniqueKeysWithValues: coordinator.chromeModel.strips.map {
            ($0.id, $0.frame.offsetBy(dx: origin.x, dy: origin.y))
        })
    }

    static func windowPoint(_ point: CGPoint, in table: NSTableView) -> NSPoint { table.convert(point, to: nil) }

    // MARK: Strips

    @Test func oneOverlayHoldsTheStripsOfTheDrawnMessageRowsInView() async throws {
        let (probe, _) = await Self.probe()
        let coordinator = try #require(probe.coordinator)
        let table = try #require(probe.table)
        coordinator.refreshChrome()
        let overlay = try #require(coordinator.chromeOverlay)
        #expect(overlay.superview === probe.scrollView?.contentView, "above the rows, scrolling with them")
        #expect(coordinator.showsNoHostingRoot, "no hosting root per row")
        #expect(coordinator.chromeModel.strips.map(\.id) == ["p", "reply", Self.queued.id], "message rows only: no thought")
        #expect(coordinator.chromeModel.strips.map(\.alignment) == [.trailing, .leading, .trailing])

        let frames = try Self.stripFrames(coordinator)
        for id in ["p", "reply", Self.queued.id] {
            let tableRow = try #require(coordinator.tableRow(forID: id))
            let row = table.rect(ofRow: tableRow)
            let layout = try #require(Rows.drawnCells(probe)[id]?.rowLayout)
            let frame = try #require(frames[id])
            #expect(abs(frame.minX - (row.minX + TranscriptDrawnCell.contentX(width: Double(row.width)))) < 0.5, "\(id)")
            #expect(abs(frame.width - layout.context.width) < 0.5, "\(id): across the content column")
            #expect(abs(frame.height - MessageActions.stripHeight) < 0.5, "\(id)")
            // Under its content, at the top of its own gap, inside its row (#1338).
            #expect(abs(frame.minY - (row.minY + layout.height(coordinator.expansion(of: layout)))) < 0.5, "\(id): under the content")
            #expect(frame.maxY <= row.maxY + 0.5, "\(id): inside its row")
        }
        let union = frames.values.reduce(CGRect.null) { $0.union($1) }
        #expect(table.convert(overlay.frame, from: overlay.superview).equalTo(union), "the overlay spans its strips only")
    }

    @Test func scrollingKeepsOneOverlayWithTheStripsInView() async throws {
        let (probe, _) = await Self.probe(Rows.proseRows(30))
        let coordinator = try #require(probe.coordinator)
        await probe.scrollToTop()
        coordinator.refreshChrome()
        let visible = try #require(probe.scrollView?.contentView.bounds)
        let table = try #require(probe.table)
        let top = coordinator.chromeModel.strips.map(\.id)
        #expect(top.first == "row-0")
        for (id, frame) in try Self.stripFrames(coordinator) {
            #expect(table.rect(ofRow: try #require(coordinator.tableRow(forID: id))).intersects(visible), "\(id) in view")
            _ = frame
        }
        await probe.scrollToBottom()
        coordinator.refreshChrome()
        #expect(coordinator.chromeModel.strips.map(\.id) != top)
        #expect(coordinator.chromeModel.strips.last?.id == "row-29")
        let overlays = probe.scrollView?.contentView.subviews.filter { $0 is TranscriptChromeHostingView } ?? []
        #expect(overlays.count == 1)
    }

    /// A scrolled transcript at its top with a manual clock: its strips placed, no scroll waiting to rest.
    static func restingAtTop(_ rows: [TranscriptRow] = Rows.proseRows(30)) async throws -> (Probe, TranscriptTableCoordinator, ManualClock) {
        let (probe, _) = await probe(rows)
        let coordinator = try #require(probe.coordinator)
        await probe.scrollToTop()
        coordinator.endChromeScroll()
        coordinator.refreshChrome()
        let clock = ManualClock()
        coordinator.chrome.clock = clock
        return (probe, coordinator, clock)
    }

    /// Rows scrolled into view take their strips, and the row under a still pointer its hover, once the scroll rests: placed
    /// per frame they cost several times the scroll itself and dropped frames on a busy Mac.
    @Test func aScrollPlacesNewStripsOnceItRests() async throws {
        let (probe, coordinator, clock) = try await Self.restingAtTop()
        let table = try #require(probe.table)
        let top = coordinator.chromeModel.strips
        coordinator.pointerMoved(toWindow: Self.windowPoint(CGPoint(x: table.bounds.midX, y: table.visibleRect.midY), in: table))
        let hovered = try #require(coordinator.chromeModel.hovered)

        // Step by step: strips partly in view, then their rows gone.
        let clip = try #require(probe.scrollView?.contentView)
        for step in 1 ... 40 {
            clip.scroll(to: NSPoint(x: 0, y: Double(step) * 40))
            await runMainLoop(for: 0.01)
            #expect(coordinator.chromeModel.strips == top, "step \(step)")
        }
        await probe.scrollToBottom()
        #expect(coordinator.chromeModel.strips == top, "mid-scroll the strips stand")
        #expect(coordinator.chromeModel.hovered == hovered)
        await clock.waitForSleepers()
        // Scrolled again before the rest: the wait starts over.
        await probe.scroll(to: table.visibleRect.minY - 40)
        clock.advance(by: TranscriptTableCoordinator.chromeScrollRest)
        await clock.waitForSleepers()
        #expect(coordinator.chromeModel.strips == top)

        clock.advance(by: TranscriptTableCoordinator.chromeScrollRest)
        #expect(await waitFor { coordinator.chromeModel.strips.last?.id == "row-29" })
        #expect(coordinator.chromeModel.hovered != hovered, "the row now under the pointer")
        #expect(coordinator.chrome.scrollRest == nil)
    }

    /// Every strip in the overlay lies where its drawn row's goes now.
    static func stripsAreUnderTheirRows(_ probe: Probe) -> Bool {
        guard let coordinator = probe.coordinator, let table = probe.table,
              let frames = try? stripFrames(coordinator), !frames.isEmpty else { return false }
        let cells = Rows.drawnCells(probe)
        return frames.allSatisfy { id, frame in
            guard let row = coordinator.tableRow(forID: id), let layout = cells[id]?.rowLayout else { return false }
            let rect = table.rect(ofRow: row)
            return abs(rect.maxY - coordinator.gap(ofTableRow: row) - frame.minY) < 0.5
                && abs(rect.minX + TranscriptDrawnCell.contentX(width: Double(rect.width)) - frame.minX) < 0.5
                && abs(layout.context.width - frame.width) < 0.5
        }
    }

    /// Rows moving under the overlay mid-scroll (a page landing above) take their strips along at once.
    @Test func rowsMovingMidScrollMoveTheirStripsAtOnce() async throws {
        let (probe, coordinator, clock) = try await Self.restingAtTop()
        await probe.scroll(to: 40)
        await clock.waitForSleepers()
        probe.model.rows = Rows.proseRows(3, from: 100) + probe.model.rows
        #expect(await waitFor { coordinator.items.count >= 33 && Self.stripsAreUnderTheirRows(probe) })
        #expect(coordinator.chrome.scrollRest != nil, "still waiting for the rest")
    }

    /// A narrower transcript mid-scroll whose rows keep their heights (short messages): the strips follow the new column.
    @Test func aWidthChangeMidScrollMovesTheStripsAtOnce() async throws {
        let (probe, coordinator, clock) = try await Self.restingAtTop((0 ..< 40).map { .prompt(UserMessage(id: "p-\($0)", text: "hi", parentToolUseID: nil)) })
        let width = try #require(coordinator.chromeModel.strips.first?.frame.width)
        await probe.scroll(to: 10)
        await clock.waitForSleepers()
        probe.model.width = 480
        await probe.settle { (coordinator.chromeModel.strips.first?.frame.width ?? width) < width - 50 && Self.stripsAreUnderTheirRows(probe) }
        #expect(coordinator.chrome.scrollRest != nil, "still waiting for the rest")
        #expect(try #require(coordinator.chromeModel.strips.first?.frame.width) < width - 50)
    }

    /// A message changing mid-scroll (its turn ended: Fork is offered) changes its strip at once.
    @Test func aMessageChangingMidScrollChangesItsStripAtOnce() async throws {
        let (probe, coordinator, clock) = try await Self.restingAtTop()
        await probe.scroll(to: 10)
        await clock.waitForSleepers()
        guard case .text(let id, let text, _, _, _) = probe.model.rows[0] else { Issue.record("no reply"); return }
        #expect(coordinator.chromeModel.strips.first { $0.id == id }?.target.forkable == false)
        probe.model.rows[0] = .text(id: id, text: text, isStreaming: false, sentAt: nil, forkable: true)
        #expect(await waitFor { coordinator.chromeModel.strips.first { $0.id == id }?.target.forkable == true })
        #expect(coordinator.chrome.scrollRest != nil, "still waiting for the rest")
    }

    /// The overlay takes clicks over its shown strips only: a click on a row between two strips reaches the row.
    @Test func theOverlayHitTestsItsStripsOnly() async throws {
        let (probe, _) = await Self.probe()
        let coordinator = try #require(probe.coordinator)
        coordinator.refreshChrome()
        let overlay = try #require(coordinator.chromeOverlay)
        let clip = try #require(overlay.superview)
        let table = try #require(probe.table)
        let frames = try Self.stripFrames(coordinator)
        let prompt = try #require(frames["p"]), reply = try #require(frames["reply"])
        let between = table.convert(CGPoint(x: reply.midX, y: (prompt.maxY + reply.minY) / 2), to: clip)
        #expect(overlay.hitTest(between) == nil)
        #expect(overlay.isInStrip(table.convert(CGPoint(x: reply.midX, y: reply.midY), to: clip)))
    }

    /// The overlay's accessibility hit test between strips answers the row under its frame (#741): XCUITest calls an
    /// element under it hittable only when the hit test there finds it. (The system's descent from the scroll view needs
    /// an on-screen window: UI tests cover that.)
    @Test func theOverlaysAccessibilityHitTestBetweenStripsAnswersTheRow() async throws {
        let (probe, _) = await Self.probe()
        let coordinator = try #require(probe.coordinator)
        coordinator.refreshChrome()
        let overlay = try #require(coordinator.chromeOverlay)
        let clip = try #require(overlay.superview)
        let table = try #require(probe.table)
        let frames = try Self.stripFrames(coordinator)
        let prompt = try #require(frames["p"]), reply = try #require(frames["reply"])
        let cell = try #require(Rows.drawnCells(probe)["reply"])
        let text = try #require(cell.accessibilityRegions.first)
        let frame = text.accessibilityFrame()
        let inTable = table.convert(table.window?.convertFromScreen(frame) ?? .zero, from: nil)
        #expect(inTable.midY > prompt.maxY && inTable.midY < reply.minY, "the text lies between the strips")
        #expect(table.convert(overlay.frame, from: clip).contains(CGPoint(x: inTable.midX, y: inTable.midY)), "under the overlay")
        let hit = overlay.accessibilityHitTest(CGPoint(x: frame.midX, y: frame.midY))
        #expect((hit as AnyObject?) === text, "hit: \(String(describing: hit))")
        // Over a strip the overlay keeps its own answer (the hosted strip), never the row under it.
        let strip = Self.screen(reply, in: table)
        let onStrip = overlay.accessibilityHitTest(CGPoint(x: strip.midX, y: strip.midY)) as AnyObject?
        #expect(onStrip != nil)
        #expect(!(onStrip is TranscriptDrawnCell.RegionElement) && !(onStrip is TranscriptDrawnCell))
    }

    // MARK: Accessibility

    /// The cell's strip element (`message-toolbar-<row>`), nil on a row without one.
    static func strip(_ cell: TranscriptDrawnCell) -> TranscriptDrawnCell.StripElement? {
        cell.accessibilityChildren()?.lazy.compactMap { $0 as? TranscriptDrawnCell.StripElement }.first
    }

    static func itemIDs(_ strip: TranscriptDrawnCell.StripElement?) -> [String] {
        strip?.accessibilityChildren()?.compactMap { ($0 as? NSAccessibilityElement)?.accessibilityIdentifier() } ?? []
    }

    static func screen(_ rect: CGRect, in table: NSTableView) -> CGRect {
        table.window?.convertToScreen(table.convert(rect, to: nil)) ?? .null
    }

    /// The overlay's elements are never hittable for XCUITest (another hosting view over the rows): each drawn message
    /// row's cell carries its strip as its own element at the overlay strip's rect, beside the row's text, which stops
    /// above it. A hidden toolbar's buttons are absent; the strip stays.
    @Test func aDrawnMessageRowsCellCarriesItsStripElement() async throws {
        let (probe, _) = await Self.probe()
        let coordinator = try #require(probe.coordinator)
        let table = try #require(probe.table)
        coordinator.refreshChrome()
        let cells = Rows.drawnCells(probe)
        let cell = try #require(cells["reply"])
        await probe.settle { coordinator.chrome.reports["reply"] != nil }
        // #788: a hidden strip builds no toolbar (only what shows without a pointer): it lays out no buttons to report.
        #expect(coordinator.chrome.reports["reply"] == MessageStripReport(isShown: false, items: []))
        let strip = try #require(Self.strip(cell))
        #expect(strip.accessibilityIdentifier() == "message-toolbar-reply")
        #expect(strip.accessibilityRole() == .group)
        let frame = try #require(try Self.stripFrames(coordinator)["reply"])
        let expected = Self.screen(frame, in: table), actual = strip.accessibilityFrame()
        #expect(abs(actual.minX - expected.minX) < 0.5 && abs(actual.minY - expected.minY) < 0.5
                && abs(actual.width - expected.width) < 0.5 && abs(actual.height - expected.height) < 0.5,
                "where the overlay draws it: \(actual) vs \(expected)")
        #expect(Self.itemIDs(strip).isEmpty, "not hovered: no buttons")
        let text = try #require(cell.accessibilityRegions.first)
        #expect(text.accessibilityRole() == .staticText)
        #expect((text.accessibilityValue() as? String)?.contains("for more.") == true)
        #expect(text.accessibilityFrame().minY >= strip.accessibilityFrame().maxY - 0.5, "the text stops above the strip")
        let thought = try #require(cells["t"])
        #expect(Self.strip(thought) == nil, "a thought has no strip")
        let onThought = Self.screen(table.rect(ofRow: try #require(coordinator.tableRow(forID: "t"))), in: table)
        #expect((thought.accessibilityHitTest(CGPoint(x: onThought.midX, y: onThought.midY)) as AnyObject?) === thought,
                "no regions, no strip: the row itself")
        #expect(Self.strip(try #require(cells["p"]))?.accessibilityIdentifier() == "message-toolbar-p")
    }

    /// Hovered, the strip's buttons are elements where the overlay lays them out, labelled as the toolbar's; a press runs
    /// the action, an accessibility hit test finds it. Leaving the row hides them again.
    @Test func hoveringShowsTheStripsButtonsAsElementsThatPress() async throws {
        let (probe, _) = await Self.probe()
        let copied = TranscriptDrawnCodeTests.Copied()
        probe.model.pasteboard = MessagePasteboard { copied.strings.append($0) }
        await probe.settle()
        let coordinator = try #require(probe.coordinator)
        let table = try #require(probe.table)
        coordinator.refreshChrome()
        let cell = try #require(Rows.drawnCells(probe)["reply"])
        let row = table.rect(ofRow: try #require(coordinator.tableRow(forID: "reply")))
        coordinator.pointerMoved(toWindow: Self.windowPoint(CGPoint(x: row.midX, y: row.maxY - 4), in: table))
        await probe.settle { !Self.itemIDs(Self.strip(cell)).isEmpty }
        let strip = try #require(Self.strip(cell))
        #expect(Self.itemIDs(strip).first == "message-action-copy-reply")
        let copy = try #require(strip.accessibilityChildren()?.first as? TranscriptDrawnCell.StripItemElement)
        #expect(copy.accessibilityRole() == .button)
        #expect(copy.accessibilityLabel() == "Copy")
        #expect(copy.isAccessibilityEnabled())
        let button = copy.accessibilityFrame()
        #expect(strip.accessibilityFrame().contains(button) && button.width > 0, "on the strip")
        #expect(button.minX - strip.accessibilityFrame().minX < 1, "a reply's toolbar is leading")
        let hit = cell.accessibilityHitTest(CGPoint(x: button.midX, y: button.midY))
        #expect((hit as AnyObject?) === copy)
        #expect(copy.accessibilityPerformPress())
        #expect(copied.strings == ["See [the docs](https://example.com/docs) for more."])

        coordinator.pointerMoved(toWindow: nil)
        await probe.settle { Self.itemIDs(Self.strip(cell)).isEmpty }
        #expect(Self.strip(cell) != nil, "the strip stays")
        // Its toolbar is gone once hidden (#788), not kept transparent: the report says so after the fade.
        await probe.settle { coordinator.chrome.reports["reply"]?.items.isEmpty == true }
        #expect(coordinator.chrome.reports["reply"]?.isShown == false)
        // Hovered again, the toolbar is built anew with its buttons.
        coordinator.pointerMoved(toWindow: Self.windowPoint(CGPoint(x: row.midX, y: row.maxY - 4), in: table))
        await probe.settle { !Self.itemIDs(Self.strip(cell)).isEmpty }
        #expect(Self.itemIDs(Self.strip(cell)).first == "message-action-copy-reply")
    }

    /// A reply with a send time: hidden, its strip reports nothing (#788: no toolbar, no time built); hovered, the time
    /// shows after the buttons.
    @Test func aHoveredReplyWithASendTimeShowsItsTime() async throws {
        let timed = TranscriptRow.text(id: "timed", text: "Done.", isStreaming: false, sentAt: Date(timeIntervalSince1970: 0))
        let (probe, _) = await Self.probe([Prompts.prompt("hi"), timed])
        let coordinator = try #require(probe.coordinator)
        let table = try #require(probe.table)
        coordinator.refreshChrome()
        await probe.settle { coordinator.chrome.reports["timed"] != nil }
        #expect(coordinator.chrome.reports["timed"]?.items.isEmpty == true)
        let row = table.rect(ofRow: try #require(coordinator.tableRow(forID: "timed")))
        coordinator.pointerMoved(toWindow: Self.windowPoint(CGPoint(x: row.midX, y: row.maxY - 4), in: table))
        await probe.settle { coordinator.chrome.reports["timed"]?.items.contains { $0.id == "message-time-timed" } == true }
        let items = try #require(coordinator.chrome.reports["timed"]?.items)
        #expect(items.last?.id == "message-time-timed" && items.last?.role == .text)
        #expect(items.first?.id == "message-action-copy-timed")
    }

    /// A queued row's toolbar always shows (no hover): its buttons are elements, Edit's enabled state mirrors the
    /// toolbar's, and a disabled button's press does nothing.
    @Test func aQueuedRowsButtonsAreElementsWithoutHover() async throws {
        let (probe, _) = await Self.probe()
        let cancelled = TranscriptDrawnCodeTests.Copied()
        probe.model.queue = QueueActions(sendNow: { _ in }, cancel: { cancelled.strings.append($0) }, edit: { _ in }, canEdit: false,
                                         revision: 1)
        await probe.settle()
        let coordinator = try #require(probe.coordinator)
        coordinator.refreshChrome()
        let id = Self.queued.id
        let cell = try #require(Rows.drawnCells(probe)[id])
        await probe.settle { Self.itemIDs(Self.strip(cell)).contains("message-action-cancel-\(id)") }
        let items = Self.strip(cell)?.accessibilityChildren()?.compactMap { $0 as? TranscriptDrawnCell.StripItemElement } ?? []
        let edit = try #require(items.first { $0.accessibilityIdentifier() == "message-action-edit-\(id)" })
        #expect(!edit.isAccessibilityEnabled())
        #expect(!edit.accessibilityPerformPress())
        let cancel = try #require(items.first { $0.accessibilityIdentifier() == "message-action-cancel-\(id)" })
        #expect(cancel.accessibilityPerformPress())
        #expect(cancelled.strings == ["q"])
    }

    /// The cell mirrors a strip's report as it is: the sent time is static text with its label and full date, a
    /// button's flashing confirmation is its value, and a report for a reused cell's new row replaces the old one.
    @Test func aStripReportBecomesTheStripsElements() throws {
        let (cell, _) = try TranscriptDrawnStatusTests.cell(Links.reply)
        cell.messageActions = { [MessageAction(id: "copy", title: "Copy", detail: "Copy the text", symbol: "doc.on.doc", perform: {})] }
        cell.placeSubviews()
        let strip = try #require(cell.updateStripElement())
        #expect(Self.itemIDs(strip).isEmpty, "no report yet: the strip only")
        cell.stripReport = MessageStripReport(isShown: true, items: [
            .init(id: "message-action-copy-reply", role: .button(actionID: "copy", isEnabled: true),
                  frame: CGRect(x: 0, y: 2, width: 22, height: 22), label: "Copy", value: "Copied", hint: "Copy the text"),
            .init(id: "message-time-reply", role: .text, frame: CGRect(x: 30, y: 4, width: 60, height: 16), label: "This minute",
                  value: "17 November 2026 at 10:00")
        ])
        let items = Self.strip(cell)?.accessibilityChildren()?.compactMap { $0 as? TranscriptDrawnCell.StripItemElement } ?? []
        #expect(items.map { $0.accessibilityIdentifier() } == ["message-action-copy-reply", "message-time-reply"])
        #expect(items[0].accessibilityValue() as? String == "Copied")
        #expect(items[0].accessibilityHelp() == "Copy the text")
        #expect(items[1].accessibilityRole() == .staticText)
        #expect(items[1].accessibilityLabel() == "This minute")
        #expect(items[1].accessibilityValue() as? String == "17 November 2026 at 10:00")
        let rect = try #require(cell.stripRect)
        #expect(items[1].rectInCell == CGRect(x: rect.minX + 30, y: rect.minY + 4, width: 60, height: 16))
        #expect(!items[1].accessibilityPerformPress(), "the time is no button")
        cell.stripReport = MessageStripReport(isShown: false, items: [])
        #expect(Self.itemIDs(Self.strip(cell)).isEmpty)
    }

    /// An animated expansion moves rows over its duration while the table already holds the final rects: the strips
    /// hide until it ends rather than float at the final place, then show at their rows.
    @Test func stripsHideWhileHeightsAnimate() async throws {
        let (probe, _) = await Self.probe()
        let coordinator = try #require(probe.coordinator)
        coordinator.reduceMotionOverride = false
        coordinator.refreshChrome()
        let overlay = try #require(coordinator.chromeOverlay)
        #expect(!overlay.isHidden)
        coordinator.rowState.toggle("t", default: false)
        await runMainLoop(for: 0.02)
        #expect(overlay.isHidden, "mid-animation")
        // The test window is transparent: Core Animation may not complete its animations, so the end is told here as
        // its completion (`heightAnimationEnded`) tells it in the app (if it did complete too, the count only goes
        // below zero: still shown).
        await probe.settle()
        coordinator.chromeHeightAnimationEnded()
        await probe.settle { !coordinator.chrome.refreshScheduled }
        #expect(!overlay.isHidden)
        let table = try #require(probe.table)
        let tableRow = try #require(coordinator.tableRow(forID: "reply"))
        let row = table.rect(ofRow: tableRow)
        let frame = try #require(try Self.stripFrames(coordinator)["reply"])
        #expect(abs(frame.minY - (row.maxY - coordinator.gap(ofTableRow: tableRow))) < 0.5, "back under its row's content")
    }

    @Test func aContextChangeReachesTheOverlay() async throws {
        let (probe, _) = await Self.probe()
        let coordinator = try #require(probe.coordinator)
        probe.model.queue = QueueActions(sendNow: { _ in }, cancel: { _ in }, edit: { _ in }, canEdit: true, revision: 1)
        await probe.settle()
        coordinator.refreshChrome()
        #expect(coordinator.chromeOverlay?.rootView.context.queue?.revision == 1)
        probe.model.queue = QueueActions(sendNow: { _ in }, cancel: { _ in }, edit: { _ in }, canEdit: false, revision: 2)
        await probe.settle()
        #expect(coordinator.chromeOverlay?.rootView.context.queue?.revision == 2)
    }

    // MARK: Pointer

    @Test func thePointerSaysWhichRowIsHoveredAndWhichLinkTheBubbleNames() async throws {
        let opened = Opened()
        let previewer = Self.previewer(opened)
        let (probe, _) = await Self.probe(previewer: previewer)
        let coordinator = try #require(probe.coordinator)
        let table = try #require(probe.table)
        let cell = try #require(Rows.drawnCells(probe)["reply"])
        let link = try Links.linkRect(cell)

        coordinator.pointerMoved(toWindow: cell.convert(Links.centre(link), to: nil))
        #expect(coordinator.chromeModel.hovered == "reply")
        #expect(previewer.hover.destination == Links.url.absoluteString)

        let promptRow = table.rect(ofRow: try #require(coordinator.tableRow(forID: "p")))
        coordinator.pointerMoved(toWindow: Self.windowPoint(CGPoint(x: promptRow.midX, y: promptRow.maxY - 4), in: table))
        #expect(coordinator.chromeModel.hovered == "p")
        #expect(previewer.hover.destination == nil, "off the link: the bubble goes")

        coordinator.pointerMoved(toWindow: cell.convert(Links.centre(link), to: nil))
        coordinator.pointerMoved(toWindow: nil)
        #expect(coordinator.chromeModel.hovered == nil)
        #expect(previewer.hover.destination == nil)
    }

    /// The table's own mouse events (its one tracking area) drive the pointer: entered/moved set the row, exited clears.
    @Test func theTablesMouseEventsDriveThePointer() async throws {
        let (probe, _) = await Self.probe()
        let coordinator = try #require(probe.coordinator)
        let table = try #require(probe.table as? TranscriptTableView)
        let row = table.rect(ofRow: try #require(coordinator.tableRow(forID: "reply")))
        let location = Self.windowPoint(CGPoint(x: row.midX, y: row.maxY - 4), in: table)
        let number = probe.window.windowNumber
        let moved = try #require(NSEvent.mouseEvent(with: .mouseMoved, location: location, modifierFlags: [], timestamp: 0,
                                                     windowNumber: number, context: nil, eventNumber: 0, clickCount: 0,
                                                     pressure: 0))
        func enterExit(_ type: NSEvent.EventType) throws -> NSEvent {
            try #require(NSEvent.enterExitEvent(with: type, location: location, modifierFlags: [], timestamp: 0,
                                                windowNumber: number, context: nil, eventNumber: 0, trackingNumber: 0,
                                                userData: nil))
        }
        table.mouseEntered(with: try enterExit(.mouseEntered))
        #expect(coordinator.chromeModel.hovered == "reply")
        table.mouseExited(with: try enterExit(.mouseExited))
        #expect(coordinator.chromeModel.hovered == nil)
        table.mouseMoved(with: moved)
        #expect(coordinator.chromeModel.hovered == "reply")
    }

    /// A right-click on a drawn row asks its menu (`menu(for:)`), whose items run through their target.
    @Test func aRightClickAsksTheRowsMenu() async throws {
        let (probe, _) = await Self.probe()
        let copied = TranscriptDrawnCodeTests.Copied()
        probe.model.pasteboard = MessagePasteboard { copied.strings.append($0) }
        await probe.settle()
        let cell = try #require(Rows.drawnCells(probe)["reply"])
        let location = cell.convert(CGPoint(x: 2, y: 2), to: nil)
        let event = try #require(NSEvent.mouseEvent(with: .rightMouseDown, location: location, modifierFlags: [], timestamp: 0,
                                                     windowNumber: probe.window.windowNumber, context: nil, eventNumber: 0,
                                                     clickCount: 1, pressure: 1))
        let menu = try #require(cell.menu(for: event))
        let copy = try #require(menu.items.first { $0.title == "Copy" })
        let target = try #require(copy.target as? TranscriptDrawnCell.MenuAction)
        target.run(copy)
        #expect(copied.strings == ["See [the docs](https://example.com/docs) for more."])
    }

    @Test func aThoughtIsHoveredButHasNoStrip() async throws {
        let (probe, _) = await Self.probe()
        let coordinator = try #require(probe.coordinator)
        let table = try #require(probe.table)
        let row = table.rect(ofRow: try #require(coordinator.tableRow(forID: "t")))
        coordinator.pointerMoved(toWindow: Self.windowPoint(CGPoint(x: row.midX, y: row.maxY - 4), in: table))
        #expect(coordinator.chromeModel.hovered == "t")
        #expect(!coordinator.chromeModel.strips.contains { $0.id == "t" })
    }

    // MARK: Wiring

    @Test func aDrawnLinkClickOpensThroughTheSurfacesPreviewer() async throws {
        let opened = Opened()
        let (probe, _) = await Self.probe(previewer: Self.previewer(opened))
        let cell = try #require(Rows.drawnCells(probe)["reply"])
        #expect(cell.click(at: Links.centre(try Links.linkRect(cell)), commandDown: true))
        #expect(opened.links.map(\.0) == [Links.url])
        #expect(opened.links.map(\.1) == [true])
    }

    @Test func aDrawnRowsMenuCarriesItsMessageActions() async throws {
        let (probe, _) = await Self.probe()
        let copied = TranscriptDrawnCodeTests.Copied()
        probe.model.pasteboard = MessagePasteboard { copied.strings.append($0) }
        await probe.settle()
        let cell = try #require(Rows.drawnCells(probe)["reply"])
        let menu = try #require(cell.contextMenu(at: CGPoint(x: 2, y: 2)))
        let copy = try #require(menu.items.first { $0.title == "Copy" })
        TranscriptDrawnCell.MenuAction.perform(copy)
        #expect(copied.strings == ["See [the docs](https://example.com/docs) for more."])
        #expect(Rows.drawnCells(probe)["t"]?.messageActions == nil, "a thought has no message actions")
    }
}
#endif
