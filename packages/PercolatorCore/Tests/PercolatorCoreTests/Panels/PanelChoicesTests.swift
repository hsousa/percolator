import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// Prop choices the panel's program supplies (#1569): `panel.choices` runs it once with a `choices` event and the form's values,
/// in the session, the project or the host alone, under a tab run's trust and limits, and touches no tab.
@Suite(.timeLimit(.minutes(1))) struct PanelChoicesTests {
    typealias Rig = PanelServiceTests.Rig
    static let manifest = #"""
        {"panelAPI":1,"capabilities":[],"title":"Board","run":"./run","context":["sessions","tabs"],
         "props":{"project":{"default":"","choices":true},"view":{"default":"","choices":{"dependsOn":["project"]}},"limit":10}}
        """#
    static let printed = #"{"panelAPI":1,"options":[{"value":"v1","title":" Backlog ","symbol":"tray"},{"value":"","title":"None"}]}"#
    static let options = [PanelOption(value: "v1", title: "Backlog", symbol: "tray"), PanelOption(value: "", title: "None")]

    private func rig(at folder: (Rig) -> URL = \.hostFolder, _ out: String = printed) async throws -> Rig {
        let rig = try await Rig.make()
        try PanelFake.install(at: folder(rig), manifest: Self.manifest)
        try rig.write(out, "out.json")
        return rig
    }

    private func ask(_ rig: Rig, _ params: PanelChoicesParams) async throws -> PanelChoices {
        let response = await rig.handler.handle(.panelChoices(params))
        guard case .panelChoices(let choices) = response else { throw PanelServiceTests.Unexpected(response: response) }
        return choices
    }

    private func inSession(_ rig: Rig, prop: String = "view", values: [String: JSONValue]? = nil) -> PanelChoicesParams {
        PanelChoicesParams(sessionID: rig.session.id, panel: "prs", prop: prop, values: values)
    }

    private func seen(_ rig: Rig) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: rig.data.appending(path: "seen.json")))
    }

    private func environment(_ rig: Rig) throws -> [String] {
        try String(contentsOf: rig.data.appending(path: "seen.env"), encoding: .utf8).split(separator: "\n")
            .compactMap { $0.split(separator: "=").first.map(String.init) }
    }

    private func folder(_ rig: Rig) throws -> String {
        let path = try String(contentsOf: rig.data.appending(path: "seen.cwd"), encoding: .utf8).trimmingCharacters(in: .newlines)
        return URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    }

    private func code(_ response: Response) -> ProtocolError.Code? {
        guard case .failure(let error) = response else { return nil }
        return error.code
    }

    @Test func theProgramGetsTheEventAndTheFormsValuesAndNoTabOrLastRunChanges() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        let choices = try await ask(rig, inSession(rig, values: ["project": .string("P1"), "limit": .string("many"), "gone": .bool(true)]))
        #expect(choices == PanelChoices(options: Self.options))
        let input = try seen(rig)
        #expect(input["event"] == .object(["kind": .string("choices"), "prop": .string("view")]))
        // A value that doesn't fit is the default, one of no prop is left out.
        #expect(input["props"] == .object(["project": .string("P1"), "view": .string(""), "limit": .number(10)]))
        #expect(input["context"]?["session"]?["id"] == .string(rig.session.id.description))
        #expect(input["context"]?["sessions"] != nil && input["context"]?["tabs"] != nil)
        #expect(await rig.f.store.session(rig.session.id)?.panelTabs == nil)
        #expect(await rig.panels.lastRunCount == 0)
        #expect(PanelFake.runs(in: rig.data) == 1)
    }

    @Test func aProjectsPageRunsInItsRootCheckoutWithoutASession() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        let choices = try await ask(rig, PanelChoicesParams(projectID: rig.session.projectID, panel: "prs", prop: "project"))
        #expect(choices.options == Self.options)
        let context = try #require(try seen(rig)["context"])
        #expect(context["project"]?["id"] == .string(rig.session.projectID.description) && context["path"] == .string(rig.f.repo.path))
        #expect(context["session"] == nil && context["tabs"] == nil && context["sessions"] != nil)
        let names = try environment(rig)
        #expect(names.contains("PERCOLATOR_PROJECT_ID") && names.contains("PERCOLATOR_PATH") && !names.contains("PERCOLATOR_SESSION_ID"))
        #expect(try folder(rig) == rig.f.repo.resolvingSymlinksInPath().path)
    }

    @Test func theHostsPageRunsInTheHomeFolderWithTheHostAlone() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        let choices = try await ask(rig, PanelChoicesParams(panel: "prs", prop: "project"))
        #expect(choices.options == Self.options)
        #expect(try seen(rig)["context"] == .object(["host": .string(ManagerFixture.host.rawValue)]))
        #expect(try Set(environment(rig)) == ["PERCOLATOR_HOST", "PERCOLATOR_PANEL", "PERCOLATOR_PANEL_DIR"])
        #expect(try folder(rig) == FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path)
        // A project's own panel isn't the host's.
        try FileManager.default.removeItem(at: rig.hostFolder)
        try PanelFake.install(at: rig.projectFolder, manifest: Self.manifest)
        #expect(code(await rig.handler.handle(.panelChoices(PanelChoicesParams(panel: "prs", prop: "project")))) == .panelNotFound)
    }

    @Test(arguments: [false, true]) func anUnapprovedOrChangedProjectPanelNeverRuns(inSession: Bool) async throws {
        let rig = try await rig(at: \.projectFolder)
        defer { rig.f.temp.remove() }
        let params = PanelChoicesParams(
            sessionID: inSession ? rig.session.id : nil, projectID: inSession ? nil : rig.session.projectID, panel: "prs", prop: "view")
        let approval = try #require(try await ask(rig, params).approval)
        #expect(!approval.changed && PanelFake.runs(in: rig.data) == 0)
        #expect(await rig.trust(approval.hash) == .accepted)
        #expect(try await ask(rig, params).options == Self.options)
        try Data("x".utf8).write(to: rig.projectFolder.appending(path: "extra"))
        let changed = try await ask(rig, params)
        #expect(changed.approval?.changed == true && changed.options == nil)
        #expect(PanelFake.runs(in: rig.data) == 1)
    }

    @Test(arguments: [
        ("", "printed nothing"), ("[1]", "object with options"), (#"{"panelAPI":1,"body":{"kind":"loading"}}"#, "object with options"),
        (#"{"panelAPI":2,"options":[]}"#, "panelAPI"), (#"{"options":[]}"#, "panelAPI"),
        (#"{"panelAPI":1,"options":[{"value":"a","title":"A"},{"value":3,"title":"B"}]}"#, "options[1]"),
        (#"{"panelAPI":1,"options":[{"value":"a","title":" "}]}"#, "options[0]"),
        (#"{"panelAPI":1,"options":[{"value":"a","title":"two\nlines"}]}"#, "options[0]"),
        (#"{"panelAPI":1,"options":[{"value":"a","title":"A"},{"value":"a","title":"B"}]}"#, "two options with value"),
    ])
    func aBadAnswerSaysWhatIsWrong(_ out: String, _ message: String) async throws {
        let rig = try await rig(at: \.hostFolder, out)
        defer { rig.f.temp.remove() }
        let choices = try await ask(rig, inSession(rig))
        #expect(choices.options == nil && choices.error?.message.contains(message) == true, "\(choices)")
    }

    /// Names from elsewhere hold joiners and direction marks.
    @Test func aTitleKeepsItsInvisibleFormatCharacters() async throws {
        let titles = ["\u{1F469}\u{200D}\u{1F4BB} Team", "\u{200F}\u{5E9}\u{5DC}\u{5D5}\u{5DD} (a)"]
        let items = titles.enumerated().map { #"{"value":"\#($0)","title":"\#($1)"}"# }.joined(separator: ",")
        let rig = try await rig(at: \.hostFolder, #"{"panelAPI":1,"options":["# + items + "]}")
        defer { rig.f.temp.remove() }
        #expect(try await ask(rig, inSession(rig)).options?.map(\.title) == titles)
    }

    /// A form's newer question ends its older run for the same prop; another form's, or an older one arriving late, doesn't.
    @Test func aFormsNewerQuestionEndsItsOlderRun() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        try rig.write("", "hang")
        let panels = rig.panels
        func asking(_ form: String, _ number: Int) -> Task<PanelChoices, any Error> {
            var params = inSession(rig)
            params.ask = PanelChoicesAsk(form: form, number: number)
            return Task { [params] in try await panels.choices(params) }
        }
        let other = asking("other", 9)
        let first = asking("form", 1)
        #expect(await waitFor { PanelFake.runs(in: rig.data) == 2 })
        let second = asking("form", 2)
        await #expect(throws: CancellationError.self) { try await first.value }
        #expect(await waitFor { PanelFake.runs(in: rig.data) == 3 })
        await #expect(throws: CancellationError.self) { try await asking("form", 1).value }
        #expect(PanelFake.runs(in: rig.data) == 3)
        #expect(await panels.checks.count == 2, "another form's run, or the newest one, was ended")
        await panels.stop()
        for task in [other, second] { await #expect(throws: CancellationError.self) { try await task.value } }
    }

    @Test func theNumberOfChoicesIsBoundedAndNoneIsFine() async throws {
        func list(_ count: Int) -> String {
            #"{"panelAPI":1,"options":["# + (0..<count).map { #"{"value":"\#($0)","title":"T"}"# }.joined(separator: ",") + "]}"
        }
        let rig = try await rig(at: \.hostFolder, list(PanelRunner.maxChoices))
        defer { rig.f.temp.remove() }
        #expect(try await ask(rig, inSession(rig)).options?.count == PanelRunner.maxChoices)
        try rig.write(list(PanelRunner.maxChoices + 1), "out.json")
        #expect(try await ask(rig, inSession(rig)).error?.message.contains("\(PanelRunner.maxChoices)") == true)
        try rig.write(list(0), "out.json")
        #expect(try await ask(rig, inSession(rig)).options == [])
    }

    @Test func aFailedRunAnswersItsErrorAndLeavesAnOpenTabAlone() async throws {
        let rig = try await rig(at: \.hostFolder, PanelFake.tree("Tab"))
        defer { rig.f.temp.remove() }
        let tab = try await rig.open()
        let before = try await rig.view(tab) { $0.tree != nil && !$0.running }
        try rig.write("not signed in", "stderr")
        try rig.write("4", "status")
        let failed = try await ask(rig, inSession(rig))
        #expect(failed.options == nil && failed.error?.exitCode == 4 && failed.error?.stderr == "not signed in")
        #expect(try await rig.view(tab) == before)
    }

    @Test func aRunPastTheManifestsTimeoutFails() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try PanelFake.install(
            at: rig.hostFolder,
            manifest: #"{"panelAPI":1,"capabilities":[],"title":"T","run":"./run","timeout":0.3,"props":{"view":{"default":"","choices":true}}}"#)
        try rig.write("", "hang")
        #expect(try await ask(rig, inSession(rig)).error?.message.contains("didn't finish") == true)
    }

    @Test func aBadManifestAnswersItsErrorAndBadQuestionsAreRefused() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        func refusal(_ params: PanelChoicesParams) async -> ProtocolError.Code? { code(await rig.handler.handle(.panelChoices(params))) }
        #expect(await refusal(inSession(rig, prop: "limit")) == .invalidRequest)
        #expect(await refusal(inSession(rig, prop: "gone")) == .invalidRequest)
        #expect(await refusal(PanelChoicesParams(sessionID: rig.session.id, panel: "nope", prop: "view")) == .panelNotFound)
        #expect(await refusal(PanelChoicesParams(
            sessionID: rig.session.id, projectID: rig.session.projectID, panel: "prs", prop: "view")) == .invalidRequest)
        let unknown = ProjectID(host: ManagerFixture.host, local: "gone")
        #expect(await refusal(PanelChoicesParams(projectID: unknown, panel: "prs", prop: "view")) == .notFound)
        #expect(PanelFake.runs(in: rig.data) == 0)
        try PanelFake.install(at: rig.hostFolder, manifest: "{")
        #expect(try await ask(rig, inSession(rig)).error?.message == "panel.json isn't a JSON object")
    }

    @Test func stoppingEndsARunInFlightAndRefusesNewOnes() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        try rig.write("", "hang")
        let panels = rig.panels
        let params = inSession(rig)
        let asking = Task { try await panels.choices(params) }
        #expect(await waitFor { PanelFake.runs(in: rig.data) == 1 })
        await panels.stop()
        await #expect(throws: CancellationError.self) { try await asking.value }
        #expect(code(await rig.handler.handle(.panelChoices(params))) == .unsupported)
        #expect(PanelFake.runs(in: rig.data) == 1)
    }

    // MARK: panel.check

    @Test func aCheckWithAChoicesEventAnswersTheChoicesAlsoToAReadOnlyAgent() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        _ = try await rig.f.manager.updateProjectSetting(
            UpdateProjectSettingParams(projectID: rig.session.projectID, key: .permissionMode, user: .set(.string("plan"))))
        let scope = ToolScope(sessionID: rig.session.id, agentID: try #require(rig.session.agents.first?.id))
        func check(_ prop: JSONValue?) async -> Response {
            var event: [String: JSONValue] = ["kind": .string("choices")]
            event["prop"] = prop
            return await rig.handler.handle(
                .panelCheck(PanelCheckParams(sessionID: rig.session.id, panel: "prs", event: .object(event))),
                connection: UUID(), isRemote: false, scope: scope)
        }
        guard case .panelChecked(let result) = await check(.string("view")) else {
            Issue.record("expected panelChecked")
            return
        }
        #expect(result.options == Self.options && result.tree == nil && result.error == nil && result.milliseconds != nil)
        #expect(await rig.panels.lastRunCount == 0)
        #expect(code(await check(.string("limit"))) == .invalidRequest)
        #expect(code(await check(nil)) == .invalidRequest)
        // A tree printed for a choices event is the author's mistake.
        try rig.write(PanelFake.tree("One"), "out.json")
        guard case .panelChecked(let wrong) = await check(.string("view")) else {
            Issue.record("expected panelChecked")
            return
        }
        #expect(wrong.options == nil && wrong.error?.message.contains("object with options") == true)
    }

    // MARK: panel.json

    private func prop(_ text: String) throws(PanelManifestError) -> PanelProp? {
        try PanelManifest.parse(Data(#"{"panelAPI":1,"capabilities":[],"title":"T","run":"./run","props":{"a":"","x":\#(text)}}"#.utf8))
            .props?.last
    }

    @Test func choicesAreTrueOrWhatTheyDependOn() throws {
        #expect(try prop(#"{"default":"","choices":true}"#)?.choices == PanelPropChoices())
        #expect(try prop(#"{"default":"","choices":false}"#)?.choices == nil)
        #expect(try prop(#"{"default":"","choices":{"dependsOn":["a","a"]}}"#)?.choices == PanelPropChoices(dependsOn: ["a"]))
        let kept = try prop(#"{"default":"z","kind":"text","choices":{}}"#)
        #expect(kept?.choices == PanelPropChoices() && kept?.accepts(.string("anything")) == true)
    }

    @Test(arguments: [
        #"{"default":"","choices":"a"}"#, #"{"default":3,"choices":true}"#, #"{"default":null,"choices":true}"#,
        #"{"default":"","kind":"textarea","choices":true}"#,
        #"{"default":"a","kind":"picker","options":[{"value":"a","title":"A"}],"choices":true}"#,
        #"{"default":"","choices":{"dependsOn":"a"}}"#, #"{"default":"","choices":{"dependsOn":[1]}}"#,
        #"{"default":"","choices":{"dependsOn":["x"]}}"#, #"{"default":"","choices":{"dependsOn":["gone"]}}"#,
    ])
    func badChoicesAreNamed(_ text: String) {
        let error = #expect(throws: PanelManifestError.self) { try prop(text) }
        #expect(error?.message.contains("props.x.choices") == true, "\(String(describing: error))")
    }
}
