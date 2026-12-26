import Foundation

/// A project's merge queue as clients see it (ADR 0061, 235, #1591): `Snapshot.mergeQueues`, replaced whole by the event
/// `mergeQueue.updated`. A project that never used its queue has none.
public struct ProjectMergeQueue: Codable, Hashable, Sendable, Identifiable {
    /// How many finished landings `recent` holds.
    public static let maxRecent = 20

    public var projectID: ProjectID
    /// Nil while it runs. Only the person resumes it (`mergeQueue.resume`).
    public var pause: MergeQueuePauseInfo?
    /// What the person approved; nil until they did, and after `mergeQueue.forgetConsent`.
    public var consent: MergeQueueConsent?
    /// What waits for the person's answer (`mergeQueue.answerConsent`): the oldest submission the approval doesn't cover.
    public var request: MergeQueueConsentRequest?
    /// What is in the queue: the one being landed, then the waiting ones in landing order. A bad entry drops itself only.
    public var entries: [QueuedLanding]
    /// What left it (landed, returned, removed), newest first, at most `maxRecent`.
    public var recent: [QueuedLanding]
    /// What the target branch's own `.percolator.json` says, approved or not (236, ADR 0063); nil: not read yet, or an older daemon.
    public var shared: MergeQueueCommands?
    /// The project folder beside that branch (237, #1605); nil without an approval, not looked at yet, or an older daemon.
    public var folder: ProjectFolderStatus?

    public var id: ProjectID { projectID }

    public init(
        projectID: ProjectID, pause: MergeQueuePauseInfo? = nil, consent: MergeQueueConsent? = nil, request: MergeQueueConsentRequest? = nil,
        entries: [QueuedLanding] = [], recent: [QueuedLanding] = [], shared: MergeQueueCommands? = nil, folder: ProjectFolderStatus? = nil
    ) {
        self.projectID = projectID
        self.pause = pause
        self.consent = consent
        self.request = request
        self.entries = entries
        self.recent = recent
        self.shared = shared
        self.folder = folder
    }

    /// What of `session` is in the queue: at most one being pushed and one behind it. The first is the one to show.
    public func entries(of session: SessionID) -> [QueuedLanding] { entries.filter { $0.sessionID == session } }

    /// The session's newest landing, in the queue or not.
    public func latest(of session: SessionID) -> QueuedLanding? {
        entries(of: session).first ?? recent.first { $0.sessionID == session }
    }

    private enum CodingKeys: String, CodingKey { case projectID, pause, consent, request, entries, recent, shared, folder }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        projectID = try container.decode(ProjectID.self, forKey: .projectID)
        pause = (try? container.decodeIfPresent(MergeQueuePauseInfo.self, forKey: .pause)) ?? nil
        consent = (try? container.decodeIfPresent(MergeQueueConsent.self, forKey: .consent)) ?? nil
        request = (try? container.decodeIfPresent(MergeQueueConsentRequest.self, forKey: .request)) ?? nil
        entries = container.decodeLossyList(QueuedLanding.self, forKey: .entries) ?? []
        recent = container.decodeLossyList(QueuedLanding.self, forKey: .recent) ?? []
        shared = (try? container.decodeIfPresent(MergeQueueCommands.self, forKey: .shared)) ?? nil
        folder = (try? container.decodeIfPresent(ProjectFolderStatus.self, forKey: .folder)) ?? nil
    }
}

/// How far the project folder is behind the branch work lands on, as last fetched, and what keeps Percolator from bringing
/// it up to date (237, #1605, ADR 0063). Fast-forward only: the folder is never merged, rebased or switched.
public struct ProjectFolderStatus: Codable, Hashable, Sendable {
    public enum Reason: String, Codable, Hashable, Sendable, CaseIterable {
        /// `mergeQueue.updateProjectFolder` is false.
        case off
        /// Something Percolator knows of runs there (`detail`): the one reason `MergeQueueUpdateFolderParams.force` overrides.
        case inUse
        /// Not on the target branch: `detail` is its own, nil when on none.
        case otherBranch
        /// It holds commits the target branch doesn't.
        case ownCommits
        case uncommitted
        /// A merge, rebase or the like is under way (`detail`).
        case operation
        /// An untracked or ignored file (`detail`) is where the update brings one.
        case fileInTheWay
        /// git refused, or something couldn't be read (`detail`).
        case failed
        /// A reason of a newer daemon.
        case unknown

        public init(from decoder: any Decoder) throws {
            self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
        }
    }

    /// Commits of the target branch the folder doesn't have; 0: up to date.
    public var behind: Int
    /// Why it stays behind; nil when it doesn't.
    public var reason: Reason?
    /// One line of names from the repository or of what runs. Untrusted text.
    public var detail: String?
    /// The last update worked, its `post-merge` hook didn't: one line. Untrusted text.
    public var hookFailure: String?

