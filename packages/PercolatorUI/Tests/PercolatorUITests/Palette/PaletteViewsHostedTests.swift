#if os(macOS)
import AppKit
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// The shared palette views (#1081) laid out at each geometry. Their ids and clicks: `CommandPaletteUITests`,
/// `PalettePluginsUITests` (Mac app).
@MainActor @Suite(.timeLimit(.minutes(1))) struct PaletteViewsHostedTests {
    @Test func aTouchRowIsAFullTargetAndTallerThanTheMacOne() {
        let row = PaletteRow(item: PaletteItem(id: "r", title: "Open", symbol: "doc", section: "s", actions: []),
                             match: PaletteMatch(tier: .prefix, offsets: [0]))
        func height(_ geometry: PaletteGeometry) -> CGFloat {
            let view = PaletteRowView(row: row, selected: false, showsHost: false, hostName: nil)
                .environment(\.paletteGeometry, geometry)
                .frame(width: 400)
            return NSHostingView(rootView: view).fittingSize.height
        }
        #expect(height(.touch) >= 44)
        #expect(height(.mac) < height(.touch))
        #expect(height(.mac) > 0)
    }

    @Test(arguments: [PaletteGeometry.mac, .touch])
    func aFormWithAChoiceItsProblemAndItsRefusalLaysOutAtEitherGeometry(geometry: PaletteGeometry) async {
        let form = PaletteForm(
            fields: [
                PaletteFormField(id: "where", label: "Workspace", initial: "a",
                                 kind: .choice([.init(id: "a", title: "Same"), .init(id: "b", title: "New worktree")])),
                PaletteFormField(id: "name", label: "Name", initial: "x"),
                PaletteFormField(id: "note", label: "Note", initial: "a\nb", kind: .textarea, help: "Sent first"),
                PaletteFormField(id: "state", label: "State", initial: "all", kind: .menu([.init(id: "all", title: "All")])),
                PaletteFormField(id: "drafts", label: "Drafts", initial: "true", kind: .toggle),
            ],
            submitTitle: "Fork",
            validate: { _ in PaletteFormValidation(problems: ["name": "Taken"]) }
        ) { _ in "Refused" }
        let model = PaletteModel(plugins: [], context: PaletteContext(windowHost: .local, hosts: []),
                                 page: PalettePage(id: "f", title: "Fork", content: .form(form)))
        #expect(model.handle(.enter))
        #expect(await waitFor { model.formError == "Refused" })
        let hosting = NSHostingView(rootView: PaletteFormView(model: model, form: form).environment(\.paletteGeometry, geometry))
        let window = TestWindow(width: 500, height: 300)
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        #expect(hosting.fittingSize.height > 0)
        #expect(model.formValues["where"] == "a")
        #expect(model.formValidation.problems == ["name": "Taken"])
        window.contentView = nil
    }

    /// #1737: the Mac drew every option alike. The control itself must hold the selection, and follow it.
    @Test func aMacChoiceShowsWhichOptionIsSelected() async throws {
        let form = PaletteForm(
            fields: [PaletteFormField(id: "where", label: "Workspace", initial: "a",
                                      kind: .choice([.init(id: "a", title: "Same"), .init(id: "b", title: "New worktree")]))],
            submitTitle: "Fork"
        ) { _ in nil }
        let model = PaletteModel(plugins: [], context: PaletteContext(windowHost: .local, hosts: []),
                                 page: PalettePage(id: "f", title: "Fork", content: .form(form)))
        let hosting = NSHostingView(rootView: PaletteFormView(model: model, form: form).environment(\.paletteGeometry, .mac))
        let window = TestWindow(width: 500, height: 300)
        window.contentView = hosting
        defer { window.contentView = nil }
        hosting.layoutSubtreeIfNeeded()
        func segments(in view: NSView) -> NSSegmentedControl? {
            (view as? NSSegmentedControl) ?? view.subviews.lazy.compactMap { segments(in: $0) }.first
        }
        func selected() -> String? {
            guard let control = segments(in: hosting), control.selectedSegment >= 0 else { return nil }
            return control.label(forSegment: control.selectedSegment)
        }
        #expect(selected() == "Same")
        model.formValues["where"] = "b"
        #expect(await waitFor { selected() == "New worktree" })
        let control = try #require(segments(in: hosting))
        #expect(control.trackingMode == .selectOne)
        #expect(control.frame.width < 400, "as wide as its options, not the form")
    }

    /// #1486: a form taller than the palette scrolls its fields; the submit button stays inside.
    @Test func aLongFormFitsTheHeightItGets() async {
        let fields = (0..<6).map { PaletteFormField(id: "f\($0)", label: "F\($0)", initial: String(repeating: "x\n", count: 8), kind: .textarea) }
        func height(_ fields: [PaletteFormField]) async -> CGFloat {
            let form = PaletteForm(fields: fields, submitTitle: "Open") { _ in nil }
            let model = PaletteModel(plugins: [], context: PaletteContext(windowHost: .local, hosts: []),
                                     page: PalettePage(id: "f", title: "F", content: .form(form)))
            var height: CGFloat = 0
            let view = PaletteFormView(model: model, form: form).environment(\.paletteGeometry, .mac)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
                .frame(width: 500, height: 420, alignment: .top)
            let window = TestWindow(width: 500, height: 420)
            window.contentView = NSHostingView(rootView: view)
            window.show()
            await runMainLoop(for: 0.2)
            window.close()
            return height
        }
        #expect(await height(fields) <= 420)
        let short = await height([PaletteFormField(id: "name", label: "Name")])
        #expect(short > 0 && short < 200, "a short form keeps its own height: \(short)")
    }

    @Test func theResultListLaysOutGroupedOnTouch() {
        let stub = StubPalettePlugin(sections: [PaletteModelTests.commands, PaletteModelTests.sessions])
        stub.instant = [
            PaletteItem(id: "a", title: "Open", section: PaletteModelTests.commands.id,
                        actions: [PaletteAction(id: "go", title: "Go", effect: .enterScope("x"))]),
            PaletteItem(id: "b", title: "Other", section: PaletteModelTests.sessions.id, actions: []),
        ]
        let model = PaletteModel(plugins: [stub], context: PaletteContext(windowHost: .local, hosts: []))
        model.query = "o"
        #expect(model.rows.count == 2)
        #expect(model.sections.count == 2)
        for geometry in [PaletteGeometry.mac, .touch] {
            let hosting = NSHostingView(rootView: PaletteResultsView(model: model).environment(\.paletteGeometry, geometry))
            let window = TestWindow(width: 500, height: 300)
            window.contentView = hosting
            hosting.layoutSubtreeIfNeeded()
            #expect(hosting.bounds.height > 0)
            window.contentView = nil
        }
    }

    @Test func aTranscriptHitRowWithHostAndShortcutLaysOut() {
        let item = PaletteItem(id: "hit", title: "Fix", subtitle: "You · Session", symbol: "text.bubble", section: "s",
                               host: .local, shortcut: "⇧⌘N", actions: [],
                               snippet: PaletteSnippet(text: "fix the bug", matches: [HistorySearchMatch(start: 8, length: 3)]))
        let row = PaletteRow(item: item, match: PaletteMatch(tier: .all, offsets: []))
        for geometry in [PaletteGeometry.mac, .touch] {
            let view = PaletteRowView(row: row, selected: true, showsHost: true, hostName: "This Mac")
                .environment(\.paletteGeometry, geometry)
                .frame(width: 400)
            #expect(NSHostingView(rootView: view).fittingSize.height > 0)
        }
    }

    @Test func aCheckedRowSaysItIsTheCurrentOneBeforeItsShortcut() {
        func value(checked: Bool, shortcut: String?) -> String {
            PaletteRowText.accessibilityValue(
                PaletteItem(id: "r", title: "Opus", section: "s", shortcut: shortcut, actions: [], isChecked: checked))
        }
        #expect(value(checked: true, shortcut: nil) == "Current")
        #expect(value(checked: true, shortcut: "⌘N") == "Current, ⌘N")
        #expect(value(checked: false, shortcut: "⌘N") == "⌘N")
        #expect(value(checked: false, shortcut: nil).isEmpty)
    }

    /// The row draws `isChecked` (#1327).
    @Test(arguments: [PaletteGeometry.mac, .touch])
    func aCheckedRowDrawsItsCheck(geometry: PaletteGeometry) {
        func width(checked: Bool) -> CGFloat {
            let item = PaletteItem(id: "r", title: "Opus", section: "s", actions: [], isChecked: checked)
            let view = PaletteRowView(row: PaletteRow(item: item, match: PaletteMatch(tier: .all, offsets: [])),
                                      selected: false, showsHost: false, hostName: nil)
                .environment(\.paletteGeometry, geometry)
            return NSHostingView(rootView: view).fittingSize.width
        }
        #expect(width(checked: true) > width(checked: false))
    }

    @Test func anEmptyListSaysWhetherToTypeOrThatNothingMatched() {
        let model = PaletteModel(plugins: [], context: PaletteContext(windowHost: .local, hosts: []))
        for query in ["", "zzz"] {
            model.query = query
            #expect(model.rows.isEmpty)
            let hosting = NSHostingView(rootView: PaletteResultsView(model: model))
            let window = TestWindow(width: 500, height: 300)
            window.contentView = hosting
            hosting.layoutSubtreeIfNeeded()
            #expect(hosting.bounds.height > 0)
            window.contentView = nil
        }
    }
}
#endif
