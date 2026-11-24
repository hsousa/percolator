import Foundation
import PercolatorProtocol

/// Per-site approval of an agent's browser ops (#321): the gate in front of `navigate`/history/`cdp`/`browser.open`, and
/// the person's list/revoke/answer requests.
extension BrowserService {
    /// Wires the approval machinery (the daemon; tests that don't care leave it unset and the gate is a no-op).
    func setApprovals(_ approvals: BrowserApprovals, grants: BrowserGrantStore) {
        self.approvals = approvals
        self.grants = grants
    }

    /// Names an unverified caller in its prompts (#547): the person gate's words for where a connection's process runs.
    func setAskerOrigin(_ origin: @escaping @Sendable (UUID) async -> String) async {
        await approvals?.setAskerOrigin(origin)
    }

    /// Gate for an agent op on `tab`: returns when the site of `targetURL` (else the tab's current URL) may be acted on,
    /// else throws `siteDenied` / `approvalRequired` / `CancellationError`. Waits for the person without holding the CDP
    /// lane (callers gate before `enterCdpLane`/`perform`). An empty or `about:blank` URL with no target skips the gate.
    /// Returns the URL that was authorized, nil when nothing was gated. `caller`: the agent, or an unverified local client
    /// acting as one (#547: its own prompt and answers).
    @discardableResult
    func authorizeAgent(tab: BrowserTabID, targetURL: String?, caller: BrowserCaller = .agent) async throws -> String? {
        guard let approvals else { return nil }
        let (session, stored) = try await liveTab(tab)
        let url = targetURL ?? stored.url
        guard !Self.isBlank(url) else { return nil }
        // A local file page never prompts (ADR 0022); returned so the host's cdp still checks the page stayed a file page.
        if BrowserTabs.isLocalFile(url) { return url }
        let project = try await projectPath(of: session)
        try await approvals.authorize(session: session.id, tab: tab, project: project, url: url, caller: caller)
        return url
    }

    /// The origin of the tab's stored URL now (nil: gate off or blank). Compared with the origin of what `authorizeAgent`
    /// returned by a call that holds the CDP lane.
    func currentAgentOrigin(tab: BrowserTabID) async throws -> String? {
        guard approvals != nil else { return nil }
        let (_, stored) = try await liveTab(tab)
        return Self.isBlank(stored.url) ? nil : Self.origin(of: stored.url)
    }

    /// `scheme://host:port` (lowercased; the URL itself when unparsable, so any change still differs); every local file
    /// page is one origin, `file://` (ADR 0022).
    static func origin(of url: String) -> String {
        if BrowserTabs.isLocalFile(url) { return "file://" }
        guard let parts = URLComponents(string: url), let scheme = parts.scheme?.lowercased(), let host = parts.host?.lowercased() else { return url }
        return "\(scheme)://\(host):\(parts.port ?? (scheme == "https" ? 443 : 80))"
    }

    /// `browser.open` by an agent: the tab doesn't exist yet, so the gate names the session.
    func authorizeAgentOpen(session id: SessionID, url: String, caller: BrowserCaller = .agent) async throws {
        guard let approvals, !Self.isBlank(url), !BrowserTabs.isLocalFile(url) else { return }
        guard let session = await store.session(id), session.status != .archived else {
            throw ProtocolError(code: .notFound, message: "No such session \(id)")
        }
        let project = try await projectPath(of: session)
        try await approvals.authorize(session: id, tab: nil, project: project, url: url, caller: caller)
    }

    func listGrants(project: String) async -> BrowserSiteGrantList {
        guard let grants else { return BrowserSiteGrantList(grants: [], persisted: true) }
        return BrowserSiteGrantList(grants: await grants.grants(project: project), persisted: await grants.isPersisted())
    }

    func revokeGrant(project: String, site: String) async {
        await grants?.revoke(project: project, site: site)
        await approvals?.dropAllowOnce(project: project, site: site)
    }

    func answerApproval(_ params: BrowserSitesAnswerParams) async throws {
        guard let approvals else { throw Self.unavailable }
        try await approvals.answer(requestID: params.requestID, params.answer)
    }

    /// The prompts a connection that joins now hasn't seen.
    func pendingApprovals() async -> [BrowserApprovalRequest] {
        await approvals?.pendingRequests() ?? []
    }

    private static func isBlank(_ url: String) -> Bool {
        url.isEmpty || url == "about:blank"
    }

    /// The session's project root path: the key grants are stored under (`Project.path`, as `RememberedProjects`).
    private func projectPath(of session: Session) async throws -> String {
        guard let project = await store.project(session.projectID) else {
            throw ProtocolError(code: .notFound, message: "No such project \(session.projectID)")
        }
        projectPaths[project.id] = project.path
        return project.path
    }

    /// Hub follow: an archived session's prompts and allow-once sites go.
    func dropApprovals(ofArchived session: SessionID) async {
        await approvals?.dropSession(session)
    }

    /// Hub follow: a removed project (its path from before the removal: the store no longer has it) loses its grants and prompts.
    func dropApprovals(ofRemoved project: ProjectID) async {
        guard let path = projectPaths.removeValue(forKey: project) else { return }
        await grants?.removeProject(path)
        await approvals?.dropProject(path)
    }

    /// Remembers every project's path so a later removal can be mapped to its grants.
    func rememberProjectPaths() async {
        for project in await store.projects { projectPaths[project.id] = project.path }
    }
}
