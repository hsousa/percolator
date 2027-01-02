import Foundation
import Network
import PercolatorProtocol
@testable import PercolatorUIHarnessKit
import Testing

/// Records what the routes asked for; answers from its script.
private actor FakeFixtures: FixtureProvider {
    var started: [FixtureSpec] = []
    var stopped: [String] = []
    var failure: (any Error)?
    var known: Set<String> = ["f1"]

    func fail(with error: any Error) { failure = error }

    func start(_ spec: FixtureSpec) async throws -> FixtureInfo {
        started.append(spec)
        if let failure { throw failure }
        return FixtureInfo(
            id: "f1", link: "percolator-dev://pair?x", hostID: "ui-f1", project: spec.project,
            sessions: [.init(id: "ui-f1:s1", name: spec.project)], remotePort: 4242)
    }

    var demos: [DemoSceneOptions] = []

    func startDemo(_ options: DemoSceneOptions) async throws -> DemoSceneInfo {
        demos.append(options)
        if let failure { throw failure }
        return DemoSceneInfo(id: "d1", home: "/tmp/pci-d1", hostID: "ui-d1", sessions: [.init(id: "ui-d1:s1", name: "Goose Alarm")], slotJobIDs: [])
    }

    func stop(_ id: String) async -> Bool {
        stopped.append(id)
        return known.remove(id) != nil
    }

    var prompts: [(String, FixturePrompt)] = []

    func prompt(_ id: String, _ prompt: FixturePrompt) async throws -> Bool {
        prompts.append((id, prompt))
        if let failure { throw failure }
        return known.contains(id)
    }

    var reads: [(String, FixtureFileRead)] = []

    func readFile(_ id: String, _ read: FixtureFileRead) async throws -> FixtureFileContent? {
        reads.append((id, read))
        if let failure { throw failure }
        return known.contains(id) ? FixtureFileContent(text: "# demo\nhello") : nil
    }

    var layoutReads: [(String, FixtureLayoutRead)] = []

    func layout(_ id: String, _ read: FixtureLayoutRead) async throws -> SessionLayout? {
        layoutReads.append((id, read))
        if let failure { throw failure }
        return known.contains(id) ? SessionLayout(main: [.diff], sideFraction: 0.3, sideCollapsed: true) : nil
    }

    var previews: [(String, FixturePreviewOpen)] = []

    func openPreview(_ id: String, _ open: FixturePreviewOpen) async throws -> Bool {
        previews.append((id, open))
        if let failure { throw failure }
        return known.contains(id)
    }

    var browsers: [(String, FixtureBrowserOpen)] = []

    func openBrowser(_ id: String, _ open: FixtureBrowserOpen) async throws -> Bool {
        browsers.append((id, open))
        if let failure { throw failure }
        return known.contains(id)
    }

    var gated: [String] = []

    func personGate(_ id: String) async throws -> Bool {
        gated.append(id)
        if let failure { throw failure }
        return known.contains(id)
    }

    var asked: [String] = []
    var personOutcome = FixturePersonOutcome(outcome: .refused, code: "personDenied")

    func personAsk(_ id: String) async throws -> FixturePersonOutcome? {
        asked.append(id)
        if let failure { throw failure }
        return known.contains(id) ? personOutcome : nil
    }

    var restartsWhenIdle: [String] = []

    var queueSteps: [FixtureQueueStep] = []

    func mergeQueue(_ id: String, _ step: FixtureQueueStep) async throws -> FixtureQueueState? {
        queueSteps.append(step)
        if let failure { throw failure }
        return known.contains(id) ? FixtureQueueState(queued: "verifying", archivesSession: false, isOnRemote: false) : nil
    }

    func restartWhenIdle(_ id: String) async throws -> Bool {
        restartsWhenIdle.append(id)
        if let failure { throw failure }
        return known.contains(id)
    }

    var looks: [(String, SimulatorLook)] = []

    func look(udid: String, _ look: SimulatorLook) async throws {
        looks.append((udid, look))
        if let failure { throw failure }
    }

    var pushes: [(String, SimulatorPush)] = []

    func push(udid: String, _ push: SimulatorPush) async throws {
        pushes.append((udid, push))
        if let failure { throw failure }
    }
}

private struct Boom: Error, CustomStringConvertible {
    var description: String { "the daemon exploded" }
}

