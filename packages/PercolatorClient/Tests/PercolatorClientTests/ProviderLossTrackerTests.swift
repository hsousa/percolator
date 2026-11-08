import Foundation
import PercolatorProtocol
import Testing

@testable import PercolatorClient

/// Which providers went unavailable since the host's last list, and what depended on them (#235).
@Suite(.timeLimit(.minutes(1))) struct ProviderLossTrackerTests {
    static let codex = ProviderID("codex")
    static let host = HostID(rawValue: "h")
    static let remote = HostRef.remote("mini")

    static func info(_ id: ProviderID, _ available: Bool) -> ProviderInfo {
        ProviderInfo(
            id: id, displayName: id == .claude ? "Claude" : "Codex", available: available,
            unavailableReason: available ? nil : "not found")
    }

    static let up = [info(.claude, true), info(codex, true)]
    static let down = [info(.claude, true), info(codex, false)]

    static func project(_ local: String, _ provider: ProviderID?) -> Project {
        Project(id: ProjectID(host: host, local: local), name: local, path: "/\(local)", isGitRepository: false, defaultProvider: provider)
    }

    static func session(_ local: String, _ provider: ProviderID?, status: SessionStatus = .idle) -> Session {
        let created = Date(timeIntervalSince1970: 0)
        let agent = Agent(
            id: AgentID(host: host, local: "a-\(local)"), conversationID: nil, previousConversationIDs: [], mode: .rendered, provider: provider)
        return Session(
            id: SessionID(host: host, local: local), projectID: ProjectID(host: host, local: "p"), name: local, workspace: .root,
            status: status, agents: [agent], terminals: [], createdAt: created, lastActivityAt: created)
    }

    static let projects = [project("web", codex), project("api", nil)]
    static let sessions = [session("s1", codex), session("s2", nil)]

    @Test func theFirstSnapshotNeverFiresEvenWhenUnavailable() {
        var tracker = ProviderLossTracker()
        #expect(tracker.update(host: .local, providers: Self.down, projects: Self.projects, sessions: Self.sessions).isEmpty)
        #expect(tracker.update(host: .local, providers: Self.down, projects: Self.projects, sessions: Self.sessions).isEmpty)
    }

    @Test func anEmptyListIsNotASnapshot() {
        var tracker = ProviderLossTracker()
        #expect(tracker.update(host: .local, providers: [], projects: Self.projects, sessions: Self.sessions).isEmpty)
        // The first real list is the baseline: unavailable at launch never fires.
        #expect(tracker.update(host: .local, providers: Self.down, projects: Self.projects, sessions: Self.sessions).isEmpty)
    }

    @Test func anEmptyListAfterABaselineKeepsTheBaseline() {
        var tracker = ProviderLossTracker()
        _ = tracker.update(host: .local, providers: Self.up, projects: Self.projects, sessions: Self.sessions)
        #expect(tracker.update(host: .local, providers: [], projects: Self.projects, sessions: Self.sessions).isEmpty)
        #expect(tracker.update(host: .local, providers: Self.down, projects: Self.projects, sessions: Self.sessions).count == 1)
    }

    @Test func aProjectOnlyImpactFires() {
        var tracker = ProviderLossTracker()
        _ = tracker.update(host: .local, providers: Self.up, projects: Self.projects, sessions: [])
        let losses = tracker.update(host: .local, providers: Self.down, projects: Self.projects, sessions: [])
        #expect(losses.count == 1)
        #expect(losses.first?.projects == [Self.projects[0]])
        #expect(losses.first?.sessions == [])
    }

    @Test func severalLossesComeBackInIDOrder() {
        var tracker = ProviderLossTracker()
        let other = ProviderID("aider")
        let all = [Self.info(.claude, true), Self.info(Self.codex, true), Self.info(other, true)]
        let none = [Self.info(.claude, true), Self.info(Self.codex, false), Self.info(other, false)]
        let projects = [Self.project("web", Self.codex), Self.project("lib", other)]
        _ = tracker.update(host: .local, providers: all, projects: projects, sessions: [])
        let losses = tracker.update(host: .local, providers: none, projects: projects, sessions: [])
        #expect(losses.map(\.provider.id) == [other, Self.codex])
    }

    @Test func goingUnavailableFiresWithItsImpact() {
        var tracker = ProviderLossTracker()
        _ = tracker.update(host: .local, providers: Self.up, projects: Self.projects, sessions: Self.sessions)
        let losses = tracker.update(host: .local, providers: Self.down, projects: Self.projects, sessions: Self.sessions)
        #expect(losses == [ProviderLoss(
            host: .local, provider: Self.info(Self.codex, false), projects: [Self.projects[0]], sessions: [Self.sessions[0]])])
    }

    @Test func aFlapFiresOncePerTransition() {
        var tracker = ProviderLossTracker()
        _ = tracker.update(host: .local, providers: Self.up, projects: Self.projects, sessions: Self.sessions)
        #expect(tracker.update(host: .local, providers: Self.down, projects: Self.projects, sessions: Self.sessions).count == 1)
        #expect(tracker.update(host: .local, providers: Self.down, projects: Self.projects, sessions: Self.sessions).isEmpty)
        #expect(tracker.update(host: .local, providers: Self.up, projects: Self.projects, sessions: Self.sessions).isEmpty)
        #expect(tracker.update(host: .local, providers: Self.down, projects: Self.projects, sessions: Self.sessions).count == 1)
    }

    @Test func nothingDependingOnItMeansNoLoss() {
        var tracker = ProviderLossTracker()
        let claudeOnly = [Self.project("api", nil)]
        _ = tracker.update(host: .local, providers: Self.up, projects: claudeOnly, sessions: [Self.session("s2", nil)])
        #expect(tracker.update(host: .local, providers: Self.down, projects: claudeOnly, sessions: [Self.session("s2", nil)]).isEmpty)
    }

    @Test func archivedSessionsAreNotImpacted() {
        var tracker = ProviderLossTracker()
        let archived = [Self.session("old", Self.codex, status: .archived)]
        _ = tracker.update(host: .local, providers: Self.up, projects: [], sessions: archived)
        #expect(tracker.update(host: .local, providers: Self.down, projects: [], sessions: archived).isEmpty)
        let mixed = archived + [Self.session("live", Self.codex)]
        _ = tracker.update(host: .local, providers: Self.up, projects: [], sessions: mixed)
        #expect(tracker.update(host: .local, providers: Self.down, projects: [], sessions: mixed).first?.sessions.map(\.name) == ["live"])
    }

    @Test func aProviderDroppedFromTheListIsLost() {
        var tracker = ProviderLossTracker()
        _ = tracker.update(host: .local, providers: Self.up, projects: Self.projects, sessions: Self.sessions)
        let losses = tracker.update(host: .local, providers: [Self.info(.claude, true)], projects: Self.projects, sessions: Self.sessions)
        #expect(losses.first?.provider == .unknown(Self.codex))
        #expect(losses.first?.projects == [Self.projects[0]])
        // Worded as the banner words an unlisted provider, never the protocol's "Unknown provider".
        #expect(losses.first?.isListed == false)
        #expect(losses.first?.block == ProviderAvailability.composerBlock(provider: Self.codex, providers: [Self.info(.claude, true)]))
        #expect(losses.first?.explanation == "This host doesn't offer it.")
    }

    /// A listed loss reads with the host's reason; none when it gave none (the alert then adds no reason line).
    @Test func aListedLossKeepsTheHostsReason() {
        let down = ProviderInfo(id: Self.codex, displayName: "Codex", available: false, unavailableReason: " codex not found ")
        let loss = ProviderLoss(host: .local, provider: down, projects: [], sessions: [])
        #expect(loss.isListed)
        #expect(loss.block == ProviderBlock(provider: Self.codex, name: "Codex", reason: "codex not found"))
        #expect(loss.explanation == "codex not found")
        let silent = ProviderLoss(host: .local, provider: ProviderInfo(id: Self.codex, displayName: "Codex", available: false), projects: [], sessions: [])
        #expect(silent.explanation == nil)
    }

    @Test func hostsAreTrackedApart() {
        var tracker = ProviderLossTracker()
        _ = tracker.update(host: .local, providers: Self.up, projects: Self.projects, sessions: Self.sessions)
        // The remote's first list is its own baseline, whatever This Mac saw.
        #expect(tracker.update(host: Self.remote, providers: Self.down, projects: Self.projects, sessions: Self.sessions).isEmpty)
        let losses = tracker.update(host: .local, providers: Self.down, projects: Self.projects, sessions: Self.sessions)
        #expect(losses.map(\.host) == [.local])
        _ = tracker.update(host: Self.remote, providers: Self.up, projects: Self.projects, sessions: Self.sessions)
        #expect(tracker.update(host: Self.remote, providers: Self.down, projects: Self.projects, sessions: Self.sessions).map(\.host) == [Self.remote])
    }

    @Test func forgettingAHostStartsItOver() {
        var tracker = ProviderLossTracker()
        _ = tracker.update(host: Self.remote, providers: Self.up, projects: Self.projects, sessions: Self.sessions)
        tracker.forget(host: Self.remote)
        #expect(tracker.update(host: Self.remote, providers: Self.down, projects: Self.projects, sessions: Self.sessions).isEmpty)
    }

    /// Nothing to reset to Claude when Claude is the one gone: only its sessions are reported.
    @Test func losingClaudeReportsSessionsOnly() {
        var tracker = ProviderLossTracker()
        let projects = [Self.project("api", .claude), Self.project("web", nil)]
        let sessions = [Self.session("s2", nil)]
        _ = tracker.update(host: .local, providers: Self.up, projects: projects, sessions: sessions)
        let losses = tracker.update(
            host: .local, providers: [Self.info(.claude, false), Self.info(Self.codex, true)], projects: projects, sessions: sessions)
        #expect(losses.count == 1)
        #expect(losses.first?.projects == [])
        #expect(losses.first?.sessions == sessions)
    }
}
