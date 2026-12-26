import Foundation
@testable import PercolatorProtocol

/// Version 235's message field pins (#1591): 234's plus the merge queue and `SessionArchiveParams.removeFromQueue`.
extension WireSurfaceTests {
    static let messageFieldSurfaces235: [String: [String]] = messageFieldSurfaces234.merging([
        "ProjectMergeQueue": ["consent", "entries", "pause", "projectID", "recent", "request"],
        "MergeQueueDestination": ["branch", "remote", "url"],
        "MergeQueueConsent": ["approvedAt", "destination", "isConfigured", "verify"],
        "MergeQueueConsentRequest": ["destination", "id", "isConfigured", "replaces", "requestedAt", "sessionID", "verify"],
        "MergeQueuePauseInfo": ["at", "message", "output", "reason"],
        "QueuedLanding": [
            "archivesSession", "awaitsConsent", "commit", "failure", "finishedAt", "id", "isUndeliverable", "landedCommit", "notice", "outcome",
            "sessionID", "startedAt", "state", "submittedAt", "summary",
        ],
        "QueuedLanding.Failure": ["kind", "message"],
        "MergeQueueSubmitParams": ["outcome", "sessionID", "summary", "verified", "verify"],
        "MergeQueueTicket": ["ahead", "destination", "landing", "output", "pause", "verify"],
        "MergeQueueRemoveParams": ["entryID", "sessionID"],
        "MergeQueueLogParams": ["entryID", "projectID"],
        "MergeQueueLog.Part": ["isCut", "name", "text"],
        "MergeQueueConsentAnswerParams": ["allow", "projectID", "requestID", "verify"],
        "MergeQueueArchiveParams": ["archives", "sessionID"],
        "SessionArchiveParams": ["children", "force", "forceChildren", "ifIdle", "removeFromQueue", "removeWorktree", "sessionID", "stopWork"],
    ]) { $1 }

    /// The keys of 235's types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields235() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        typealias Sample = MergeQueueWireTests
        var fields: [String: [String]] = try [
            "ProjectMergeQueue": keys(Sample.queue), "MergeQueueDestination": keys(Sample.destination), "MergeQueueConsent": keys(Sample.consent),
            "MergeQueueCommands": keys(Sample.queue.shared), "ProjectFolderStatus": keys(Sample.queue.folder),
            "MergeQueueConsentRequest": keys(Sample.queue.request), "MergeQueuePauseInfo": keys(Sample.pause),
            "QueuedLanding": keys(Sample.landing), "QueuedLanding.Failure": keys(Sample.landing.failure), "MergeQueueTicket": keys(Sample.ticket),
            "MergeQueueLog.Part": keys(Sample.log.parts[0]), "MergeQueueLog": keys(Sample.log), "LandingSummary": keys(Sample.summary),
            "LandingSummary.Step": keys(Sample.summary.steps[0]), "LandingSummary.Build": keys(Sample.summary.builds[0]),
            "LandingSummary.Commit": keys(Sample.summary.commits[0]),
            "SessionArchiveParams": keys(SessionArchiveParams(
                sessionID: Sample.session, removeWorktree: false, force: false, ifIdle: true, stopWork: true, children: .archive,
                forceChildren: true, removeFromQueue: true)),
        ]
        for request in Sample.requests {
            switch request {
            case .mergeQueueSubmit(let params): fields["MergeQueueSubmitParams"] = try keys(params)
            case .mergeQueueRemove(let params): fields["MergeQueueRemoveParams"] = try keys(params)
            case .mergeQueueLog(let params): fields["MergeQueueLogParams"] = try keys(params)
            case .mergeQueueAnswerConsent(let params): fields["MergeQueueConsentAnswerParams"] = try keys(params)
            case .mergeQueueSetArchiveWhenLanded(let params): fields["MergeQueueArchiveParams"] = try keys(params)
            case .mergeQueueUpdateFolder(let params): fields["MergeQueueUpdateFolderParams"] = try keys(params)
            default: break
            }
        }
        return fields
    }
}
