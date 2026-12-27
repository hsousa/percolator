import Foundation
import PercolatorProtocol

/// Where a project's queue lands (ADR 0061): the remote's default branch. `url` (the push URL) is part of what the person
/// approved: a repository whose remote was pointed elsewhere no longer matches.
struct MergeQueueTarget: Codable, Sendable, Hashable {
    var remote: String
    var url: String
    /// Short name (`main`).
    var branch: String

    var trackingRef: String { "refs/remotes/\(remote)/\(branch)" }
}

/// What the person approved for the project: the target and the command that must pass (nil: land without checks).
struct MergeQueueApproval: Codable, Sendable, Equatable {
    var target: MergeQueueTarget
    var verify: String?
}

/// The person's stored approval (#1591), in the project's record. Nothing runs or is pushed without one.
struct MergeQueueStoredConsent: Codable, Sendable, Equatable {
    static let maxAnswered = 20

    var target: MergeQueueTarget
    /// As the person answered; nil: land without checks.
    var verify: String?
    /// The `mergeQueue.verify` last applied, which goes before `verify`. Once set and gone from the config the approval no
    /// longer holds: whatever took the check out, the person is asked again.
    var configured: String?
    /// The target branch's own commands as the person approved them, by exact text (ADR 0063).
    var sharedVerify: String?
    var sharedLanded: String?
    /// Commands agents proposed that the person answered (with `verify`, maybe another one): these don't ask again.
    var answered: [String]
    var at: Date

    func allows(verify command: LandingSettings.Command) -> Bool {
        !command.isShared || command.text == sharedVerify || command.text == configured
    }

    func allows(landed command: LandingSettings.Command) -> Bool { !command.isShared || command.text == sharedLanded }

    /// Whether the entry may land as things stand. `settings`: the target's now; nil (unreadable): no.
    func covers(_ entry: MergeQueueEntry, _ settings: LandingSettings?) -> Bool {
        guard entry.target == nil || entry.target == target, approval(settings) != nil else { return false }
        if settings?.verify != nil { return true }
        guard let proposed = entry.proposed else { return true }
        return proposed == verify || answered.contains(proposed)
    }

    /// What applies with `settings`; nil: something in them, or their loss, waits for the person.
    func approval(_ settings: LandingSettings?) -> MergeQueueApproval? {
        guard let settings, settings.allowsQueue, settings.landed.map(allows(landed:)) ?? true else { return nil }
        if let now = settings.verify { return allows(verify: now) ? MergeQueueApproval(target: target, verify: now.text) : nil }
        return configured == nil ? MergeQueueApproval(target: target, verify: verify) : nil
    }

    /// What applied when the settings were last looked at.
    var lastApproval: MergeQueueApproval { MergeQueueApproval(target: target, verify: configured ?? verify) }
}

/// How handing a returned entry to its session ended.
enum MergeQueueDelivery: Sendable, Equatable {
    case taken
    /// Not now (it works, its usage limit is reached, the daemon drains): offered again.
    case later
    /// Nobody there can take it: the person hears it once. `isGone`: never will (archived); else offered again.
    case impossible(isGone: Bool)
}

/// The outcome the submitter wants once its work landed: `done`, or `handoff` with its step.
struct MergeQueueOutcome: Codable, Sendable, Equatable {
    var state: SessionOutcomeState
    var summary: String
}

struct MergeQueueSubmission: Sendable, Equatable {
    var sessionID: SessionID
    var agentID: AgentID?
    /// The submitter says it ran the checks on exactly the commit it submits.
    var verified = false
    /// The command the submitter proposes (and ran, with `verified`); nil: the approved one.
    var verify: String?
    var outcome: MergeQueueOutcome?
}

enum MergeQueueState: String, Codable, Sendable {
    /// `waiting` .. `pushing` are in the queue; the rest left it.
    case waiting, rebasing, verifying, pushing
    case landed, returned, removed

    var isLive: Bool { self == .waiting || isRunning }
    var isRunning: Bool { self == .rebasing || self == .verifying || self == .pushing }
}

/// Why an entry went back to its session.
struct MergeQueueFailure: Codable, Sendable, Equatable {
    enum Kind: String, Codable, Sendable {
        case conflict, setup, verify, stalled
        /// The project's `pre-push` hook or the remote refused the push.
        case rejected
        /// The person said no to the consent request.
        case declined
        /// The project's work lands another way, or the asking agent has the choice to commit first (ADR 0065).
        case method
    }

    var kind: Kind
    var message: String
    /// The end of the command's output, as it printed it.
    var output: String?
    /// With `method`: how work lands here, and whether the agent puts that in the shared settings.
    var method: LandingMethod?
    var shares: Bool?

    /// It goes back because the project's work lands by `method`; `shares`: for everyone, so the agent commits that.
    static func lands(by method: LandingMethod, shares: Bool = false) -> MergeQueueFailure {
        let message = switch method {
        case .queue: "How work lands has to be committed with it first"
        case .pullRequest: "Work in this project lands through pull requests"
        case .leave: "Work in this project stays on its branch until the person lands it"
        }
        return MergeQueueFailure(kind: .method, message: message, method: method, shares: shares ? true : nil)
    }

    /// Whether the target branch itself may be what is broken (two sessions in a row: it is checked alone).
    var mayBeTarget: Bool { kind == .setup || kind == .verify || kind == .stalled }
}