    public init(behind: Int, reason: Reason? = nil, detail: String? = nil, hookFailure: String? = nil) {
        self.behind = behind
        self.reason = reason
        self.detail = detail
        self.hookFailure = hookFailure
    }
}

/// `mergeQueue.updateFolder` (237, person only): fetches the target branch, then brings the project folder up to it. Refused
/// `workRunning` while something runs there, unless `force`; `invalidRequest` for any other reason, whatever `force` says.
/// Answered `.accepted`.
public struct MergeQueueUpdateFolderParams: Codable, Hashable, Sendable {
    public var projectID: ProjectID
    /// The person confirmed updating it although something runs there. Omitted when false.
    public var force: Bool?

    public init(projectID: ProjectID, force: Bool = false) {
        self.projectID = projectID
        self.force = force ? true : nil
    }
}

/// The landing settings (`mergeQueue`, `landing`) of one config file, the commands as they would run. Untrusted text.
public struct MergeQueueCommands: Codable, Hashable, Sendable {
    public var verify: String?
    public var landed: String?
    /// `mergeQueue.updateProjectFolder` (237).
    public var updatesProjectFolder: Bool?
    /// `landing.method` and `landing.when` as `LandingMethod(setting:)` and `LandingMoment(setting:)` read them (239). A shared
    /// `finished` never applies by itself.
    public var method: String?
    public var when: String?

    public init(verify: String? = nil, landed: String? = nil, updatesProjectFolder: Bool? = nil, method: String? = nil, when: String? = nil) {
        self.method = method
        self.when = when
        self.verify = verify
        self.landed = landed
        self.updatesProjectFolder = updatesProjectFolder
    }
}

/// Where a queue lands: the remote's default branch.
public struct MergeQueueDestination: Codable, Hashable, Sendable {
    /// The remote's name (`origin`).
    public var remote: String
    /// Where its pushes go, without credentials.
    public var url: String
    /// Short name (`main`).
    public var branch: String

    public init(remote: String, url: String, branch: String) {
        self.remote = remote
        self.url = url
        self.branch = branch
    }
}

/// The person's approval, as it applies now.
public struct MergeQueueConsent: Codable, Hashable, Sendable {
    public var destination: MergeQueueDestination
    /// The command that must pass; nil: land without checks.
    public var verify: String?
    /// `verify` comes from `mergeQueue.verify` in the project's settings, which goes before the approved command.
    public var isConfigured: Bool
    /// What runs after each landing (236); nil: nothing.
    public var landed: String?
    public var approvedAt: Date

    public init(destination: MergeQueueDestination, verify: String?, isConfigured: Bool = false, landed: String? = nil, approvedAt: Date) {
        self.destination = destination
        self.verify = verify
        self.isConfigured = isConfigured
        self.landed = landed
        self.approvedAt = approvedAt
    }
}

/// The request only the person answers: what the queue would do. Nothing of the submissions it holds back runs meanwhile.
public struct MergeQueueConsentRequest: Codable, Hashable, Sendable, Identifiable {
    /// Names exactly these values: an answer to an older one is refused `notFound`.
    public var id: String
    public var destination: MergeQueueDestination
    /// The command the agent proposes (or the configured one); nil: no checks. Untrusted text: show it whole.
    public var verify: String?
    /// The command is `mergeQueue.verify` of the project's settings: the answer can't change it.
    public var isConfigured: Bool
    /// What the target branch's `.percolator.json` runs after each landing: allowing approves it too, so show it whole and
    /// send it back in the answer (236, ADR 0063). Untrusted text; nil: nothing to approve.
    public var landed: String?
    /// The approval in force, when this asks for another command or target.
    public var replaces: MergeQueueConsent?
    /// The project hasn't said how work lands (239, ADR 0065): the answer names a `method`, and the values above are approved
    /// only with `queue`. Omitted when false.
    public var asksMethod: Bool?
    /// The session whose submission raised it.
    public var sessionID: SessionID
    public var requestedAt: Date

    public init(
        id: String, destination: MergeQueueDestination, verify: String?, isConfigured: Bool = false, landed: String? = nil,
        replaces: MergeQueueConsent? = nil, asksMethod: Bool = false, sessionID: SessionID, requestedAt: Date
    ) {
        self.asksMethod = asksMethod ? true : nil
        self.id = id
        self.destination = destination
        self.verify = verify
        self.isConfigured = isConfigured
        self.landed = landed
        self.replaces = replaces
        self.sessionID = sessionID
        self.requestedAt = requestedAt
    }
}

