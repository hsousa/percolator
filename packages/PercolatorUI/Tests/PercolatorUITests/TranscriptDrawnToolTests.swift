#if os(macOS)
import AppKit
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #736: tool rows in drawn cells (ADR 0014). The table takes a tool row's height from its layout in the row state's
/// expansion (each fold's key and default), a toggle lays nothing out, the state survives cell reuse; the cell turns the
/// right chevron, places spinners and Open in Tasks, opens pictures and exposes the header, clamp and pictures.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct TranscriptDrawnToolTests {
    typealias Rows = TranscriptDrawnRowsTests
    typealias Prose = TranscriptDrawnProseTests
    typealias Layouts = ToolRowLayoutTests

    static let width = 760.0
    static let context = TranscriptLayoutContext(width: TranscriptColumn.contentWidth(forColumn: width),
                                                 bodySize: TranscriptType.defaultBodySize, linkingFiles: true)

    static let bash = TranscriptRow.tool(Layouts.tool(id: "u", result: Layouts.result(
        (1 ... 60).map { "line \($0)" }.joined(separator: "\n"), id: "u")))
    static let edit = TranscriptRow.tool(Layouts.tool(
        "Edit", id: "e", input: .object(["file_path": .string("/a.swift"), "old_string": .string("a"),
                                          "new_string": .string("b")]),
        result: Layouts.result("ok", id: "e")))

    static func layout(_ row: TranscriptRow, context: TranscriptLayoutContext = context) throws -> RowLayout {
        TranscriptLayoutBuilder.layout(row, version: 1, context: context, pieces: TranscriptPieceCache(),
                                                    markdown: MarkdownBlockCache(countLimit: 50))
    }

    static func cell(_ layout: RowLayout, expansion: Expansion = [:]) -> TranscriptDrawnCell {
        let cell = TranscriptDrawnCell(frame: NSRect(x: 0, y: 0, width: width, height: 10))
        cell.show(layout, expansion: expansion)
        cell.setFrameSize(NSSize(width: width, height: layout.height(cell.expansion)))
        return cell
    }

    static func point(_ rect: CGRect, in cell: TranscriptDrawnCell) -> CGPoint {
        CGPoint(x: TranscriptDrawnCell.contentX(width: Double(cell.bounds.width)) + Double(rect.midX), y: Double(rect.midY))
    }

    // MARK: Table

    /// A tool row is drawn (no hosting root) at its collapsed height; expanding it through the row state moves the
    /// height to the expanded one without a layout, animated; an edit opens collapsed.
    @Test func aToolRowIsDrawnAndTogglesWithoutALayout() async throws {
        let rows = Rows.proseRows(2) + [Self.bash, Self.edit]
        let (probe, store) = await Prose.probe(rows)
        let coordinator = try #require(probe.coordinator)
        coordinator.reduceMotionOverride = false
        #expect(coordinator.showsNoHostingRoot, "no hosting root for a tool row")
        let bash = try #require(store.layout(for: Self.bash, in: coordinator.layoutContext))
        let edit = try #require(store.layout(for: Self.edit, in: coordinator.layoutContext))
        #expect(abs(try Prose.rowHeight(probe, "u") - bash.height(["u": false])) < 0.5)
        #expect(abs(try Prose.rowHeight(probe, "e") - edit.height(["e": false])) < 0.5, "an edit opens collapsed")
        #expect(Rows.drawnCells(probe)["e"]?.isExpanded == false)

        let requests = coordinator.counters.layoutRequests, animations = coordinator.counters.heightAnimations
        coordinator.rowState.toggle("u", default: false)
        await probe.settle()
        #expect(abs(try Prose.rowHeight(probe, "u") - bash.height(["u": true])) < 0.5)
        #expect(Rows.drawnCells(probe)["u"]?.isExpanded == true)
        #expect(coordinator.counters.layoutRequests == requests, "a toggle lays nothing out")
        #expect(coordinator.counters.heightAnimations == animations + 1)

        // The output's clamp: its own key, re-measured with its call.
        coordinator.rowState.toggle("u" + ToolLayout.outputSuffix, default: false)
        await probe.settle()
        #expect(abs(try Prose.rowHeight(probe, "u") - bash.height(["u": true, "u#output": true])) < 0.5)
        #expect(bash.height(["u": true, "u#output": true]) > bash.height(["u": true]))

        coordinator.rowState.toggle("e", default: false)
        await probe.settle()
        #expect(abs(try Prose.rowHeight(probe, "e") - edit.height(["e": true])) < 0.5, "toggled from its default")
    }

    /// The expansion lives in the row state: a reload (cell reuse) shows the call expanded, its clamp open.
    @Test func anExpandedCallSurvivesCellReuse() async throws {
        let (probe, store) = await Prose.probe(Rows.proseRows(2) + [Self.bash])
        let coordinator = try #require(probe.coordinator)
        let layout = try #require(store.layout(for: Self.bash, in: coordinator.layoutContext))
        coordinator.rowState.setExpanded("u", true)
        coordinator.rowState.setExpanded("u#output", true)
        await probe.settle()
        probe.table?.reloadData()
        await probe.settle()
        let cell = try #require(Rows.drawnCells(probe)["u"])
        #expect(cell.expansion == ["u": true, "u#output": true])
        #expect(abs(try Prose.rowHeight(probe, "u") - layout.height) < 0.5)
    }

    /// A click on the header toggles the call with its default; one on Show more its clamp; the cell's table hands
    /// the default to the row state (an edit's first click expands it).
    @Test func clicksToggleTheHeaderAndTheClamp() async throws {
        let (probe, store) = await Prose.probe([Self.edit, Self.bash])
        let coordinator = try #require(probe.coordinator)
        let edit = try #require(store.layout(for: Self.edit, in: coordinator.layoutContext))
        let editCell = try #require(Rows.drawnCells(probe)["e"])
        #expect(editCell.click(at: Self.point(try Layouts.fold(edit, "e").toggle, in: editCell)))
        #expect(coordinator.rowState.isExpanded("e", default: false))

        let layout = try Self.layout(Self.bash)
        let cell = Self.cell(layout, expansion: ["u": true])
        var toggled: [String] = []
        cell.onToggle = { key, defaultValue in toggled.append("\(key)=\(defaultValue)") }
        let output = try Layouts.fold(layout, "u#output")
        // Collapsed clamp: Show more sits a clamp's height up from its all-open place.
        let shown = cell.geometry.rect(output.toggle)
        #expect(Double(shown.minY) == Double(output.toggle.minY) - output.height)
        #expect(cell.click(at: Self.point(shown, in: cell)))
        #expect(cell.click(at: Self.point(try Layouts.fold(layout, "u").toggle, in: cell)))
        #expect(toggled == ["u#output=false", "u=false"])
        #expect(!cell.click(at: CGPoint(x: 1, y: Double(shown.midY))), "left of the content column")
    }

    /// Every element under `element`, depth first.
    static func descendants(of element: Any) -> [NSAccessibilityElement] {
        let children = ((element as? NSAccessibilityElement)?.accessibilityChildren() ?? (element as? NSView)?.accessibilityChildren()) ?? []
        return children.compactMap { $0 as? NSAccessibilityElement }.flatMap { [$0] + descendants(of: $0) }
    }

    /// #766, #939: a question record is one group holding its entries, its own text at the title: no element but the
    /// toggle's ancestors covers the Show questions toggle, so XCUITest clicks its centre. The click expands the record
    /// into its read-only cards.
    @Test func aRecordNestsItsEntriesAndItsToggleExpandsIt() async throws {
        let answered = TranscriptRow.tool(CardRowLayoutTests.answered)
        let (probe, store) = await Prose.probe(Rows.proseRows(2) + [answered])
        let coordinator = try #require(probe.coordinator)
        let layout = try #require(store.layout(for: answered, in: coordinator.layoutContext))
        let cell = try #require(Rows.drawnCells(probe)["k"])
        let top = (cell.accessibilityChildren() ?? []).compactMap { ($0 as? NSAccessibilityElement)?.accessibilityIdentifier() }
        #expect(top == ["question-record-k"], "the record's group only: \(top)")
        let all = Self.descendants(of: cell)
        let toggle = try #require(all.first { $0.accessibilityIdentifier() == "question-record-toggle-k" })
        let card = try #require(all.first { $0.accessibilityIdentifier() == "question-record-k" })
        #expect((toggle.accessibilityParent() as AnyObject?) === card)
        #expect(toggle.accessibilityValue() as? String == "Collapsed")
        var ancestors: [AnyObject] = []
        var parent = toggle.accessibilityParent() as AnyObject?
        while let current = parent as? NSAccessibilityElement {
            ancestors.append(current)
            parent = current.accessibilityParent() as AnyObject?
        }
        let frame = toggle.accessibilityFrame()
        let covering = all.filter { element in
            element !== toggle && !ancestors.contains { $0 === element } && element.accessibilityFrame().intersects(frame)
        }
        #expect(covering.isEmpty, "over the toggle: \(covering.map { $0.accessibilityIdentifier() ?? "\($0.accessibilityRole()?.rawValue ?? "")" })")
        #expect(all.contains { $0.accessibilityValue() as? String == "Answered · 2 questions" && $0.accessibilityFrame().height < 30 },
                "the group's text reads its title")
        #expect(!all.contains { $0.accessibilityIdentifier() == "record-question-k-0" }, "collapsed: no cards")

        let fold = try #require(layout.folds.first { $0.key == "k" && !$0.inverted })
        let point = Self.point(cell.geometry.rect(fold.toggle), in: cell)
        #expect(cell.click(at: point))
        await probe.settle()
        #expect(coordinator.rowState.isExpanded("k", default: false))
        #expect(abs(try Prose.rowHeight(probe, "k") - layout.height(["k": true])) < 0.5)
        let shown = Self.descendants(of: try #require(Rows.drawnCells(probe)["k"]))
        #expect(shown.contains { $0.accessibilityIdentifier() == "record-question-k-0" })
        #expect(shown.contains { $0.accessibilityIdentifier() == "answered-preview-k-0" })
        #expect(!shown.contains { $0.accessibilityIdentifier() == "answered-answer-k-0" }, "expanded: the compact lines go")
    }

    /// #766: a link in an answered card's answer is that answer's child, not the card group's (the innermost region).
    @Test func aLinkInAnAnswerBelongsToTheAnswer() async throws {
        let input: JSONValue = .object(["questions": .array([.object(["question": .string("Docs?")])])])
        let result = ToolResult(toolUseID: "l", content: "answered", isError: false, truncated: false,
                                questionAnswers: [QuestionAnswer(question: "Docs?", answer: "See [the docs](https://example.com/d)")])
        let row = TranscriptRow.tool(ToolRow(id: "l", name: AnsweredQuestions.toolName, input: input, result: result, children: []))
        let (probe, _) = await Prose.probe(Rows.proseRows(2) + [row])
        let cell = try #require(Rows.drawnCells(probe)["l"])
        let link = try #require(Self.descendants(of: cell).first { $0.accessibilityRole() == .link })
        let parent = link.accessibilityParent() as? NSAccessibilityElement
        #expect(parent?.accessibilityIdentifier() == "answered-answer-l-0", "parent: \(String(describing: parent?.accessibilityIdentifier()))")
    }

    // MARK: Cell

    /// Collapsed, only the header is shown (body pieces, regions and the clamp's labels hidden); the clamp shows Show
    /// more over the cut output, expanded Show less over all of it.
    @Test func foldedPiecesAndRegionsAreHidden() throws {
        let layout = try Self.layout(Self.bash)
        let cell = Self.cell(layout)
        #expect(layout.pieces.filter(cell.isShown).count == 1, "the header only")
        #expect(cell.accessibilityRole() == .group)
        let regions = cell.accessibilityRegions
        #expect(regions.map { $0.accessibilityIdentifier() } == ["tool-line-u"])
        #expect(regions.first?.accessibilityValue() as? String == "Collapsed")

        cell.show(layout, expansion: ["u": true])
        let labels = layout.pieces.filter { $0.shownWhen != nil && cell.isShown($0) }
        #expect(labels.map { $0.layout.texts.first?.layout.string.string } == ["Show more"])
        #expect(cell.accessibilityRegions.first?.accessibilityValue() as? String == "Expanded")
        let clamp = try #require(cell.accessibilityRegions.first { $0.accessibilityIdentifier() == "tool-output-u" })
        #expect(clamp.accessibilityLabel() == "Show more" && clamp.accessibilityValue() as? String == "Collapsed")
        let text = try #require(layout.pieces.first { $0.layout.texts.first?.layout.lines.count ?? 0 > 30 })
        #expect(cell.geometry.clipHeight(top: Double(text.origin.y), bottom: Double(text.origin.y) + text.layout.height)
                == ToolBodyMetrics.maxContentHeight)

        cell.show(layout, expansion: ["u": true, "u#output": true])
        #expect(layout.pieces.filter { $0.shownWhen != nil && cell.isShown($0) }
            .map { $0.layout.texts.first?.layout.string.string } == ["Show less"])
        #expect(cell.accessibilityRegions.first { $0.accessibilityIdentifier() == "tool-output-u" }?.accessibilityLabel()
                == "Show less")
    }

    /// A collapse keeps drawing the expanded call until the row has shrunk to its collapsed height (a wipe).
    @Test func aCollapseWipesBeforeTheStateSwaps() throws {
        let layout = try Self.layout(Self.bash)
        let cell = Self.cell(layout, expansion: ["u": true])
        cell.show(layout, expansion: ["u": false])
        #expect(cell.shownExpansion["u"] == true, "still the expanded call while the row is tall")
        cell.setFrameSize(NSSize(width: Self.width, height: layout.height(["u": false])))
        #expect(cell.shownExpansion["u"] == false)
        #expect(layout.pieces.filter(cell.isShown).count == 1)
        cell.show(layout, expansion: ["u": true])
        #expect(cell.shownExpansion["u"] == true, "expanding: drawn at once")
    }

    /// A press on a region toggles its own key (the clamp's) with its default.
    @Test func aRegionPressTogglesItsKey() throws {
        let layout = try Self.layout(Self.bash)
        let cell = Self.cell(layout, expansion: ["u": true])
        var toggled: [String] = []
        cell.onToggle = { key, _ in toggled.append(key) }
        let clamp = try #require(cell.accessibilityRegions.first { $0.accessibilityIdentifier() == "tool-output-u" })
        #expect(clamp.accessibilityPerformPress())
        #expect(cell.accessibilityRegions.first?.accessibilityPerformPress() == true)
        #expect(toggled == ["u#output", "u"])
        let text = try #require(cell.accessibilityRegions.first { $0.accessibilityRole() == .staticText })
        #expect(!text.accessibilityPerformPress(), "a text region does nothing")
        #expect(toggled == ["u#output", "u"])
    }

    /// A raw input tile's backdrop draws under its JSON (and shortens with the clamp).
    @Test func aRawInputTileDrawsItsBackdrop() throws {
        let layout = try Self.layout(.tool(Layouts.tool("Mystery", id: "m", input: .object(["k": .string("v")]))))
        let tile = try #require(layout.backdrops.first)
        let cell = Self.cell(layout, expansion: ["m": true])
        let rep = try #require(cell.bitmapImageRepForCachingDisplay(in: cell.bounds))
        cell.cacheDisplay(in: cell.bounds, to: rep)
        let scale = Double(rep.pixelsWide) / Self.width
        let x = (TranscriptDrawnCell.contentX(width: Self.width) + Double(tile.rect.maxX) - 4) * scale
        let color = try #require(rep.colorAt(x: Int(x), y: Int((Double(tile.rect.midY)) * scale)))
        #expect(color.alphaComponent > 0, "the tile's fill")
    }

    /// A running call shows a spinner; a subagent's running calls one each while it's open, and every open nested
    /// chevron is placed, turning only the one toggled.
    @Test func spinnersAndChevronsPerRunningCallAndFold() throws {
        let running = try Self.layout(.tool(Layouts.tool(id: "r")))
        let cell = Self.cell(running)
        #expect(cell.spinner?.isHidden == false)
        #expect(cell.spinners.filter { !$0.isHidden }.count == 1)
        #expect(cell.chevronAngle == 0)

        let subagent = Layouts.subagent([.tool(Layouts.tool(id: "c1")), .tool(Layouts.tool(id: "c2"))])
        let block = try Self.layout(.tool(subagent))
        cell.show(block)
        cell.setFrameSize(NSSize(width: Self.width, height: block.height(cell.expansion)))
        #expect(cell.spinners.filter { !$0.isHidden }.count == 1, "collapsed: the block's own")
        #expect(cell.chevronAngle(at: 1) == nil)
        cell.show(block, expansion: ["s#subagent": true], animated: true)
        cell.setFrameSize(NSSize(width: Self.width, height: block.height(cell.expansion)))
        #expect(cell.spinners.filter { !$0.isHidden }.count == 3)
        #expect(cell.chevronAngle == 90 && cell.chevronAngle(at: 1) == 0 && cell.chevronAngle(at: 2) == 0)
        #expect(cell.chevronAnimated)
        cell.show(block, expansion: ["s#subagent": true, "c2": true], animated: true)
        #expect(cell.chevronAngle(at: 2) == 90 && cell.chevronAngle(at: 1) == 0)
    }

    /// Open in Tasks shows only with the surface's `openTask` and a task for the call; a press opens that task.
    @Test func openInTasksNeedsATaskForTheCall() throws {
        let block = try Self.layout(.tool(Layouts.subagent([])))
        let cell = Self.cell(block, expansion: ["s#subagent": true])
        #expect(cell.openTaskButton?.isHidden ?? true)
        var opened: [String] = []
        cell.openTask = { opened.append($0) }
        #expect(cell.openTaskButton?.isHidden ?? true, "no task for the call")
        cell.taskKeys = ["s": "task-1"]
        let button = try #require(cell.openTaskButton)
        #expect(!button.isHidden && button.accessibilityIdentifier() == "open-in-tasks")
        button.sendAction(button.action, to: button.target)
        #expect(opened == ["task-1"])
        cell.show(block, expansion: ["s#subagent": false])
        cell.setFrameSize(NSSize(width: Self.width, height: block.height(cell.expansion)))
        #expect(button.isHidden, "folded away with the block")
    }

    /// #851: Open in Diff Pane shows only with the surface's opener and a diff block's file under its folder; a press
    /// opens that file; Copy is the block's too.
    @Test func openInDiffPaneNeedsAnOpenerAndAFileUnderTheFolder() throws {
        let edit = ToolRow(id: "e", name: "Edit", input: .object(["file_path": .string("/r/p/a.swift"),
                                                                  "old_string": .string("a"), "new_string": .string("b")]),
                           result: nil, children: [])
        var context = Self.context
        context.diffRoot = "/r/p"
        let block = try Self.layout(.tool(edit), context: context)
        let cell = Self.cell(block, expansion: ["e": true])
        #expect(cell.openDiffButtons.allSatisfy { $0.isHidden }, "no opener: no button")
        var opened: [String] = []
        cell.openDiff = { opened.append($0) }
        let button = try #require(cell.openDiffButtons.first { !$0.isHidden })
        #expect(button.accessibilityIdentifier() == "diff-block-open")
        #expect(cell.press(at: CGPoint(x: button.frame.midX, y: button.frame.midY)) == .openDiff(0))
        button.sendAction(button.action, to: button.target)
        #expect(opened == ["/r/p/a.swift"])
        let copy = try #require(cell.copyButtons.first { !$0.isHidden })
        #expect(copy.code == "-a\n+b")
        let exposed = (cell.accessibilityChildren() ?? []).compactMap { $0 as? NSButton }
        let open = try #require(exposed.first { $0.accessibilityLabel() == "Open in Diff Pane" })
        #expect(open.accessibilityIdentifier() == "diff-block-open", "id: \(open.accessibilityIdentifier())")
        #expect(open.accessibilityRole() == .button, "role: \(String(describing: open.accessibilityRole()))")
        cell.openDiff = nil
        #expect(cell.openDiffButtons.allSatisfy { $0.isHidden }, "the surface lost its opener: the button goes")
        let outside = Self.cell(try Self.layout(.tool(edit), context: Self.context), expansion: ["e": true])
        outside.openDiff = { _ in }
        #expect(outside.openDiffButtons.allSatisfy { $0.isHidden }, "no folder: the layout offers none")
    }

    /// #765: a drawn row's elements read as enabled (an element's default is disabled: VoiceOver said "dimmed", XCUITest
    /// "Disabled"), the header toggle and its links alike.
    @Test func aDrawnRowsElementsAreEnabled() throws {
        let block = try Self.layout(.tool(Layouts.subagent([])))
        let cell = Self.cell(block)
        let toggle = try #require(cell.accessibilityRegions.first { $0.accessibilityIdentifier() == "tool-line-s" })
        #expect(toggle.accessibilityRole() == .button)
        #expect(cell.accessibilityRegions.allSatisfy { $0.isAccessibilityEnabled() })
    }

    /// #764/#765: after an animated expansion the cell has its row's height (it stayed collapsed-tall, clipped, so a click on
    /// Open in Tasks below it reached nothing), the click lands on the cell and its press opens the task.
    @Test func aClickOnOpenInTasksInTheTableReachesTheCellAndOpensTheTask() async throws {
        let row = TranscriptRow.tool(Layouts.subagent([], result: Layouts.result("done", id: "s")))
        let (probe, store) = await Prose.probe(Rows.proseRows(1) + [row])
        var opened: [String] = []
        probe.model.openTask = { opened.append($0) }
        probe.model.taskKeys = ["s": "task-1"]
        await Rows.settleLaidOut(probe, store)
        let coordinator = try #require(probe.coordinator), table = try #require(probe.table)
        coordinator.reduceMotionOverride = false
        try #require(Rows.drawnCells(probe)["s"]).onToggle?("s#subagent", false)
        await Rows.settleLaidOut(probe, store)
        let rowRect = table.rect(ofRow: try #require(coordinator.tableRow(forID: "s")))
        // The expansion animates the row's height: the cell grows with its row (it stayed at the collapsed height,
        // clipped, its lower part never hit).
        await probe.settle { abs((Rows.drawnCells(probe)["s"]?.frame.height ?? 0) - rowRect.height) < 0.5 }
        let cell = try #require(Rows.drawnCells(probe)["s"])
        try #require(abs(cell.frame.height - rowRect.height) < 0.5, "cell \(cell.frame.height), row \(rowRect.height)")
        let button = try #require(cell.openTaskButton)
        #expect(!button.isHidden)
        let centre = CGPoint(x: button.frame.midX, y: button.frame.midY)
        // The window's hit is the cell (the table lets it take the mouse-down), never the button.
        let frameView = try #require(probe.window.contentView?.superview)
        let hit = frameView.hitTest(frameView.convert(cell.convert(centre, to: nil), from: nil))
        #expect(hit === cell, "got \(String(describing: hit))")
        #expect(cell.press(at: centre) == .openTask("task-1"))
        var clicked = false
        // #825: the press sends the button's action; `performClick` waited out its flash in a nested event loop, whose
        // leftover HIToolbox block later stopped the test process's main run loop (exit 0 mid-run).
        let nested = nestedRunLoopEntries { clicked = cell.click(at: centre) }
        #expect(clicked)
        #expect(nested == 0, "the press ran \(nested) nested run loop(s)")
        #expect(opened == ["task-1"])
        #expect(!cell.click(at: CGPoint(x: button.frame.maxX + 40, y: centre.y)), "beside it: nothing")
    }


    /// #764/#765: rows are `TranscriptTableRowView`s whose cell follows them both ways: an animated collapse leaves the cell at the
    /// collapsed height (it shrinks with its row: the wipe), never stuck tall.
    @Test func anAnimatedCollapseLeavesTheCellAtItsRowsHeight() async throws {
        let row = TranscriptRow.tool(Layouts.subagent([], result: Layouts.result("done", id: "s")))
        let (probe, store) = await Prose.probe(Rows.proseRows(1) + [row])
        let coordinator = try #require(probe.coordinator), table = try #require(probe.table)
        coordinator.reduceMotionOverride = false
        let tableRow = try #require(coordinator.tableRow(forID: "s"))
        #expect(table.rowView(atRow: tableRow, makeIfNecessary: false) is TranscriptTableRowView)
        func cellHeight() -> Double { Double(Rows.drawnCells(probe)["s"]?.frame.height ?? 0) }
        try #require(Rows.drawnCells(probe)["s"]).onToggle?("s#subagent", false)
        await Rows.settleLaidOut(probe, store)
        let expanded = Double(table.rect(ofRow: tableRow).height)
        await probe.settle { abs(cellHeight() - expanded) < 0.5 }
        try #require(abs(cellHeight() - expanded) < 0.5)
        try #require(Rows.drawnCells(probe)["s"]).onToggle?("s#subagent", false)
        await Rows.settleLaidOut(probe, store)
        let collapsed = Double(table.rect(ofRow: tableRow).height)
        #expect(collapsed < expanded - 0.5)
        await probe.settle { abs(cellHeight() - collapsed) < 0.5 }
        #expect(abs(cellHeight() - collapsed) < 0.5, "cell \(cellHeight()), row \(collapsed)")
        #expect(Rows.drawnCells(probe)["s"]?.isExpanded == false, "the collapse reached its height: collapsed state shown")
    }

    /// #765: a double-click on Open in Tasks opens it once; a press highlights the button until release.
    @Test func openInTasksOpensOncePerDoubleClickAndHighlightsWhilePressed() throws {
        let block = try Self.layout(.tool(Layouts.subagent([])))
        let cell = Self.cell(block, expansion: ["s#subagent": true])
        var opened: [String] = []
        cell.openTask = { opened.append($0) }
        cell.taskKeys = ["s": "task-1"]
        let button = try #require(cell.openTaskButton)
        let window = NSWindow(contentRect: cell.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = cell
        let location = cell.convert(CGPoint(x: button.frame.midX, y: button.frame.midY), to: nil)
        func event(_ type: NSEvent.EventType, clicks: Int, at point: NSPoint? = nil) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: point ?? location, modifierFlags: [], timestamp: 0,
                                            windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                            clickCount: clicks, pressure: 1))
        }
        cell.mouseDown(with: try event(.leftMouseDown, clicks: 1))
        #expect(button.isHighlighted)
        cell.mouseDragged(with: try event(.leftMouseDragged, clicks: 1, at: cell.convert(CGPoint(x: 1, y: 1), to: nil)))
        #expect(!button.isHighlighted, "dragged off")
        cell.mouseDragged(with: try event(.leftMouseDragged, clicks: 1))
        #expect(button.isHighlighted, "back on")
        cell.mouseUp(with: try event(.leftMouseUp, clicks: 1))
        #expect(!button.isHighlighted)
        cell.mouseDown(with: try event(.leftMouseDown, clicks: 2))
        cell.mouseUp(with: try event(.leftMouseUp, clicks: 2))
        #expect(opened == ["task-1"])
    }

    /// #765: Retry is pressed through the cell too (its button never takes the mouse); without `retry` it is no press.
    @Test func retryIsPressedThroughTheCell() throws {
        let (cell, _) = try TranscriptDrawnStatusTests.cell(.exit(id: "x", ProcessExit(status: 9, signaled: true, message: nil)))
        #expect(cell.press(at: CGPoint(x: cell.bounds.maxX - 30, y: cell.bounds.midY)) != .retry, "no retry: no press")
        var retries = 0
        cell.retry = { retries += 1 }
        let button = try #require(cell.retryButton)
        #expect(!button.isHidden && button.hitTest(CGPoint(x: button.frame.midX, y: button.frame.midY)) == nil)
        let centre = CGPoint(x: button.frame.midX, y: button.frame.midY)
        #expect(cell.press(at: centre) == .retry)
        #expect(cell.click(at: centre))
        #expect(retries == 1)
        button.sendAction(button.action, to: button.target)
        #expect(retries == 2, "its native press still resends")
    }

    /// A picture click (or its button's press) opens it in the viewer with its bytes and file; without files nothing.
    @Test func aPictureOpensTheViewer() throws {
        let data = try Layouts.png(width: 64, height: 32)
        let tool = Layouts.tool("Read", id: "p", input: .object(["file_path": .string("/s.png")]),
                                result: Layouts.result("pic", id: "p", images: [ToolResultImage(mimeType: "image/png", data: data,
                                                                                                width: 64, height: 32)]))
        let layout = try Self.layout(.tool(tool))
        let cell = Self.cell(layout, expansion: ["p": true])
        let slot = try #require(layout.pieces.lazy.compactMap { placed in
            placed.layout.decorations.lazy.compactMap { if case .picture(let s) = $0 { s.rect.offsetBy(dx: placed.origin.x, dy: placed.origin.y) } else { nil } }.first
        }.first)
        #expect(!cell.click(at: Self.point(slot, in: cell)), "no files: nothing opens")
        let files = Prose.files { _ in Data() }
        cell.files = files
        #expect(cell.click(at: Self.point(slot, in: cell)))
        #expect(files.viewing?.source == .picture(data, path: "/s.png"))
        files.viewing = nil
        let button = try #require(cell.accessibilityRegions.first { $0.accessibilityIdentifier() == "tool-picture-p-0" })
        #expect(button.accessibilityRole() == .button && button.accessibilityPerformPress())
        #expect(files.viewing?.source == .picture(data, path: "/s.png"))
        // Drawn: the picture's pixels land in its slot.
        let rep = try #require(cell.bitmapImageRepForCachingDisplay(in: cell.bounds))
        cell.cacheDisplay(in: cell.bounds, to: rep)
        let scale = Double(rep.pixelsWide) / Self.width
        let centre = Self.point(slot, in: cell)
        let color = try #require(rep.colorAt(x: Int(centre.x * scale), y: Int(centre.y * scale)))
        #expect(color.redComponent > 0.9 && color.alphaComponent > 0.9)
    }

    /// #764: a Read of a picture expanded in the table (animated, pinned, as `TranscriptFileLinksUITests` does) draws the
    /// picture and its button answers the window's hit test at its centre.
    @Test func anExpandedPictureInTheTableIsDrawnAndHittable() async throws {
        let data = try Layouts.png(width: 240, height: 160)
        let tool = Layouts.tool("Read", id: "p", input: .object(["file_path": .string("/s.png")]),
                                result: Layouts.result("", id: "p", images: [ToolResultImage(mimeType: "image/png", data: data,
                                                                                             width: 240, height: 160)]))
        // As the UI test: a prompt, the Read, an answer with an inline image; expanded, the Read's header leaves the top.
        let rows = Rows.proseRows(1) + [.tool(tool), Prose.imageReply(), .text(id: "after", text: "THE-END-MARKER", isStreaming: false)]
        let (probe, _) = await Prose.probe(rows, files: Prose.files { _ in data })
        let coordinator = try #require(probe.coordinator)
        let table = try #require(probe.table)
        coordinator.reduceMotionOverride = false
        coordinator.rowState.toggle("p", default: false)
        await probe.settle()
        let row = try #require(coordinator.tableRow(forID: "p"))
        #expect(table.rowView(atRow: row, makeIfNecessary: false) is TranscriptTableRowView)
        // XCUITest scrolls the picture into view.
        await probe.scroll(to: table.rect(ofRow: row).minY)
        let cell = try #require(Rows.drawnCells(probe)["p"])
        #expect(cell.isExpanded)
        #expect(abs(cell.frame.height - table.rect(ofRow: row).height) < 0.5,
                "cell \(cell.frame.height) high in a \(table.rect(ofRow: row).height) row")
        let button = try #require(cell.accessibilityRegions.first { $0.accessibilityIdentifier() == "tool-picture-p-0" })
        let frame = button.accessibilityFrame()
        let centre = CGPoint(x: frame.midX, y: frame.midY)
        // Drawn: the picture's pixels at its centre.
        let inHost = probe.host.convert(probe.window.convertPoint(fromScreen: centre), from: nil)
        let rep = try #require(probe.host.bitmapImageRepForCachingDisplay(in: probe.host.bounds))
        probe.host.cacheDisplay(in: probe.host.bounds, to: rep)
        let scale = Double(rep.pixelsWide) / Double(probe.host.bounds.width)
        let color = try #require(rep.colorAt(x: Int(inHost.x * scale), y: Int(inHost.y * scale)))
        #expect(color.redComponent > 0.8 && color.blueComponent < 0.3, "not the picture at its centre: \(color); cell \(cell.frame) in row \(table.rect(ofRow: row))")
        let hit = probe.window.accessibilityHitTest(centre)
        #expect((hit as AnyObject?) === button, "the window's hit test found \(String(describing: hit))")
    }

    /// #764: a cell fills its row view, however it was added or resized. In the app an animated expansion grew the row
    /// view but left the cell at its collapsed height: the body drew nothing and the picture's button lay outside its
    /// cell (XCUITest: not hittable).
    @Test func aDrawnCellFillsItsRowView() throws {
        let rowView = TranscriptTableRowView(frame: NSRect(x: 0, y: 0, width: Self.width, height: 24))
        let cell = TranscriptDrawnCell(frame: .zero)
        rowView.addSubview(cell)
        #expect(rowView.needsLayout, "an add defers the fit to layout: a frame change inside addSubview can throw")
        rowView.layoutSubtreeIfNeeded()
        #expect(cell.frame == rowView.bounds, "added: cell \(cell.frame) in a \(rowView.bounds) row view")
        rowView.setFrameSize(NSSize(width: Self.width, height: 290))
        #expect(cell.frame == rowView.bounds, "grown: cell \(cell.frame) in a \(rowView.bounds) row view")
        cell.frame = NSRect(x: 0, y: -0.08, width: Self.width, height: 24)
        rowView.layout()
        #expect(cell.frame == rowView.bounds, "laid out: cell \(cell.frame) in a \(rowView.bounds) row view")
    }

    // MARK: Groups

    static let group = TranscriptRow.toolGroup(ToolGroup(tools: [
        Layouts.tool(id: "g1", result: Layouts.result("x", id: "g1")),
        Layouts.tool(id: "g2", result: Layouts.result("y\nz", id: "g2")),
    ]))

    /// #846: a group is drawn (no hosting root) closed; its key opens the entries, a member's key its body, both through
    /// the row state without a layout; closing the group keeps the member's state.
    @Test func aGroupIsDrawnAndOpensTwoLevelsWithoutALayout() async throws {
        let (probe, store) = await Prose.probe(Rows.proseRows(2) + [Self.group])
        let coordinator = try #require(probe.coordinator)
        coordinator.reduceMotionOverride = false
        #expect(coordinator.showsNoHostingRoot, "no hosting root for a group")
        let layout = try #require(store.layout(for: Self.group, in: coordinator.layoutContext))
        #expect(abs(try Prose.rowHeight(probe, "group-g1") - layout.height(["group-g1": false])) < 0.5)
        let requests = coordinator.counters.layoutRequests

        coordinator.rowState.toggle("group-g1", default: false)
        await probe.settle()
        let opened = try Prose.rowHeight(probe, "group-g1")
        #expect(abs(opened - layout.height(["group-g1": true])) < 0.5)
        coordinator.rowState.toggle("g2", default: false)
        await probe.settle()
        let member = try Prose.rowHeight(probe, "group-g1")
        #expect(member > opened + 1 && abs(member - layout.height(["group-g1": true, "g2": true])) < 0.5)
        coordinator.rowState.toggle("group-g1", default: false)
        await probe.settle()
        #expect(abs(try Prose.rowHeight(probe, "group-g1") - layout.height(["group-g1": false])) < 0.5)
        #expect(coordinator.rowState.isExpanded("g2", default: false), "the member keeps its state")
        #expect(coordinator.counters.layoutRequests == requests, "toggles lay nothing out")
    }

    /// #846: reading a group while Load earlier extends its run (`group-g5` becomes `group-g3`): the table keeps the
    /// reading position on the renamed group, though it is a row that didn't exist before.
    @Test func loadingEarlierKeepsTheReadingPositionOnARenamedGroup() async throws {
        func group(_ ids: [String]) -> TranscriptRow {
            .toolGroup(ToolGroup(tools: ids.map { Layouts.tool(id: $0, result: Layouts.result("x", id: $0)) }))
        }
        let (probe, _) = await Prose.probe(Rows.proseRows(10) + [group(["g5", "g6"])] + Rows.proseRows(10, from: 10))
        let coordinator = try #require(probe.coordinator)
        let table = try #require(probe.table)
        let row = try #require(coordinator.tableRow(forID: "group-g5"))
        await probe.scroll(to: table.rect(ofRow: row).minY)
        try #require(!coordinator.scroller.pin.isPinned)
        let older = Rows.proseRows(3, from: 100)
        probe.model.replace(older + Rows.proseRows(10) + [group(["g3", "g4", "g5", "g6"])] + Rows.proseRows(10, from: 10),
                            hasMore: false)
        await probe.settle()
        let renamed = try #require(coordinator.tableRow(forID: "group-g3"))
        #expect(coordinator.tableRow(forID: "group-g5") == nil)
        #expect(abs(coordinator.visibleTop - Double(table.rect(ofRow: renamed).minY)) < 1.5,
                "scrolled to \(coordinator.visibleTop), the group is at \(table.rect(ofRow: renamed).minY)")
    }

    /// A group's cell: closed, one toggle element (`tool-group-<first>`); open, its entries' toggles too; a press on the
    /// header toggles the group's key, one on an entry its call's.
    @Test func aGroupCellExposesItsToggleAndItsEntries() throws {
        let layout = try Self.layout(Self.group)
        let cell = Self.cell(layout)
        func ids() -> [String] { cell.accessibilityRegions.compactMap { $0.accessibilityIdentifier() }.filter { !$0.isEmpty } }
        #expect(ids() == ["tool-group-g1"])
        #expect(cell.accessibilityRegions.first?.accessibilityValue() as? String == "Collapsed")
        #expect(cell.press(at: Self.point(try #require(layout.folds.first { $0.key == "group-g1" }).toggle, in: cell))
                == .toggle(key: "group-g1", default: false))

        cell.show(layout, expansion: ["group-g1": true])
        #expect(ids() == ["tool-group-g1", "tool-line-g1", "tool-line-g2"])
        #expect(cell.accessibilityRegions.first?.accessibilityValue() as? String == "Expanded")
        let entry = try #require(layout.folds.first { $0.key == "g2" })
        #expect(cell.press(at: Self.point(cell.geometry.rect(entry.toggle), in: cell)) == .toggle(key: "g2", default: false))
    }

    /// Highlighted diff runs draw in their `SyntaxPalette` colour, washes in the diff colours.
    @Test func syntaxRolesHaveTheirPaletteColours() {
        #expect(TranscriptDrawnCell.color(TextRole.keyword) != TranscriptDrawnCell.color(TextRole.primary))
        #expect(TranscriptDrawnCell.color(TextRole.string) != TranscriptDrawnCell.color(TextRole.keyword))
        #expect(TranscriptDrawnCell.color(PieceLayout.FillStyle.diffAdded) != TranscriptDrawnCell.color(PieceLayout.FillStyle.diffRemoved))
        #expect(abs(Double(TranscriptDrawnCell.color(PieceLayout.FillStyle.diffAdded).usingColorSpace(.sRGB)?.alphaComponent ?? 0) - DiffLayout.washOpacity) < 0.01)
    }
}
#endif
