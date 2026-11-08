import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import Percolator_Dev

/// The provider-loss alert (#235): what it says, Reset Projects to Claude, and who shows it.
@MainActor @Suite(.timeLimit(.minutes(1))) struct ProviderLossAlertTests {
    static let host = HostID(rawValue: "h")
    static let codex = ProviderInfo(id: ProviderID("codex"), displayName: "Codex", available: false, unavailableReason: "codex not found")

    static func project(_ name: String) -> Project {
        Project(id: ProjectID(host: host, local: name), name: name, path: "/\(name)", isGitRepository: false, defaultProvider: codex.id)
    }

    static func session(_ name: String) -> Session {
        let created = Date(timeIntervalSince1970: 0)
        return Session(
            id: SessionID(host: host, local: name), projectID: ProjectID(host: host, local: "web"), name: name, workspace: .root,
            status: .idle, agents: [], terminals: [], createdAt: created, lastActivityAt: created)
    }

    @Test func oneProjectAndOneSession() {
        let alert = ProviderLossAlert(ProviderLoss(host: .local, provider: Self.codex, projects: [Self.project("web")], sessions: [Self.session("fix")]))
        #expect(alert.title == "Codex is no longer available")
        #expect(alert.message == """
            codex not found

            New sessions in web start on it.

            fix runs on it and can't take prompts until it's back.

            Reset web to Claude?
            """)
        #expect(alert.offersReset)
    }

    @Test func severalProjectsAndSessions() {
        let loss = ProviderLoss(
            host: .local, provider: Self.codex, projects: [Self.project("web"), Self.project("api")],
            sessions: [Self.session("a"), Self.session("b")])
        let alert = ProviderLossAlert(loss)
        #expect(alert.message.contains("New sessions in 2 projects start on it: web, api."))
        #expect(alert.message.contains("2 sessions run on it and can't take prompts until it's back: a, b."))
        #expect(alert.message.hasSuffix("Reset these projects to Claude?"))
    }

    @Test func sessionsOnlyOffersNoReset() {
        var provider = Self.codex
        provider.unavailableReason = nil
        let alert = ProviderLossAlert(ProviderLoss(host: .local, provider: provider, projects: [], sessions: [Self.session("fix")]))
        #expect(!alert.offersReset)
        #expect(alert.message == "fix runs on it and can't take prompts until it's back.")
    }

    /// A blank or whitespace reason adds no empty paragraph; a padded one is trimmed.
    @Test func aBlankReasonIsLeftOutAndAPaddedOneTrimmed() {
        for blank in ["", "  ", "\n\t "] {
            var provider = Self.codex
            provider.unavailableReason = blank
            let alert = ProviderLossAlert(ProviderLoss(host: .local, provider: provider, projects: [], sessions: [Self.session("fix")]))
            #expect(alert.message == "fix runs on it and can't take prompts until it's back.")
        }
        var padded = Self.codex
        padded.unavailableReason = "  codex not found\n"
        let alert = ProviderLossAlert(ProviderLoss(host: .local, provider: padded, projects: [], sessions: [Self.session("fix")]))
        #expect(alert.message.hasPrefix("codex not found\n\nfix runs"))
    }

    /// A provider the host dropped from its list (a loss built by the tracker) reads as the banner words it, never the
    /// protocol's "Unknown provider".
    @Test func aProviderDroppedFromTheListReadsAsTheBannerWordsIt() throws {
        let codex = ProviderID("codex")
        let up = [ProviderInfo(id: .claude, displayName: "Claude", available: true), ProviderInfo(id: codex, displayName: "Codex", available: true)]
        let project = Self.project("web")
        var tracker = ProviderLossTracker()
        _ = tracker.update(host: .local, providers: up, projects: [project], sessions: [])
        let loss = try #require(tracker.update(host: .local, providers: [up[0]], projects: [project], sessions: []).first)
        let alert = ProviderLossAlert(loss)
        #expect(alert.title == "codex is no longer available")
        #expect(alert.message.hasPrefix("This host doesn't offer it.\n\nNew sessions in web start on it."))
        #expect(!alert.message.contains("Unknown provider"))
        // The same name and reason as the agent's banner on that host.
        let banner = try #require(ProviderAvailability.composerBlock(provider: codex, providers: [up[0]]))
        #expect(alert.title == "\(banner.name) is no longer available")
        #expect(alert.message.hasPrefix(banner.reason))
    }

    /// Long lists name the first five, then "and N more"; five or fewer are all named.
    @Test func longListsNameFiveThenCountTheRest() {
        let projects = (1...7).map { Self.project("p\($0)") }
        let sessions = (1...6).map { Self.session("s\($0)") }
        let alert = ProviderLossAlert(ProviderLoss(host: .local, provider: Self.codex, projects: projects, sessions: sessions))
        #expect(alert.message.contains("New sessions in 7 projects start on it: p1, p2, p3, p4, p5 and 2 more."))
        #expect(alert.message.contains("6 sessions run on it and can't take prompts until it's back: s1, s2, s3, s4, s5 and 1 more."))
        let five = ProviderLossAlert(ProviderLoss(
            host: .local, provider: Self.codex, projects: (1...5).map { Self.project("p\($0)") }, sessions: []))
        #expect(five.message.contains("New sessions in 5 projects start on it: p1, p2, p3, p4, p5."))
        #expect(ProviderLossAlert.names(["a", "b", "c", "d", "e", "f", "g", "h"]) == "a, b, c, d, e and 3 more")
    }

    /// A Claude loss never names projects (nothing to reset to), so its alert has no Reset button.
    @Test func aClaudeLossOffersNoReset() {
        let claude = ProviderInfo(id: .claude, displayName: "Claude", available: false, unavailableReason: "claude not found")
        let alert = ProviderLossAlert(ProviderLoss(host: .local, provider: claude, projects: [], sessions: [Self.session("fix")]))
        #expect(alert.title == "Claude is no longer available")
        #expect(!alert.offersReset)
    }

    /// Records every `setProjectDefault` with the host it was resolved for; throws for the projects in `refusals`.
    @MainActor final class FakeDefaults: ProjectDefaultSetting {
        struct Call: Equatable {
            let host: HostRef
            let project: ProjectID
            let provider: ProviderID?
            let account: AccountID?
        }

        let host: HostRef
        let refusals: [ProjectID: ProtocolError]
        var calls: [Call] = []

        init(host: HostRef, refusals: [ProjectID: ProtocolError] = [:]) {
            self.host = host
            self.refusals = refusals
        }

        func setProjectDefault(_ projectID: ProjectID, provider: ProviderID?, accountID: AccountID?) async throws {
            calls.append(Call(host: host, project: projectID, provider: provider, account: accountID))
            if let refusal = refusals[projectID] { throw refusal }
        }
    }

    @Test func resetSetsEachProjectBackToClaude() async {
        let loss = ProviderLoss(host: .local, provider: Self.codex, projects: [Self.project("web"), Self.project("api")], sessions: [])
        let fake = FakeDefaults(host: .local)
        let failure = await ProviderLossAlert.reset(loss) { $0 == .local ? fake : nil }
        #expect(failure == nil)
        #expect(fake.calls.map(\.project) == [Self.project("web").id, Self.project("api").id])
    }

    /// Reset acts on the loss's own host, never another one the resolver knows: every call goes to `.remote("x")`
    /// with provider nil and account nil (inherited).
    @Test func resetActsOnTheLossesOwnHost() async {
        let loss = ProviderLoss(host: .remote("x"), provider: Self.codex, projects: [Self.project("web"), Self.project("api")], sessions: [])
        let local = FakeDefaults(host: .local)
        let remote = FakeDefaults(host: .remote("x"))
        var resolved: [HostRef] = []
        let failure = await ProviderLossAlert.reset(loss) { ref in
            resolved.append(ref)
            return ref == .local ? local : ref == .remote("x") ? remote : nil
        }
        #expect(failure == nil)
        #expect(resolved == [.remote("x")])
        #expect(local.calls.isEmpty)
        #expect(remote.calls == [
            FakeDefaults.Call(host: .remote("x"), project: Self.project("web").id, provider: nil, account: nil),
            FakeDefaults.Call(host: .remote("x"), project: Self.project("api").id, provider: nil, account: nil),
        ])
    }

    /// The loss's host was removed before Reset: the window's alert says so, nothing is sent.
    @Test func aResetOnARemovedHostIsReported() async {
        let loss = ProviderLoss(host: .remote("gone"), provider: Self.codex, projects: [Self.project("web"), Self.project("api")], sessions: [])
        let failure = await ProviderLossAlert.reset(loss) { _ in nil }
        #expect(failure == "Couldn't reset web, api to Claude: that host was removed.")
    }

    /// A refused project doesn't stop the others; the window's alert names it with the daemon's reason.
    @Test func aRefusedResetIsReported() async {
        let loss = ProviderLoss(host: .local, provider: Self.codex, projects: [Self.project("web"), Self.project("api")], sessions: [])
        let fake = FakeDefaults(host: .local, refusals: [Self.project("web").id: ProtocolError(code: .notFound, message: "gone")])
        let failure = await ProviderLossAlert.reset(loss) { _ in fake }
        #expect(fake.calls.count == 2)
        #expect(failure == "Couldn't reset web to Claude: The daemon could not find it. (gone)")
    }

    /// Every refused project is reported with its own reason, one line each; a project that succeeded isn't named.
    @Test func everyRefusalKeepsItsOwnReason() async {
        let loss = ProviderLoss(
            host: .local, provider: Self.codex, projects: [Self.project("web"), Self.project("api"), Self.project("docs")], sessions: [])
        let fake = FakeDefaults(host: .local, refusals: [
            Self.project("web").id: ProtocolError(code: .notFound, message: "first"),
            Self.project("docs").id: ProtocolError(code: .notFound, message: "second"),
        ])
        let failure = await ProviderLossAlert.reset(loss) { _ in fake }
        #expect(fake.calls.count == 3)
        #expect(failure == """
            Couldn't reset web to Claude: The daemon could not find it. (first)
            Couldn't reset docs to Claude: The daemon could not find it. (second)
            """)
    }

    @Test func aLossOfAnUnknownHostIsDropped() {
        let app = AppModel(options: HostScopeFixtures.options(), hosts: HostScopeFixtures.hosts())
        let up = [ProviderInfo(id: .claude, displayName: "Claude", available: true), ProviderInfo(id: Self.codex.id, displayName: "Codex", available: true)]
        let down = [up[0], Self.codex]
        app.providersChanged(on: .remote("gone"), providers: up, projects: [Self.project("web")], sessions: [])
        app.providersChanged(on: .remote("gone"), providers: down, projects: [Self.project("web")], sessions: [])
        #expect(app.providerLosses.count == 1)
        #expect(app.takeProviderLoss() == nil)
        #expect(app.providerLosses.isEmpty)

        app.providersChanged(on: .local, providers: up, projects: [Self.project("web")], sessions: [])
        app.providersChanged(on: .local, providers: down, projects: [Self.project("web")], sessions: [])
        #expect(app.takeProviderLoss()?.host == .local)
        #expect(app.takeProviderLoss() == nil)
    }

    /// A provider lost with nothing on it (no project defaults to it, no live session runs it) queues no alert.
    @Test func aLossWithNothingOnItQueuesNothing() {
        let app = AppModel(options: HostScopeFixtures.options(), hosts: HostScopeFixtures.hosts())
        let up = [ProviderInfo(id: .claude, displayName: "Claude", available: true), ProviderInfo(id: Self.codex.id, displayName: "Codex", available: true)]
        app.providersChanged(on: .local, providers: up, projects: [], sessions: [Self.session("idle")])
        app.providersChanged(on: .local, providers: [up[0], Self.codex], projects: [], sessions: [Self.session("idle")])
        #expect(app.providerLosses.isEmpty)
        #expect(app.takeProviderLoss() == nil)
    }

    @Test func onlyAnActiveFreeWindowTakesTheLoss() {
        let loss = ProviderLoss(host: .local, provider: Self.codex, projects: [Self.project("web")], sessions: [])
        let scene = SceneModel()
        var taken = 0
        #expect(!scene.takeProviderLoss(active: false) { taken += 1; return loss })
        scene.errorMessage = "busy"
        #expect(!scene.takeProviderLoss(active: true) { taken += 1; return loss })
        #expect(taken == 0)
        scene.errorMessage = nil
        #expect(scene.takeProviderLoss(active: true) { taken += 1; return loss })
        #expect(scene.providerLoss == loss)
        #expect(scene.hasOtherPresentation)
        #expect(!scene.takeProviderLoss(active: true) { taken += 1; return loss })
        #expect(taken == 1)
    }
}