/// Why a queue stands still.
public struct MergeQueuePauseInfo: Codable, Hashable, Sendable {
    public enum Reason: String, Codable, Hashable, Sendable, CaseIterable {
        /// The person paused it.
        case person
        /// The approval no longer matches the repository.
        case settings
        /// The target branch fails its own checks.
        case target
        /// Login, network, or a push that ended without an answer.
        case remote
        /// The branch kept moving.
        case moved
        /// The command kept answering that it could not run (75).
        case couldNotRun
        /// The queue's worktree, git or the database failed.
        case internalFailure
        /// A reason of a newer daemon.
        case unknown

        public init(from decoder: any Decoder) throws {
            self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
        }
    }

    public var reason: Reason
    /// One line, daemon-worded.
    public var message: String
    /// The end of what git or the command printed, control sequences removed. Untrusted text.
    public var output: String?
    public var at: Date

    public init(reason: Reason, message: String, output: String? = nil, at: Date) {
        self.reason = reason
        self.message = message
        self.output = output
        self.at = at
    }
}

/// One submission of a session's work.
public struct QueuedLanding: Codable, Hashable, Sendable, Identifiable {
    /// A state a newer daemon adds fails the entry, which its list drops.
    public enum State: String, Codable, Hashable, Sendable, CaseIterable {
        case waiting, rebasing, verifying, pushing
        case landed, returned, removed
    }

    /// Why it went back to its session.
    public struct Failure: Codable, Hashable, Sendable {
        public enum Kind: String, Codable, Hashable, Sendable, CaseIterable {
            case conflict, setup, verify, stalled, rejected
            /// The person said no to the consent request.
            case declined
            /// The project doesn't land work through the queue, or its agent has the choice to commit first (239).
            case method
            case unknown

            public init(from decoder: any Decoder) throws {
                self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
            }
        }

        public var kind: Kind
        /// One line. File names in it are the repository's.
        public var message: String

        public init(kind: Kind, message: String) {
            self.kind = kind
            self.message = message
        }
    }

    public var id: String
    public var sessionID: SessionID
    /// The submitted commit, then the one it landed as.
    public var commit: String
    public var landedCommit: String?
    public var state: State
    /// Waits for the person's answer to `ProjectMergeQueue.request`, not for its turn. Omitted when false.
    public var awaitsConsent: Bool?
    /// What the session will report once it landed: `done`, or `handoff` with its step in `summary`.
    public var outcome: SessionOutcomeState?
    public var summary: String?
    /// The person chose to archive the session once this landed. Omitted when false.
    public var archivesSession: Bool?
    public var submittedAt: Date
    public var startedAt: Date?
    public var finishedAt: Date?
    /// Set when `returned`.
    public var failure: Failure?
    /// Returned, and its session can't take it (no agent, a missing folder): the person was notified. Omitted when false.
    public var isUndeliverable: Bool?
    /// Landed, but something after it went wrong (`mergeQueue.landed` failed, the session wasn't archived): one line.
    public var notice: String?

    public init(
        id: String, sessionID: SessionID, commit: String, landedCommit: String? = nil, state: State, awaitsConsent: Bool = false,
        outcome: SessionOutcomeState? = nil, summary: String? = nil, archivesSession: Bool = false, submittedAt: Date, startedAt: Date? = nil,
        finishedAt: Date? = nil, failure: Failure? = nil, isUndeliverable: Bool = false, notice: String? = nil
    ) {
        self.id = id
        self.sessionID = sessionID
        self.commit = commit
        self.landedCommit = landedCommit
        self.state = state
        self.awaitsConsent = awaitsConsent ? true : nil
        self.outcome = outcome
        self.summary = summary
        self.archivesSession = archivesSession ? true : nil
        self.submittedAt = submittedAt
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.failure = failure
        self.isUndeliverable = isUndeliverable ? true : nil
        self.notice = notice
    }

    public var isInQueue: Bool {
        switch state {
        case .waiting, .rebasing, .verifying, .pushing: true
        case .landed, .returned, .removed: false
        }
    }
}

/// `mergeQueue.submit` (tool only): lands the calling session's `HEAD`; answered `.mergeQueueTicket`.
public struct MergeQueueSubmitParams: Codable, Hashable, Sendable {
    /// Longest `verify`, in characters.
    public static let maxCommandLength = 2000

    public var sessionID: SessionID
    /// The command proposed to check the work; nil: the approved one (none proposed when nothing is approved yet).
    public var verify: String?
    /// The submitter ran that command on exactly this commit and it passed. Omitted when false.
    public var verified: Bool?
    /// `done` or `handoff`; anything else is refused.
    public var outcome: SessionOutcomeState
    public var summary: String

    public init(sessionID: SessionID, verify: String? = nil, verified: Bool = false, outcome: SessionOutcomeState = .done, summary: String) {
        self.sessionID = sessionID
        self.verify = verify
        self.verified = verified ? true : nil
        self.outcome = outcome
        self.summary = summary
    }
}

