import Foundation
import PercolatorClient
import PercolatorProtocol
import SlotsClient
import Testing
@testable import PercolatorCore

/// The daemon's agent and terminal launches get `<home>/xcslot/shims` first on PATH iff global `xcslot.shims` is on.
@Suite(.timeLimit(.minutes(1))) struct DaemonShimsDaemonTests {
    private struct Launched {
        var agentPath: String
        var terminalPath: String
        var agentZsh: [String: String]
        var terminalZdotdir: String
        var terminalShimsDir: String
        var shims: URL
        var wrapper: URL
        var installed: Bool
        var wrapperInstalled: Bool
    }

    /// `xcslot shims install <dir>`: empty stand-in shims and the document.
    private static let script = """
        #!/bin/sh
        [ "$1 $2 $4 $5 $6" = "shims install --json --api 1" ] || exit 0
        mkdir -p "$3"
        : > "$3/xcodebuild"
        printf '{"api":1,"kind":"shims","directory":"%s","shims":[{"tool":"xcodebuild","path":"%s/xcodebuild","change":"written"}]}' "$3" "$3"
        """

    private func launch(shimsSetting: Bool?) async throws -> Launched {
        let setup = try AgentDaemon()
        defer { setup.temp.remove() }
        if let shimsSetting {
            let json = #"""
            {"claude": {"binaryPath": "\#(setup.fake.executable.path)"},
             "env": {"FAKE_CLAUDE_DIR": "\#(setup.fake.directory.path)", "CLAUDE_CONFIG_DIR": "\#(setup.claudeHome.path)"},
             "xcslot": {"shims": \#(shimsSetting)}}
            """#
            try json.write(to: setup.paths.configFile, atomically: true, encoding: .utf8)
        }
        let shellDirectory = setup.temp.url.appending(path: "shell", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: shellDirectory, withIntermediateDirectories: true)
        let shell = try FakeShell(directory: shellDirectory)
        let xcslot = setup.temp.url.appending(path: "bin/xcslot")
        try FileManager.default.createDirectory(at: xcslot.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FakeExecutable.install(Self.script, at: xcslot)
        let home = setup.temp.url.path
        let daemon = try await Daemon(
            paths: setup.paths, version: "test", environment: { ["PATH": "/usr/bin:/bin", "HOME": home] },
            terminalShell: shell.executable, registry: ProcessGroupRegistry(), xcslotBinary: xcslot
        )
        try await daemon.start()
        defer { await daemon.stop() }
        let (client, session) = try await setup.connectWithSession()
        defer { Task { await client.close() } }

        try setup.fake.enqueue(["#await", FakeLine.initialize(), FakeLine.result("ok")])
        let agent = session.agents[0].id
        let (_, agentStream) = try await client.subscribe(agent: agent)
        var agentEvents = agentStream.makeAsyncIterator()
        #expect(try await client.request(.agentPrompt(AgentPromptParams(agentID: agent, text: "hi"))) == .accepted)
        _ = await agentEvents.collect { if case .turnCompleted = $0 { true } else { false } }
        let agentPath = try #require(setup.fake.launchPaths().first)
        let agentZsh = try #require(setup.fake.launchZshVariables().first)

        let info = try await client.openTerminal(session: session.id, cols: 80, rows: 24)
        let (_, terminalEvents) = try await client.subscribe(terminal: info.id)
        var output = ""
        var iterator = terminalEvents.makeAsyncIterator()
        func read(until marker: String) async -> Bool {
            while !output.contains(marker) {
                guard case .output(let data)? = await iterator.next() else { return false }
                output += String(decoding: data, as: UTF8.self)
            }
            return true
        }
        #expect(await read(until: "READY"))
        let commands = "echo <<\nenv PATH\necho ||\nenv ZDOTDIR\necho ||\nenv PERCOLATOR_SHIMS_DIR\necho >>\n"
        try await client.sendInput(Data(commands.utf8), to: info.id)
        #expect(await read(until: ">>"))
        let between = output.components(separatedBy: "<<").last?.components(separatedBy: ">>").first ?? ""
        let values = between.components(separatedBy: "||").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        try #require(values.count == 3)
        try await client.closeTerminal(info.id)

        let shims = setup.paths.xcslotShims
        let wrapper = setup.paths.xcslotZsh
        return Launched(
            agentPath: agentPath, terminalPath: values[0], agentZsh: agentZsh, terminalZdotdir: values[1],
            terminalShimsDir: values[2], shims: shims, wrapper: wrapper,
            installed: FileManager.default.fileExists(atPath: shims.appending(path: "xcodebuild").path),
            wrapperInstalled: FileManager.default.fileExists(atPath: wrapper.appending(path: ".zshenv").path)
        )
    }

    @Test(.timeLimit(.minutes(1)))
    func shimsComeFirstByDefault() async throws {
        let launched = try await launch(shimsSetting: nil)
        let first = launched.shims.path + ":"
        #expect(launched.agentPath.hasPrefix(first))
        #expect(launched.terminalPath.hasPrefix(first))
        #expect(launched.installed)
        #expect(launched.agentZsh == ["ZDOTDIR": launched.wrapper.path, "PERCOLATOR_SHIMS_DIR": launched.shims.path])
        #expect(launched.terminalZdotdir == launched.wrapper.path)
        #expect(launched.terminalShimsDir == launched.shims.path)
        #expect(launched.wrapperInstalled)
    }

    @Test(.timeLimit(.minutes(1)))
    func shimsOffLeavesPathAlone() async throws {
        let launched = try await launch(shimsSetting: false)
        #expect(!launched.agentPath.contains(launched.shims.path))
        #expect(!launched.terminalPath.contains(launched.shims.path))
        #expect(launched.terminalPath.hasPrefix("/usr/bin:/bin"))
        #expect(!launched.installed)
        #expect(launched.agentZsh.isEmpty)
        #expect(launched.terminalZdotdir.isEmpty)
        #expect(launched.terminalShimsDir.isEmpty)
        #expect(!launched.wrapperInstalled)
    }
}
