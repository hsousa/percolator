import Foundation
import Testing
import PercolatorProtocol
import Synchronization
@testable import PercolatorCore

/// One panel run (#1417, ADR 0050): what the program gets (stdin, environment, working directory) and how each way of
/// failing reads.
@Suite(.timeLimit(.minutes(1))) struct PanelRunnerTests {
    struct Rig {
        let temp: TempDir
        let folder: URL
        let data: URL
        let checkout: URL
        let context: PanelContext

        static func make(manifest: String = PanelFake.manifest) throws -> Rig {
            let temp = try TempDir()
            let folder = temp.url.appending(path: "panels/prs", directoryHint: .isDirectory)
            let data = temp.url.appending(path: "data", directoryHint: .isDirectory)
            let checkout = temp.url.appending(path: "repo", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: checkout, withIntermediateDirectories: true)
            try PanelFake.install(at: folder, manifest: manifest)
            let host = HostID(rawValue: "h")
            let project = Project(
                id: ProjectID(host: host, local: "p"), name: "snout", path: checkout.path, isGitRepository: true,
                remotes: [GitRemote(name: "upstream", url: "git@example.com:u/snout.git"), GitRemote(name: "origin", url: "git@example.com:me/snout.git")])
            let session = Session(
                id: SessionID(host: host, local: "s"), projectID: project.id, name: "Fix it", workspace: .root, status: .idle, agents: [],
                createdAt: Date(), lastActivityAt: Date())
            let context = PanelContext(host: host, project: project, session: session, checkout: checkout, branch: "main")
            return Rig(temp: temp, folder: folder, data: data, checkout: checkout, context: context)
        }

        var definition: PanelDefinition {
            PanelDefinition(name: "prs", folder: folder, source: .host, manifest: Result { try PanelManifest.parse(Data(contentsOf: folder.appending(path: "panel.json"))) }.mapError { _ in .missing })
        }

        var manifest: PanelManifest { get throws { try definition.manifest.get() } }

        var cacheRoot: URL { temp.url.appending(path: "cache", directoryHint: .isDirectory) }

        func run(clock: any Clock<Duration> = ContinuousClock(), state: [String: JSONValue]? = nil, props: [String: JSONValue]? = nil) async throws -> PanelTree {
            try await output(clock: clock, state: state, props: props).tree
        }

        func output(clock: any Clock<Duration> = ContinuousClock(), state: [String: JSONValue]? = nil, props: [String: JSONValue]? = nil) async throws -> PanelRunOutput {
            let runner = PanelRunner(processes: ProcessRunner(clock: clock), cacheRoot: cacheRoot, environment: PanelFake.environment(data))
            return try await runner.run(
                definition, manifest: try manifest, event: .object(["kind": .string("open")]), state: state, props: props, context: context)
        }

        func failure(clock: any Clock<Duration> = ContinuousClock()) async -> PanelRunFailure? {
            do {
                _ = try await run(clock: clock)
                return nil
            } catch {
                return error as? PanelRunFailure
            }
        }

        func write(_ text: String, _ name: String) throws { try PanelFake.write(text, name, in: data) }
        func read(_ name: String) throws -> String { try String(contentsOf: data.appending(path: name), encoding: .utf8) }
    }

    @Test func theProgramGetsItsInputEnvironmentAndCheckout() async throws {
        let rig = try Rig.make()
        defer { rig.temp.remove() }
        try rig.write(PanelFake.tree("Hello"), "out.json")
        let tree = try await rig.run(state: ["scope": .string("mine")], props: ["limit": .number(3)])
        #expect(PanelFake.title(tree) == "Hello")

        let input = try JSONDecoder().decode(JSONValue.self, from: Data(rig.read("seen.json").utf8))
        #expect(input["event"] == .object(["kind": .string("open")]))
        #expect(input["state"] == .object(["scope": .string("mine")]))
        #expect(input["props"] == .object(["limit": .number(3), "repo": .string("x")]))
        #expect(input["context"] == .object([
            "host": .string("h"), "path": .string(rig.checkout.path), "branch": .string("main"), "repo": .string("git@example.com:me/snout.git"),
            "project": .object(["id": .string("h:p"), "name": .string("snout"), "path": .string(rig.checkout.path)]),
            "session": .object(["id": .string("h:s"), "name": .string("Fix it")]),
        ]))
        let seenEnv = try rig.read("seen.env").split(separator: "\n").map(String.init)
        #expect(seenEnv == [
            "PERCOLATOR_BRANCH=main", "PERCOLATOR_HOST=h", "PERCOLATOR_PANEL=prs", "PERCOLATOR_PANEL_CACHE=\(rig.cacheRoot.path)/host/prs",
            "PERCOLATOR_PANEL_DIR=\(rig.folder.path)",
            "PERCOLATOR_PATH=\(rig.checkout.path)", "PERCOLATOR_PROJECT=snout", "PERCOLATOR_PROJECT_ID=h:p",
            "PERCOLATOR_PROJECT_PATH=\(rig.checkout.path)", "PERCOLATOR_REPO=git@example.com:me/snout.git", "PERCOLATOR_SESSION_ID=h:s",
        ])
        var isDirectory: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: rig.cacheRoot.appending(path: "host/prs").path, isDirectory: &isDirectory) && isDirectory.boolValue)
        let project = PanelDefinition(name: "prs", folder: rig.folder, source: .project, manifest: .failure(.missing))
        #expect(PanelRunner(cacheRoot: rig.cacheRoot, environment: { [:] }).cache(for: project, project: rig.context.project)
            == rig.cacheRoot.appending(path: "project-p/prs", directoryHint: .isDirectory))
        let cwd = try rig.read("seen.cwd").trimmingCharacters(in: .newlines)
        #expect(URL(fileURLWithPath: cwd).resolvingSymlinksInPath() == rig.checkout.resolvingSymlinksInPath(), "\(cwd)")
    }

    /// #1426: `panel_check` shows a good run's standard error too (its tail); none reads nil.
    @Test func aGoodRunKeepsItsStandardErrorTail() async throws {
        let rig = try Rig.make()
        defer { rig.temp.remove() }
        try rig.write(PanelFake.tree("One"), "out.json")
        #expect(try await rig.output().stderr == nil)
        try rig.write(String(repeating: "x", count: 10_000) + "warned\n", "stderr")
        let output = try await rig.output()
        #expect(PanelFake.title(output.tree) == "One" && output.stderr?.hasSuffix("warned") == true)
        #expect(output.stderr?.utf8.count ?? 0 <= PanelRunner.stderrTail)
    }

    @Test func aFailingExitKeepsItsStatusAndStandardErrorTail() async throws {
        let rig = try Rig.make()
        defer { rig.temp.remove() }
        try rig.write("3", "status")
        try rig.write(String(repeating: "x", count: 10_000) + "the end\n", "stderr")
        let failure = try #require(await rig.failure())
        #expect(failure.message == "The panel exited with status 3" && failure.exitCode == 3)
        #expect(failure.stderr?.hasSuffix("the end") == true && failure.stderr?.utf8.count ?? 0 <= PanelRunner.stderrTail)
    }

    @Test func aTimeoutKillsTheProgram() async throws {
        let rig = try Rig.make()
        defer { rig.temp.remove() }
        try rig.write("", "hang")
        let clock = ManualClock()
        async let failure = rig.failure(clock: clock)
        await clock.waitForSleepers(1)
        clock.advance(by: PanelManifest.defaultTimeout)
        #expect(await failure == PanelRunFailure(message: "The panel didn't finish within 30 s"))
    }

    @Test func tooMuchOutputFails() async throws {
        let rig = try Rig.make()
        defer { rig.temp.remove() }
        try rig.write("", "big")
        #expect(await rig.failure()?.message == "The panel printed more than 1024 KB")
    }

    @Test func outputThatIsntAValidTreeSaysWhy() async throws {
        let rig = try Rig.make()
        defer { rig.temp.remove() }
        #expect(await rig.failure() == PanelRunFailure(message: "The panel printed nothing", exitCode: 0))
        let cases: [(String, String)] = [
            ("not json", "The panel didn't print a view tree: not JSON"),
            (#"{"panelAPI":1}"#, #"The panel didn't print a view tree: missing "body""#),
            (#"{"panelAPI":2,"body":{"kind":"loading"}}"#, "The panel printed panelAPI 2 but panel.json declares 1"),
            (#"{"panelAPI":1,"body":{"kind":"carousel"}}"#, #"The view tree has a node "carousel" panelAPI 1 doesn't define"#),
            (#"{"panelAPI":1,"toolbar":[{"kind":"slider"}],"body":{"kind":"loading"}}"#,
             #"The view tree has a toolbar item "slider" panelAPI 1 doesn't define"#),
            (#"{"panelAPI":1,"toolbar":[{"kind":"menu","id":"m","title":"M","items":[{"kind":"search","id":"q"}]}],"body":{"kind":"loading"}}"#,
             #"The view tree has a toolbar menu item "search" panelAPI 1 doesn't define"#),
            (#"{"panelAPI":1,"body":{"kind":"list","sections":[{"id":"s","rows":[{"id":"r","title":"R","detail":{"kind":"map"}}]}]}}"#,
             #"The view tree has a node "map" panelAPI 1 doesn't define"#),
        ]
        for (output, message) in cases {
            try rig.write(output, "out.json")
            #expect(await rig.failure()?.message == message, "\(output)")
        }
    }

    static let sheetButton = #"{"title":"New","form":{"id":"f","fields":[{"kind":"slider","id":"x","label":"X"}],"submit":{"title":"Go","action":{"verb":"refresh"}}}}"#

    @Test func aToolbarButtonsSheetFormIsChecked() throws {
        let tree = try PercolatorJSON.decoder().decode(PanelTree.self, from: Data(
            #"{"panelAPI":1,"toolbar":[{"kind":"button",\#(Self.sheetButton.dropFirst())],"body":{"kind":"loading"}}"#.utf8))
        #expect(PanelTreeCheck.firstUnknown(in: tree) == #"form field "slider""#)
        let menu = try PercolatorJSON.decoder().decode(PanelTree.self, from: Data(
            #"{"panelAPI":1,"toolbar":[{"kind":"menu","id":"m","title":"M","items":[{"kind":"button",\#(Self.sheetButton.dropFirst())]}],"body":{"kind":"loading"}}"#.utf8))
        #expect(PanelTreeCheck.firstUnknown(in: menu) == #"form field "slider""#)
        let spaced = try PercolatorJSON.decoder().decode(PanelTree.self, from: Data(
            #"{"panelAPI":1,"toolbar":[{"kind":"search","id":"q"},{"kind":"spacer"}],"body":{"kind":"loading"}}"#.utf8))
        #expect(PanelTreeCheck.firstUnknown(in: spaced) == nil, "a spacer (#1494) is a known toolbar item")
    }

    /// Row ids are unique across a list, nested rows too (#1436): a repeat is the author's mistake, named now.
    @Test func aRowIdRepeatedAnywhereInAListIsNamed() throws {
        let manifest = try PanelManifest.parse(Data(PanelFake.manifest.utf8))
        let cases: [(String, String?)] = [
            (#"{"kind":"list","sections":[{"id":"a","rows":[{"id":"r","title":"R","children":[{"id":"build","title":"B"}]},{"id":"q","title":"Q","children":[{"id":"build","title":"B"}]}]}]}"#,
             "build"),
            (#"{"kind":"list","sections":[{"id":"a","rows":[{"id":"r","title":"R"}]},{"id":"b","rows":[{"id":"r","title":"R"}]}]}"#, "r"),
            (#"{"kind":"list","sections":[{"id":"a","rows":[{"id":"r","title":"R","children":[{"id":"s","title":"S"}]}]}]}"#, nil),
        ]
        for (body, repeated) in cases {
            let output = Data(#"{"panelAPI":1,"body":\#(body)}"#.utf8)
            let tree = try PercolatorJSON.decoder().decode(PanelTree.self, from: output)
            #expect(PanelTreeCheck.firstRepeatedRow(in: tree.body) == repeated, "\(body)")
            if let repeated {
                #expect(throws: PanelRunFailure(message: "The view tree has two rows with id \"\(repeated)\"", exitCode: 0)) {
                    try PanelRunner.tree(from: output, manifest: manifest, stderr: nil)
                }
            }
        }
    }

    /// #1566: a detail goes by its card's id, so a card with one can't share its id; without details repeats still draw.
    @Test func aRepeatedCardIdIsNamedOnlyWhenOneOfThemHasADetail() throws {
        let manifest = try PanelManifest.parse(Data(PanelFake.manifest.utf8))
        let cases: [(String, String, String?)] = [
            ("", "", nil), (#","lazyDetail":false"#, "", nil),
            (#","lazyDetail":true"#, "", "c"), ("", #","detail":{"kind":"loading"}"#, "c"),
        ]
        for (first, second, repeated) in cases {
            let output = Data(#"""
            {"panelAPI":1,"body":{"kind":"board","columns":[
              {"id":"x","title":"X","cards":[{"id":"c","title":"C"\#(first)},{"id":"other","title":"O","lazyDetail":true}]},
              {"id":"y","title":"Y","cards":[{"id":"c","title":"C"\#(second)}]}]}}
            """#.utf8)
            if let repeated {
                #expect(throws: PanelRunFailure(
                    message: "The view tree has two cards with id \"\(repeated)\", and one has a detail", exitCode: 0)) {
                    try PanelRunner.tree(from: output, manifest: manifest, stderr: nil)
                }
            } else {
                _ = try PanelRunner.tree(from: output, manifest: manifest, stderr: nil)
            }
        }
    }

    /// #1661: sections and entries draw by id, so a repeat is named wherever the detail is; two sections may share entry ids.
    @Test func aRepeatedSectionOrEntryIdInADetailIsNamed() throws {
        let manifest = try PanelManifest.parse(Data(PanelFake.manifest.utf8))
        func section(_ id: String, _ entries: String...) -> String {
            #"{"id":"\#(id)","entries":[\#(entries.map { #"{"id":"\#($0)","title":"T"}"# }.joined(separator: ","))]}"#
        }
        let details: [(String, String?)] = [
            ("\(section("a", "x", "y")),\(section("b", "x"))", nil),
            ("\(section("a", "x")),\(section("a", "y"))", #"sections with id "a""#),
            ("\(section("a")),\(section("b", "test", "test"))", #"entries with id "test" in section "b""#),
        ]
        for (sections, repeated) in details {
            let detail = #"{"kind":"detail","sections":[\#(sections)]}"#
            let bodies = [
                detail,
                #"{"kind":"list","sections":[{"id":"s","rows":[{"id":"r","title":"R"},{"id":"q","title":"Q","detail":\#(detail)}]}]}"#,
                #"{"kind":"board","columns":[{"id":"c","title":"C","cards":[{"id":"k","title":"K","detail":\#(detail)}]}]}"#,
            ]
            for body in bodies {
                let output = Data(#"{"panelAPI":1,"body":\#(body)}"#.utf8)
                if let repeated {
                    #expect(throws: PanelRunFailure(message: "The view tree has a detail with two \(repeated)", exitCode: 0)) {
                        try PanelRunner.tree(from: output, manifest: manifest, stderr: nil)
                    }
                } else {
                    _ = try PanelRunner.tree(from: output, manifest: manifest, stderr: nil)
                }
            }
        }
    }

    @Test func anUnknownKindAnywhereInTheTreeIsNamed() throws {
        let manifest = try PanelManifest.parse(Data(PanelFake.manifest.utf8))
        let cases: [(String, String?)] = [
            (#"{"kind":"list","header":[{"kind":"chart"}],"sections":[]}"#, #"node "chart""#),
            (#"{"kind":"list","sections":[{"id":"s","rows":[{"id":"r","title":"R","accessories":[{"kind":"spark"}]}]}]}"#, #"accessory "spark""#),
            (#"{"kind":"list","sections":[{"id":"s","rows":[{"id":"r","title":"R"}]}]}"#, nil),
            (#"{"kind":"form","id":"f","fields":[{"kind":"slider","id":"x","label":"X"}],"submit":{"title":"Go","action":{"verb":"refresh"}}}"#,
             #"form field "slider""#),
            (#"{"kind":"form","id":"f","fields":[],"submit":{"title":"Go","action":{"verb":"refresh"}}}"#, nil),
            (#"{"kind":"board","columns":[{"id":"c","title":"C","cards":[{"id":"k","title":"K","accessories":[{"kind":"gauge"}]}]}]}"#,
             #"accessory "gauge""#),
            (#"{"kind":"board","columns":[{"id":"c","title":"C","cards":[{"id":"k","title":"K"}]}]}"#, nil),
            // A form a button opens in a sheet (206, #1420): its fields are checked wherever the button is.
            (#"{"kind":"list","sections":[{"id":"s","rows":[{"id":"r","title":"R","actions":[\#(Self.sheetButton)]}]}]}"#, #"form field "slider""#),
            (#"{"kind":"detail","actions":[\#(Self.sheetButton)]}"#, #"form field "slider""#),
            (#"{"kind":"empty","title":"E","action":\#(Self.sheetButton)}"#, #"form field "slider""#),
            (#"{"kind":"grid","tiles":[{"id":"t","title":"T","actions":[\#(Self.sheetButton)]}]}"#, #"form field "slider""#),
            (#"{"kind":"board","columns":[{"id":"c","title":"C","cards":[{"id":"k","title":"K","actions":[\#(Self.sheetButton)]}]}]}"#,
             #"form field "slider""#),
            // A card's detail (234, #1566).
            (#"{"kind":"board","columns":[{"id":"c","title":"C","cards":[{"id":"k","title":"K","detail":{"kind":"chart"}}]}]}"#, #"node "chart""#),
            (#"{"kind":"board","columns":[{"id":"c","title":"C","cards":[{"id":"k","title":"K","detail":{"kind":"detail","text":"T"}}]}]}"#, nil),
            // A nested row (221, #1436) is checked like a top one.
            (#"{"kind":"list","sections":[{"id":"s","rows":[{"id":"r","title":"R","children":[{"id":"n","title":"N","accessories":[{"kind":"spark"}]}]}]}]}"#,
             #"accessory "spark""#),
        ]
        for (body, unknown) in cases {
            let output = Data(#"{"panelAPI":1,"body":\#(body)}"#.utf8)
            let tree = try PercolatorJSON.decoder().decode(PanelTree.self, from: output)
            #expect(PanelTreeCheck.firstUnknown(in: tree) == unknown, "\(body)")
            if let unknown {
                #expect(throws: PanelRunFailure(message: "The view tree has a \(unknown) panelAPI 1 doesn't define", exitCode: 0)) {
                    try PanelRunner.tree(from: output, manifest: manifest, stderr: nil)
                }
            }
        }
    }

    @Test func aRunPathOutsideTheFolderIsRefusedAndABareNameUsesPath() async throws {
        let escaping = try Rig.make(manifest: #"{"panelAPI":1,"capabilities":[],"title":"T","run":["../../data/run"]}"#)
        defer { escaping.temp.remove() }
        #expect(await escaping.failure()?.message == "panel.json's run names ../../data/run, outside the panel's folder")

        let bare = try Rig.make(manifest: #"{"panelAPI":1,"capabilities":[],"title":"T","run":["sh","-c","echo '{\"panelAPI\":1,\"body\":{\"kind\":\"loading\"}}'"]}"#)
        defer { bare.temp.remove() }
        let printed = try await bare.run().body
        #expect({ if case .loading = printed { true } else { false } }())

        let missing = try Rig.make(manifest: #"{"panelAPI":1,"capabilities":[],"title":"T","run":"./absent"}"#)
        defer { missing.temp.remove() }
        #expect(await missing.failure()?.message.hasPrefix("Couldn't run ./absent") == true)
        #expect(throws: PanelRunFailure(message: "panel.json's run names ./, which isn't a program")) {
            try PanelRunner.command(["./"], folder: missing.folder)
        }
        #expect(try PanelRunner.command(["./lib/../run", "a"], folder: missing.folder) == (missing.folder.appending(path: "run"), ["a"]))
    }

    @Test func theScriptRunnerIsLookedUpAtEachRun() async throws {
        let rig = try Rig.make(manifest: #"{"panelAPI":1,"capabilities":[],"title":"T","run":["percolator-panels","panel.js"]}"#)
        defer { rig.temp.remove() }
        let runner = rig.temp.url.appending(path: "bin/percolator-panels")
        try FakeExecutable.install("#!/bin/sh\necho '{\"panelAPI\":1,\"body\":{\"kind\":\"loading\"}}'\n", at: runner)
        let installed = Mutex(false)
        let panels = PanelRunner(scriptRunner: { installed.withLock { $0 } ? runner : nil }, environment: PanelFake.environment(rig.data))
        let event: JSONValue = .object(["kind": .string("open")])
        await #expect(throws: PanelRunFailure.self) {
            try await panels.run(rig.definition, manifest: try rig.manifest, event: event, state: nil, props: nil, context: rig.context)
        }
        // Built after the daemon started: the next run finds it.
        installed.withLock { $0 = true }
        let output = try await panels.run(rig.definition, manifest: try rig.manifest, event: event, state: nil, props: nil, context: rig.context)
        #expect({ if case .loading = output.tree.body { true } else { false } }())
    }

    @Test func percolatorPanelsIsTheBundledScriptRunnerNeverAPathLookup() throws {
        let folder = URL(fileURLWithPath: "/panels/mine")
        let runner = URL(fileURLWithPath: "/Applications/Percolator.app/Contents/Helpers/percolator-panels")
        #expect(try PanelRunner.command(["percolator-panels", "panel.js"], folder: folder, scriptRunner: runner) == (runner, ["panel.js"]))
        #expect(throws: PanelRunFailure.self) { try PanelRunner.command(["percolator-panels", "panel.js"], folder: folder) }
        // Only the bare name: a program of that name in the folder is the folder's.
        #expect(try PanelRunner.command(["./percolator-panels"], folder: folder, scriptRunner: runner).0 == folder.appending(path: "percolator-panels"))
    }

    @Test func cancellingTheRunStopsTheProgram() async throws {
        let rig = try Rig.make()
        defer { rig.temp.remove() }
        try rig.write("", "hang")
        let task = Task { try await rig.run() }
        #expect(await waitFor { FileManager.default.fileExists(atPath: rig.data.appending(path: "runs").path) })
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}
