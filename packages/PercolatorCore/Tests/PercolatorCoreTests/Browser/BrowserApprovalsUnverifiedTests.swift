import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

private let s1 = SessionID(host: HostID(rawValue: "h"), local: "s1")
private let s2 = SessionID(host: HostID(rawValue: "h"), local: "s2")
private let c1 = UUID()
private let c2 = UUID()

/// Cancellation-propagating, so `.timeLimit` can end a test that waits on a stuck task.
private func outcome(_ task: Task<Void, any Error>) async -> ProtocolError.Code?? {
    await withTaskCancellationHandler {
        do { try await task.value; return .some(nil) } catch { return (error as? ProtocolError)?.code }
    } onCancel: { task.cancel() }
}

private func protocolCode(_ body: () async throws -> Void) async -> ProtocolError.Code? {
    do { try await body(); return nil } catch { return (error as? ProtocolError)?.code }
}

/// Where each connection runs, as the person gate words it (#500); records who was looked up.
private final class Origins: @unchecked Sendable {
    private let lock = NSLock()
    private var asked: [UUID] = []
    var lookups: [UUID] { lock.withLock { asked } }
    func text(_ connection: UUID) -> String {
        lock.withLock { asked.append(connection) }
        return connection == c1 ? #"from "curl" on ttys003, outside Percolator"# : #"from "nc" on this Mac, outside Percolator"#
    }
}