struct MergeQueuePause: Codable, Sendable, Equatable {
    enum Reason: String, Codable, Sendable {
        case person
        /// The approval is gone, or no longer matches the repository or what was being landed.
        case settings
        /// The target branch fails its own checks.
        case target
        /// Login, network, or a push that ended without an answer.
        case remote
        /// The branch moved during every allowed push.
        case moved
        /// The command kept answering 75.
        case couldNotRun
        /// The queue's worktree, git or the database failed.
        case internalFailure
    }

    var reason: Reason
    var message: String
    var output: String?
    var at: Date
}

/// A started `git push`, so the next daemon can tell it from a process that reused its id.
struct MergeQueuePushProcess: Codable, Sendable, Equatable {
    var pid: Int32
    var startSec: Int
    var startUsec: Int
    var bootTime: Int
}

/// When a session's work was being landed, from its first run to the end: retries and pauses included.
struct MergeQueueLandingSpan: Sendable, Equatable {
    var projectID: ProjectID
    var sessionID: SessionID
    var start: Date
    var end: Date?
}

/// One submission. Every field added later must be optional (rows are never rewritten).
struct MergeQueueEntry: Codable, Sendable, Equatable, Identifiable {
    var id: String
    var projectID: ProjectID
    var sessionID: SessionID
    var agentID: AgentID?
    /// The submitted `HEAD` (full sha), kept from git's pruning by `MergeQueueEntry.ref(id)` until the entry leaves.
    var commit: String
    /// The submitter verified exactly `commit`.
    var verified: Bool
    /// The target commit this work was last verified on: the submitter's merge base, then the queue's own passes.
    var verifiedBase: String?
    var outcome: MergeQueueOutcome?
    /// Place among the waiting entries, lowest first.
    var position: Int
    var state: MergeQueueState
    var submittedAt: Date
    var startedAt: Date?
    /// The current or last run's start: a pause or a restarted check begins another (`startedAt` stays, for `waitSeconds`).
    var runStartedAt: Date?
    var finishedAt: Date?
    /// Times in a row this session's returned work went next.
    var returns: Int = 0
    /// Pushes tried since the entry was submitted or the queue last resumed.
    var pushes: Int = 0
    /// The target commit and the rebased commit of the current try; with `pushing`, the stored intent.
    var base: String?
    var head: String?
    /// Every commit a push was started for: any of them on the target means the work landed.
    var attempted: [String] = []
    var push: MergeQueuePushProcess?
    var failure: MergeQueueFailure?
    /// A returned entry its session was not told about yet.
    var undelivered: Bool = false
    /// A landed entry whose session was not moved or told yet.
    var unsettled: Bool = false
    /// Whether the session's checkout was moved to the landed commit.
    var movedCheckout: Bool?
    /// Where it was submitted to land, and the command its submitter proposed (#1591).
    var target: MergeQueueTarget?
    var proposed: String?
    /// Held back until the person answers: never run (`nextJob`).
    var awaitsConsent: Bool?
    /// The command `verified` and `verifiedBase` are about: they count only while it is the one that applies.
    var verifiedCommand: String?
    /// The person's Archive When Landed.
    var archives: Bool?
    /// The person had the submitting agent do something since: its session keeps its own word when this lands.
    var movedOn: Bool?
    /// The submitting turn's end is told with how this ends (#1639), as nobody saw it and no turn began since.
    var holdsNews: Bool?
    /// Returned, and the person was told its session can't take it.
    var undeliverable: Bool?
    /// Landed: the outcome was set and the parent told; `mergeQueue.landed` ran to its end. So a restart repeats neither.
    var reported: Bool?
    /// Its transcript has the row that says so (or lost it to a crash: never twice).
    var announced: Bool?
    var ranLanded: Bool?
    /// This landing changed `mergeQueue.landed`, so it didn't run (ADR 0063): said, but no failure.
    var skippedLanded: Bool?
    /// What went wrong after it landed, one line.
    var notice: String?
    var verifySeconds: Double?
    var pushSeconds: Double?
    /// What its last run did (#1607).
    var activity: MergeQueueActivity?

    /// How it ends is still to come: in the queue, or landed or returned and the session not told yet. Not when it can't be.
    var isAwaited: Bool {
        state.isLive || (unsettled && reported != true) || (undelivered && undeliverable != true)
    }

    var waitSeconds: Double? { startedAt.map { $0.timeIntervalSince(submittedAt) } }

    static func ref(_ id: String) -> String { "refs/percolator/merge-queue/\(id)" }
}

/// A project's queue beside its entries.
struct MergeQueueRecord: Codable, Sendable, Equatable {
    var pause: MergeQueuePause?
    /// The session whose entry failed last; another session failing next has the target checked alone.
    var failedSession: SessionID?
    /// That check is due (set with the second failure, so a restart still runs it).
    var checksTarget: Bool = false
    /// The queue's worktree (canonical path), and when an entry last used it.
    var checkout: String?
    var checkoutUsedAt: Date?
    /// The person's approval (#1591); an unreadable one makes the whole record unreadable, so the queue stays off.
    var consent: MergeQueueStoredConsent?
    /// The consent request the person was notified of, so each notifies once.
    var notifiedRequest: String?
    /// Checks that passed here lately (#1603).
    var passes: MergeQueuePasses?
    /// What the last check of the target alone did (#1607).
    var target: MergeQueueActivity?
}