@Suite(.timeLimit(.minutes(1))) struct HarnessRouterTests {
    private func error(_ response: HarnessResponse) -> String? {
        (try? JSONDecoder().decode([String: String].self, from: response.body))?["error"]
    }

    /// #1182: the demo scene, everything on by default.
    @Test func postDemoStartsTheSceneWithItsOptions() async throws {
        let fixtures = FakeFixtures()
        let router = HarnessRouter(fixtures: fixtures)
        let response = await router.handle(HarnessRequest(method: "POST", path: "/daemons/demo"))
        #expect(response.status == 200)
        let info = try JSONDecoder().decode(DemoSceneInfo.self, from: response.body)
        #expect(info.id == "d1" && info.home == "/tmp/pci-d1")
        let off = await router.handle(HarnessRequest(method: "POST", path: "/daemons/demo", body: Data(#"{"simulator":false}"#.utf8)))
        #expect(off.status == 200)
        #expect(await fixtures.demos == [DemoSceneOptions(), DemoSceneOptions(simulator: false, browser: true)])
    }

    @Test func aDemoWithBadOptionsOrAFailedSeedIsRefused() async {
        let fixtures = FakeFixtures()
        let router = HarnessRouter(fixtures: fixtures)
        let bad = await router.handle(HarnessRequest(method: "POST", path: "/daemons/demo", body: Data(#"{"simulator":"yes"}"#.utf8)))
        #expect(bad.status == 400)
        #expect(await fixtures.demos.isEmpty)
        await fixtures.fail(with: FixtureError.stopped)
        let failed = await router.handle(HarnessRequest(method: "POST", path: "/daemons/demo"))
        #expect(failed.status == 500)
        #expect(await router.handle(HarnessRequest(method: "GET", path: "/daemons/demo")).status == 405)
    }

    @Test func healthAnswers() async {
        let response = await HarnessRouter(fixtures: FakeFixtures()).handle(HarnessRequest(method: "GET", path: "/health"))
        #expect(response.status == 200)
    }

    @Test func postStartsTheSpecAndReturnsItsInfo() async throws {
        let fixtures = FakeFixtures()
        let body = Data(#"{"project":"app","sessions":["main","feature"]}"#.utf8)
        let response = await HarnessRouter(fixtures: fixtures).handle(HarnessRequest(method: "POST", path: "/daemons", body: body))
        #expect(response.status == 200)
        let info = try JSONDecoder().decode(FixtureInfo.self, from: response.body)
        #expect(info.id == "f1" && info.project == "app" && info.remotePort == 4242)
        #expect(await fixtures.started == [FixtureSpec(project: "app", sessions: ["main", "feature"])])
    }

    @Test func aGroupIsDecoded() async {
        let fixtures = FakeFixtures()
        let body = Data(#"{"project":"loose","group":{"name":"Work","projects":["alpha","beta"]}}"#.utf8)
        let response = await HarnessRouter(fixtures: fixtures).handle(HarnessRequest(method: "POST", path: "/daemons", body: body))
        #expect(response.status == 200)
        #expect(await fixtures.started == [FixtureSpec(project: "loose", group: .init(name: "Work", projects: ["alpha", "beta"]))])
    }

    /// #892: worktree sessions to archive once made (the iOS project page's history).
    @Test func archivedSessionsAreDecoded() async {
        let fixtures = FakeFixtures()
        let body = Data(#"{"project":"app","sessions":["main","feature","fix"],"archived":["fix"]}"#.utf8)
        let response = await HarnessRouter(fixtures: fixtures).handle(HarnessRequest(method: "POST", path: "/daemons", body: body))
        #expect(response.status == 200)
        #expect(await fixtures.started == [FixtureSpec(project: "app", sessions: ["main", "feature", "fix"], archived: ["fix"])])
    }

    /// #1084: folders made beside the project but not added (Add Project has something to add).
    @Test func foldersAreDecoded() async {
        let fixtures = FakeFixtures()
        let body = Data(#"{"project":"app","folders":["other"]}"#.utf8)
        let response = await HarnessRouter(fixtures: fixtures).handle(HarnessRequest(method: "POST", path: "/daemons", body: body))
        #expect(response.status == 200)
        #expect(await fixtures.started == [FixtureSpec(project: "app", folders: ["other"])])
    }

    /// #441: files left changed (uncommitted) in the project's checkout, so its sessions have a diff.
    @Test func changedFilesAreDecoded() async {
        let fixtures = FakeFixtures()
        let body = Data(#"{"project":"app","changedFiles":["README.md","Sources/App/main.swift"]}"#.utf8)
        let response = await HarnessRouter(fixtures: fixtures).handle(HarnessRequest(method: "POST", path: "/daemons", body: body))
        #expect(response.status == 200)
        #expect(await fixtures.started == [FixtureSpec(project: "app", changedFiles: ["README.md", "Sources/App/main.swift"])])
    }

    /// #708: a running build/test job in the root session's checkout; lines default to none.
    @Test func aSlotJobIsDecoded() async {
        let fixtures = FakeFixtures()
        let router = HarnessRouter(fixtures: fixtures)
        let body = Data(#"{"slotJob":{"label":"build","lines":["Compiling A.swift"]}}"#.utf8)
        #expect(await router.handle(HarnessRequest(method: "POST", path: "/daemons", body: body)).status == 200)
        let bare = Data(#"{"slotJob":{"label":"test"}}"#.utf8)
        #expect(await router.handle(HarnessRequest(method: "POST", path: "/daemons", body: bare)).status == 200)
        #expect(await fixtures.started == [
            FixtureSpec(slotJob: .init(label: "build", lines: ["Compiling A.swift"])), FixtureSpec(slotJob: .init(label: "test")),
        ])
    }

    /// #1270: a child spawned by the root session's agent, its changed files defaulting to none.
    @Test func aChildIsDecoded() async {
        let fixtures = FakeFixtures()
        let router = HarnessRouter(fixtures: fixtures)
        let body = Data(#"{"fakeClaudeTurn":"text","child":{"name":"helper","changedFiles":["notes.txt"]}}"#.utf8)
        #expect(await router.handle(HarnessRequest(method: "POST", path: "/daemons", body: body)).status == 200)
        let bare = Data(#"{"fakeClaudeTurn":"text","child":{"name":"helper"}}"#.utf8)
        #expect(await router.handle(HarnessRequest(method: "POST", path: "/daemons", body: bare)).status == 200)
        #expect(await fixtures.started == [
            FixtureSpec(fakeClaudeTurn: .text, child: .init(name: "helper", changedFiles: ["notes.txt"])),
            FixtureSpec(fakeClaudeTurn: .text, child: .init(name: "helper")),
        ])
    }

    /// #1422: a host panel printing the given tree.
    @Test func aPanelIsDecoded() async {
        let fixtures = FakeFixtures()
        let router = HarnessRouter(fixtures: fixtures)
        let body = Data(#"{"panel":{"name":"prs","title":"Pull requests","tree":"{\"panelAPI\":1}"}}"#.utf8)
        #expect(await router.handle(HarnessRequest(method: "POST", path: "/daemons", body: body)).status == 200)
        #expect(await fixtures.started == [FixtureSpec(panel: .init(name: "prs", title: "Pull requests", tree: #"{"panelAPI":1}"#))])
    }

    /// #1541: the project's committed `.percolator.json`.
    @Test func aCommittedConfigIsDecoded() async {
        let fixtures = FakeFixtures()
        let body = Data(#"{"committedConfig":"{\"terminals\":[]}"}"#.utf8)
        let response = await HarnessRouter(fixtures: fixtures).handle(HarnessRequest(method: "POST", path: "/daemons", body: body))
        #expect(response.status == 200)
        #expect(await fixtures.started == [FixtureSpec(committedConfig: #"{"terminals":[]}"#)])
    }

    /// #1731: a setup that failed in the first later session.
    @Test func aFailedSetupIsDecoded() async {
        let fixtures = FakeFixtures()
        let body = Data(#"{"sessions":["main","fix"],"failedSetup":"npm ci"}"#.utf8)
        let response = await HarnessRouter(fixtures: fixtures).handle(HarnessRequest(method: "POST", path: "/daemons", body: body))
        #expect(response.status == 200)
        #expect(await fixtures.started == [FixtureSpec(sessions: ["main", "fix"], failedSetup: "npm ci")])
    }

    /// #1394: the program every terminal runs as.
    @Test func aTerminalProgramIsDecoded() async {
        let fixtures = FakeFixtures()
        let body = Data(#"{"terminalProgram":"nvim"}"#.utf8)
        let response = await HarnessRouter(fixtures: fixtures).handle(HarnessRequest(method: "POST", path: "/daemons", body: body))
        #expect(response.status == 200)
        #expect(await fixtures.started == [FixtureSpec(terminalProgram: "nvim")])
    }

    @Test func emptyBodyAndMissingKeysTakeTheDefaults() async {
        let fixtures = FakeFixtures()
        let router = HarnessRouter(fixtures: fixtures)
        _ = await router.handle(HarnessRequest(method: "POST", path: "/daemons"))
        _ = await router.handle(HarnessRequest(method: "POST", path: "/daemons?x=1", body: Data("{}".utf8)))
        #expect(await fixtures.started == [FixtureSpec(), FixtureSpec()])
    }

    @Test(arguments: [
        #"{"project":"../etc"}"#, #"{"project":""}"#, #"{"sessions":[]}"#, #"{"sessions":["a","a"]}"#,
        #"{"sessions":["a b"]}"#, #"{"sessions":["-x"]}"#, #"{"project":7}"#, "not json",
        #"{"sessions":["a","b","c","d","e","f","g","h","i"]}"#,
        #"{"group":{"name":"W","projects":[]}}"#, #"{"group":{"name":"","projects":["a"]}}"#,
        #"{"group":{"name":"W","projects":["a","a"]}}"#, #"{"group":{"name":"W","projects":["demo"]}}"#,
        #"{"group":{"name":"W","projects":["../x"]}}"#, #"{"group":{"name":"W","projects":["a","b","c","d","e"]}}"#,
        // Only a later (worktree) session can be archived: not the home, not an unknown name, never twice.
        #"{"sessions":["main","a"],"archived":["main"]}"#, #"{"sessions":["main","a"],"archived":["b"]}"#,
        #"{"sessions":["main","a"],"archived":["a","a"]}"#,
        // A folder is a new directory beside the projects: a valid name, once, never a project's.
        #"{"folders":["../x"]}"#, #"{"folders":["a","a"]}"#, #"{"folders":["a/b/c"]}"#, #"{"folders":["demo/a"]}"#, #"{"folders":["a","a/b"]}"#, #"{"folders":["demo"]}"#,
        #"{"group":{"name":"W","projects":["a"]},"folders":["a"]}"#, #"{"folders":["a","b","c","d","e"]}"#,
        // #1728: a used folder is one of the folders, once.
        #"{"usedFolders":["a"]}"#, #"{"folders":["a"],"usedFolders":["a","a"]}"#,
        // #441: a changed file is a relative path of valid names, each once, inside the checkout (never `.git`).
        #"{"changedFiles":["../x"]}"#, #"{"changedFiles":["/etc/x"]}"#, #"{"changedFiles":["a","a"]}"#,
        #"{"changedFiles":[".git/config"]}"#, #"{"changedFiles":["a//b"]}"#, #"{"changedFiles":[""]}"#,
        // A file can't also be a folder: another changed path's, or the committed README.md.
        #"{"changedFiles":["a","a/b"]}"#, #"{"changedFiles":["a/b","a"]}"#, #"{"changedFiles":["README.md/x"]}"#,
        "{\"changedFiles\":[\((0 ... FixtureSpec.maxChangedFiles).map { "\"f\($0)\"" }.joined(separator: ","))]}",
        // #708: a queued job needs a label of 1-64 characters and at most `SlotJob.maxLines` lines.
        #"{"slotJob":{"label":"","lines":[]}}"#, "{\"slotJob\":{\"label\":\"\(String(repeating: "x", count: 65))\"}}",
        "{\"slotJob\":{\"label\":\"build\",\"lines\":[\(Array(repeating: "\"l\"", count: 201).joined(separator: ","))]}}",
        // #1270: a child needs the root agent's turn (its spawn token), a valid name no session has, valid changed files.
        #"{"child":{"name":"helper"}}"#, #"{"fakeClaudeTurn":"text","child":{"name":"a b"}}"#,
        #"{"fakeClaudeTurn":"text","child":{"name":"main"}}"#, #"{"fakeClaudeTurn":"text","child":{"name":"demo"}}"#,
        #"{"fakeClaudeTurn":"text","child":{"name":"helper","changedFiles":["../x"]}}"#,
        #"{"fakeClaudeTurn":"text","group":{"name":"W","projects":["helper"]},"child":{"name":"helper"}}"#,
        // #1422: a panel needs a valid folder name, a 1-64 character title and a tree that is a JSON object (<= 64 KiB).
        #"{"panel":{"name":"../x","title":"T","tree":"{}"}}"#, #"{"panel":{"name":"prs","title":"","tree":"{}"}}"#,
        #"{"panel":{"name":"prs","title":"T","tree":"[]"}}"#, #"{"panel":{"name":"prs","title":"T","tree":"nope"}}"#,
        "{\"panel\":{\"name\":\"prs\",\"title\":\"\(String(repeating: "x", count: 65))\",\"tree\":\"{}\"}}",
        "{\"panel\":{\"name\":\"prs\",\"title\":\"T\",\"tree\":\"{\\\"a\\\":\\\"\(String(repeating: "x", count: 65_536))\\\"}\"}}",
        #"{"panel":{"name":"prs","title":"T"}}"#,
        // #1541: a committed config is a JSON object.
        #"{"committedConfig":"[]"}"#, #"{"committedConfig":"nope"}"#,
        // #1731: a setup fails in a later session's worktree.
        #"{"failedSetup":"npm ci"}"#, #"{"sessions":["main","fix"],"failedSetup":""}"#,
        // #1394: a terminal's program is a plain name, never shell syntax.
        #"{"terminalProgram":""}"#, #"{"terminalProgram":"a;b"}"#, #"{"terminalProgram":"-c"}"#,
    ])
    func badSpecsAreRefusedWithoutStarting(body: String) async {
        let fixtures = FakeFixtures()
        let response = await HarnessRouter(fixtures: fixtures).handle(HarnessRequest(method: "POST", path: "/daemons", body: Data(body.utf8)))
        #expect(response.status == 400)
        #expect(error(response) != nil)
        #expect(await fixtures.started.isEmpty)
    }

    @Test func aFailedStartIs500WithTheReason() async {
        let fixtures = FakeFixtures()
        await fixtures.fail(with: Boom())
        let response = await HarnessRouter(fixtures: fixtures).handle(HarnessRequest(method: "POST", path: "/daemons"))
        #expect(response.status == 500)
        #expect(error(response) == "the daemon exploded")
    }

    @Test func deleteStopsAKnownFixtureOnce() async {
        let fixtures = FakeFixtures()
        let router = HarnessRouter(fixtures: fixtures)
        #expect(await router.handle(HarnessRequest(method: "DELETE", path: "/daemons/f1")).status == 204)
        #expect(await router.handle(HarnessRequest(method: "DELETE", path: "/daemons/f1")).status == 404)
        #expect(await fixtures.stopped == ["f1", "f1"])
    }

    /// #438: a prompt sent to a session's agent after the app is linked (its pushes are live only).
    @Test func promptSendsTheTextToTheSessionsAgent() async {
        let fixtures = FakeFixtures()
        let body = Data(#"{"session":"ui-f1:s1","text":"Ask the phone for approval"}"#.utf8)
        let response = await HarnessRouter(fixtures: fixtures)
            .handle(HarnessRequest(method: "POST", path: "/daemons/f1/prompt", body: body))
        #expect(response.status == 204)
        let prompts = await fixtures.prompts
        #expect(prompts.map(\.0) == ["f1"])
        #expect(prompts.map(\.1) == [FixturePrompt(session: "ui-f1:s1", text: "Ask the phone for approval")])
    }

    @Test(arguments: ["", "not json", #"{"text":"x"}"#, #"{"session":"ui-f1:s1"}"#,
                      #"{"session":"nohost","text":"x"}"#, #"{"session":"ui-f1:s1","text":""}"#])
    func aBadPromptIsRefusedWithoutSending(body: String) async {
        let fixtures = FakeFixtures()
        let response = await HarnessRouter(fixtures: fixtures)
            .handle(HarnessRequest(method: "POST", path: "/daemons/f1/prompt", body: Data(body.utf8)))
        #expect(response.status == 400)
        #expect(await fixtures.prompts.isEmpty)
    }

    @Test func promptOnAnUnknownFixtureIs404AndAFailureIs500() async {
        let fixtures = FakeFixtures()
        let body = Data(#"{"session":"ui-f1:s1","text":"x"}"#.utf8)
        let router = HarnessRouter(fixtures: fixtures)
        #expect(await router.handle(HarnessRequest(method: "POST", path: "/daemons/nope/prompt", body: body)).status == 404)
        await fixtures.fail(with: Boom())
        let failed = await router.handle(HarnessRequest(method: "POST", path: "/daemons/f1/prompt", body: body))
        #expect(failed.status == 500)
        #expect(error(failed) == "the daemon exploded")
    }

    /// #1173: a repo file as on disk, for an edit made on the phone.
    @Test func fileReturnsTheReposFile() async throws {
        let fixtures = FakeFixtures()
        let body = Data(#"{"project":"demo","path":"docs/README.md"}"#.utf8)
        let response = await HarnessRouter(fixtures: fixtures).handle(HarnessRequest(method: "POST", path: "/daemons/f1/file", body: body))
        #expect(response.status == 200)
        #expect(try JSONDecoder().decode(FixtureFileContent.self, from: response.body) == FixtureFileContent(text: "# demo\nhello"))
        #expect(await fixtures.reads.map(\.1) == [FixtureFileRead(project: "demo", path: "docs/README.md")])
    }

    /// Only a file inside one of the fixture's repos: never absolute, `..` or an empty part.
    @Test(arguments: ["", "not json", #"{"project":"demo"}"#, #"{"project":"","path":"a"}"#, #"{"project":"..","path":"a"}"#,
                      #"{"project":"a/b","path":"a"}"#, #"{"project":"demo","path":""}"#, #"{"project":"demo","path":"/etc/hosts"}"#,
                      #"{"project":"demo","path":"../x"}"#, #"{"project":"demo","path":"a/../../x"}"#, #"{"project":"demo","path":"a//b"}"#])
    func aBadFileReadIsRefused(body: String) async {
        let fixtures = FakeFixtures()
        let response = await HarnessRouter(fixtures: fixtures)
            .handle(HarnessRequest(method: "POST", path: "/daemons/f1/file", body: Data(body.utf8)))
        #expect(response.status == 400)
        #expect(await fixtures.reads.isEmpty)
    }

    @Test func fileOnAnUnknownFixtureIs404AndAFailureIs500() async {
        let fixtures = FakeFixtures()
        let body = Data(#"{"project":"demo","path":"README.md"}"#.utf8)
        let router = HarnessRouter(fixtures: fixtures)
        #expect(await router.handle(HarnessRequest(method: "POST", path: "/daemons/nope/file", body: body)).status == 404)
        #expect(await router.handle(HarnessRequest(method: "GET", path: "/daemons/f1/file")).status == 405)
        await fixtures.fail(with: Boom())
        #expect(await router.handle(HarnessRequest(method: "POST", path: "/daemons/f1/file", body: body)).status == 500)
    }

    /// #1173: a file's preview tab opened in a session, as a local client.
    @Test func previewOpenOpensTheTab() async {
        let fixtures = FakeFixtures()
        let body = Data(#"{"session":"ui-f1:s1","path":"README.md"}"#.utf8)
        let router = HarnessRouter(fixtures: fixtures)
        #expect(await router.handle(HarnessRequest(method: "POST", path: "/daemons/f1/preview-open", body: body)).status == 204)
        #expect(await fixtures.previews.map(\.1) == [FixturePreviewOpen(session: "ui-f1:s1", path: "README.md")])
        #expect(await router.handle(HarnessRequest(method: "POST", path: "/daemons/nope/preview-open", body: body)).status == 404)
        #expect(await router.handle(HarnessRequest(method: "GET", path: "/daemons/f1/preview-open")).status == 405)
        for bad in ["", #"{"session":"nohost","path":"a"}"#, #"{"session":"ui-f1:s1","path":""}"#] {
            #expect(await router.handle(HarnessRequest(method: "POST", path: "/daemons/f1/preview-open", body: Data(bad.utf8))).status == 400)
        }
        await fixtures.fail(with: Boom())
        #expect(await router.handle(HarnessRequest(method: "POST", path: "/daemons/f1/preview-open", body: body)).status == 500)
    }

    /// #1647: a browser tab at a URL opened in a session, as a local client.
    @Test func browserOpenOpensTheTab() async {
        let fixtures = FakeFixtures()
        let body = Data(#"{"session":"ui-f1:s1","url":"https://a.test/"}"#.utf8)
        let router = HarnessRouter(fixtures: fixtures)
        #expect(await router.handle(HarnessRequest(method: "POST", path: "/daemons/f1/browser-open", body: body)).status == 204)
        #expect(await fixtures.browsers.map(\.1) == [FixtureBrowserOpen(session: "ui-f1:s1", url: "https://a.test/")])
        #expect(await router.handle(HarnessRequest(method: "POST", path: "/daemons/nope/browser-open", body: body)).status == 404)
        #expect(await router.handle(HarnessRequest(method: "GET", path: "/daemons/f1/browser-open")).status == 405)
        for bad in ["", #"{"session":"nohost","url":"a"}"#, #"{"session":"ui-f1:s1","url":""}"#] {
            #expect(await router.handle(HarnessRequest(method: "POST", path: "/daemons/f1/browser-open", body: Data(bad.utf8))).status == 400)
        }
        await fixtures.fail(with: Boom())
        #expect(await router.handle(HarnessRequest(method: "POST", path: "/daemons/f1/browser-open", body: body)).status == 500)
    }

    /// #1263: a session's daemon layout as a local client reads it (the iOS split must leave it untouched).
    @Test func layoutReadsASessionsDaemonLayout() async throws {
        let fixtures = FakeFixtures()
        let body = Data(#"{"session":"ui-f1:s1"}"#.utf8)
        let router = HarnessRouter(fixtures: fixtures)
        let response = await router.handle(HarnessRequest(method: "POST", path: "/daemons/f1/layout", body: body))
        #expect(response.status == 200)
        let layout = try JSONDecoder().decode(SessionLayout.self, from: response.body)
        #expect(layout.sideCollapsed && layout.sideFraction == 0.3 && layout.main == [.diff])
        #expect(await fixtures.layoutReads.map(\.1) == [FixtureLayoutRead(session: "ui-f1:s1")])
        #expect(await router.handle(HarnessRequest(method: "POST", path: "/daemons/nope/layout", body: body)).status == 404)
        #expect(await router.handle(HarnessRequest(method: "GET", path: "/daemons/f1/layout")).status == 405)
        for bad in ["", #"{"session":"nohost"}"#] {
            #expect(await router.handle(HarnessRequest(method: "POST", path: "/daemons/f1/layout", body: Data(bad.utf8))).status == 400)
        }
        await fixtures.fail(with: Boom())
        #expect(await router.handle(HarnessRequest(method: "POST", path: "/daemons/f1/layout", body: body)).status == 500)
    }

    /// #1141: `person-gate` restarts the fixture gated (204), `person-ask` returns the asker's outcome (200).
    @Test func personGateAndAskReachTheFixture() async throws {
        let fixtures = FakeFixtures()
        let router = HarnessRouter(fixtures: fixtures)
        #expect(await router.handle(HarnessRequest(method: "POST", path: "/daemons/f1/person-gate")).status == 204)
        #expect(await fixtures.gated == ["f1"])
        let asked = await router.handle(HarnessRequest(method: "POST", path: "/daemons/f1/person-ask"))
        #expect(asked.status == 200)
        #expect(try JSONDecoder().decode(FixturePersonOutcome.self, from: asked.body)
            == FixturePersonOutcome(outcome: .refused, code: "personDenied"))
        #expect(await fixtures.asked == ["f1"])
    }

    /// #1248: `restart-when-idle` asks the fixture's daemon for a holding drain (204).
    @Test func restartWhenIdleReachesTheFixture() async {
        let fixtures = FakeFixtures()
        let router = HarnessRouter(fixtures: fixtures)
        #expect(await router.handle(HarnessRequest(method: "POST", path: "/daemons/f1/restart-when-idle")).status == 204)
        #expect(await fixtures.restartsWhenIdle == ["f1"])
        #expect(await router.handle(HarnessRequest(method: "GET", path: "/daemons/f1/restart-when-idle")).status == 405)
    }

    /// #1593: a step is decoded and passed on, an empty body only reads, and the state comes back.
    @Test func mergeQueueStepsReachTheFixture() async throws {
        let fixtures = FakeFixtures()
        let router = HarnessRouter(fixtures: fixtures)
        let path = "/daemons/f1/merge-queue"
        let answer = await router.handle(HarnessRequest(method: "POST", path: path, body: Data(#"{"propose":"make fast"}"#.utf8)))
        #expect(answer.status == 200)
        #expect(try JSONDecoder().decode(FixtureQueueState.self, from: answer.body).queued == "verifying")
        #expect(await router.handle(HarnessRequest(method: "POST", path: path)).status == 200)
        #expect(await fixtures.queueSteps == [FixtureQueueStep(propose: "make fast"), FixtureQueueStep()])
        #expect(await router.handle(HarnessRequest(method: "POST", path: path, body: Data("[".utf8))).status == 400)
        #expect(await router.handle(HarnessRequest(method: "GET", path: path)).status == 405)
    }

    @Test(arguments: ["merge-queue", "person-gate", "person-ask", "restart-when-idle"])
    func personRoutesOnAnUnknownFixtureAre404AndAFailureIs500(route: String) async {
        let fixtures = FakeFixtures()
        let router = HarnessRouter(fixtures: fixtures)
        #expect(await router.handle(HarnessRequest(method: "POST", path: "/daemons/nope/\(route)")).status == 404)
        await fixtures.fail(with: Boom())
        let failed = await router.handle(HarnessRequest(method: "POST", path: "/daemons/f1/\(route)"))
        #expect(failed.status == 500)
        #expect(error(failed) == "the daemon exploded")
    }

    /// #1185: an iOS capture run asks for 9:41 and an appearance on its own simulator (the runner can't run simctl).
    @Test func lookReachesTheSimulatorAndIsChecked() async throws {
        let fixtures = FakeFixtures()
        let router = HarnessRouter(fixtures: fixtures)
        let udid = "0B2E1C5A-1D2F-4A57-9E3B-2C7D8F9A0B1C"
        let set = await router.handle(HarnessRequest(method: "POST", path: "/simulators/\(udid)/look", body: Data(#"{"appearance":"dark"}"#.utf8)))
        #expect(set.status == 204)
        #expect(await fixtures.looks.map(\.0) == [udid])
        #expect(await fixtures.looks.map(\.1) == [SimulatorLook(appearance: "dark")])
        let badUDID = await router.handle(HarnessRequest(method: "POST", path: "/simulators/booted/look", body: Data(#"{"appearance":"dark"}"#.utf8)))
        #expect(badUDID.status == 400)
        let badLook = await router.handle(HarnessRequest(method: "POST", path: "/simulators/\(udid)/look", body: Data(#"{"appearance":"sepia"}"#.utf8)))
        #expect(badLook.status == 400)
        #expect(await router.handle(HarnessRequest(method: "POST", path: "/simulators/\(udid)/look", body: Data("x".utf8))).status == 400)
        #expect(await router.handle(HarnessRequest(method: "GET", path: "/simulators/\(udid)/look")).status == 405)
        #expect(await fixtures.looks.count == 1)
        await fixtures.fail(with: Boom())
        let failed = await router.handle(HarnessRequest(method: "POST", path: "/simulators/\(udid)/look", body: Data(#"{"appearance":"light"}"#.utf8)))
        #expect(failed.status == 500)
        #expect(error(failed) == "the daemon exploded")
    }

    @Test func aLookIsTheStatusBarAt941AndTheAppearance() throws {
        let udid = "0B2E1C5A-1D2F-4A57-9E3B-2C7D8F9A0B1C"
        #expect(SimulatorLook(appearance: "light").simctlCommands(udid: udid) == [
            ["simctl", "status_bar", udid, "override", "--time", "9:41", "--dataNetwork", "wifi", "--wifiMode", "active", "--wifiBars", "3",
             "--cellularMode", "active", "--cellularBars", "4", "--batteryState", "charged", "--batteryLevel", "100"],
            ["simctl", "ui", udid, "appearance", "light"],
        ])
        // The capture's teardown: the real status bar back, light.
        let reset = SimulatorLook(appearance: "light", clearsStatusBar: true)
        #expect(reset.simctlCommands(udid: udid) == [["simctl", "status_bar", udid, "clear"], ["simctl", "ui", udid, "appearance", "light"]])
        #expect(try JSONDecoder().decode(SimulatorLook.self, from: Data(#"{"appearance":"dark"}"#.utf8)) == SimulatorLook(appearance: "dark"))
        #expect(try JSONDecoder().decode(SimulatorLook.self, from: Data(#"{"appearance":"light","clearsStatusBar":true}"#.utf8)) == reset)
    }

    /// #1214: an iOS capture run posts a real notification to its own simulator's app (the runner can't run simctl).
    @Test func pushReachesTheSimulatorAndIsChecked() async throws {
        let fixtures = FakeFixtures()
        let router = HarnessRouter(fixtures: fixtures)
        let udid = "0B2E1C5A-1D2F-4A57-9E3B-2C7D8F9A0B1C"
        let body = #"{"bundleID":"com.butitworks.percolator.ios.debug","title":"Demo · Goose Alarm","body":"Approval needed: Bash","category":"approval","threadID":"t1"}"#
        let sent = await router.handle(HarnessRequest(method: "POST", path: "/simulators/\(udid)/push", body: Data(body.utf8)))
        #expect(sent.status == 204)
        #expect(await fixtures.pushes.map(\.0) == [udid])
        #expect(await fixtures.pushes.map(\.1) == [SimulatorPush(
            bundleID: "com.butitworks.percolator.ios.debug", title: "Demo · Goose Alarm", body: "Approval needed: Bash", category: "approval",
            threadID: "t1")])
        #expect(await router.handle(HarnessRequest(method: "POST", path: "/simulators/booted/push", body: Data(body.utf8))).status == 400)
        #expect(await router.handle(HarnessRequest(method: "POST", path: "/simulators/\(udid)/push", body: Data("x".utf8))).status == 400)
        for bad in [#"{"bundleID":"","title":"t","body":"b"}"#, #"{"bundleID":"com.x; rm","title":"t","body":"b"}"#,
                    #"{"bundleID":"com.x","title":"","body":""}"#] {
            #expect(await router.handle(HarnessRequest(method: "POST", path: "/simulators/\(udid)/push", body: Data(bad.utf8))).status == 400)
        }
        #expect(await router.handle(HarnessRequest(method: "GET", path: "/simulators/\(udid)/push")).status == 405)
        #expect(await fixtures.pushes.count == 1)
        await fixtures.fail(with: Boom())
        let failed = await router.handle(HarnessRequest(method: "POST", path: "/simulators/\(udid)/push", body: Data(body.utf8)))
        #expect(failed.status == 500)
        #expect(error(failed) == "the daemon exploded")
    }

    /// A plain `aps` alert: no `mutable-content`, so the app's service extension (which opens sealed relay pushes) stays
    /// out and iOS shows the words as given, with the category's actions.
    @Test func aPushIsAPlainAlertWithTheAppsCategory() throws {
        let push = SimulatorPush(bundleID: "com.x.app", title: "T", body: "B", category: "approval", threadID: "t1")
        let payload = try #require(try JSONSerialization.jsonObject(with: push.payload()) as? [String: Any])
        let aps = try #require(payload["aps"] as? [String: Any])
        #expect(aps["alert"] as? [String: String] == ["title": "T", "body": "B"])
        #expect(aps["category"] as? String == "approval")
        #expect(aps["thread-id"] as? String == "t1")
        #expect(aps["mutable-content"] == nil)
        #expect(payload.count == 1)
        let bare = SimulatorPush(bundleID: "com.x.app", title: "T", body: "")
        let bareAPS = try #require((try JSONSerialization.jsonObject(with: bare.payload()) as? [String: Any])?["aps"] as? [String: Any])
        #expect(bareAPS["category"] == nil)
        #expect(bareAPS["thread-id"] == nil)
        #expect(push.simctlCommand(udid: "U", payloadPath: "/tmp/p.json") == ["simctl", "push", "U", "com.x.app", "/tmp/p.json"])
        // Past APNs' 4 KB the push is refused before simctl.
        #expect(SimulatorPush(bundleID: "com.x.app", title: "T", body: String(repeating: "x", count: 4100)).problem != nil)
    }

    @Test(arguments: [("GET", "/daemons", 405), ("PUT", "/daemons/f1", 405), ("POST", "/health", 405), ("GET", "/nope", 404),
                      ("DELETE", "/daemons/a/b", 404), ("GET", "/", 404), ("POST", "/daemons/f1/browser-close", 404), ("GET", "/daemons/f1/prompt", 405),
                      ("GET", "/daemons/f1/person-gate", 405), ("DELETE", "/daemons/f1/person-ask", 405),
                      ("POST", "/daemons/f1/other", 404), ("POST", "/simulators/0B2E1C5A-1D2F-4A57-9E3B-2C7D8F9A0B1C/other", 404)])
    func otherRoutesAreRefused(method: String, path: String, status: Int) async {
        let fixtures = FakeFixtures()
        let response = await HarnessRouter(fixtures: fixtures).handle(HarnessRequest(method: method, path: path))
        #expect(response.status == status)
        #expect(await fixtures.started.isEmpty)
        #expect(await fixtures.stopped.isEmpty)
    }
}

@Suite(.timeLimit(.minutes(1))) struct HarnessCommandTests {
    @Test func parsesEveryFlag() throws {
        let command = try HarnessCommand(arguments: ["--daemon", "/bin/d", "--port-file", "/tmp/p", "--home-root", "/tmp/r", "--port", "80"])
        #expect(command.daemon.path == "/bin/d" && command.portFile.path == "/tmp/p" && command.homeRoot.path == "/tmp/r" && command.port == 80)
    }

    @Test func homeRootAndPortDefault() throws {
        let command = try HarnessCommand(arguments: ["--port-file", "/tmp/p", "--daemon", "/bin/d"])
        #expect(command.homeRoot.path == "/tmp" && command.port == 0)
    }

    @Test(arguments: [
        [String](), ["--daemon", "/bin/d"], ["--port-file", "/tmp/p"], ["--daemon"], ["--daemon", "", "--port-file", "/p"],
        ["--daemon", "/d", "--port-file", "/p", "--port", "70000"], ["--daemon", "/d", "--port-file", "/p", "--verbose"],
    ])
    func refusesBadArguments(arguments: [String]) {
        #expect(throws: HarnessCommand.UsageError.self) { try HarnessCommand(arguments: arguments) }
    }

    @Test func tokensAre256RandomBitsInHex() {
        let first = HarnessCommand.makeToken()
        #expect(first.count == 64 && first.allSatisfy { "0123456789abcdef".contains($0) })
        #expect(HarnessCommand.makeToken() != first)
    }
}

@Suite(.timeLimit(.minutes(1))) struct HarnessServerTests {
    static let token = "s3cret"

    /// The head every accepted request carries: the bound port's Host and the bearer token.
    static func trusted(_ requestLine: String, port: UInt16, _ extra: String = "") -> String {
        "\(requestLine)\r\nHost: 127.0.0.1:\(port)\r\nAuthorization: Bearer \(token)\r\n\(extra)"
    }

    @Test func parsesTheRequestLineLengthAndHeaders() throws {
        let head = "POST /daemons HTTP/1.1\r\nHost: x\r\nContent-length: 12\r\nX-A:  1 "
        let parsed = try #require(HarnessServer.parse(head: head))
        #expect(parsed.request.method == "POST" && parsed.request.path == "/daemons" && parsed.length == 12)
        #expect(parsed.headers.map(\.name) == ["host", "content-length", "x-a"])
        #expect(parsed.headers.map(\.value) == ["x", "12", "1"])
        #expect(HarnessServer.parse(head: "GET /health HTTP/1.1")?.length == 0)
    }

    @Test(arguments: ["GET /x", "GET x HTTP/1.1", "GET /x SPDY/3", "POST /x HTTP/1.1\r\nContent-Length: -1", "POST /x HTTP/1.1\r\nContent-Length: z"])
    func refusesMalformedHeads(head: String) {
        #expect(HarnessServer.parse(head: head) == nil)
    }

    @Test func acceptsTheTokenOnTheBoundHost() throws {
        let headers = try #require(HarnessServer.parse(head: Self.trusted("GET /health HTTP/1.1", port: 4100))).headers
        #expect(HarnessServer.refusal(headers: headers, port: 4100, token: Self.token) == nil)
    }

    /// A DNS-rebinding page reaches 127.0.0.1 under its own Host and with an Origin, and can't read the port file.
    @Test(arguments: [
        ("Host: 127.0.0.1:4100", 401), ("Host: 127.0.0.1:4100\r\nAuthorization: Bearer nope", 401),
        ("Host: 127.0.0.1:4100\r\nAuthorization: s3cret", 401), ("Host: 127.0.0.1:4100\r\nAuthorization: Bearer s3cret2", 401),
        ("Authorization: Bearer s3cret", 403), ("Host: evil.example:4100\r\nAuthorization: Bearer s3cret", 403),
        ("Host: localhost:4100\r\nAuthorization: Bearer s3cret", 403), ("Host: 127.0.0.1:4101\r\nAuthorization: Bearer s3cret", 403),
        ("Host: 127.0.0.1\r\nAuthorization: Bearer s3cret", 403),
        ("Host: 127.0.0.1:4100\r\nHost: evil.example\r\nAuthorization: Bearer s3cret", 403),
        ("Host: 127.0.0.1:4100\r\nAuthorization: Bearer s3cret\r\nAuthorization: Bearer s3cret", 401),
        ("Host: 127.0.0.1:4100\r\nAuthorization: Bearer s3cret\r\nOrigin: http://evil.example", 403),
        ("Host: 127.0.0.1:4100\r\nAuthorization: Bearer s3cret\r\nOrigin: null", 403),
        ("Host: 127.0.0.1:4100\r\nAuthorization: Bearer s3cret\r\norigin: http://127.0.0.1:4100", 403),
    ])
    func refusesWhatAWebPageCouldSend(headerLines: String, status: Int) throws {
        let headers = try #require(HarnessServer.parse(head: "GET /health HTTP/1.1\r\n\(headerLines)")).headers
        #expect(HarnessServer.refusal(headers: headers, port: 4100, token: Self.token)?.status == status)
    }

    @Test func servesOverLoopback() async throws {
        let server = try await HarnessServer.start(token: Self.token) { request in
            HarnessResponse(status: 200, body: Data("\(request.method) \(request.path) \(request.body.count)".utf8))
        }
        defer { server.stop() }
        var post = URLRequest(url: URL(string: "http://127.0.0.1:\(server.port)/daemons")!)
        post.httpMethod = "POST"
        post.httpBody = Data(#"{"project":"x"}"#.utf8)
        post.setValue("Bearer \(Self.token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: post)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        #expect(String(decoding: data, as: UTF8.self) == "POST /daemons 15")
    }

    @Test func refusesAnUntrustedRequestWithoutCallingTheHandler() async throws {
        let called = CallCount()
        let server = try await HarnessServer.start(token: Self.token) { _ in
            await called.add()
            return HarnessResponse(status: 200)
        }
        defer { server.stop() }
        let port = server.port
        let noToken = await Self.exchange(port: port, Data("POST /daemons HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n\r\n".utf8))
        let foreignHost = await Self.exchange(port: port, Data("POST /daemons HTTP/1.1\r\nHost: evil.example:\(port)\r\nAuthorization: Bearer \(Self.token)\r\n\r\n".utf8))
        let origin = await Self.exchange(port: port, Data((Self.trusted("POST /daemons HTTP/1.1", port: port, "Origin: http://evil.example\r\n") + "\r\n").utf8))
        #expect(noToken.hasPrefix("HTTP/1.1 401 "))
        #expect(foreignHost.hasPrefix("HTTP/1.1 403 "))
        #expect(origin.hasPrefix("HTTP/1.1 403 "))
        #expect(await called.count == 0)
    }

    @Test func refusesAnOversizedBodyWithoutCallingTheHandler() async throws {
        let called = CallCount()
        let server = try await HarnessServer.start(token: Self.token) { _ in
            await called.add()
            return HarnessResponse(status: 200)
        }
        defer { server.stop() }
        // Only the head: the server answers from the declared length, before any body.
        let head = Self.trusted("POST /daemons HTTP/1.1", port: server.port, "Content-Length: \(HarnessServer.maxBodyBytes + 1)\r\n\r\n")
        let answer = await Self.exchange(port: server.port, Data(head.utf8))
        #expect(answer.hasPrefix("HTTP/1.1 413 "))
        #expect(await called.count == 0)
    }

    @Test func answersAMalformedRequestWith400() async throws {
        let server = try await HarnessServer.start(token: Self.token) { _ in HarnessResponse(status: 200) }
        defer { server.stop() }
        let answer = await Self.exchange(port: server.port, Data("HELLO\r\n\r\n".utf8))
        #expect(answer.hasPrefix("HTTP/1.1 400 "))
    }

    @Test func readsABodyThatArrivesAfterTheHead() async throws {
        let server = try await HarnessServer.start(token: Self.token) { request in
            HarnessResponse(status: 200, body: request.body)
        }
        defer { server.stop() }
        let head = Self.trusted("POST /daemons HTTP/1.1", port: server.port, "Content-Length: 11\r\n\r\n")
        let answer = await Self.exchange(port: server.port, [Data(head.utf8), Data("hello".utf8), Data(" world".utf8)])
        #expect(answer.hasPrefix("HTTP/1.1 200 "))
        #expect(answer.hasSuffix("\r\n\r\nhello world"))
    }

    @Test func aPortInUseFailsTheStart() async throws {
        let first = try await HarnessServer.start(token: Self.token) { _ in HarnessResponse(status: 200) }
        defer { first.stop() }
        await #expect(throws: (any Error).self) {
            let second = try await HarnessServer.start(port: first.port, token: Self.token) { _ in HarnessResponse(status: 200) }
            second.stop()
        }
    }

    /// Sends `bytes` on a raw connection and returns everything the server wrote until it closed.
    static func exchange(port: UInt16, _ bytes: Data) async -> String {
        await exchange(port: port, [bytes])
    }

    /// Sends each part as its own write, 50 ms apart (so the server reads them separately).
    static func exchange(port: UInt16, _ parts: [Data]) async -> String {
        let connection = NWConnection(
            host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: LoopbackSource.tcpParameters(forHost: "127.0.0.1")
        )
        connection.start(queue: .global())
        defer { connection.cancel() }
        for (index, part) in parts.enumerated() {
            if index > 0 {
                do { try await Task.sleep(for: .milliseconds(50)) } catch { return "" }
            }
            connection.send(content: part, completion: .idempotent)
        }
        var received = Data()
        while true {
            let chunk: Data? = await withCheckedContinuation { continuation in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { data, _, _, error in
                    continuation.resume(returning: error == nil && data?.isEmpty == false ? data : nil)
                }
            }
            guard let chunk else { break }
            received.append(chunk)
        }
        return String(decoding: received, as: UTF8.self)
    }
}

private actor CallCount {
    var count = 0
    func add() { count += 1 }
}
