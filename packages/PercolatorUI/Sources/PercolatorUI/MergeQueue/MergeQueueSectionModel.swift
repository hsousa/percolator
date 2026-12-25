import Foundation
import PercolatorClient
import PercolatorProtocol

/// A project's merge queue as its page lists it (#1592): what is being landed and what waits, why it stands still, and what
/// left it lately. Pure; nil until the project first used its queue.
public struct MergeQueueSectionModel: Equatable, Sendable {
    public struct Entry: Equatable, Sendable, Identifiable {
        public let landing: SessionLanding
        /// Nil once its session is gone from the store.
        public let session: String?
        public var id: String { landing.id }
        public var name: String { session ?? String(localized: "Removed session", bundle: #bundle) }
    }

    /// What left the queue lately: landed, or back at its session.
    public struct Recent: Equatable, Sendable, Identifiable {
        public let id: String
        public let sessionID: SessionID
        public let session: String?
        /// The commit it landed as, else the submitted one, short.
        public let commit: String
        public let at: Date
        /// Why it came back; nil: it landed.
        public let failure: String?
        /// Something after the landing went wrong.
        public let notice: String?
        /// Its commands' output; nil when nothing ran for it.
        public let log: MergeQueueLogRequest?
        public var name: String { session ?? String(localized: "Removed session", bundle: #bundle) }
    }

    public struct Pause: Equatable, Sendable {
        public let title: String
        public let waiting: String?
        /// The person's own pause is no problem.
        public let isProblem: Bool
        public let log: MergeQueueLogRequest?
        /// What git or the command printed, when no log is kept for it.
        public let output: String?
    }

    /// The project folder, when it isn't simply up to date (#1605).
    public struct Folder: Equatable, Sendable {
        public let title: String
        /// Why it stays behind, or what its hook said.
        public let details: [String]
        public let isProblem: Bool
        /// Update is offered.
        public let isBehind: Bool
        /// Updating asks first: something runs there.
        public let isInUse: Bool
    }

    public let projectID: ProjectID
    public let entries: [Entry]
    public let recent: [Recent]
    public let pause: Pause?
    public let folder: Folder?

    public init?(queue: ProjectMergeQueue?, sessionName: (SessionID) -> String?) {
        guard let queue else { return nil }
        projectID = queue.projectID
        entries = queue.entries.compactMap { entry in
            SessionLanding(entry, in: queue).map { Entry(landing: $0, session: sessionName(entry.sessionID)) }
        }
        recent = queue.recent.filter { $0.state != .removed }.map { entry in
            Recent(
                id: entry.id, sessionID: entry.sessionID, session: sessionName(entry.sessionID),
                commit: String((entry.landedCommit ?? entry.commit).prefix(9)), at: entry.finishedAt ?? entry.submittedAt,
                failure: entry.state == .returned ? MergeQueueWords.returned(entry.failure) : nil, notice: entry.notice,
                log: entry.startedAt.map { _ in
                    MergeQueueLogRequest(project: queue.projectID, entry: entry.id, title: sessionName(entry.sessionID) ?? "")
                })
        }
        folder = Self.folder(queue)
        pause = queue.pause.map { pause in
            let tried = queue.entries.first { $0.startedAt != nil }
            let log: MergeQueueLogRequest? = switch pause.reason {
            case .person, .settings: nil
            case .target:
                MergeQueueLogRequest(
                    project: queue.projectID, entry: nil,
                    title: queue.consent?.destination.branch ?? String(localized: "Target branch", bundle: #bundle))
            case .couldNotRun, .remote, .moved, .internalFailure, .unknown:
                // Git's own words are in no log: they show on the banner (`output`).
                pause.reason != .couldNotRun && pause.output != nil ? nil : tried.map { MergeQueueLogRequest(project: queue.projectID, entry: $0.id, title: sessionName($0.sessionID) ?? "") }
            }
            return Pause(
                title: MergeQueueWords.pauseTitle(pause),
                waiting: MergeQueueWords.waiting(queue.entries.count { $0.awaitsConsent != true }),
                isProblem: pause.reason != .person, log: log, output: pause.output)
        }
    }

    private static func folder(_ queue: ProjectMergeQueue) -> Folder? {
        guard let status = queue.folder, let branch = queue.consent?.destination.branch, status.behind > 0 || status.hookFailure != nil else { return nil }
        return Folder(
            title: MergeQueueWords.folder(behind: status.behind, branch: branch),
            details: [status.behind > 0 ? MergeQueueWords.folderReason(status, branch: branch) : nil, status.hookFailure].compactMap(\.self),
            isProblem: status.hookFailure != nil || status.reason == .failed, isBehind: status.behind > 0, isInUse: status.reason == .inUse)
    }

    /// Its section shows once something was queued, landed, asked for or paused.
    public static func shows(_ queue: ProjectMergeQueue?) -> Bool {
        guard let queue else { return false }
        return queue.consent != nil || queue.request != nil || queue.pause != nil || !queue.entries.isEmpty || !queue.recent.isEmpty
    }
}