/// What a session's own agent sees of the queue (`mergeQueue.submit`, `mergeQueue.status`, `mergeQueue.remove`): its own
/// landing, never another session's.
public struct MergeQueueTicket: Codable, Hashable, Sendable {
    /// The session's newest landing, in the queue or not; nil when it never submitted.
    public var landing: QueuedLanding?
    /// Entries that go before it.
    public var ahead: Int
    public var pause: MergeQueuePauseInfo?
    public var destination: MergeQueueDestination?
    /// The command its work is checked with once approved; nil: none, or nothing approved yet.
    public var verify: String?
    /// The end of a returned landing's output, control sequences removed. Untrusted text.
    public var output: String?

    public init(
        landing: QueuedLanding?, ahead: Int = 0, pause: MergeQueuePauseInfo? = nil, destination: MergeQueueDestination? = nil,
        verify: String? = nil, output: String? = nil
    ) {
        self.landing = landing
        self.ahead = ahead
        self.pause = pause
        self.destination = destination
        self.verify = verify
        self.output = output
    }
}

/// `mergeQueue.remove`: takes the session's landings out of the queue (`entryID`: only that one); answered
/// `.mergeQueueTicket`. `notFound` when none is in it, `sessionBusy` once its push started. A tool: its own session.
public struct MergeQueueRemoveParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var entryID: String?

    public init(sessionID: SessionID, entryID: String? = nil) {
        self.sessionID = sessionID
        self.entryID = entryID
    }
}

/// `mergeQueue.log`: the output of a landing's commands, or of the last check of the target branch alone (`entryID` nil);
/// answered `.mergeQueueLog`. Tools denied.
public struct MergeQueueLogParams: Codable, Hashable, Sendable {
    public var projectID: ProjectID
    public var entryID: String?

    public init(projectID: ProjectID, entryID: String? = nil) {
        self.projectID = projectID
        self.entryID = entryID
    }
}

/// The logs still kept, in the order they ran.
public struct MergeQueueLog: Codable, Hashable, Sendable {
    public struct Part: Codable, Hashable, Sendable {
        /// `setup`, `verify`, `push` or `landed`.
        public var name: String
        /// The end of the output as plain text, control sequences removed. Untrusted text.
        public var text: String
        /// The beginning is left out. Omitted when false.
        public var isCut: Bool?

        public init(name: String, text: String, isCut: Bool = false) {
            self.name = name
            self.text = text
            self.isCut = isCut ? true : nil
        }
    }

    public var parts: [Part]
    /// What it does and did (241, #1607); nil: never run, or an older daemon.
    public var summary: LandingSummary?

    public init(parts: [Part], summary: LandingSummary? = nil) {
        self.parts = parts
        self.summary = summary
    }

    private enum CodingKeys: String, CodingKey { case parts, summary }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        parts = try container.decode([Part].self, forKey: .parts)
        summary = (try? container.decodeIfPresent(LandingSummary.self, forKey: .summary)) ?? nil
    }
}

/// `mergeQueue.answerConsent` (person only): answers the request `requestID`. Allowed, the submissions it held back wait
/// their turn and `verify` is what checks them (nil: land without checks); denied, they go back to their sessions.
/// `notFound` when the request changed since. Answered `.accepted`.
public struct MergeQueueConsentAnswerParams: Codable, Hashable, Sendable {
    public var projectID: ProjectID
    public var requestID: String
    public var allow: Bool
    /// With `allow`: the command as the person left it, never defaulted from the request.
    public var verify: String?
    /// With `allow`: the request's `landed` as it was shown (236). Missing where the request has one, the answer is refused
    /// `invalidRequest`: its app never showed it.
    public var landed: String?
    /// With `allow`, only where the request `asksMethod` (239): how work lands from now on, stored as the person's setting. Nil
    /// there (an older app): the queue, with nothing stored. With another method nothing is approved.
    public var method: LandingMethod?
    /// The choice is for everyone: the asking agent is told to commit it too. Omitted when false.
    public var shares: Bool?

    public init(
        projectID: ProjectID, requestID: String, allow: Bool, verify: String? = nil, landed: String? = nil, method: LandingMethod? = nil,
        shares: Bool = false
    ) {
        self.method = method
        self.shares = shares ? true : nil
        self.projectID = projectID
        self.requestID = requestID
        self.allow = allow
        self.verify = verify
        self.landed = landed
    }
}

/// `mergeQueue.setArchiveWhenLanded` (person only): archive the session once its work in the queue landed. Skipped then
/// with a notice when the outcome is a handoff, the checkout has new work, something still runs, or the project's
/// `mergeQueue.landed` failed. `invalidRequest` when nothing of it is in the queue. Answered `.accepted`.
public struct MergeQueueArchiveParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var archives: Bool

    public init(sessionID: SessionID, archives: Bool) {
        self.sessionID = sessionID
        self.archives = archives
    }
}
