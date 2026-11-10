import Foundation
import PercolatorProtocol

extension DaemonStore {
    /// `browser.approval` (also the hello replay, which carries the Welcome's seq and so is applied before the seq guard):
    /// appended unless that request id is already pending.
    func noteBrowserApproval(_ request: BrowserApprovalRequest) {
        guard !pendingBrowserApprovals.contains(where: { $0.id == request.id }) else { return }
        pendingBrowserApprovals.append(request)
    }

    /// `browser.approval.resolved`: removes the request; an unknown id (answered here already) is fine.
    func noteBrowserApprovalResolved(_ id: String) {
        pendingBrowserApprovals.removeAll { $0.id == id }
        if answeringApprovals.contains(id) { resolvedWhileAnswering.insert(id) }
    }

    /// Answers a pending approval. The row leaves `pendingBrowserApprovals` at once; a failed request puts it back where it
    /// was, except `notFound` (someone else answered first, or it timed out), which keeps it gone. Nor is it put back when
    /// the request ended meanwhile (`resolved` arrived) or the link changed (`adopt` reset the list and the new link's
    /// replay decided what is still pending).
    public func answerBrowserApproval(_ id: String, _ answer: BrowserApprovalAnswer) async throws {
        let index = pendingBrowserApprovals.firstIndex { $0.id == id }
        let removed = index.map { pendingBrowserApprovals.remove(at: $0) }
        let generation = linkGeneration
        if removed != nil {
            answeringApprovals.insert(id)
            resolvedWhileAnswering.remove(id)
        }
        defer {
            if removed != nil {
                answeringApprovals.remove(id)
                resolvedWhileAnswering.remove(id)
            }
        }
        do {
            guard case .accepted = try await send(.browserSitesAnswer(BrowserSitesAnswerParams(requestID: id, answer: answer))) else {
                throw ClientError.unexpectedResponse
            }
        } catch {
            if let removed, Self.keepsRow(after: error), generation == linkGeneration, !resolvedWhileAnswering.contains(id),
               !pendingBrowserApprovals.contains(where: { $0.id == id }) {
                pendingBrowserApprovals.insert(removed, at: min(index ?? 0, pendingBrowserApprovals.count))
            }
            throw error
        }
    }

    /// The project's site grants (`browserSites.list`).
    public func browserSiteGrants(project: String) async throws -> [BrowserSiteGrant] {
        try await browserSiteGrantList(project: project).grants
    }

    /// The project's site grants plus whether the daemon can save decisions (`persisted == false`: this daemon run only).
    public func browserSiteGrantList(project: String) async throws -> BrowserSiteGrantList {
        guard case .browserSiteGrants(let list) = try await send(.browserSitesList(BrowserSitesProject(project: project))) else {
            throw ClientError.unexpectedResponse
        }
        return list
    }

    /// Drops the project's grant for `site` (`browserSites.revoke`); it asks again next time.
    public func revokeBrowserSite(project: String, site: String) async throws {
        guard case .accepted = try await send(.browserSitesRevoke(BrowserSitesRevokeParams(project: project, site: site))) else {
            throw ClientError.unexpectedResponse
        }
    }

    /// Removes the project's browser data for `site` (`browserSites.clear`).
    public func clearBrowserSiteData(project: String, site: String) async throws {
        guard case .accepted = try await send(.browserSitesClear(BrowserSitesClearParams(project: project, site: site))) else {
            throw ClientError.unexpectedResponse
        }
    }

    /// Whether a failed answer leaves the request pending: not when the daemon no longer knows it.
    private static func keepsRow(after error: any Error) -> Bool {
        (error as? ProtocolError)?.code != .notFound
    }
}
