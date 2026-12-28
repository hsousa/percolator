#if os(macOS)
import AppKit
import Foundation
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// Closing a detail with Esc and its pinned header (#1660), hosted in a key window: lists and boards, beside (900) and below
/// (500). The Close button and the discard dialog's buttons need the app UI test (`PanelTabUITests`).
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
        func actInPanel(session: SessionID, tab: PanelTabID, input: PanelUserInput, key: String?) async throws -> PanelActed { PanelActed() }
        func trustPanel(session: SessionID, panel: String, hash: String) async throws {}
        func refreshPanel(session: SessionID, tab: PanelTabID) async throws {}
    }

    @MainActor private final class Stand {
        let model: PanelTabModel
        let window: TestWindow
        let focus = Focus()
        let source: PanelTabModelSource

        init(_ body: String, width: CGFloat, geometry: PanelGeometry = .mac) async throws {
            var view = PanelView(sessionID: PanelTabViewHostedTests.session, tabID: PanelTabViewHostedTests.tab, updatedAt: Date(timeIntervalSince1970: 1))
            view.tree = try PanelPresentationTests.decode(PanelTree.self, #"{"panelAPI":1,"body":\#(body)}"#)
            source = PanelTabModelSource(view)
            model = PanelTabModel(
                key: PanelTabKey(session: PanelTabViewHostedTests.session, tab: PanelTabViewHostedTests.tab),
                source: source)
            window = KeptKeyWindow(width: width, height: 600)
            window.contentView = NSHostingView(rootView: Root(model: model, focus: focus, geometry: geometry))
            model.start()
            window.showKey()
            let model = model
            #expect(await waitUntil { model.tree != nil })
            await runMainLoop(for: 0.1)
        }

        func views<V: NSView>(_ type: V.Type) -> [V] {
            func all(_ view: NSView) -> [V] { (view as? V).map { [$0] } ?? [] + view.subviews.flatMap(all) }
            return window.contentView.map(all) ?? []
        }

        /// Types in the first field, asked until SwiftUI's focus follows the window's.
        func focusField() async throws {
            var tries = 0
            while model.editingForm == nil, tries < 40 {
                tries += 1
                window.makeFirstResponder(nil)
                window.makeFirstResponder(try #require(views(NSTextField.self).first { $0.isEditable }))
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

    @Test(arguments: [900.0, 500.0]) func escapeClosesARowsDetail(width: Double) async throws {
        let stand = try await Stand(Self.list(Self.detail), width: width)
        stand.model.select(["a"])
        await runMainLoop(for: 0.3)
        stand.window.makeFirstResponder(try #require(stand.views(NSTableView.self).first))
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

    /// Pushed (a narrow iPad pane with a keyboard), Esc goes Back, asking the same.
    @Test func escapeInAPushedFormAsksToo() async throws {
        let stand = try await Stand(Self.list(Self.form("f")), width: 402, geometry: .touch)
        stand.model.select(["a"])
        await runMainLoop(for: 0.5)
        guard case .node(.form(let form))? = stand.model.shownDetail(of: "a") else { Issue.record("no form"); return }
        try await stand.focusField()
        stand.model.setFormValue(.string("typed"), for: PanelTabModel.inputs(of: form)[0], in: form)
        await runMainLoop(for: 0.1)
        try await stand.escape()
        #expect(stand.model.selection == ["a"])
        #expect(stand.window.attachedSheet != nil, "Esc didn't ask")
        await stand.close()
    }

    /// A header taller than its pane scrolls too: the text keeps half the room.
    @Test func aTallHeaderLeavesRoomForTheText() async throws {
        let subtitle = Array(repeating: "long subtitle", count: 400).joined(separator: " ")
        let detail = try PanelPresentationTests.decode(PanelNode.self, #"{"kind":"detail","title":"T","subtitle":"\#(subtitle)","text":"Body"}"#)
        let stand = try await Stand(#"{"kind":"loading"}"#, width: 500)
        stand.window.contentView = NSHostingView(
            rootView: PanelDetailNode(node: detail, owner: "a", runner: PanelActionRunner(model: stand.model), close: {})
                .environment(\.panelGeometry, .mac))
        await runMainLoop(for: 0.3)
        let heights = stand.views(NSScrollView.self).map(\.frame.height)
        #expect(heights.count == 2 && heights.allSatisfy { $0 > 200 && $0 < 400 }, "scroll view heights: \(heights)")
        await stand.close()
    }

    /// The actions sit outside what scrolls: they take their height from the scroll view, however long the text is.
    @Test func aDetailsActionsStayOutOfItsScrollView() async throws {
        let text = Array(repeating: "line", count: 400).joined(separator: "\\n")
        var heights: [CGFloat] = []
        for actions in ["", #","actions":[{"title":"Go","action":{"verb":"callback","id":"go"}}]"#] {
            let detail = try PanelPresentationTests.decode(PanelNode.self, #"{"kind":"detail","title":"T","text":"\#(text)"\#(actions)}"#)
            let stand = try await Stand(#"{"kind":"loading"}"#, width: 500)
            stand.window.contentView = NSHostingView(
                rootView: PanelDetailNode(node: detail, owner: "a", runner: PanelActionRunner(model: stand.model), close: {})
                    .environment(\.panelGeometry, .mac))
            await runMainLoop(for: 0.2)
            heights.append(try #require(stand.views(NSScrollView.self).last).frame.height)
            await stand.close()
        }
        #expect(heights[0] - heights[1] >= 20, "scroll view heights: \(heights)")
    }
}
#endif