/// #547: an unverified local caller's prompts (ADR 0007) name it, never merge with the agent's, and its answers cover
/// that connection alone; the project's grants and the agent's allow-once never cover it (a project deny still blocks).
@Suite(.timeLimit(.minutes(1))) struct BrowserApprovalsUnverifiedTests {
    private func rig() async throws -> (ApprovalRig, Origins) {
        let rig = try ApprovalRig()
        let origins = Origins()
        await rig.approvals.setAskerOrigin { origins.text($0) }
        return (rig, origins)
    }

    private func request(_ rig: ApprovalRig, asker: String?) throws -> BrowserApprovalRequest {
        try #require(rig.recorder.requested.last { $0.asker == asker && !rig.recorder.resolved.contains($0.id) })
    }

    @Test func itsPromptNamesItAndNeverMergesWithTheAgents() async throws {
        let (rig, origins) = try await rig(); defer { rig.clean() }
        let agent = rig.start(url: "https://example.com/a")
        try await rig.announced(1)
        let caller = rig.start(url: "https://example.com/b", caller: .unverified(c1))
        try await rig.announced(2)
        let agentRequest = try request(rig, asker: nil)
        let callerRequest = try request(rig, asker: #"from "curl" on ttys003, outside Percolator"#)
        #expect(agentRequest.id != callerRequest.id && callerRequest.site == "example.com" && callerRequest.sessionID == s1)
        // The first-grant note speaks of the agent's grants, which its answer never writes.
        #expect(agentRequest.firstGrant && !callerRequest.firstGrant)
        #expect(rig.recorder.notified.contains(callerRequest))
        #expect(origins.lookups == [c1])
        // Answering one leaves the other pending.
        try await rig.approvals.answer(requestID: callerRequest.id, .deny)
        #expect(await outcome(caller) == .siteDenied)
        #expect(await rig.approvals.pendingRequests() == [agentRequest])
        try await rig.approvals.answer(requestID: agentRequest.id, .allow)
        #expect(await outcome(agent) == .some(nil))
    }

    @Test func twoConnectionsPromptSeparatelyAndOneConnectionsCallsShareItsPrompt() async throws {
        let (rig, origins) = try await rig(); defer { rig.clean() }
        let first = rig.start(url: "https://example.com/a", caller: .unverified(c1))
        try await rig.announced(1)
        let again = rig.start(url: "https://www.example.com/b", caller: .unverified(c1))
        try await rig.waiters(2)
        let other = rig.start(url: "https://example.com/c", caller: .unverified(c2))
        try await rig.announced(2)
        #expect(rig.recorder.requested.count == 2)
        #expect(Set(rig.recorder.requested.compactMap(\.asker)) == [origins.text(c1), origins.text(c2)])
        try await rig.approvals.answer(requestID: request(rig, asker: origins.text(c1)).id, .allowOnce)
        #expect(await outcome(first) == .some(nil))
        #expect(await outcome(again) == .some(nil))
        try await rig.approvals.answer(requestID: request(rig, asker: origins.text(c2)).id, .deny)
        #expect(await outcome(other) == .siteDenied)
    }

    @Test(arguments: [BrowserApprovalAnswer.allow, .allowOnce])
    func anAllowCoversThatConnectionInThatSessionOnlyAndIsNeverAGrant(_ answer: BrowserApprovalAnswer) async throws {
        let (rig, origins) = try await rig(); defer { rig.clean() }
        let task = rig.start(url: "https://example.com", caller: .unverified(c1))
        try await rig.announced(1)
        try await rig.approvals.answer(requestID: request(rig, asker: origins.text(c1)).id, answer)
        #expect(await outcome(task) == .some(nil))
        #expect(await rig.store.decision(project: "/p", site: "example.com") == nil)
        #expect(await !rig.store.hasGrants(project: "/p"))
        // The same connection again: no prompt.
        try await rig.approvals.authorize(session: s1, tab: nil, project: "/p", url: "https://example.com/x", caller: .unverified(c1))
        #expect(rig.recorder.requested.count == 1)
        // The agent, another connection and another session each still ask (allow-once: a deny would persist the agent's).
        let askers: [(SessionID, BrowserCaller, String?)] = [(s1, .agent, nil), (s1, .unverified(c2), origins.text(c2)), (s2, .unverified(c1), origins.text(c1))]
        for (session, caller, asker) in askers {
            let asked = rig.start(session: session, url: "https://example.com", caller: caller)
            try await rig.announced(1)
            let open = try #require(await rig.approvals.pendingRequests().first)
            #expect(open.sessionID == session && open.asker == asker)
            try await rig.approvals.answer(requestID: open.id, .allowOnce)
            #expect(await outcome(asked) == .some(nil))
        }
        #expect(rig.recorder.requested.count == 4)
    }

    @Test func aDenyRefusesThatConnectionWithoutAskingAgainAndLeavesTheAgentAlone() async throws {
        let (rig, origins) = try await rig(); defer { rig.clean() }
        let task = rig.start(url: "https://evil.test", caller: .unverified(c1))
        try await rig.announced(1)
        try await rig.approvals.answer(requestID: request(rig, asker: origins.text(c1)).id, .deny)
        #expect(await outcome(task) == .siteDenied)
        #expect(await rig.store.decision(project: "/p", site: "evil.test") == nil)
        #expect(await protocolCode {
            try await rig.approvals.authorize(session: s1, tab: nil, project: "/p", url: "https://evil.test/again", caller: .unverified(c1))
        } == .siteDenied)
        #expect(rig.recorder.requested.count == 1)
        // The agent asks for itself.
        let agent = rig.start(url: "https://evil.test")
        try await rig.announced(1)
        try await rig.approvals.answer(requestID: request(rig, asker: nil).id, .allowOnce)
        #expect(await outcome(agent) == .some(nil))
    }

    @Test func theAgentsGrantAndAllowOnceNeverCoverIt() async throws {
        let (rig, origins) = try await rig(); defer { rig.clean() }
        await rig.store.set(project: "/p", site: "granted.com", .allow)
        try await rig.approvals.authorize(session: s1, tab: nil, project: "/p", url: "https://granted.com")
        let agentOnce = rig.start(url: "https://once.com")
        try await rig.announced(1)
        try await rig.approvals.answer(requestID: request(rig, asker: nil).id, .allowOnce)
        #expect(await outcome(agentOnce) == .some(nil))
        #expect(rig.recorder.requested.count == 1)
        for site in ["granted.com", "once.com"] {
            let caller = rig.start(url: "https://\(site)", caller: .unverified(c1))
            try await rig.announced(1)
            let open = try request(rig, asker: origins.text(c1))
            #expect(open.site == site)
            try await rig.approvals.answer(requestID: open.id, .deny)
            #expect(await outcome(caller) == .siteDenied)
        }
        // Its denies didn't touch the agent's grant.
        #expect(await rig.store.decision(project: "/p", site: "granted.com") == .allow)
    }

    @Test func aProjectDenyBlocksItWithoutAPromptAndDevServersStayOpen() async throws {
        let (rig, origins) = try await rig(); defer { rig.clean() }
        await rig.store.set(project: "/p", site: "evil.test", .deny)
        #expect(await protocolCode {
            try await rig.approvals.authorize(session: s1, tab: nil, project: "/p", url: "https://evil.test", caller: .unverified(c1))
        } == .siteDenied)
        rig.ports.ports = [3000]
        try await rig.approvals.authorize(session: s1, tab: nil, project: "/p", url: "http://localhost:3000/", caller: .unverified(c1))
        #expect(rig.recorder.requested.isEmpty)
        #expect(origins.lookups.isEmpty, "nothing to ask: where it runs is never read")
    }

    @Test func unverifiedPromptsHaveTheirOwnCap() async throws {
        let (rig, _) = try await rig(); defer { rig.clean() }
        let cap = BrowserApprovals.maxPendingPerSession
        var tasks = (0..<cap).map { rig.start(url: "https://agent\($0).com") }
        try await rig.announced(cap)
        // The agent's full table leaves the unverified callers' slots free.
        tasks += (0..<cap).map { rig.start(url: "https://other\($0).com", caller: .unverified($0.isMultiple(of: 2) ? c1 : c2)) }
        try await rig.announced(2 * cap)
        let refused = await protocolCode {
            try await rig.approvals.authorize(session: s1, tab: nil, project: "/p", url: "https://more.com", caller: .unverified(UUID()))
        }
        #expect(refused == .approvalRequired)
        // Another session's unverified caller isn't counted.
        tasks.append(rig.start(session: s2, url: "https://more.com", caller: .unverified(c1)))
        try await rig.announced(2 * cap + 1)
        for open in await rig.approvals.pendingRequests() { try await rig.approvals.answer(requestID: open.id, .deny) }
        for task in tasks { #expect(await outcome(task) == .siteDenied) }
    }

    @Test func theConnectionsEndResolvesItsPromptsAndForgetsItsAnswers() async throws {
        let (rig, origins) = try await rig(); defer { rig.clean() }
        let allowed = rig.start(url: "https://ok.com", caller: .unverified(c1))
        try await rig.announced(1)
        try await rig.approvals.answer(requestID: request(rig, asker: origins.text(c1)).id, .allow)
        #expect(await outcome(allowed) == .some(nil))
        let pending = rig.start(url: "https://wait.com", caller: .unverified(c1))
        let agent = rig.start(url: "https://wait.com")
        let other = rig.start(url: "https://wait.com", caller: .unverified(c2))
        try await rig.announced(3)
        let callerRequest = try request(rig, asker: origins.text(c1))
        await rig.approvals.dropCaller(c1)
        #expect(await outcome(pending) == .approvalRequired)
        #expect(rig.recorder.resolved.contains(callerRequest.id))
        #expect(await rig.approvals.pendingRequests().count == 2)
        // Closing: its requests still in flight never open another prompt (the drain would wait it out), Allow or not.
        for site in ["https://late.com", "https://ok.com"] {
            #expect(await protocolCode {
                try await rig.approvals.authorize(session: s1, tab: nil, project: "/p", url: site, caller: .unverified(c1))
            } == .approvalRequired)
        }
        #expect(await rig.approvals.pendingRequests().count == 2)
        // Ended: forgotten. A connection id is never reused, but its answers are gone all the same.
        await rig.approvals.forgetCaller(c1)
        let again = rig.start(url: "https://ok.com", caller: .unverified(c1))
        try await rig.announced(3)
        for open in await rig.approvals.pendingRequests() { try await rig.approvals.answer(requestID: open.id, .deny) }
        for task in [agent, other, again] { #expect(await outcome(task) == .siteDenied) }
    }

    @Test func droppingTheSessionTheProjectOrTheSiteForgetsItsAnswers() async throws {
        let (rig, origins) = try await rig(); defer { rig.clean() }
        func allow(_ site: String, session: SessionID = s1, project: String = "/p") async throws {
            let task = rig.start(session: session, project: project, url: "https://\(site)", caller: .unverified(c1))
            try await rig.announced(1)
            try await rig.approvals.answer(requestID: request(rig, asker: origins.text(c1)).id, .allow)
            #expect(await outcome(task) == .some(nil))
        }
        func asksAgain(_ site: String, session: SessionID = s1, project: String = "/p") async throws {
            let task = rig.start(session: session, project: project, url: "https://\(site)", caller: .unverified(c1))
            try await rig.announced(1)
            try await rig.approvals.answer(requestID: request(rig, asker: origins.text(c1)).id, .deny)
            #expect(await outcome(task) == .siteDenied)
        }
        try await allow("a.com")
        try await allow("b.com")
        try await allow("a.com", session: s2, project: "/q")
        await rig.approvals.dropAllowOnce(project: "/p", site: "a.com")
        try await asksAgain("a.com")
        try await rig.approvals.authorize(session: s1, tab: nil, project: "/p", url: "https://b.com", caller: .unverified(c1))
        try await rig.approvals.authorize(session: s2, tab: nil, project: "/q", url: "https://a.com", caller: .unverified(c1))
        // Revoking forgets its Allows only: a program the person denied doesn't get to ask again.
        await rig.approvals.dropAllowOnce(project: "/p", site: "a.com")
        #expect(await protocolCode {
            try await rig.approvals.authorize(session: s1, tab: nil, project: "/p", url: "https://a.com", caller: .unverified(c1))
        } == .siteDenied)
        await rig.approvals.dropSession(s1)
        try await asksAgain("b.com")
        await rig.approvals.dropProject("/q")
        try await asksAgain("a.com", session: s2, project: "/q")
    }

    @Test func withoutAnOriginLookupItSaysAProgramOnThisMac() async throws {
        let rig = try ApprovalRig(); defer { rig.clean() }
        let task = rig.start(url: "https://example.com", caller: .unverified(c1))
        try await rig.announced(1)
        let open = try #require(rig.recorder.requested.first)
        #expect(open.asker == PersonOrigin.unknownLocal)
        try await rig.approvals.answer(requestID: open.id, .deny)
        #expect(await outcome(task) == .siteDenied)
    }
}
