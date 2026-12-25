import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorClient

/// #1569: when a settings form asks a panel's program for its props' choices, and which answer counts.
@MainActor @Suite(.timeLimit(.minutes(1))) struct PanelPropChoicesModelTests {
    /// The program: each question waits until the test answers it.
    @MainActor final class Program {
        struct Question {
            var panel: String
            var prop: String
            var values: [String: JSONValue]
            var ask: PanelChoicesAsk
            var answer: CheckedContinuation<PanelChoices, any Error>
        }

        var asked: [Question] = []

        func ask(_ panel: String, _ prop: String, _ values: [String: JSONValue], _ ask: PanelChoicesAsk) async throws -> PanelChoices {
            try await withCheckedThrowingContinuation { asked.append(Question(panel: panel, prop: prop, values: values, ask: ask, answer: $0)) }
        }

        func answer(_ index: Int, _ values: String...) {
            asked[index].answer.resume(returning: PanelChoices(options: values.map { PanelOption(value: $0, title: $0.uppercased()) }))
        }
    }

    private func info(needsApproval: Bool = false) -> PanelInfo {
        PanelInfo(name: "board", source: .host, folder: "/p/board", needsApproval: needsApproval, propFields: [
            PanelProp(name: "project", defaultValue: .string(""), choices: PanelPropChoices()),
            PanelProp(name: "prompt", defaultValue: .string("Fix")),
            PanelProp(name: "view", defaultValue: .string(""), choices: PanelPropChoices(dependsOn: ["project"])),
        ])
    }

    private func rows(_ saved: [String: JSONValue] = [:], of info: PanelInfo? = nil) -> [PanelSettingsPresentation.PropRow] {
        var host = HostSettings(autoName: .init(enabled: true, model: []), xcslotShims: true)
        host.panelProps = ["board": saved]
        return PanelSettingsPresentation.propRows(info ?? self.info(), scope: .host, settings: PanelSettingsValues(host: host))
    }

    private func values(_ state: PanelPropChoicesModel.State?) -> [String]? {
        guard case .loaded(let options)? = state else { return nil }
        return options.map(\.value)
    }

    private func isLoading(_ state: PanelPropChoicesModel.State?) -> Bool {
        if case .loading? = state { true } else { false }
    }

    @Test func aShownFormAsksOnceForEachPropWithChoicesAndTheFormsValues() async {
        let program = Program()
        let model = PanelPropChoicesModel(ask: program.ask)
        model.update(info(), rows: rows(["prompt": .string("Do")]))
        model.update(info(), rows: rows(["prompt": .string("Do")]))
        await waitUntil { program.asked.count == 2 }
        #expect(program.asked.map(\.prop) == ["project", "view"] && program.asked.allSatisfy { $0.panel == "board" })
        #expect(program.asked[0].values == ["project": .string(""), "prompt": .string("Do"), "view": .string("")])
        #expect(isLoading(model.states["project"]) && isLoading(model.states["view"]) && model.states["prompt"] == nil)
        program.answer(0, "p1")
        program.answer(1)
        await waitUntil { values(model.states["project"]) == ["p1"] && values(model.states["view"]) == [] }
    }

    @Test func onlyAValueAPropDependsOnReloadsItAndTheOlderAnswerIsDropped() async {
        let program = Program()
        let model = PanelPropChoicesModel(ask: program.ask)
        model.update(info(), rows: rows())
        await waitUntil { program.asked.count == 2 }
        // Its own value and another prop's change nothing.
        model.update(info(), rows: rows(["prompt": .string("Do"), "view": .string("v")]))
        #expect(isLoading(model.states["view"]))
        model.update(info(), rows: rows(["project": .string("p2")]))
        await waitUntil { program.asked.count == 3 }
        #expect(program.asked[2].prop == "view" && program.asked[2].values["project"] == .string("p2"))
        program.answer(2, "new")
        await waitUntil { values(model.states["view"]) == ["new"] }
        program.answer(1, "old")
        program.answer(0, "p2")
        await waitUntil { values(model.states["project"]) == ["p2"] }
        #expect(values(model.states["view"]) == ["new"], "an older answer replaced a newer one")
        #expect(program.asked.count == 3)
    }

    @Test func choicesOfTheOldValueGoAsSoonAsItChanges() async {
        let program = Program()
        let model = PanelPropChoicesModel(ask: program.ask)
        model.update(info(), rows: rows())
        await waitUntil { program.asked.count == 2 }
        program.answer(0, "p1")
        program.answer(1, "v1")
        await waitUntil { values(model.states["view"]) == ["v1"] }
        model.update(info(), rows: rows(["project": .string("p1")]))
        #expect(isLoading(model.states["view"]) && values(model.states["project"]) == ["p1"])
        await waitUntil { program.asked.count == 3 }
        program.answer(2)
    }

    @Test func aFailureIsKeptUntilRetryAsksAgainWithTheNewestValues() async throws {
        let program = Program()
        let model = PanelPropChoicesModel(ask: program.ask)
        model.update(info(), rows: rows())
        await waitUntil { program.asked.count == 2 }
        let error = PanelRunError(message: "The panel exited with status 4", stderr: "sign in", exitCode: 4, at: Date(timeIntervalSince1970: 0))
        program.asked[0].answer.resume(returning: PanelChoices(error: error))
        program.asked[1].answer.resume(throwing: ProtocolError(code: .internalError, message: "no"))
        await waitUntil {
            guard case .failed(.run(error))? = model.states["project"], case .failed(.request)? = model.states["view"] else { return false }
            return true
        }
        model.update(info(), rows: rows(["prompt": .string("Do")]))
        try #require(program.asked.count == 2, "a failure isn't asked again on its own")
        model.retry("project")
        #expect(isLoading(model.states["project"]))
        await waitUntil { program.asked.count == 3 }
        #expect(program.asked[2].values["prompt"] == .string("Do"))
        program.asked[2].answer.resume(returning: PanelChoices(approval: PanelApproval(panel: "board", path: "/p", hash: "h")))
        await waitUntil { if case .failed(.needsApproval)? = model.states["project"] { true } else { false } }
        // An answer with nothing in it is a failure too, not an empty list.
        model.retry("view")
        await waitUntil { program.asked.count == 4 }
        program.asked[3].answer.resume(returning: PanelChoices())
        await waitUntil { if case .failed(.request)? = model.states["view"] { true } else { false } }
        model.retry("prompt")
        #expect(model.states["prompt"] == nil, "a prop without choices is never asked")
    }

    @Test func aPanelThatWaitsForApprovalOrDoesntLoadIsNeverAsked() async {
        let program = Program()
        let model = PanelPropChoicesModel(ask: program.ask)
        model.update(info(needsApproval: true), rows: rows())
        var broken = info()
        broken.error = "bad"
        model.update(broken, rows: rows())
        #expect(model.states.isEmpty)
        model.update(info(), rows: rows())
        await waitUntil { program.asked.count == 2 }
        // Approval lost meanwhile: what is on its way no longer counts.
        model.update(info(needsApproval: true), rows: rows())
        #expect(model.states.isEmpty)
        program.answer(0, "p1")
        program.answer(1, "v1")
        #expect(await staysFalse(for: .milliseconds(100)) { !model.states.isEmpty })
    }

    @Test func anOlderDaemonsRefusalLeavesThePlainField() async {
        let program = Program()
        let model = PanelPropChoicesModel(ask: program.ask)
        model.update(info(), rows: rows())
        await waitUntil { program.asked.count == 2 }
        for question in program.asked { question.answer.resume(throwing: ProtocolError(code: .unsupported, message: "old")) }
        await waitUntil { model.states.isEmpty }
        model.update(info(), rows: rows())
        #expect(model.states.isEmpty && program.asked.count == 2)
    }

    /// Customized or reset to bundled: the same name runs another program.
    @Test func anotherProgramUnderTheSameNameIsAsked() async {
        let program = Program()
        let model = PanelPropChoicesModel(ask: program.ask)
        model.update(info(), rows: rows())
        await waitUntil { program.asked.count == 2 }
        program.answer(0, "p1")
        program.answer(1, "v1")
        await waitUntil { values(model.states["project"]) == ["p1"] && values(model.states["view"]) == ["v1"] }
        var bundled = info()
        (bundled.source, bundled.folder) = (.bundled, "/b/board")
        model.update(bundled, rows: rows())
        #expect(isLoading(model.states["project"]) && isLoading(model.states["view"]))
        await waitUntil { program.asked.count == 4 }
        // One form, its questions numbered per prop: the daemon ends the older run.
        #expect(Set(program.asked.map(\.ask.form)).count == 1 && program.asked.map(\.ask.number) == [1, 1, 2, 2])
        program.answer(2)
        program.answer(3)
    }

    @Test func aPropThatNoLongerListsChoicesIsAPlainFieldAgain() async {
        let program = Program()
        let model = PanelPropChoicesModel(ask: program.ask)
        model.update(info(), rows: rows())
        await waitUntil { program.asked.count == 2 }
        program.answer(0, "p1")
        program.answer(1, "v1")
        await waitUntil { values(model.states["view"]) == ["v1"] }
        var plain = info()
        plain.propFields = plain.propFields?.map { PanelProp(name: $0.name, defaultValue: $0.defaultValue) }
        model.update(plain, rows: rows(of: plain))
        #expect(model.states.isEmpty)
    }

    /// A panel edited while its page is open: the page lists again, so it shows the approval.
    @Test func aPageListsAgainWhenThePanelTurnsOutToWaitForApproval() async throws {
        var reads = 0
        let waits = PanelApproval(panel: "board", path: "/p", hash: "h")
        let model = PanelSettingsModel(
            scope: .host, catalog: { [self] in
                reads += 1
                return [info(needsApproval: reads > 1)]
            }, approve: { _, _ in }, setSetting: { _, _, _, _ in }, choices: { _, _, _, _ in PanelChoices(approval: waits) })
        let ask = PanelChoicesAsk(form: "f", number: 1)
        // A tab's sheet never listed: nothing to list again.
        #expect(try await model.askChoices("board", "view", [:], ask).approval == waits && reads == 0)
        await model.load()
        #expect(model.panel(named: "board")?.needsApproval == false)
        #expect(try await model.askChoices("board", "view", [:], ask).approval == waits)
        #expect(reads == 2 && model.panel(named: "board")?.needsApproval == true)
    }

    @Test func aFormThatGoesAwayIsNotKeptByAQuestionOnItsWay() async {
        let program = Program()
        weak var gone: PanelPropChoicesModel?
        do {
            let model = PanelPropChoicesModel(ask: program.ask)
            gone = model
            model.update(info(), rows: rows())
            await waitUntil { program.asked.count == 2 }
        }
        #expect(gone == nil)
        program.answer(0, "p1")
        program.answer(1, "v1")
    }

    /// Each form asks where its panel runs: a tab's sheet in the session, a project's page in the project, the host's alone.
    @Test func eachScopeAsksInItsOwnPlace() async throws {
        let project = Fixtures.project()
        let session = Fixtures.session("main", in: project)
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [project], sessions: [session])) { request in
            if case .panelChoices = request { .panelChoices(PanelChoices(options: [])) } else { .accepted }
        }
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper, joinsTopics: true)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        let models = [
            PanelSettingsModel(store: store, scope: .host), PanelSettingsModel(store: store, scope: .hostPanel(in: project.id)),
            PanelSettingsModel(store: store, scope: .hostPanel(in: project.id), session: session.id),
        ]
        let ask = PanelChoicesAsk(form: "f", number: 1)
        for model in models { #expect(try await model.askChoices("board", "view", ["a": .string("b")], ask).options == []) }
        #expect(link.intents.compactMap { if case .panelChoices(let params) = $0 { params } else { nil } } == [
            PanelChoicesParams(panel: "board", prop: "view", values: ["a": .string("b")], ask: ask),
            PanelChoicesParams(projectID: project.id, panel: "board", prop: "view", values: ["a": .string("b")], ask: ask),
            PanelChoicesParams(sessionID: session.id, panel: "board", prop: "view", values: ["a": .string("b")], ask: ask),
        ])
        await store.stop()
    }
}
