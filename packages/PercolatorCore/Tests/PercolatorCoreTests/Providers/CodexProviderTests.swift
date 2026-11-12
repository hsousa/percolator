import Foundation
import PercolatorProtocol
import Testing
import UniformTypeIdentifiers
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct CodexProviderTests {
    let provider = CodexProvider()

    private func config(_ json: String = "{}") throws -> ResolvedConfig {
        ResolvedConfig(try JSONDecoder().decode(PercolatorConfig.self, from: Data(json.utf8)))
    }

    /// What 0.166.0's `codex app-server --help` starts with (abridged).
    static let appServerHelp = "[experimental] Run the app server or related tooling\n\nUsage: codex app-server [OPTIONS] [COMMAND]\n\nOptions:\n      --listen <URL>\n"
    /// What a codex without the subcommand prints for `codex app-server --help` (it reads `app-server` as a prompt).
    static let topLevelHelp = "Codex CLI\n\nUsage: codex [OPTIONS] [PROMPT]\n       codex [OPTIONS] <COMMAND> [ARGS]\n"

    /// A zsh `codex` that prints `output` for `--version` and exits `status` (after `sleep` seconds), and prints
    /// `appServer` for `app-server --help`, exiting `appServerStatus`.
    private func stub(
        in temp: TempDir, output: String, status: Int = 0, sleep: Int = 0, appServer: String = Self.appServerHelp, appServerStatus: Int = 0
    ) throws -> URL {
        let directory = temp.url.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let codex = directory.appending(path: "codex")
        let script = "#!/bin/zsh\n"
            + "if [[ $1 == app-server && $2 == --help ]]; then print -r -- '\(appServer)'; exit \(appServerStatus); fi\n"
            + (sleep > 0 ? "sleep \(sleep)\n" : "") + "print -r -- '\(output)'\nexit \(status)\n"
        try FakeExecutable.installOwn(script, at: codex) // own: these tests set its mtime
        return codex
    }

    @Test func codexCantForkYet() async throws {
        #expect(try await info(binary: nil).fork == false)
    }

    private func info(binary: URL?, allowUntested: Bool = false, provider: CodexProvider = CodexProvider()) async throws -> ProviderInfo {
        var config = try config()
        config.codexBinaryPath = binary?.path ?? "/nope/codex"
        config.codexAllowUntestedVersion = allowUntested
        return await provider.info(config: config, environment: [:])
    }

    @Test func itIsCodex() {
        #expect(provider.id == .codex)
        #expect(provider.strippedVariables.isEmpty)
        #expect(provider.authStatusArguments.isEmpty)
        #expect(provider.missingBinaryMessage == "Can't find codex; set codex.binaryPath in ~/.percolator/config.json")
    }

    @Test func aTestedVersionIsAvailableWithTheCodexFlags() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let info = try await info(binary: stub(in: temp, output: "codex-cli 0.165.0"))
        #expect(info.available)
        #expect(info.unavailableReason == nil)
        #expect(info.version == "0.165.0")
        #expect(info.id == .codex)
        #expect(info.displayName == "Codex")
        #expect(info.icon == "codex")
        #expect(info.permissionModes.map(\.value) == ["read-only", "auto", "full-access"])
        #expect(info.permissionModes.map(\.dangerous) == [false, false, true])
        #expect(!info.effortLevels.isEmpty)
        #expect(info.terminalHandoff)
        #expect(info.usageWindows)
        #expect(!info.liveSettings)
        #expect(!info.backgroundTasks)
        #expect(!info.slashCommands)
        #expect(!info.askQuestion)
        #expect(!info.cost)
        #expect(!info.loginNeedsCode)
    }

    @Test func theUpperEdgeOfTheRangeIsAvailable() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        #expect(try await info(binary: stub(in: temp, output: "codex-cli 0.165.99")).available)
    }

    /// Below and above the tested range, a prerelease: the number never decides; the capability check does.
    @Test(arguments: ["codex-cli 0.164.9", "codex-cli 0.166.0", "codex-cli 1.0.0", "codex-cli 0.165.0-rc.1"])
    func anUntestedVersionStaysAvailableAndReportsItsVersion(_ output: String) async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let version = output.replacingOccurrences(of: "codex-cli ", with: "")
        #expect(try !CodexProvider.testedVersions.contains(#require(CodexVersion.parse(output))))
        for allowUntested in [false, true] {
            // `codex.allowUntestedVersion` is a deprecated no-op either way.
            let info = try await info(binary: stub(in: temp, output: output), allowUntested: allowUntested)
            #expect(info.available, "\(output)")
            #expect(info.unavailableReason == nil)
            #expect(info.version == version)
        }
    }

    @Test(arguments: [(topLevelHelp, 0), ("", 0), (appServerHelp, 2), ("error: unrecognized subcommand 'app-server'", 2)])
    func aCodexWithoutTheAppServerIsUnavailableWithItsVersion(_ help: String, _ status: Int) async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let info = try await info(binary: stub(in: temp, output: "codex-cli 0.165.0", appServer: help, appServerStatus: status))
        #expect(!info.available)
        #expect(info.version == "0.165.0")
        #expect(info.unavailableReason?.contains("app-server") == true)
        // Modes and flags don't depend on availability.
        #expect(info.permissionModes.count == 3)
    }

    @Test func theAppServerCheckIsCachedByPathAndModificationTime() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let binary = try stub(in: temp, output: "codex-cli 0.165.0")
        let modified = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: binary.path)
        #expect(await CodexProvider.hasAppServer(binary, environment: [:]))
        // Same path and mtime: the cache answers, though the binary has now lost the subcommand.
        try FakeExecutable.installOwn("#!/bin/zsh\nprint 'Usage: codex [OPTIONS] [PROMPT]'\n", at: binary)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: binary.path)
        #expect(await CodexProvider.hasAppServer(binary, environment: [:]))
        try FileManager.default.setAttributes([.modificationDate: modified.addingTimeInterval(60)], ofItemAtPath: binary.path)
        #expect(await !CodexProvider.hasAppServer(binary, environment: [:]))
    }

    @Test func anAppServerCheckThatTimesOutIsUnavailableAndNotCached() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let binary = try stub(in: temp, output: "codex-cli 0.165.0")
        let modified = Date(timeIntervalSince1970: 1_700_000_000)
        try FakeExecutable.installOwn("#!/bin/zsh -f\nif [[ $1 == app-server ]]; then sleep 30; fi\nprint 'codex-cli 0.165.0'\n", at: binary)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: binary.path)
        // The version is read (and cached) with the normal timeout first, so only the app-server check meets the short one.
        #expect(await CodexProvider.version(of: binary, environment: [:]) == CodexVersion(0, 165, 0))
        var quick = CodexProvider()
        quick.versionTimeout = .milliseconds(200)
        let clock = ContinuousClock()
        let started = clock.now
        let info = try await info(binary: binary, provider: quick)
        #expect(started.duration(to: clock.now) < .seconds(28))
        #expect(!info.available)
        #expect(info.version == "0.165.0")
        #expect(info.unavailableReason?.contains("app-server") == true)
        // Nothing was cached: the same path and mtime, now answering at once, is checked afresh.
        try FakeExecutable.installOwn("#!/bin/zsh\nprint -r -- 'Usage: codex app-server [OPTIONS]'\nprint -r -- '--listen <URL>'\n", at: binary)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: binary.path)
        #expect(await CodexProvider.hasAppServer(binary, environment: [:]))
    }

    private static func resolved(_ path: URL, _ number: Int, kind: AttachmentKind = .image) -> ResolvedAttachment {
        ResolvedAttachment(number: number, info: AttachmentInfo(id: AttachmentID(hashing: Data(path.path.utf8)), name: path.lastPathComponent, kind: kind, mimeType: "image/x", size: 1), path: path)
    }

    @Test(arguments: [UTType.heic, UTType.tiff])
    func preparationConvertsNonNativeImagesToACachedPNGSibling(_ type: UTType) async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let sha = temp.url.appending(path: AttachmentID(hashing: Data("i".utf8)).rawValue)
        try FileManager.default.createDirectory(at: sha, withIntermediateDirectories: true)
        let url = sha.appending(path: "photo.\(type.preferredFilenameExtension ?? "img")")
        try ImageNormalizerTests.write(ImageNormalizerTests.image(width: 6, height: 6, alpha: false, noise: false), as: type, to: url)
        let png = sha.appending(path: "shot.png")
        try ImageNormalizerTests.write(ImageNormalizerTests.image(width: 6, height: 6, alpha: true, noise: false), as: .png, to: png)
        let first = await provider.prepareAttachments([Self.resolved(url, 1), Self.resolved(png, 2), Self.resolved(sha.appending(path: "gone.heic"), 3)])
        #expect(first.map(\.image) == [.file(sha.appending(path: ImageNormalizer.convertedName)), .file(png), .unavailable])
        let again = await provider.prepareAttachments([Self.resolved(url, 1)])
        #expect(again.first?.image == first.first?.image)
    }

    @Test func preparationLeavesFilesAlone() async throws {
        let file = Self.resolved(URL(fileURLWithPath: "/s/a.log"), 1, kind: .file)
        #expect(await provider.prepareAttachments([file]) == [file])
    }

    @Test func aMissingBinaryIsUnavailableWithTheConfigHint() async throws {
        let info = try await info(binary: nil)
        #expect(!info.available)
        #expect(info.unavailableReason == provider.missingBinaryMessage)
        #expect(info.version == nil)
    }

    @Test func aBinaryThatPrintsGarbageOrFailsIsUnavailable() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        for (output, status) in [("not a version", 0), ("", 0), ("codex-cli 0.165.0", 1)] {
            let info = try await info(binary: stub(in: temp, output: output, status: status), allowUntested: true)
            #expect(!info.available, "\(output) / \(status)")
            #expect(info.unavailableReason?.contains("version") == true)
            #expect(info.version == nil)
        }
    }

    @Test func theBinaryResolvesFromConfigThenPath() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let codex = try stub(in: temp, output: "codex-cli 0.165.0")
        let bin = codex.deletingLastPathComponent().path
        var config = try config()
        #expect(provider.resolveBinary(config: config, environment: ["PATH": "/nope:\(bin)"])?.path == codex.path)
        #expect(provider.resolveBinary(config: config, environment: ["PATH": "/nope"]) == nil)
        #expect(provider.resolveBinary(config: config, environment: [:]) == nil)
        config.codexBinaryPath = codex.path
        #expect(provider.resolveBinary(config: config, environment: [:])?.path == codex.path)
        config.codexBinaryPath = "/nope/codex"
        #expect(provider.resolveBinary(config: config, environment: ["PATH": bin]) == nil)
        config.codexBinaryPath = ""
        #expect(provider.resolveBinary(config: config, environment: ["PATH": bin])?.path == codex.path)
    }

    @Test func theVersionIsCachedByPathAndModificationTime() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let binary = try stub(in: temp, output: "codex-cli 0.165.1")
        let environment: [String: String] = [:]
        // Whole seconds, so the date reads back exactly.
        let modified = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: binary.path)
        #expect(await CodexProvider.version(of: binary, environment: environment) == CodexVersion(0, 165, 1))
        // Same path and mtime: the cache answers, whatever the script now prints.
        try FakeExecutable.installOwn("#!/bin/zsh\nprint 'codex-cli 0.200.0'\n", at: binary)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: binary.path)
        #expect(await CodexProvider.version(of: binary, environment: environment) == CodexVersion(0, 165, 1))
        // A new mtime (a reinstall) runs it again.
        try FileManager.default.setAttributes([.modificationDate: modified.addingTimeInterval(60)], ofItemAtPath: binary.path)
        #expect(await CodexProvider.version(of: binary, environment: environment) == CodexVersion(0, 200, 0))
    }

    @Test func everyRecordedCatalogEffortIsOffered() throws {
        func efforts(in value: Any) -> Set<String> {
            if let object = value as? [String: Any] {
                var found = Set<String>()
                for (key, child) in object {
                    if key == "supportedReasoningEfforts", let list = child as? [[String: Any]] {
                        found.formUnion(list.compactMap { $0["reasoningEffort"] as? String })
                    }
                    found.formUnion(efforts(in: child))
                }
                return found
            }
            if let array = value as? [Any] { return array.reduce(into: Set<String>()) { $0.formUnion(efforts(in: $1)) } }
            return []
        }
        var recorded = Set<String>()
        for line in try CodexFixtures.lines("catalog") {
            if let message = line.message { recorded.formUnion(efforts(in: message)) }
        }
        #expect(!recorded.isEmpty)
        #expect(recorded.isSubset(of: Set(CodexProvider.efforts)), "\(recorded.subtracting(CodexProvider.efforts))")
    }

    @Test func aVersionThatTimesOutIsUnavailableAndNotCached() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let slow = try stub(in: temp, output: "codex-cli 0.165.0", sleep: 30)
        let clock = ContinuousClock()
        let started = clock.now
        #expect(await CodexProvider.version(of: slow, environment: [:], timeout: .milliseconds(200)) == nil)
        #expect(started.duration(to: clock.now) < .seconds(28))

        var config = try config()
        config.codexBinaryPath = slow.path
        var quick = CodexProvider()
        quick.versionTimeout = .milliseconds(200)
        let info = await quick.info(config: config, environment: [:])
        #expect(!info.available)
        #expect(info.version == nil)
        #expect(info.unavailableReason?.contains("version") == true)

        // Nothing was cached: the same path and mtime, now answering at once, is read afresh.
        let modified = Date(timeIntervalSince1970: 1_700_000_000)
        try FakeExecutable.installOwn("#!/bin/zsh\nprint 'codex-cli 0.165.2'\n", at: slow)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: slow.path)
        #expect(await CodexProvider.version(of: slow, environment: [:], timeout: .seconds(5)) == CodexVersion(0, 165, 2))
    }

    @Test func conversationIDsAreBoundedLettersDigitsDashesAndUnderscores() {
        #expect(provider.isValidConversationID("019e1234-abcd-7000-8000-0123456789ab"))
        #expect(provider.isValidConversationID("thread_01"))
        #expect(provider.isValidConversationID(String(repeating: "a", count: 64)))
        #expect(!provider.isValidConversationID("a/b"))
        #expect(!provider.isValidConversationID("é"))
        #expect(!provider.isValidConversationID(""))
        #expect(!provider.isValidConversationID("../etc"))
        #expect(!provider.isValidConversationID("a b"))
        #expect(!provider.isValidConversationID(String(repeating: "a", count: 65)))
        // It goes into `codex resume <id>`: a leading dash would read as a flag.
        #expect(!provider.isValidConversationID("-h"))
        #expect(!provider.isValidConversationID("--config=x"))
        #expect(!provider.isValidConversationID("_thread"))
        #expect(provider.isValidConversationID("0-a"))
        #expect(provider.isValidConversationID("Z_"))
    }

    @Test func theAccountMembersCodexDoesntHaveYetAreHarmless() {
        let home = URL(fileURLWithPath: "/tmp", isDirectory: true)
        #expect(provider.authStatus(Data()) == .unreadable)
        #expect(provider.identity(fromConfigDirectory: home) == nil)
        #expect(!provider.mintsConversationID)
        #expect(provider.makeConnection().displayName == "Codex")
        #expect(provider.historyByteBudget == ConversationWindow.byteBudget)
        #expect(provider.historyTimeout == CodexConnection.defaultThreadTimeout)
    }

    @Test func theProbeIsTheAppServerInTheHomeUnderTheAccountsEnvironment() throws {
        var config = try config(#"{"env": {"B": "config"}}"#)
        config.codexBinaryPath = "/opt/codex"
        let home = URL(fileURLWithPath: "/tmp/home", isDirectory: true)
        let probe = provider.probeConfiguration(
            binary: URL(fileURLWithPath: "/opt/codex"), config: config, baseEnvironment: ["A": "shell"], accountOverlay: ["CODEX_HOME": "/acct"], home: home
        )
        #expect(probe.arguments == ["app-server", "--listen", "stdio://"])
        #expect(probe.currentDirectory == home)
        #expect(probe.environment == ["A": "shell", "B": "config", "CODEX_HOME": "/acct"])
    }

    @Test func theLaunchIsTheAppServerInTheWorkspaceWithTheLayeredEnvironment() throws {
        var config = try config(#"{"env": {"B": "config", "C": "config"}, "agent": {"env": {"C": "agent"}}}"#)
        config.codexBinaryPath = "/opt/codex"
        let workspace = URL(fileURLWithPath: "/work/tree", isDirectory: true)
        let binary = URL(fileURLWithPath: "/opt/codex")
        for conversation in [ConversationStart.new(id: nil), .resume("019e1234-abcd-7000-8000-0123456789ab")] {
            let launch = provider.launch(
                binary: binary, conversation: conversation, config: config, settings: AgentSettings(model: "gpt-5", effort: "high", permissionMode: "read-only"),
                projectPath: "/p", workspace: workspace,
                baseEnvironment: ["A": "shell", "B": "shell", "CODEX_HOME": "/shell/codex"], accountOverlay: ["CODEX_HOME": "/accounts/codex/work", "B": "account"], mcp: nil
            )
            // The conversation and the settings go through the handshake and each turn, never argv.
            #expect(launch.executable == binary)
            #expect(launch.arguments == ["app-server", "--listen", "stdio://"])
            #expect(launch.currentDirectory == workspace)
            // shell < account overlay < config env < agent env.
            #expect(launch.environment == ["A": "shell", "B": "config", "C": "agent", "CODEX_HOME": "/accounts/codex/work"])
        }
    }

    @Test func theHandoffResumesTheThreadWithTheTurnsSettings() throws {
        let config = try config()
        let binary = URL(fileURLWithPath: "/opt/codex")
        let id = "019e1234-abcd-7000-8000-0123456789ab"
        let overlay = ["CODEX_HOME": "/accounts/codex/work"]
        let full = try #require(provider.terminalProgram(
            binary: binary, conversationID: id, config: config, settings: AgentSettings(model: "gpt-5-codex", effort: "high", permissionMode: "full-access"),
            projectPath: "/p", workspace: URL(fileURLWithPath: "/p"), accountOverlay: overlay, mcp: nil
        ))
        #expect(full.executable == binary)
        // The person reviews approvals (whatever their config's `approvals_reviewer`) and the TUI offers no self-update.
        let fixed = ["-c", #"approvals_reviewer="user""#, "-c", "check_for_update_on_startup=false"]
        #expect(full.arguments == ["resume", "--model=gpt-5-codex", "-s", "danger-full-access", "-a", "never"] + fixed + [
            "-c", #"model_reasoning_effort="high""#, "--", id,
        ])
        #expect(full.accountOverlay == overlay)
        #expect(full.strippedVariables.isEmpty)
        // Nothing set: the default mode (auto), no model, no effort.
        let plain = try #require(provider.terminalProgram(binary: binary, conversationID: id, config: config, settings: nil, projectPath: "/p", workspace: URL(fileURLWithPath: "/p"), accountOverlay: [:], mcp: nil))
        #expect(plain.arguments == ["resume", "-s", "workspace-write", "-a", "on-request"] + fixed + ["--", id])
        // A Claude model and mode (a global `agent.model`/`permissionMode`) are left out / read as auto; an effort Codex
        // doesn't offer is never spliced into the TOML override.
        let claude = try #require(provider.terminalProgram(
            binary: binary, conversationID: id, config: config, settings: AgentSettings(model: "opus", effort: #"x" y="1"#, permissionMode: "acceptEdits"),
            projectPath: "/p", workspace: URL(fileURLWithPath: "/p"), accountOverlay: [:], mcp: nil
        ))
        #expect(claude.arguments == ["resume", "-s", "workspace-write", "-a", "on-request"] + fixed + ["--", id])
        // A model id that starts with a dash stays the flag's value.
        let dashed = try #require(provider.terminalProgram(
            binary: binary, conversationID: id, config: config, settings: AgentSettings(model: "-x"), projectPath: "/p", workspace: URL(fileURLWithPath: "/p"), accountOverlay: [:], mcp: nil
        ))
        #expect(dashed.arguments.contains("--model=-x"))
        #expect(full.displayCommand.hasPrefix("'/opt/codex' 'resume'"))
    }

    @Test(arguments: ["-h", "--config=x", "", "a/b", String(repeating: "a", count: 65)])
    func anInvalidThreadIDHasNoHandoff(_ id: String) throws {
        #expect(provider.terminalProgram(
            binary: URL(fileURLWithPath: "/opt/codex"), conversationID: id, config: try config(), settings: nil, projectPath: "/p", workspace: URL(fileURLWithPath: "/p"), accountOverlay: [:], mcp: nil
        ) == nil)
    }

    private func accounts(_ temp: TempDir) async throws -> AccountStore {
        let store = AccountStore(
            root: temp.url.appending(path: "accounts", directoryHint: .isDirectory),
            sharedClaudeDirectory: temp.url.appending(path: "claude-home", directoryHint: .isDirectory),
            sharedClaudeJSON: temp.url.appending(path: "claude.json"),
            sharedCodexDirectory: temp.url.appending(path: "codex-home", directoryHint: .isDirectory)
        )
        try await store.load()
        return store
    }

    @Test func theDefaultAccountRunsUnderTheOwnLogin() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let store = try await accounts(temp)
        #expect(try await provider.accountOverlay(for: nil, store: store) == [:])
        #expect(try await provider.accountOverlay(for: Account.defaultID, store: store) == [:])
    }

    @Test func aCodexAccountIsItsDirectoryAsCodexHome() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let store = try await accounts(temp)
        let account = try await store.create(label: "Work", provider: .codex)
        let directory = await store.credentialDirectory(account.id)
        #expect(directory.path.hasSuffix("/accounts/codex/\(account.id)"))
        #expect(try await provider.accountOverlay(for: account.id, store: store) == ["CODEX_HOME": directory.path])
    }

    @Test func aMissingOrForeignAccountIsUnavailable() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let store = try await accounts(temp)
        let claude = try await store.create(label: "Claude work")
        let expected = [
            "gone": "Account gone no longer exists.",
            claude.id: "Account \(claude.id) isn't a Codex account.",
        ]
        for (id, message) in expected {
            let error = await #expect(throws: ProtocolError.self) { try await provider.accountOverlay(for: id, store: store) }
            #expect(error?.code == .accountUnavailable, "\(id)")
            #expect(error?.message == message, "\(id)")
        }
    }

    @Test func aDeletedCodexDirectoryIsRecreatedAndSeededByTheOverlay() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let store = try await accounts(temp)
        let codex = try await store.create(label: "Codex work", provider: .codex)
        let directory = await store.credentialDirectory(codex.id)
        try FileManager.default.removeItem(at: directory)
        #expect(try await provider.accountOverlay(for: codex.id, store: store) == ["CODEX_HOME": directory.path])
        var isDirectory: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory) && isDirectory.boolValue)
    }

    @Test func aDirectoryThatCannotBePreparedIsUnavailableWithAMessage() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let store = try await accounts(temp)
        let codex = try await store.create(label: "Codex work", provider: .codex)
        let directory = await store.credentialDirectory(codex.id)
        // A file where the provider folder belongs: the directory can't be recreated.
        try FileManager.default.removeItem(at: directory.deletingLastPathComponent())
        try Data("x".utf8).write(to: directory.deletingLastPathComponent())
        let error = await #expect(throws: ProtocolError.self) { try await provider.accountOverlay(for: codex.id, store: store) }
        #expect(error?.code == .accountUnavailable)
        #expect(error?.message.hasPrefix("Account \(codex.id)'s Codex directory can't be prepared: ") == true)
    }

    @Test func anInheritedCodexHomeUnderTheAccountsRootIsDropped() {
        let root = URL(fileURLWithPath: "/tmp/p/accounts", isDirectory: true)
        #expect(provider.clearingInheritedAccount(["CODEX_HOME": "/tmp/p/accounts/codex/work", "A": "1"], accountsRoot: root) == ["A": "1"])
        #expect(provider.clearingInheritedAccount(["CODEX_HOME": "/tmp/p/accounts/", "A": "1"], accountsRoot: root) == ["A": "1"])
        // The person's own and a sibling that merely shares the prefix are kept.
        #expect(provider.clearingInheritedAccount(["CODEX_HOME": "/Users/me/.codex"], accountsRoot: root) == ["CODEX_HOME": "/Users/me/.codex"])
        #expect(provider.clearingInheritedAccount(["CODEX_HOME": "/tmp/p/accounts-old/x"], accountsRoot: root) == ["CODEX_HOME": "/tmp/p/accounts-old/x"])
        #expect(provider.clearingInheritedAccount(["A": "1"], accountsRoot: root) == ["A": "1"])
    }

    @Test func everyProvidersInheritedAccountVariablesAreDropped() {
        let root = URL(fileURLWithPath: "/tmp/p/accounts", isDirectory: true)
        let environment = [
            "CODEX_HOME": "/tmp/p/accounts/codex/work", "CLAUDE_CONFIG_DIR": "/tmp/p/accounts/claude/work/config", "PATH": "/usr/bin",
        ]
        #expect(AgentProviders.default.clearingInheritedAccounts(environment, accountsRoot: root) == ["PATH": "/usr/bin"])
    }
}
