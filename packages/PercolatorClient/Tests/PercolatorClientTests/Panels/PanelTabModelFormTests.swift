import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// `PanelTabModel`'s forms (#1420, ADR 0050): values typed here until a submit, required fields, submitting, field errors
/// the program prints back, cancel, and forms a button opens in a sheet.
@MainActor @Suite(.timeLimit(.minutes(1))) struct PanelTabModelFormTests {
    typealias FakeSource = PanelTabModelTests.FakeSource

    /// A form `f` with a required text `name`, a textarea `notes`, a toggle `draft`, a date `due`, and an unknown field.
    static func formTree(name: String = #""value":"tree""#, nameError: String? = nil, extra: String = "", toolbar: String = "[]") throws -> PanelTree {
        let error = nameError.map { #","error":"\#($0)""# } ?? ""
        return try PanelTabModelTests.tree(#"""
        {"panelAPI":1,"toolbar":\#(toolbar),"body":{"kind":"form","id":"f","title":"New","fields":[
          {"kind":"text","id":"name","label":"Name","required":true,\#(name)\#(error)},
          {"kind":"textarea","id":"notes","label":"Notes"},
          {"kind":"toggle","id":"draft","label":"Draft","value":true},
          {"kind":"date","id":"due","label":"Due"},
          {"kind":"color","id":"tint","label":"Tint"}\#(extra)],
         "submit":{"title":"Create","action":{"verb":"callback","id":"create"}},"cancel":{"title":"Clear"}}}
        """#)
    }

    /// A toolbar button `new` that opens form `s` (required `title`) in a sheet; the body is a loading node.
    static func sheetTree(titleError: String? = nil) throws -> PanelTree {
        let error = titleError.map { #","error":"\#($0)""# } ?? ""
        return try PanelTabModelTests.tree(#"""
        {"panelAPI":1,"toolbar":[{"kind":"button","id":"new","title":"New","form":{"id":"s","title":"New","fields":[
          {"kind":"text","id":"title","label":"Title","required":true\#(error)}],
          "submit":{"title":"Create","action":{"verb":"callback","id":"make"}}}}],
         "body":{"kind":"loading"}}
        """#)
    }

    private func started(_ source: FakeSource) async -> PanelTabModel {
        let model = PanelTabModel(key: PanelTabModelTests.key, source: source, clock: ManualClock())
        model.start()
        await waitUntil { model.phase != .loading }
        return model
    }

    private func form(_ model: PanelTabModel) throws -> PanelForm {
        guard case .form(let form)? = model.tree?.body else { throw PanelFormTestError.noForm }
        return form
    }

    private func input(_ form: PanelForm, _ id: String) throws -> PanelInput {
        let input = form.fields.lazy.compactMap { field -> PanelInput? in
            if case .input(let input) = field, input.id == id { return input }
            return nil
        }.first
        return try #require(input)
    }

    enum PanelFormTestError: Error { case noForm }

    @Test func aTypedValueShowsOverTheTreesAndSurvivesARedrawWhileItsFieldStays() async throws {
        let source = FakeSource()
        source.answer = .success(PanelTabModelTests.view(try Self.formTree()))
        let model = await started(source)
        var form = try form(model)
        #expect(model.formValue(try input(form, "name"), in: form) == .string("tree"))
        model.setFormValue(.string("typed"), for: try input(form, "name"), in: form)
        model.setFormValue(.string("n"), for: try input(form, "notes"), in: form)
        #expect(model.formValue(try input(form, "name"), in: form) == .string("typed"))
        // A redraw keeping `name` keeps its typed value; `notes` is gone, so is its edit.
        let redrawn = try PanelTabModelTests.tree(#"""
        {"panelAPI":1,"body":{"kind":"form","id":"f","fields":[{"kind":"text","id":"name","label":"Name","value":"newer"},
          {"kind":"text","id":"other","label":"Other"}],"submit":{"title":"Go","action":{"verb":"callback","id":"create"}}}}
        """#)
        source.emit(PanelTabModelTests.view(redrawn, at: 2))
        await waitUntil { (try? self.form(model).fields.count) == 2 }
        form = try self.form(model)
        #expect(model.formValue(try input(form, "name"), in: form) == .string("typed"))
        // The field comes back: the tree's value, not the dropped edit.
        source.emit(PanelTabModelTests.view(try Self.formTree(), at: 3))
        await waitUntil { (try? self.form(model).fields.count) == 5 }
        form = try self.form(model)
        #expect(model.formValue(try input(form, "notes"), in: form) == nil)
        #expect(model.formValue(try input(form, "name"), in: form) == .string("typed"))
        await model.stop()
    }

    @Test func aFormThatLeavesTheTreeDropsItsValuesUnlessItsSubmitIsRunning() async throws {
        let source = FakeSource()
        source.answer = .success(PanelTabModelTests.view(try Self.formTree()))
        let model = await started(source)
        let form = try form(model)
        let name = try input(form, "name")
        model.setFormValue(.string("typed"), for: name, in: form)
        let loading = try PanelTabModelTests.tree(#"{"panelAPI":1,"body":{"kind":"loading"}}"#)
        source.emit(PanelTabModelTests.view(loading, at: 2))
        await waitUntil { model.view?.updatedAt == Date(timeIntervalSince1970: 2) }
        #expect(model.formValue(name, in: form) == .string("tree"))
        // While its submit runs, a redraw without it keeps the values the submit sent.
        source.emit(PanelTabModelTests.view(try Self.formTree(), at: 3))
        await waitUntil { model.view?.updatedAt == Date(timeIntervalSince1970: 3) }
        model.setFormValue(.string("typed"), for: name, in: form)
        source.holdsActs = true
        model.submit(form)
        await waitUntil { source.acts.count == 1 }
        source.emit(PanelTabModelTests.view(loading, at: 4))
        await waitUntil { model.view?.updatedAt == Date(timeIntervalSince1970: 4) }
        #expect(model.formValue(name, in: form) == .string("typed"))
        source.resumeActs()
        await waitUntil { !model.isSubmitting(form) }
        await model.stop()
    }

    @Test func submitWaitsForEveryRequiredFieldAndHonoursADisabledSubmit() async throws {
        let source = FakeSource()
        source.answer = .success(PanelTabModelTests.view(try Self.formTree(name: #""value":"  ""#)))
        let model = await started(source)
        let form = try form(model)
        #expect(!model.canSubmit(form))
        model.submit(form)
        #expect(source.acts.isEmpty && !model.hasActInFlight)
        model.setFormValue(.string("x"), for: try input(form, "name"), in: form)
        #expect(model.canSubmit(form))
        var disabled = form
        disabled.submit.disabled = true
        #expect(!model.canSubmit(disabled))
        await model.stop()
    }

    @Test func aRequiredDateNeedsAValueAndAClearedOneIsSentAsNull() async throws {
        let source = FakeSource()
        source.answer = .success(PanelTabModelTests.view(try Self.formTree(
            extra: #",{"kind":"date","id":"when","label":"When","required":true,"value":"2026-12-16"}"#)))
        let model = await started(source)
        let form = try form(model)
        let when = try input(form, "when")
        #expect(model.canSubmit(form))
        model.setFormValue(nil, for: when, in: form)
        #expect(model.formValue(when, in: form) == nil)
        #expect(!model.canSubmit(form))
        model.setFormValue(.string("2026-12-17"), for: when, in: form)
        model.setFormValue(nil, for: try input(form, "due"), in: form)
        model.submit(form)
        await waitUntil { source.acts.count == 1 }
        guard case .submit(_, _, let values) = source.acts.first else { Issue.record("sent \(source.acts)"); return }
        #expect(values["when"] == .string("2026-12-17") && values["due"] == .null)
        await model.stop()
    }

    @Test func submitSendsEveryKnownFieldAndIsBusyUntilItAnswers() async throws {
        let source = FakeSource()
        source.answer = .success(PanelTabModelTests.view(try Self.formTree()))
        let model = await started(source)
        let form = try form(model)
        model.setFormValue(.bool(false), for: try input(form, "draft"), in: form)
        source.holdsActs = true
        model.submit(form)
        await waitUntil { source.acts.count == 1 }
        #expect(model.isSubmitting(form) && !model.canSubmit(form))
        model.submit(form)
        model.cancel(form)
        #expect(source.acts.count == 1)
        #expect(model.formValue(try input(form, "draft"), in: form) == .bool(false))
        #expect(source.acts == [.submit(form: "f", action: PanelVerb(verb: "callback", arguments: ["id": .string("create")]), values: [
            "name": .string("tree"), "notes": .string(""), "draft": .bool(false), "due": .null,
        ])])
        source.resumeActs()
        await waitUntil { !model.isSubmitting(form) }
        await model.stop()
    }

    @Test func aRefusedSubmitKeepsTheValuesAndShowsTheNotice() async throws {
        let source = FakeSource()
        source.answer = .success(PanelTabModelTests.view(try Self.formTree()))
        let model = await started(source)
        let form = try form(model)
        model.setFormValue(.string("typed"), for: try input(form, "name"), in: form)
        source.actResult = .failure(ProtocolError(code: .unsupported, message: "Can't yet"))
        model.submit(form)
        await waitUntil { !model.isSubmitting(form) && source.acts.count == 1 }
        #expect(model.actionError == "Can't yet")
        #expect(model.formValue(try input(form, "name"), in: form) == .string("typed"))
        #expect(model.fieldFocus == nil)
        await model.stop()
    }

    @Test func fieldErrorsPrintedBackKeepTheValuesAndFocusTheFirstErroredField() async throws {
        let source = FakeSource()
        source.answer = .success(PanelTabModelTests.view(try Self.formTree()))
        let model = await started(source)
        let form = try form(model)
        model.setFormValue(.string("bad name"), for: try input(form, "name"), in: form)
        model.submit(form)
        await waitUntil { !model.isSubmitting(form) && source.acts.count == 1 }
        source.emit(PanelTabModelTests.view(try Self.formTree(nameError: "Taken"), at: 2))
        await waitUntil { model.fieldFocus != nil }
        #expect(model.fieldFocus?.form.id == "f" && model.fieldFocus?.field == "name")
        let after = try self.form(model)
        #expect(model.formValue(try input(after, "name"), in: after) == .string("bad name"))
        // A later redraw without a submit doesn't move focus again.
        let request = model.fieldFocus?.request
        source.emit(PanelTabModelTests.view(try Self.formTree(nameError: "Taken"), at: 3))
        await waitUntil { model.view?.updatedAt == Date(timeIntervalSince1970: 3) }
        #expect(model.fieldFocus?.request == request)
        await model.stop()
    }

    @Test func aCleanTreeAfterASubmitClearsTheValues() async throws {
        let source = FakeSource()
        source.answer = .success(PanelTabModelTests.view(try Self.formTree()))
        let model = await started(source)
        let form = try form(model)
        model.setFormValue(.string("typed"), for: try input(form, "name"), in: form)
        model.submit(form)
        await waitUntil { !model.isSubmitting(form) && source.acts.count == 1 }
        source.emit(PanelTabModelTests.view(try Self.formTree(name: #""value":"""#), at: 2))
        await waitUntil { model.view?.updatedAt == Date(timeIntervalSince1970: 2) }
        let after = try self.form(model)
        #expect(model.formValue(try input(after, "name"), in: after) == .string(""))
        #expect(model.fieldFocus == nil)
        await model.stop()
    }

    @Test func aRunThatFailsAfterASubmitKeepsTheValues() async throws {
        let source = FakeSource()
        let tree = try Self.formTree()
        source.answer = .success(PanelTabModelTests.view(tree))
        let model = await started(source)
        let form = try form(model)
        model.setFormValue(.string("typed"), for: try input(form, "name"), in: form)
        model.submit(form)
        await waitUntil { !model.isSubmitting(form) && source.acts.count == 1 }
        source.emit(PanelTabModelTests.view(tree, running: true))
        var failed = PanelTabModelTests.view(tree)
        failed.error = PanelRunError(message: "exit 1", at: Date(timeIntervalSince1970: 1))
        source.emit(failed)
        await waitUntil { model.view?.error != nil }
        #expect(model.formValue(try input(form, "name"), in: form) == .string("typed"))
        await model.stop()
    }

    @Test func cancelRestoresTheTreesValues() async throws {
        let source = FakeSource()
        source.answer = .success(PanelTabModelTests.view(try Self.formTree()))
        let model = await started(source)
        let form = try form(model)
        model.setFormValue(.string("typed"), for: try input(form, "name"), in: form)
        model.cancel(form)
        #expect(model.formValue(try input(form, "name"), in: form) == .string("tree"))
        await model.stop()
    }

    @Test func aButtonWithAFormOpensItInASheetWithoutRunningAnything() async throws {
        let source = FakeSource()
        source.answer = .success(PanelTabModelTests.view(try Self.sheetTree()))
        let model = await started(source)
        guard case .button(let button)? = model.tree?.toolbar?.first else { Issue.record("no button"); return }
        model.run(button, id: "panel-toolbar-new", rows: nil)
        #expect(model.sheet?.id == "s" && source.acts.isEmpty)
        let sheet = try #require(model.sheet)
        model.setFormValue(.string("typed"), for: try input(sheet, "title"), in: sheet)
        model.cancel(sheet)
        #expect(model.sheet == nil)
        // Opened again: fresh values.
        model.run(button, id: "panel-toolbar-new", rows: nil)
        #expect(model.formValue(try input(sheet, "title"), in: sheet) == nil)
        await model.stop()
    }

    @Test func aSheetStaysOpenWithTheProgramsErrorsAndClosesOnACleanTree() async throws {
        let source = FakeSource()
        source.answer = .success(PanelTabModelTests.view(try Self.sheetTree()))
        let model = await started(source)
        guard case .button(let button)? = model.tree?.toolbar?.first else { Issue.record("no button"); return }
        model.run(button, id: "panel-toolbar-new", rows: nil)
        var sheet = try #require(model.sheet)
        model.setFormValue(.string("dup"), for: try input(sheet, "title"), in: sheet)
        model.submit(sheet)
        await waitUntil { !model.isSubmitting(sheet) && source.acts.count == 1 }
        #expect(source.acts == [.submit(form: "s", action: PanelVerb(verb: "callback", arguments: ["id": .string("make")]), values: ["title": .string("dup")])])
        source.emit(PanelTabModelTests.view(try Self.sheetTree(titleError: "Exists"), at: 2))
        await waitUntil { model.fieldFocus != nil }
        sheet = try #require(model.sheet)
        #expect(try input(sheet, "title").error == "Exists")
        #expect(model.formValue(try input(sheet, "title"), in: sheet) == .string("dup"))
        model.setFormValue(.string("fresh"), for: try input(sheet, "title"), in: sheet)
        model.submit(sheet)
        await waitUntil { !model.isSubmitting(sheet) && source.acts.count == 2 }
        source.emit(PanelTabModelTests.view(try Self.sheetTree(), at: 3))
        await waitUntil { model.sheet == nil }
        #expect(model.formValue(try input(sheet, "title"), in: sheet) == nil)
        await model.stop()
    }

    /// Rows a and b each have a Rename button opening form `rename`; only its submit's `row` tells them apart.
    static func renameRowsTree(at seconds: TimeInterval = 1) throws -> PanelView {
        func row(_ id: String) -> String {
            #"""
            {"id":"\#(id)","title":"\#(id)","actions":[{"title":"Rename","form":{"id":"rename","fields":[
              {"kind":"text","id":"title","label":"Title","value":"\#(id)"}],
              "submit":{"title":"Save","action":{"verb":"callback","id":"rename","row":"\#(id)"}}}}]}
            """#
        }
        let tree = try PanelTabModelTests.tree(#"""
        {"panelAPI":1,"body":{"kind":"list","sections":[{"id":"s","rows":[\#(row("a")),\#(row("b"))]}]}}
        """#)
        return PanelTabModelTests.view(tree, at: seconds)
    }

    @Test func rowsSharingAFormIDKeepTheirOwnSheetAndValues() async throws {
        let source = FakeSource()
        source.answer = .success(try Self.renameRowsTree())
        let model = await started(source)
        guard case .list(let list)? = model.tree?.body else { Issue.record("no list"); return }
        let rows = list.sections.flatMap(\.rows)
        let renameA = try #require(rows[0].actions?.first?.form)
        let renameB = try #require(rows[1].actions?.first)
        model.setFormValue(.string("typed a"), for: try input(renameA, "title"), in: renameA)
        model.run(renameB, id: "panel-row-b-0", rows: ["b"])
        var sheet = try #require(model.sheet)
        #expect(model.formValue(try input(sheet, "title"), in: sheet) == .string("b"))
        source.emit(try Self.renameRowsTree(at: 2))
        await waitUntil { model.view?.updatedAt == Date(timeIntervalSince1970: 2) }
        sheet = try #require(model.sheet)
        #expect(sheet.submit.action?.arguments["row"] == .string("b"))
        model.setFormValue(.string("typed b"), for: try input(sheet, "title"), in: sheet)
        #expect(model.formValue(try input(renameA, "title"), in: renameA) == .string("typed a"))
        model.submit(sheet)
        await waitUntil { source.acts.count == 1 }
        guard case .submit(_, let action, let values) = source.acts.first else { Issue.record("sent \(source.acts)"); return }
        #expect(action.arguments["row"] == .string("b") && values["title"] == .string("typed b"))
        await model.stop()
    }

    @Test func aSubmitAnsweredAfterItsCleanTreeStillSettles() async throws {
        let source = FakeSource()
        source.answer = .success(PanelTabModelTests.view(try Self.sheetTree()))
        let model = await started(source)
        guard case .button(let button)? = model.tree?.toolbar?.first else { Issue.record("no button"); return }
        model.run(button, id: "panel-toolbar-new", rows: nil)
        let sheet = try #require(model.sheet)
        model.setFormValue(.string("new"), for: try input(sheet, "title"), in: sheet)
        source.holdsActs = true
        model.submit(sheet)
        await waitUntil { source.acts.count == 1 }
        // The run's events overtake the act's answer.
        source.emit(PanelTabModelTests.view(try Self.sheetTree(), at: 2, running: true))
        source.emit(PanelTabModelTests.view(try Self.sheetTree(), at: 2))
        await waitUntil { model.view?.updatedAt == Date(timeIntervalSince1970: 2) && model.view?.running == false }
        #expect(model.sheet != nil)
        source.resumeActs()
        await waitUntil { model.sheet == nil }
        #expect(model.formValue(try input(sheet, "title"), in: sheet) == nil)
        await model.stop()
    }

    @Test func aDateThatDoesntReadCountsAsEmpty() async throws {
        let source = FakeSource()
        source.answer = .success(PanelTabModelTests.view(try Self.formTree(extra: #"""
            ,{"kind":"date","id":"when","label":"When","required":true,"value":"soon"},
            {"kind":"date","id":"at","label":"At","time":true,"required":true,"value":"2026-12-18"},
            {"kind":"date","id":"later","label":"Later","value":"someday"}
            """#)))
        let model = await started(source)
        let form = try form(model)
        #expect(!model.canSubmit(form), "`when` doesn't read as a date")
        model.setFormValue(.string("2026-12-17"), for: try input(form, "when"), in: form)
        #expect(model.canSubmit(form), "a date-only value reads in a date-and-time field")
        model.submit(form)
        await waitUntil { source.acts.count == 1 }
        guard case .submit(_, _, let values) = source.acts.first else { Issue.record("sent \(source.acts)"); return }
        #expect(values["at"] == .string("2026-12-18") && values["later"] == .null)
        await model.stop()
    }

    @Test func aDisabledSheetButtonDoesntOpen() async throws {
        let source = FakeSource()
        source.answer = .success(PanelTabModelTests.view(try Self.sheetTree()))
        let model = await started(source)
        guard case .button(var button)? = model.tree?.toolbar?.first else { Issue.record("no button"); return }
        button.disabled = true
        model.run(button, id: "panel-toolbar-new", rows: nil)
        #expect(model.sheet == nil)
        await model.stop()
    }
}
