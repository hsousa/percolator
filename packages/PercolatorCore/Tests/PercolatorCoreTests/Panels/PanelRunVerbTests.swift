import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// A person's click on `terminal.run`, `agent.prompt` and `composer.insert` (#1425): a run terminal per panel tab and name,
/// rerun once its command exited; a prompt to the session's main agent; text or a session file for the clicking device's
/// composer.
@Suite(.timeLimit(.minutes(1))) struct PanelRunVerbTests {
    typealias Rig = PanelServiceTests.Rig

    static func verb(_ name: String, _ fields: [String: JSONValue] = [:]) -> PanelVerb {
        PanelVerb(verb: name, arguments: fields)
    }

    static let run = verb("terminal.run", ["command": .string("make test")])
    static let named = verb("terminal.run", ["command": .string("make lint"), "terminal": .string("Checks"), "cwd": .string("sub")])
    static let closing = verb("terminal.run", ["command": .string("deploy"), "close": .string("onSuccess")])
    static let nowhere = verb("terminal.run", ["command": .string("ls"), "cwd": .string("missing")])
    static let shipping = verb("terminal.run", ["command": .string("ship"), "terminal": .string("Ship"), "close": .string("onSuccess")])
    static let keeping = verb("terminal.run", ["command": .string("ship --dry"), "terminal": .string("Ship")])
    static let ask = verb("agent.prompt", ["text": .string("Review #12")])
    static let note = verb("composer.insert", ["text": .string("See #12 ")])
    static let attach = verb("composer.insert", ["path": .string("README.md")])
    static let outside = verb("composer.insert", ["path": .string("../secret")])

    static let tree = #"""
    {"panelAPI":1,"body":{"kind":"list","sections":[{"id":"s","rows":[{"id":"r1","title":"One","actions":[
      {"title":"Run","action":{"verb":"terminal.run","command":"make test"}},
      {"title":"Checks","action":{"verb":"terminal.run","command":"make lint","terminal":"Checks","cwd":"sub"}},
      {"title":"Deploy","action":{"verb":"terminal.run","command":"deploy","close":"onSuccess"}},
      {"title":"Nowhere","action":{"verb":"terminal.run","command":"ls","cwd":"missing"}},
      {"title":"Ship","action":{"verb":"terminal.run","command":"ship","terminal":"Ship","close":"onSuccess"}},
      {"title":"Dry","action":{"verb":"terminal.run","command":"ship --dry","terminal":"Ship"}},
      {"title":"Ask","action":{"verb":"agent.prompt","text":"Review #12"}},
      {"title":"Note","action":{"verb":"composer.insert","text":"See #12 "}},
      {"title":"Attach","action":{"verb":"composer.insert","path":"README.md"}},
      {"title":"Outside","action":{"verb":"composer.insert","path":"../secret"}}]}]}]}}
    """#

    static func opened(props: [String: JSONValue]? = nil) async throws -> (Rig, PanelTab) {
        let rig = try await Rig.make()
        try PanelFake.install(at: rig.hostFolder)
        try rig.write(tree, "out.json")
        let tab = try await rig.open(props: props)
        _ = try await rig.view(tab) { $0.tree != nil && !$0.running }
        return (rig, tab)
    }

    private func click(_ rig: Rig, _ tab: PanelTab, _ verb: PanelVerb) async -> Response {
        await rig.handler.handle(.panelAct(PanelActParams(sessionID: rig.session.id, tabID: tab.id, input: .action(verb, rows: nil), key: "k")))
    }

    private func failure(_ response: Response) -> ProtocolError? {
        guard case .failure(let error) = response else { return nil }
        return error
    }

    private func effect(_ response: Response) throws -> PanelClientEffect? {
        guard case .panelActed(let acted) = response else { throw PanelServiceTests.Unexpected(response: response) }
        return acted.effect
    }

    private func terminals(_ rig: Rig) async -> [TerminalInfo] {
        await rig.f.store.session(rig.session.id)?.terminals ?? []
    }

    private func exit(_ rig: Rig, _ id: TerminalID, code: Int32) async throws -> Int32? {
        #expect(await rig.f.terminals.write(Data("exit \(code)\n".utf8), to: id, by: .unverifiedLocal))
        return await rig.f.terminals.waitForExit(id)
    }

    // MARK: - terminal.run

    @Test func aRunOpensAShownTerminalWithTheCommandLinkedToItsTabWithoutAPreset() async throws {
        let (rig, tab) = try await Self.opened()
        defer { rig.f.temp.remove() }
        let answer = await click(rig, tab, Self.run)
        let info = try #require(await terminals(rig).first)
        #expect(answer == .panelActed(PanelActed(openedTab: .terminal(info.id))))
        #expect(info.command == "make test" && info.preset == nil && info.name == "make test" && info.state == .running)
        #expect(info.panelRun == PanelRunLink(tabID: tab.id, name: "make test"))
        #expect(info.cwd == rig.session.workspace(in: try #require(await rig.f.store.project(rig.session.projectID))).path)
        let session = try #require(await rig.f.store.session(rig.session.id))
        #expect(session.effectiveLayout.region(of: .terminal(info.id)) != nil)
        await rig.f.terminals.stop([info.id])
    }

    @Test func aClickWhileItRunsRunsNothingAndAfterItExitedRerunsInTheSameTerminal() async throws {
        let (rig, tab) = try await Self.opened()
        defer { rig.f.temp.remove() }
        _ = await click(rig, tab, Self.run)
        let first = try #require(await terminals(rig).first)
        let busy = failure(await click(rig, tab, Self.run))
        #expect(busy?.code == .invalidRequest && busy?.message.contains("still running") == true)
        #expect(await terminals(rig).count == 1)
        #expect(try await exit(rig, first.id, code: 3) == 3)

        #expect(await click(rig, tab, Self.run) == .panelActed(PanelActed(openedTab: .terminal(first.id))))
        let again = await terminals(rig)
        #expect(again.map(\.id) == [first.id] && again.first?.state == .running && again.first?.exitCode == nil)
        await rig.f.terminals.stop([first.id])
    }

    @Test func anotherNameOrAnotherTabGetsItsOwnTerminalInItsFolder() async throws {
        let (rig, tab) = try await Self.opened()
        defer { rig.f.temp.remove() }
        try FileManager.default.createDirectory(at: rig.f.repo.appending(path: "sub"), withIntermediateDirectories: true)
        _ = await click(rig, tab, Self.run)
        #expect(try effect(await click(rig, tab, Self.named)) == nil)
        let other = try await rig.open(props: ["n": .number(2)])
        _ = try await rig.view(other) { $0.tree != nil && !$0.running }
        _ = await click(rig, other, Self.run)
        let all = await terminals(rig)
        #expect(all.count == 3)
        let checks = try #require(all.first { $0.panelRun?.name == "Checks" })
        #expect(checks.name == "Checks" && checks.command == "make lint")
        #expect(URL(fileURLWithPath: checks.cwd).lastPathComponent == "sub")
        #expect(Set(all.compactMap(\.panelRun?.tabID)) == [tab.id, other.id])
        await rig.f.terminals.stop(all.map(\.id))
    }

    @Test func aMissingFolderFailsTheClickAndLeavesNoTerminal() async throws {
        let (rig, tab) = try await Self.opened()
        defer { rig.f.temp.remove() }
        #expect(failure(await click(rig, tab, Self.nowhere))?.code == .launchFailed)
        #expect(await terminals(rig).isEmpty)
    }

    @Test func closeOnSuccessClosesOnExitZeroOnly() async throws {
        let (rig, tab) = try await Self.opened()
        defer { rig.f.temp.remove() }
        _ = await click(rig, tab, Self.closing)
        let failed = try #require(await terminals(rig).first)
        #expect(failed.panelRun?.closeOnSuccess == true)
        #expect(try await exit(rig, failed.id, code: 1) == 1)
        #expect(await staysFalse(for: .milliseconds(200)) { await terminals(rig).isEmpty })

        _ = await click(rig, tab, Self.closing)
        let rerun = try #require(await terminals(rig).first)
        #expect(rerun.id == failed.id && rerun.command == "deploy")
        #expect(try await exit(rig, rerun.id, code: 0) == 0)
        #expect(await waitFor { await terminals(rig).isEmpty })
        let session = try #require(await rig.f.store.session(rig.session.id))
        #expect(session.effectiveLayout.region(of: .terminal(rerun.id)) == nil)
    }

    /// The run that ends decides: a rerun by a button without `onSuccess` keeps the terminal, whatever the run before asked.
    @Test func closeOnSuccessIsTheEndingRunsOwn() async throws {
        let (rig, tab) = try await Self.opened()
        defer { rig.f.temp.remove() }
        _ = await click(rig, tab, Self.shipping)
        let ship = try #require(await terminals(rig).first)
        #expect(try await exit(rig, ship.id, code: 1) == 1)
        _ = await click(rig, tab, Self.keeping)
        let dry = try #require(await terminals(rig).first)
        #expect(dry.id == ship.id && dry.command == "ship --dry" && dry.panelRun?.closeOnSuccess == nil)
        #expect(try await exit(rig, dry.id, code: 0) == 0)
        #expect(await staysFalse(for: .milliseconds(200)) { await terminals(rig).isEmpty })
        await rig.f.terminals.stop([dry.id])
    }

    /// The person's Restart makes the terminal a plain shell of theirs: the button's next click makes a new terminal.
    @Test func aRestartedRunIsAPlainShellAndNoLongerTheButtons() async throws {
        let (rig, tab) = try await Self.opened()
        defer { rig.f.temp.remove() }
        _ = await click(rig, tab, Self.run)
        let first = try #require(await terminals(rig).first)
        _ = try await exit(rig, first.id, code: 0)
        let restarted = try await rig.f.manager.restartTerminal(TerminalRestartParams(terminalID: first.id, cols: 80, rows: 24))
        #expect(restarted.command == nil && restarted.preset == nil && restarted.panelRun == nil)
        #expect(try effect(await click(rig, tab, Self.run)) == nil)
        let all = await terminals(rig)
        #expect(all.count == 2 && all.first { $0.id == first.id }?.panelRun == nil)
        await rig.f.terminals.stop(all.map(\.id))
    }

    /// Two clicks at once (two windows, a double click): one terminal, the other click busy.
    @Test func twoClicksAtOnceStartOneTerminal() async throws {
        let (rig, tab) = try await Self.opened()
        defer { rig.f.temp.remove() }
        async let one = click(rig, tab, Self.run)
        async let two = click(rig, tab, Self.run)
        let answers = await [one, two]
        #expect(answers.compactMap(failure).count == 1)
        #expect(await terminals(rig).count == 1)
        await rig.f.terminals.stop(await terminals(rig).map(\.id))
    }

    @Test func aRunningRunComesBackExitedAfterARestartNeverRunAndAClickRerunsIt() async throws {
        let (rig, tab) = try await Self.opened()
        defer { rig.f.temp.remove() }
        _ = await click(rig, tab, Self.run)
        let info = try #require(await terminals(rig).first)
        await rig.f.terminals.shutdown()

        let next = TerminalSupervisor(
            store: rig.f.store, configs: ProjectConfigs(loader: ConfigLoader(paths: rig.f.paths), worktrees: WorktreeService()),
            environment: { ["PATH": "/usr/bin:/bin"] }, shell: rig.f.shell.executable, registry: ProcessGroupRegistry(), paths: rig.f.paths
        )
        await next.restoreAll()
        let restored = try #require(await terminals(rig).first)
        #expect(restored.id == info.id && restored.state == .exited && restored.exitCode == 127)
        #expect(restored.panelRun == info.panelRun)

        let session = try #require(await rig.f.store.session(rig.session.id))
        let project = try #require(await rig.f.store.project(session.projectID))
        let link = try #require(info.panelRun)
        guard case .started(let rerun) = try await next.runForPanel(
            "make test", name: "make test", link: link, in: session.workspace(in: project), session: session, project: project)
        else {
            Issue.record("not rerun")
            return
        }
        #expect(rerun.id == info.id && rerun.state == .running && rerun.command == "make test")
        await next.shutdown()
    }

    @Test func aRunInAnUnknownOrArchivedSessionIsRefusedAndAnEmptyLineIsNamedRun() async throws {
        let (rig, tab) = try await Self.opened()
        defer { rig.f.temp.remove() }
        let run = PanelTerminalRun(command: "ls", terminal: nil, cwd: nil, closeOnSuccess: false)
        let unknown = SessionID(host: ManagerFixture.host, local: "nope")
        await #expect(throws: ProtocolError.self) { _ = try await rig.f.manager.runPanelTerminal(run, tab: tab.id, in: unknown) }
        _ = try await rig.f.store.updateSession(rig.session.id) { $0.status = .archived }
        do {
            _ = try await rig.f.manager.runPanelTerminal(run, tab: tab.id, in: rig.session.id)
            Issue.record("ran in an archived session")
        } catch let error as ProtocolError {
            #expect(error.code == .invalidRequest && error.message.contains("archived"))
        }
        #expect(await terminals(rig).isEmpty)
        #expect(SessionManager.panelRunName("  \n  ls") == "Run")
        #expect(SessionManager.panelRunName(String(repeating: "x", count: 100)).count == PanelTerminalRun.maxNameLength)
    }

    // MARK: - agent.prompt

    @Test func aPromptGoesToTheSessionsMainAgent() async throws {
        let (rig, tab) = try await Self.opened()
        defer { rig.f.temp.remove() }
        try rig.f.fake.enqueue(FakeLine.textTurn(reply: "On it"))
        #expect(try effect(await click(rig, tab, Self.ask)) == nil)
        #expect(await waitFor { rig.f.fake.userLines().contains { $0.contains("Review #12") } })
        await rig.f.agents.stop(rig.session.agents.map(\.id))
    }

    @Test func aPromptInAnArchivedSessionFails() async throws {
        let (rig, tab) = try await Self.opened()
        defer { rig.f.temp.remove() }
        _ = try await rig.f.store.updateSession(rig.session.id) { $0.status = .archived }
        #expect(failure(await click(rig, tab, Self.ask)) != nil)
        #expect(rig.f.fake.launches().isEmpty)
    }

    // MARK: - settings.open

    /// #1568: Configure on an `empty` node, in a panel that declares no capability: the click answers the sheet, writes nothing.
    @Test func configureOnAnEmptyNodeAnswersTheSheetAndWritesNothing() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try PanelFake.install(at: rig.hostFolder, manifest: #"{"panelAPI":1,"capabilities":[],"title":"P","run":"./run"}"#)
        try rig.write(
            #"{"panelAPI":1,"body":{"kind":"empty","title":"Not configured","action":{"title":"Configure","action":{"verb":"settings.open"}}}}"#, "out.json")
        let tab = try await rig.open()
        _ = try await rig.view(tab) { $0.tree != nil && !$0.running }
        let runs = PanelFake.runs(in: rig.data)
        let before = await (rig.f.store.project(rig.session.projectID), rig.f.store.hostSettings, rig.f.store.session(rig.session.id))
        let configure = Self.verb("settings.open")
        #expect(try effect(await click(rig, tab, configure)) == .settings)
        let after = await (rig.f.store.project(rig.session.projectID), rig.f.store.hostSettings, rig.f.store.session(rig.session.id))
        #expect(after == before && PanelFake.runs(in: rig.data) == runs)
        // A click the tree doesn't carry opens nothing.
        #expect(failure(await click(rig, tab, Self.verb("settings.open", ["panel": .string("other")])))?.code == .panelActionGone)
    }

    // MARK: - composer.insert

    @Test func anInsertOfTextAnswersItForTheMainAgentsComposer() async throws {
        let (rig, tab) = try await Self.opened()
        defer { rig.f.temp.remove() }
        let agent = try #require(rig.session.defaultAgent?.id)
        #expect(try effect(await click(rig, tab, Self.note)) == .insert(PanelComposerInsert(agentID: agent, content: .text("See #12 "))))
    }

    @Test func anInsertOfAPathStoresTheFileForTheAgentAndOutsideTheReadScopeIsRefused() async throws {
        let (rig, tab) = try await Self.opened()
        defer { rig.f.temp.remove() }
        let agent = try #require(rig.session.defaultAgent?.id)
        let bytes = try Data(contentsOf: rig.f.repo.appending(path: "README.md"))
        guard case .insert(let insert)? = try effect(await click(rig, tab, Self.attach)), case .attachment(let info) = insert.content else {
            Issue.record("no attachment")
            return
        }
        #expect(insert.agentID == agent && info.name == "README.md" && info.size == Int64(bytes.count) && info.kind == .file)
        #expect(info.id == AttachmentID(hashing: bytes))
        #expect(failure(await click(rig, tab, Self.outside))?.code == .outsideWorkspace)
    }

    @Test func anInsertWithoutAnAgentOrAnAttachmentStoreIsRefused() async throws {
        let (rig, tab) = try await Self.opened()
        defer { rig.f.temp.remove() }
        let bare = RequestHandler(
            manager: rig.f.manager, store: rig.f.store, agents: rig.f.agents, terminals: rig.f.terminals,
            files: FileService(store: rig.f.store, clock: ManualClock()), hostID: ManagerFixture.host, gate: .test, panels: rig.panels)
        let params = PanelActParams(sessionID: rig.session.id, tabID: tab.id, input: .action(Self.attach, rows: nil), key: "k")
        #expect(failure(await bare.handle(.panelAct(params)))?.message.contains("can't be attached") == true)

        _ = try await rig.f.store.updateSession(rig.session.id) { $0.agents = [] }
        #expect(failure(await click(rig, tab, Self.note))?.message.contains("has no agent") == true)
    }
}
