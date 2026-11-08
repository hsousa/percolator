import Foundation
import PercolatorProtocol
import Testing

@testable import PercolatorClient

/// Which provider a project's new sessions really get, and whether an agent's provider can take prompts (#235).
@Suite(.timeLimit(.minutes(1))) struct ProviderAvailabilityTests {
    static let codex = ProviderID("codex")
    static let host = HostID(rawValue: "h")
    static let claudeUp = ProviderInfo(id: .claude, displayName: "Claude", available: true)
    static let codexUp = ProviderInfo(id: codex, displayName: "Codex", available: true)
    static let codexDown = ProviderInfo(id: codex, displayName: "Codex", available: false, unavailableReason: "codex not found")

    static func project(_ provider: ProviderID?) -> Project {
        Project(id: ProjectID(host: host, local: "p"), name: "demo", path: "/p", isGitRepository: false, defaultProvider: provider)
    }

    @Test func noProjectOrNoDefaultIsClaude() {
        #expect(ProviderAvailability.effectiveProvider(of: nil, in: [Self.claudeUp, Self.codexUp]) == .claude)
        #expect(ProviderAvailability.effectiveProvider(of: Self.project(nil), in: [Self.claudeUp, Self.codexUp]) == .claude)
    }

    @Test func anAvailableDefaultIsUsed() {
        #expect(ProviderAvailability.effectiveProvider(of: Self.project(Self.codex), in: [Self.claudeUp, Self.codexUp]) == Self.codex)
        #expect(ProviderAvailability.effectiveProvider(of: Self.project(.claude), in: [Self.claudeUp]) == .claude)
    }

    /// Mirrors the daemon's `usableDefaultProvider`: a default that can't run falls back to Claude.
    @Test func anUnavailableOrUnlistedDefaultFallsBackToClaude() {
        #expect(ProviderAvailability.effectiveProvider(of: Self.project(Self.codex), in: [Self.claudeUp, Self.codexDown]) == .claude)
        #expect(ProviderAvailability.effectiveProvider(of: Self.project(Self.codex), in: [Self.claudeUp]) == .claude)
        // Not reported yet (before Welcome): nothing is usable, so Claude, as the daemon would pick.
        #expect(ProviderAvailability.effectiveProvider(of: Self.project(Self.codex), in: []) == .claude)
    }

    @Test func nothingBlocksBeforeTheHostReportsItsProviders() {
        #expect(ProviderAvailability.composerBlock(provider: Self.codex, providers: []) == nil)
        #expect(ProviderAvailability.composerBlock(provider: Agent.unreadableProvider, providers: []) == nil)
    }

    @Test func anAvailableProviderDoesNotBlock() {
        #expect(ProviderAvailability.composerBlock(provider: Self.codex, providers: [Self.claudeUp, Self.codexUp]) == nil)
        #expect(ProviderAvailability.composerBlock(provider: .claude, providers: [Self.claudeUp, Self.codexDown]) == nil)
    }

    @Test func anUnavailableProviderBlocksWithTheHostsReason() {
        let block = ProviderAvailability.composerBlock(provider: Self.codex, providers: [Self.claudeUp, Self.codexDown])
        #expect(block == ProviderBlock(provider: Self.codex, name: "Codex", reason: "codex not found"))
    }

    @Test func anUnavailableProviderWithNoReasonGetsAGenericOne() throws {
        let silent = ProviderInfo(id: Self.codex, displayName: "Codex", available: false)
        let block = try #require(ProviderAvailability.composerBlock(provider: Self.codex, providers: [Self.claudeUp, silent]))
        #expect(block.reason == "It can't run on this host right now.")
    }

    /// An unlisted provider reads as the host not offering it (not the protocol's raw "Unknown provider"); an unreadable
    /// one has no name worth showing ("unknown"), so the banner names it generically.
    @Test func anUnregisteredOrUnreadableProviderBlocks() {
        let gone = ProviderAvailability.composerBlock(provider: ProviderID("gemini"), providers: [Self.claudeUp])
        #expect(gone == ProviderBlock(provider: ProviderID("gemini"), name: "gemini", reason: "This host doesn't offer it."))
        let unreadable = ProviderAvailability.composerBlock(provider: Agent.unreadableProvider, providers: [Self.claudeUp])
        #expect(unreadable == ProviderBlock(
            provider: Agent.unreadableProvider, name: "This agent's provider", reason: "This host doesn't offer it."))
    }

    /// A blank or whitespace reason from the host is no reason: the generic sentence shows instead.
    @Test func aBlankReasonGetsTheGenericOne() {
        for blank in ["", "   ", " \n\t "] {
            let info = ProviderInfo(id: Self.codex, displayName: "Codex", available: false, unavailableReason: blank)
            #expect(ProviderAvailability.composerBlock(provider: Self.codex, providers: [Self.claudeUp, info])?.reason
                == "It can't run on this host right now.")
            #expect(ProviderAvailability.reason(of: info) == nil)
        }
        let padded = ProviderInfo(id: Self.codex, displayName: "Codex", available: false, unavailableReason: "  codex not found \n")
        #expect(ProviderAvailability.reason(of: padded) == "codex not found")
        #expect(ProviderAvailability.composerBlock(provider: Self.codex, providers: [Self.claudeUp, padded])?.reason == "codex not found")
    }

    /// A reported-unavailable Claude blocks too (its agents can't run); `ProviderInfo.effective` would hide that.
    @Test func anUnavailableClaudeBlocks() {
        let claudeDown = ProviderInfo(id: .claude, displayName: "Claude Code", available: false, unavailableReason: "claude not found")
        let block = ProviderAvailability.composerBlock(provider: .claude, providers: [claudeDown, Self.codexUp])
        #expect(block?.reason == "claude not found")
    }
}

/// The block follows the store's mirror: a `providers` event that flips availability clears or sets it at once.
@MainActor @Suite(.timeLimit(.minutes(1))) struct ProviderBlockLiveTests {
    @Test(.timeLimit(.minutes(1)))
    func theBlockFollowsTheProvidersEvent() async throws {
        let codex = ProviderID("codex")
        let claude = ProviderInfo(id: .claude, displayName: "Claude", available: true)
        let up = ProviderInfo(id: codex, displayName: "Codex", available: true)
        let down = ProviderInfo(id: codex, displayName: "Codex", available: false, unavailableReason: "codex not found")
        let welcome = try JSONDecoder().decode(Welcome.self, from: JSONEncoder().encode(Welcome(
            protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: Fixtures.host,
            snapshot: Snapshot(
                projects: [], sessions: [], providers: [claude, up], modelCatalogs: [:], slashCommands: [:], slashCommandDetails: [:]),
            seq: 0)))
        let link = ScriptedLink(welcome: welcome)
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        #expect(ProviderAvailability.composerBlock(provider: codex, providers: store.providers) == nil)

        link.emit(1, .providersUpdated([claude, down]))
        await waitUntil { store.lastSeq == 1 }
        #expect(ProviderAvailability.composerBlock(provider: codex, providers: store.providers)?.reason == "codex not found")

        link.emit(2, .providersUpdated([claude, up]))
        await waitUntil { store.lastSeq == 2 }
        #expect(ProviderAvailability.composerBlock(provider: codex, providers: store.providers) == nil)
        await store.stop()
    }
}
