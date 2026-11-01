import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// `PERCOLATOR_TEST_PROVIDERS` (#222): a DEBUG-only second provider for UI tests.
@Suite struct DaemonProviderSeamTests {
    private func ids(_ raw: String?, debug: Bool = true) -> [String] {
        var environment: [String: String] = [:]
        if let raw { environment["PERCOLATOR_TEST_PROVIDERS"] = raw }
        return TestProviderSwitch.ids(environment: environment, debug: debug).map(\.rawValue)
    }

    @Test func aValidIDIsRegistered() {
        #expect(ids("codex") == ["codex"])
    }

    @Test func severalIDsKeepTheirOrder() {
        #expect(ids("codex, gemini") == ["codex", "gemini"])
    }

    @Test func unsafeDuplicateAndClaudeIDsAreIgnored() {
        #expect(ids("claude,codex,codex,../x,a/b,Bad,,-lead,ok_1") == ["codex", "ok_1"])
        #expect(ids(String(repeating: "a", count: 33)).isEmpty)
    }

    @Test func nothingWithoutTheVariableOrInRelease() {
        #expect(ids(nil).isEmpty)
        #expect(ids("codex", debug: false).isEmpty)
    }

    @Test func theAliasInfoIsCodexShaped() async throws {
        let config = ResolvedConfig(try JSONDecoder().decode(PercolatorConfig.self, from: Data("{}".utf8)))
        let info = await TestAliasProvider("codex").info(config: config, environment: [:])
        #expect(info.displayName == "Codex")
        #expect(info.available)
        #expect(info.permissionModes.map(\.value) == ["read-only", "auto", "full-access"])
        #expect(info.permissionModes.map(\.dangerous) == [false, false, true])
        #expect(info.effortLevels == ["low", "high"])
        #expect(!info.terminalHandoff && !info.liveSettings && !info.backgroundTasks && !info.slashCommands)
        #expect(!info.askQuestion && !info.cost && !info.loginNeedsCode && !info.usageWindows)
        #expect(info.usageURL == nil)
    }

    private func welcomeProviders(testProviders: [ProviderID]) async throws -> [ProviderInfo] {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let daemon = try await Daemon(paths: paths, version: "test", environment: StubClaude.environment, testProviders: testProviders)
        try await daemon.start()
        defer { Task { await daemon.stop() } }
        let (client, welcome) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        await client.close()
        return welcome.snapshot.providers
    }

    @Test(.timeLimit(.minutes(1))) func theWelcomeListsClaudeAndTheTestProvider() async throws {
        let providers = try await welcomeProviders(testProviders: ["codex"])
        #expect(providers.map(\.id.rawValue) == ["claude", "codex"])
        let codex = try #require(providers.last)
        #expect(codex.displayName == "Codex" && codex.available && !codex.backgroundTasks && !codex.usageWindows)
        #expect(providers.first?.backgroundTasks == true)
    }

    @Test(.timeLimit(.minutes(1))) func withoutTheSeamTheRealProvidersAreRegistered() async throws {
        #expect(try await welcomeProviders(testProviders: []).map(\.id.rawValue) == ["claude", "codex"])
    }
}
