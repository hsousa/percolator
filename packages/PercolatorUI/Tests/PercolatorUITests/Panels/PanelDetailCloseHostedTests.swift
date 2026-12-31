#if os(macOS)
import AppKit
import Foundation
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// A detail's place and closing it (#1660, #1587), hosted in a key window: lists and boards, wide (900: beside a list, over a
/// board's trailing side) and narrow (500: over all of it). The Close button and clicks on a board (no
/// sent event reaches a SwiftUI tap) need the app UI test (`PanelTabUITests`).
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct PanelDetailCloseHostedTests {
    @Observable @MainActor final class Focus { var requests = 0 }

    private struct Root: View {
        let model: PanelTabModel
        let focus: Focus
        let geometry: PanelGeometry
        var body: some View {
            PanelTabView(model: model, onRemove: {}).environment(\.panelGeometry, geometry).environment(\.surfaceFocusRequest, focus.requests)
        }
    }

    /// Stays key while other suites' windows take it: a field losing the key window loses its focus.
    private final class KeptKeyWindow: TestWindow {
        override var isKeyWindow: Bool { true }
        override func resignKey() {}
    }

    /// Also redraws: `emit`.
    @MainActor private final class PanelTabModelSource: PanelTabSource {
        let view: PanelView
        var acted = PanelActed()
        var refusal: ProtocolError?
        private var events: AsyncStream<PanelView>.Continuation?
        init(_ view: PanelView) { self.view = view }
        var linkGeneration: Int { 0 }
        func supports(method: String) -> Bool { true }
        var reloadsPanelDetails: Bool { true }
        func session(_ id: SessionID) -> Session? { nil }
        var projects: [Project] { [] }
        func panelViews() -> AsyncStream<PanelView> { AsyncStream { events = $0 } }
        func emit(_ body: String) throws {
            var next = view
            next.updatedAt = Date(timeIntervalSince1970: 2)
            next.tree = try PanelPresentationTests.decode(PanelTree.self, #"{"panelAPI":1,"body":\#(body)}"#)
            events?.yield(next)
        }
        func panelView(session: SessionID, tab: PanelTabID) async throws -> PanelView { view }
        func setPanelState(session: SessionID, tab: PanelTabID, state: [String: JSONValue]) async throws {}
        func setPanelColumns(session: SessionID, tab: PanelTabID, table: String, columns: PanelTableColumns?) async throws {}
        func actInPanel(session: SessionID, tab: PanelTabID, input: PanelUserInput, key: String?) async throws -> PanelActed {
            if let refusal { throw refusal }
            return acted
        }
        func trustPanel(session: SessionID, panel: String, hash: String) async throws {}
        func refreshPanel(session: SessionID, tab: PanelTabID) async throws {}
        func panelImage(session: SessionID, tab: PanelTabID, url: String) async throws -> PanelImage { PanelImage(state: .failed) }
        func setPanelImageHost(session: SessionID, tab: PanelTabID, host: String, allowed: Bool) async throws {}
    }

    @MainActor private final class Stand {
        let model: PanelTabModel
        let window: TestWindow
        let focus = Focus()
        let source: PanelTabModelSource

        /// `reduceMotion`: for a test waiting for a scroll, whose animation never advances while the display sleeps (#1687).
        init(_ body: String, width: CGFloat, geometry: PanelGeometry = .mac, reduceMotion: Bool = false) async throws {
            var view = PanelView(sessionID: PanelTabViewHostedTests.session, tabID: PanelTabViewHostedTests.tab, updatedAt: Date(timeIntervalSince1970: 1))
            view.tree = try PanelPresentationTests.decode(PanelTree.self, #"{"panelAPI":1,"body":\#(body)}"#)
            source = PanelTabModelSource(view)
            model = PanelTabModel(
                key: PanelTabKey(session: PanelTabViewHostedTests.session, tab: PanelTabViewHostedTests.tab),
                source: source)
            window = KeptKeyWindow(width: width, height: 600)
            window.contentView = NSHostingView(
                rootView: Root(model: model, focus: focus, geometry: geometry).environment(\._accessibilityReduceMotion, reduceMotion))
            model.start()
            window.showKey()
            let model = model
            #expect(await waitUntil { model.tree != nil })
            await runMainLoop(for: 0.1)
        }

        func views<V: NSView>(_ type: V.Type, in root: NSView?) -> [V] {
            func all(_ view: NSView) -> [V] { (view as? V).map { [$0] } ?? [] + view.subviews.flatMap(all) }
            return root.map(all) ?? []
        }

        func views<V: NSView>(_ type: V.Type) -> [V] { views(type, in: window.contentView) }

        /// Types in the first field, asked until SwiftUI's focus follows the window's.
        func focusField() async throws {
            var tries = 0
            while model.editingForm == nil, tries < 40 {
                tries += 1
                window.makeFirstResponder(nil)
                let field = try #require(views(NSTextField.self).first { $0.isEditable })
                window.makeFirstResponder(field)
                await runMainLoop(for: 0.25)
            }
            #expect(model.editingForm != nil, "no focus: key \(window.isKeyWindow), first responder \(String(describing: window.firstResponder))")
        }

        func escape() async throws {
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53))
            if !window.performKeyEquivalent(with: event) { window.sendEvent(event) }
            await runMainLoop(for: 0.3)
        }

        /// A click on a native view at `point`, from the content's bottom leading corner.
        func click(_ point: NSPoint, modifiers: NSEvent.ModifierFlags = []) async throws {
            func event(_ type: NSEvent.EventType, after: TimeInterval) throws -> NSEvent {
                try #require(NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime + after,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
            }
            sendTrackedClick(down: try event(.leftMouseDown, after: 0), up: try event(.leftMouseUp, after: 0.05), to: window)
            await runMainLoop(for: 0.5)
        }

        func close() async {
            if let sheet = window.attachedSheet { window.endSheet(sheet) }
            window.close()
            await model.stop()
        }
    }

    private static let detail = #"{"kind":"detail","title":"T","text":"Body"}"#
    private static func form(_ id: String) -> String {
        #"""
        {"kind":"form","id":"\#(id)","fields":[{"kind":"text","id":"t","label":"T"}],
         "submit":{"title":"Send","action":{"verb":"callback","id":"send"}},"cancel":{"title":"Cancel"}}
        """#
    }
    private static func list(_ detail: String, header: String = "") -> String {
        #"{"kind":"list","selection":"single",\#(header)"sections":[{"id":"s","rows":[{"id":"a","title":"A","detail":\#(detail)},{"id":"b","title":"B"}]}]}"#
    }
    private static func board(_ detail: String) -> String {
        #"{"kind":"board","columns":[{"id":"c","title":"C","cards":[{"id":"a","title":"A","detail":\#(detail)}]}]}"#
    }

    /// #1587: a pane dragged narrower than its split takes the covering card along; the card once held the pane at its old width.
    @Test(arguments: [false, true]) func aDetailFollowsAPaneThatShrinks(board: Bool) async throws {
        let stand = try await Stand(board ? Self.board(Self.detail) : Self.list(Self.detail), width: 900)
        stand.model.select(["a"])
        await runMainLoop(for: 0.5)
        for width in [500.0, 380, 330] {
            stand.window.setContentSize(NSSize(width: width, height: 600))
            await runMainLoop(for: 0.5)
            let content = try #require(stand.window.contentView)
            for scroll in stand.views(NSScrollView.self) {
                let frame = scroll.convert(scroll.bounds, to: content)
                #expect(frame.minX >= -1 && frame.maxX <= width + 1, "at \(width): \(frame)")
            }
        }
        await stand.close()
    }

    /// #1689: the card slides out over the content. It once dropped behind it as it left, so it seemed to vanish.
    @Test(arguments: [false, true]) func aLeavingCardStaysOverTheContent(board: Bool) async throws {
        let stand = try await Stand(board ? Self.board(Self.detail) : Self.list(Self.detail), width: 500)
        let content = Set(stand.views(NSScrollView.self).map(ObjectIdentifier.init))
        stand.model.select(["a"])
        await runMainLoop(for: 0.6)
        let card = try #require(stand.views(NSScrollView.self).last { !content.contains(ObjectIdentifier($0)) })
        #expect(stand.views(NSScrollView.self).last === card)
        stand.model.select([])
        await runMainLoop(for: 0.03)
        let leaving = stand.views(NSScrollView.self)
        #expect(leaving.contains { $0 === card }, "gone at once")
        #expect(leaving.last === card, "behind the content")
        await runMainLoop(for: 1)
        #expect(!stand.views(NSScrollView.self).contains { $0 === card })
        await stand.close()
    }

    /// #1587: a title sits right under the bar whatever its text: Markdown that measured taller than it drew once pushed it down.
    @Test func aDetailsTitleStaysAtTheTopWhateverItsText() async throws {
        // Long list items of mixed words, plain, bold and in code chips: some line only just fits.
        let words = ["Remote", "viewer", "gestures,", "a", "**modifier**", "bar;", "reuses", "the", "`TabLimit.max`", "surface:", "is", "declared", "of", "engine", "(#25)", "waits"]
        let texts = (0..<12).map { page in
            var seed = UInt64(page + 1)
            func next() -> Int { seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407; return Int(seed >> 33) }
            return (0..<14).map { _ in "- " + (0..<(20 + next() % 60)).map { _ in words[next() % words.count] }.joined(separator: " ") }
                .joined(separator: "\\n")
        }
        // The detail 439 points wide, where these texts trip it.
        var geometry = PanelGeometry.mac
        geometry.listSplitMinWidth = 720
        let rows = texts.enumerated().map { index, text in
            #"{"id":"r\#(index)","title":"R","detail":{"kind":"detail","title":"T","text":"\#(text)","markdown":true}}"#
        }.joined(separator: ",")
        let stand = try await Stand(#"{"kind":"list","selection":"single","sections":[{"id":"s","rows":[\#(rows)]}]}"#, width: 760, geometry: geometry)
        var tops: Set<CGFloat> = []
        for index in texts.indices {
            stand.model.select(["r\(index)"])
            await runMainLoop(for: 0.25)
            let page = try #require(stand.views(NSScrollView.self).max { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }?.documentView)
            func texts(in view: NSView) -> [CGFloat] {
                (String(describing: type(of: view)).contains("TextInteraction") ? [view.convert(view.bounds, to: page).minY] : [])
                    + view.subviews.flatMap(texts)
            }
            tops.insert(try #require(texts(in: page).min()))
        }
        #expect(tops.count == 1, "\(tops)")
        await stand.close()
    }

    @Test(arguments: [900.0, 500.0]) func escapeClosesARowsDetail(width: Double) async throws {
        let stand = try await Stand(Self.list(Self.detail), width: width)
        stand.model.select(["a"])
        await runMainLoop(for: 0.3)
        let table = try #require(stand.views(NSTableView.self).first)
        stand.window.makeFirstResponder(table)
        try await stand.escape()
        #expect(stand.model.selection.isEmpty)
        #expect(stand.window.firstResponder is NSTableView, "the list lost the keys")
        await stand.close()
    }

    @Test(arguments: [900.0, 500.0]) func escapeClosesACardsDetail(width: Double) async throws {
        let stand = try await Stand(Self.board(Self.detail), width: width)
        stand.model.select(["a"])
        stand.window.makeFirstResponder(nil)
        while stand.window.firstResponder === stand.window, !Task.isCancelled {
            stand.focus.requests += 1
            await runMainLoop(for: 0.25)
        }
        try await stand.escape()
        #expect(stand.model.selection.isEmpty)
        #expect(stand.window.firstResponder !== stand.window, "the board lost the keys")
        await stand.close()
    }

    /// From the form's own field, whose Cancel used to clear it on Esc: typed values stay until the person says so.
    @Test(arguments: [900.0, 500.0]) func escapeInAFormAsksOnlyWithTypedValues(width: Double) async throws {
        let stand = try await Stand(Self.list(Self.form("f")), width: width)
        stand.model.select(["a"])
        await runMainLoop(for: 0.3)
        guard case .node(.form(let form))? = stand.model.shownDetail(of: "a") else { Issue.record("no form"); return }
        let input = PanelTabModel.inputs(of: form)[0]
        try await stand.focusField()
        #expect(stand.model.editingForm == PanelFormKey(form))
        stand.model.setFormValue(.string("typed"), for: input, in: form)
        await runMainLoop(for: 0.1)
        try await stand.escape()
        #expect(stand.model.selection == ["a"])
        #expect(stand.model.formValue(input, in: form) == .string("typed"))
        #expect(stand.window.attachedSheet != nil, "Esc didn't ask")
        await stand.close()

        let clean = try await Stand(Self.list(Self.form("f")), width: width)
        clean.model.select(["a"])
        await runMainLoop(for: 0.3)
        try await clean.focusField()
        try await clean.escape()
        #expect(clean.model.selection.isEmpty,
                "closing \(clean.model.detailClosing(of: "a")), key \(clean.window.isKeyWindow), first responder \(String(describing: clean.window.firstResponder))")
        #expect(clean.window.attachedSheet == nil)
        await clean.close()
    }

    /// Esc in a list header's field is that field's, not the open detail's.
    @Test func escapeInTheListsHeaderFieldKeepsTheDetail() async throws {
        let stand = try await Stand(Self.list(Self.detail, header: #""header":[\#(Self.form("add"))],"#), width: 900)
        stand.model.select(["a"])
        await runMainLoop(for: 0.3)
        try await stand.focusField()
        try await stand.escape()
        #expect(stand.model.selection == ["a"])
        await stand.close()
    }

    /// A redraw that changes what the form submits makes it another form (`PanelFormKey`): Esc from its field still closes.
    @Test func escapeClosesAFormRedrawnWithAnotherSubmit() async throws {
        let stand = try await Stand(Self.list(Self.form("f")), width: 900)
        stand.model.select(["a"])
        await runMainLoop(for: 0.3)
        try await stand.focusField()
        try stand.source.emit(Self.list(Self.form("f").replacingOccurrences(of: #""id":"send""#, with: #""id":"send2""#)))
        let model = stand.model
        #expect(await waitUntil { model.view?.updatedAt == Date(timeIntervalSince1970: 2) })
        await runMainLoop(for: 0.2)
        try await stand.escape()
        #expect(stand.model.selection.isEmpty)
        #expect(stand.model.editingForm == nil)
        await stand.close()
    }

    /// The dialog's Discard, from the form's field: the list takes the keys with nothing selected.
    @Test func discardClosesTheDetailItAskedAbout() async throws {
        let stand = try await Stand(Self.list(Self.form("f")), width: 900)
        stand.model.select(["a"])
        await runMainLoop(for: 0.3)
        guard case .node(.form(let form))? = stand.model.shownDetail(of: "a") else { Issue.record("no form"); return }
        let table = try #require(stand.views(NSTableView.self).first)
        stand.window.makeFirstResponder(table)
        try await stand.focusField()
        stand.model.setFormValue(.string("typed"), for: PanelTabModel.inputs(of: form)[0], in: form)
        await runMainLoop(for: 0.1)
        let window = stand.window, model = stand.model
        for title in [PanelText.keepEditing, PanelText.discard] {
            try await stand.escape()
            #expect(await waitUntil { window.attachedSheet != nil })
            await runMainLoop(for: 0.5)
            let button = try #require(stand.views(NSButton.self, in: window.attachedSheet?.contentView).first { $0.title == title })
            button.sendAction(button.action, to: button.target)
            #expect(await waitUntil { window.attachedSheet == nil })
            await runMainLoop(for: 1)
            #expect(model.selection == (title == PanelText.discard ? [] : ["a"]))
        }
        await stand.close()
    }

    /// #1690: the field losing the keys redrew the panel while the selection was being set, with the old one, and the form stayed
    /// for good. Some rounds only, and only from the real dialog: hence several.
    @Test(arguments: [false, true]) func discardTakesTheFormAwayEveryTime(board: Bool) async throws {
        let stand = try await Stand(board ? Self.board(Self.form("f")) : Self.list(Self.form("f")), width: 500)
        let window = stand.window, model = stand.model
        for round in 0 ..< 6 {
            model.select(["a"])
            await runMainLoop(for: 0.3)
            guard case .node(.form(let form))? = model.shownDetail(of: "a") else { Issue.record("no form"); return }
            try await stand.focusField()
            model.setFormValue(.string("typed"), for: PanelTabModel.inputs(of: form)[0], in: form)
            await runMainLoop(for: 0.1)
            try await stand.escape()
            #expect(await waitUntil { window.attachedSheet != nil })
            await runMainLoop(for: 0.1 + 0.05 * Double(round))
            let discard = try #require(stand.views(NSButton.self, in: window.attachedSheet?.contentView).first { $0.title == PanelText.discard })
            discard.sendAction(discard.action, to: discard.target)
            #expect(await waitUntil { window.attachedSheet == nil })
            await runMainLoop(for: 0.9)
            #expect(model.selection.isEmpty)
            // On a busy Mac the detail is still sliding out here; a form that stays for good runs into the time limit.
            #expect(await waitUntil { !stand.views(NSTextField.self).contains { $0.isEditable } }, "round \(round): the form stayed")
            #expect(model.detailClosing(of: "a") == .now, "round \(round): the typed value came back")
            if !board { #expect(stand.views(NSTableView.self).first?.selectedRow == -1, "round \(round): the row stayed selected") }
        }
        await stand.close()
    }

    /// ← goes to the parent, then collapses it; → expands it.
    @Test func arrowsWalkANestedList() async throws {
        let stand = try await Stand(
            #"{"kind":"list","selection":"single","sections":[{"id":"s","rows":[{"id":"run","title":"Run","children":[{"id":"job","title":"Job"}]}]}]}"#,
            width: 500)
        let model = stand.model
        let run = try #require(model.row("run"))
        model.select(["job"])
        await runMainLoop(for: 0.3)
        stand.window.makeFirstResponder(try #require(stand.views(NSTableView.self).first))
        func press(_ key: Int, _ code: UInt16) async throws {
            let text = String(UnicodeScalar(UInt32(key)).map(Character.init) ?? " ")
            stand.window.sendEvent(try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [.function, .numericPad], timestamp: 0, windowNumber: stand.window.windowNumber,
                context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)))
            await runMainLoop(for: 0.4)
        }
        try await press(NSLeftArrowFunctionKey, 123)
        #expect(model.selection == ["run"] && !model.isCollapsed(run))
        try await press(NSLeftArrowFunctionKey, 123)
        #expect(model.selection == ["run"] && model.isCollapsed(run))
        try await press(NSRightArrowFunctionKey, 124)
        #expect(model.selection == ["run"] && !model.isCollapsed(run))
        await stand.close()
    }

    /// A trailing detail covers the board's end: its card scrolls clear of it.
    @Test func aBoardsCardScrollsClearOfItsDetail() async throws {
        let columns = (0 ..< 4).map { #"{"id":"k\#($0)","title":"C","cards":[{"id":"c\#($0)","title":"T","detail":\#(Self.detail)}]}"# }
        let stand = try await Stand(#"{"kind":"board","columns":[\#(columns.joined(separator: ","))]}"#, width: 760, reduceMotion: true)
        let scroll = try #require(stand.views(NSScrollView.self).first)
        let geometry = PanelGeometry.mac
        #expect(scroll.contentView.bounds.minX <= 0)
        stand.model.select(["c1"])
        await runMainLoop(for: 1)
        let end = 2 * (geometry.boardColumnSpacing + geometry.boardColumnWidth)
        let room = 760 - geometry.trailingDetailWidth(in: 760) - 2 * geometry.floatingDetailInset
        #expect(end - scroll.contentView.bounds.minX <= room + 1, "scrolled \(scroll.contentView.bounds), card ends at \(end), room \(room)")
        await stand.close()
    }

    /// The native list drops its selection on such a click; the row stays selected while the person is asked.
    @Test func aClickOnAListsEmptySpaceAsksAndKeepsTheRowSelected() async throws {
        let stand = try await Stand(Self.list(Self.form("f")), width: 900)
        stand.model.select(["a"])
        await runMainLoop(for: 0.3)
        guard case .node(.form(let form))? = stand.model.shownDetail(of: "a") else { Issue.record("no form"); return }
        stand.model.setFormValue(.string("typed"), for: PanelTabModel.inputs(of: form)[0], in: form)
        try await stand.click(NSPoint(x: 100, y: 40))
        #expect(stand.model.selection == ["a"])
        #expect(stand.window.attachedSheet != nil, "the click didn't ask")
        // The list shows it again an update later.
        #expect(await waitUntil { (stand.views(NSTableView.self).first?.selectedRow ?? -1) >= 0 }, "the list shows no selection")
        await stand.close()
    }

    /// A wide list keeps its width as a detail comes and goes; without any detail it has the whole pane.
    @Test func aWideListKeepsItsWidth() async throws {
        let stand = try await Stand(Self.list(Self.detail), width: 900)
        let table = try #require(stand.views(NSTableView.self).first?.enclosingScrollView)
        let before = table.frame.width
        #expect(before == 360)
        stand.model.select(["a"])
        await runMainLoop(for: 0.5)
        #expect(table.frame.width == before)
        await stand.close()

        let plain = try await Stand(#"{"kind":"list","sections":[{"id":"s","rows":[{"id":"a","title":"A"}]}]}"#, width: 900)
        #expect(try #require(plain.views(NSTableView.self).first?.enclosingScrollView).frame.width == 900)
        await plain.close()
    }

    /// Narrow touch: a sheet, which goes with the selection; what the app shows itself waits until it is gone.
    @Test func aNarrowTouchDetailIsASheet() async throws {
        let stand = try await Stand(Self.list(Self.detail), width: 402, geometry: .touch)
        #expect(stand.window.attachedSheet == nil)
        stand.model.select(["a"])
        let window = stand.window, model = stand.model
        #expect(await waitUntil { window.attachedSheet != nil })
        model.select([])
        #expect(await waitUntil { window.attachedSheet == nil })
        await stand.close()
    }

    /// A detail covering a multi-selection list closes without dropping the row, so ⌘-click can add to it.
    @Test func closingOverAMultiListKeepsItsSelection() async throws {
        let list = Self.list(Self.detail).replacingOccurrences(of: #""single""#, with: #""multi""#)
        for (width, kept) in [(500.0, Set(["a"])), (900.0, [])] {
            let stand = try await Stand(list, width: width)
            stand.model.select(["a"])
            await runMainLoop(for: 0.3)
            let table = try #require(stand.views(NSTableView.self).first)
            stand.window.makeFirstResponder(table)
            try await stand.escape()
            #expect(stand.model.selection == kept)
            await stand.close()
        }
    }

    /// #1693: a ⌘-click after closing adds a row; on the closed row itself it still takes it out. The plain click that opens
    /// the detail again needs the app UI test (`PanelTabUITests`): a window of an inactive app keeps it from the rows.
    @Test func aCommandClickAfterClosingStillChangesTheSelection() async throws {
        let list = Self.list(Self.detail).replacingOccurrences(of: #""single""#, with: #""multi""#)
        let stand = try await Stand(list, width: 500, reduceMotion: true)
        let table = try #require(stand.views(NSTableView.self).first)
        let alone = stand.views(NSScrollView.self).count
        func shows() -> Bool { stand.views(NSScrollView.self).count > alone }
        for (offset, selection) in [(1, Set(["a", "b"])), (0, [])] {
            stand.model.select(["a"])
            #expect(await waitUntil { shows() })
            await runMainLoop(for: 0.3)
            let row = table.selectedRow
            try #require(row >= 0)
            stand.window.makeFirstResponder(table)
            try await stand.escape()
            #expect(await waitUntil { !shows() })
            #expect(stand.model.selection == ["a"])
            let rect = table.convert(table.rect(ofRow: row + offset), to: nil)
            try await stand.click(NSPoint(x: rect.midX, y: rect.midY), modifiers: .command)
            #expect(stand.model.selection == selection)
            #expect(!shows())
        }
        await stand.close()
    }

    @Observable @MainActor final class Shows { var list = true }
    private struct Swapped: View {
        let shows: Shows
        let list: PanelList
        let runner: PanelActionRunner
        var body: some View {
            if shows.list { PanelListView(list: list, runner: runner).environment(\.panelGeometry, .touch) } else { Text("Empty") }
        }
    }

    /// The program replaces the list under its detail's sheet: the panel's own dialogs show again.
    @Test func aSheetGoneWithItsListLeavesTheDialogsToThePanel() async throws {
        let stand = try await Stand(Self.list(Self.detail), width: 402, geometry: .touch)
        guard case .list(let list)? = stand.model.tree?.body else { Issue.record("no list"); return }
        let runner = PanelActionRunner(model: stand.model), shows = Shows(), window = stand.window
        window.contentView = NSHostingView(rootView: Swapped(shows: shows, list: list, runner: runner).frame(width: 402, height: 600))
        stand.model.select(["a"])
        #expect(await waitUntil { runner.detailSheetShown })
        shows.list = false
        #expect(await waitUntil { window.attachedSheet == nil && !runner.detailSheetShown })
        await stand.close()
    }

    /// A long action title is cut, never the bar pushed out of its detail; a short one keeps its width.
    @Test func aLongActionTitleKeepsTheBarInItsDetail() async throws {
        let stand = try await Stand(#"{"kind":"loading"}"#, width: 500)
        func width(_ title: String) throws -> CGFloat {
            let actions = try PanelPresentationTests.decode([PanelAction].self, #"[{"title":"\#(title)","style":"primary","action":{"verb":"refresh"}},{"title":"More","action":{"verb":"refresh"}}]"#)
            return NSHostingView(rootView: PanelDetailBarView(
                actions: actions, owner: "a", runner: PanelActionRunner(model: stand.model), controls: PanelDetailControls {}, width: 340)
                .environment(\.panelGeometry, .mac)).fittingSize.width
        }
        #expect(try width("Go") < 250)
        let long = try width("Start a session from this issue and assign it to me right away")
        #expect(long <= 340 && long > 300, "\(long)")
        await stand.close()
    }

    /// What opens a tab runs only once the sheet is gone.
    @Test func aTabOpensOnceTheSheetIsGone() async throws {
        let stand = try await Stand(#"{"kind":"loading"}"#, width: 500)
        let runner = PanelActionRunner(model: stand.model)
        var closed = 0
        func action(_ verb: String) throws -> PanelAction {
            try PanelPresentationTests.decode(PanelAction.self, #"{"title":"A","action":{"verb":"\#(verb)","url":"https://example.invalid"}}"#)
        }
        runner.detailSheetOpened { closed += 1 }
        runner.perform(try action("callback"), id: "x", rows: nil)
        #expect(closed == 0 && stand.model.isBusy("x"))
        runner.perform(try action("open.url"), id: "y", rows: nil)
        #expect(closed == 1 && !stand.model.isBusy("y"))
        runner.detailSheetClosed()
        #expect(stand.model.isBusy("y"))
        await stand.close()
    }

    /// #1695: only the answer says that a callback, or a form's submit, opened a tab. The sheet goes, then the tab shows.
    @Test(arguments: [false, true]) func aTabOpenedByACallbackOrASubmitTakesTheSheetAway(submits: Bool) async throws {
        let stand = try await Stand(Self.list(Self.form("f")), width: 402, geometry: .touch)
        guard case .list(let list)? = stand.model.tree?.body else { Issue.record("no list"); return }
        let runner = PanelActionRunner(model: stand.model), window = stand.window
        var shown: [Surface] = [], shownUnderSheet = false
        let page = Surface.browser(BrowserTabID(host: PanelTabViewHostedTests.session.host, local: "b"))
        window.contentView = NSHostingView(rootView: PanelListView(list: list, runner: runner)
            .environment(\.panelGeometry, .touch).frame(width: 402, height: 600))
        await runMainLoop(for: 0.2)
        runner.claim(PanelHostActions(show: { _ in }, showOpened: { [weak runner] tab in
            shownUnderSheet = runner?.detailSheetShown != false
            shown.append(tab)
        }))
        // Another window's claim since: the click's own window still gets it.
        stand.model.effects = nil
        stand.model.select(["a"])
        #expect(await waitUntil { runner.detailSheetShown })
        guard case .node(.form(let form))? = stand.model.shownDetail(of: "a") else { Issue.record("no form"); return }
        let input = PanelTabModel.inputs(of: form)[0]
        if submits { stand.model.setFormValue(.string("typed"), for: input, in: form) }
        let callback = try PanelPresentationTests.decode(PanelAction.self, #"{"title":"A","action":{"verb":"callback","id":"go"}}"#)
        func act() async {
            if submits { runner.submit(form) } else { runner.perform(callback, id: "x", rows: nil) }
            #expect(await waitUntil { !stand.model.isBusy("x") && !stand.model.isSubmitting(form) })
            await runMainLoop(for: 0.3)
        }

        // Nothing opened, then a failure: the sheet and what was typed stay.
        await act()
        #expect(runner.detailSheetShown && stand.model.selection == ["a"])
        stand.source.refusal = ProtocolError(code: .launchFailed, message: "No network")
        await act()
        #expect(runner.detailSheetShown && stand.model.actionError == "No network" && shown.isEmpty)
        if submits { #expect(stand.model.formValue(input, in: form) == .string("typed")) }

        stand.source.refusal = nil
        stand.source.acted = PanelActed(openedTab: page)
        await act()
        #expect(await waitUntil { shown == [page] })
        #expect(!shownUnderSheet && !runner.detailSheetShown && window.attachedSheet == nil && stand.model.selection.isEmpty)
        await stand.close()
    }

    /// #1695: another window keeps the shared model running after this one left the panel.
    @Test func aWindowThatLeftThePanelIsNotTakenToTheTabItsClickOpened() async throws {
        let stand = try await Stand(#"{"kind":"loading"}"#, width: 500)
        let runner = PanelActionRunner(model: stand.model)
        var shown: [Surface] = []
        runner.claim(PanelHostActions(show: { _ in }, showOpened: { shown.append($0) }))
        stand.source.acted = PanelActed(openedTab: .diff)
        let callback = try PanelPresentationTests.decode(PanelAction.self, #"{"title":"A","action":{"verb":"callback","id":"go"}}"#)
        runner.perform(callback, id: "x", rows: nil)
        runner.release()
        #expect(await waitUntil { !stand.model.isBusy("x") })
        await runMainLoop(for: 0.1)
        #expect(shown.isEmpty)
        // A stray disappear (#1280): a click proves the window still shows the panel.
        runner.perform(callback, id: "x", rows: nil)
        #expect(await waitUntil { shown == [.diff] })
        await stand.close()
    }

    /// #1695: an answer's tab once replaced the click already waiting for the sheet to go.
    @Test func everythingWaitingForTheSheetRunsInOrder() async throws {
        let stand = try await Stand(#"{"kind":"loading"}"#, width: 500)
        let runner = PanelActionRunner(model: stand.model)
        var log: [Int] = []
        runner.detailSheetOpened {}
        runner.outsideDetailSheet { log.append(1) }
        runner.outsideDetailSheet { log.append(2) }
        #expect(log.isEmpty)
        runner.detailSheetClosed()
        #expect(log == [1, 2])
        await stand.close()
    }

    /// Closing asks only for typed values, and Discard closes only the item it asked about.
    @Test func discardClosesOnlyTheItemItAskedAbout() async throws {
        let stand = try await Stand(Self.list(Self.form("f")), width: 500)
        let runner = PanelActionRunner(model: stand.model)
        stand.model.select(["a"])
        guard case .node(.form(let form))? = stand.model.shownDetail(of: "a") else { Issue.record("no form"); return }
        let input = PanelTabModel.inputs(of: form)[0]
        var closed = 0
        runner.closeDetail("a") { closed += 1 }
        #expect(closed == 1 && runner.discarding == nil)
        stand.model.setFormValue(.string("typed"), for: input, in: form)
        runner.closeDetail("a") { closed += 1 }
        let asked = try #require(runner.discarding)
        #expect(closed == 1)
        stand.model.select(["b"])
        runner.discard(asked)
        #expect(closed == 1 && runner.discarding == nil)
        stand.model.select(["a"])
        #expect(stand.model.detailClosing(of: "a") == .now, "Discard kept the typed value")
        await stand.close()
    }

    @Test func whatTheAppShowsWaitsForTheSheetToGo() async throws {
        let stand = try await Stand(#"{"kind":"loading"}"#, width: 500)
        let runner = PanelActionRunner(model: stand.model)
        var log: [String] = []
        let session = PanelTabViewHostedTests.session
        let actions = PanelHostActions(
            show: { _ in log.append("show") }, insert: { _, _ in log.append("insert") }, configure: { _ in log.append("configure") }
        ).outsideDetailSheet(of: runner)
        actions.show(session)
        actions.configure?(stand.model.key)
        #expect(log == ["show", "configure"])
        // A client that shows the tab itself, or not (the Mac): its sheet goes either way.
        let bare = PanelHostActions(show: { _ in }).outsideDetailSheet(of: runner)
        var closed = 0
        runner.detailSheetOpened { closed += 1 }
        bare.showOpened?(.diff)
        #expect(closed == 1)
        runner.detailSheetClosed()
        runner.detailSheetOpened { log.append("close") }
        actions.show(session)
        #expect(log == ["show", "configure", "close"])
        runner.detailSheetClosed()
        #expect(log == ["show", "configure", "close", "show"] && !runner.detailSheetShown)
        runner.detailSheetClosed()
        #expect(log.count == 4, "it ran twice")
        await stand.close()
    }

    /// Only the second click of the double-click that opened the card is the row's.
    @Test func theCardGivesUpOnlyTheClickThatFollowsItsOpening() {
        func takes(_ count: Int, _ time: TimeInterval) -> Bool {
            PanelSecondClickAnchor.takes(clickCount: count, at: time, openedAt: 10, interval: 0.5)
        }
        #expect(takes(2, 10.2))
        #expect(!takes(1, 10.2))
        #expect(!takes(3, 10.2))
        #expect(!takes(2, 10.6))
    }

    /// Everything of a detail scrolls under its bar: one scroll view as tall as the pane, whatever its title and actions.
    @Test func aDetailScrollsUnderItsBar() async throws {
        let long = Array(repeating: "long", count: 400).joined(separator: " ")
        let action = #"{"title":"Go","action":{"verb":"callback","id":"go"}}"#
        for json in [#"{"kind":"detail","title":"T","text":"Body"}"#,
                     #"{"kind":"detail","title":"\#(long)","subtitle":"\#(long)","text":"Body","actions":[\#(action),\#(action)]}"#] {
            let detail = try PanelPresentationTests.decode(PanelNode.self, json)
            let stand = try await Stand(#"{"kind":"loading"}"#, width: 500)
            stand.window.contentView = NSHostingView(
                rootView: PanelDetailNode(node: detail, owner: "a", runner: PanelActionRunner(model: stand.model), controls: PanelDetailControls {})
                    .environment(\.panelGeometry, .mac))
            await runMainLoop(for: 0.3)
            let heights = stand.views(NSScrollView.self).map(\.frame.height)
            let pane = try #require(stand.window.contentView).bounds.height
            #expect(heights == [pane], "scroll view heights: \(heights) in \(pane)")
            await stand.close()
        }
    }
}
#endif
