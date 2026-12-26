import Foundation

/// What a landing does and did (241, #1607): its commits, steps and builds. Live in `mergeQueue.log`'s answer; a copy stays
/// with the transcript's row (`AgentNotice.landing`), so it outlives the log and the queue's own entry. Every text comes from
/// the repository or the build queue: untrusted.
public struct LandingSummary: Codable, Hashable, Sendable {
    public static let maxCommits = 50
    public static let maxNewCommits = 20
    public static let maxBuilds = 100

    public struct Step: Codable, Hashable, Sendable, Identifiable {
        public enum Kind: String, Codable, Hashable, Sendable, CaseIterable { case rebase, setup, checks, push, landed }

        public enum State: String, Codable, Hashable, Sendable, CaseIterable {
            case running, passed, failed, skipped
            /// Cut short: paused, taken back or a restart. Also a state of a newer daemon.
            case stopped

            public init(from decoder: any Decoder) throws {
                self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .stopped
            }
        }

        public enum Skip: String, Codable, Hashable, Sendable, CaseIterable {
            /// The queue's own run of this very work passed (`passedAt`).
            case passedBefore
            /// The agent said it had run the checks on exactly this commit.
            case verifiedByAgent
            /// The project has no verify command.
            case noChecks
            /// A reason of a newer daemon.
            case unknown

            public init(from decoder: any Decoder) throws {
                self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
            }
        }

        public var kind: Kind
        public var state: State
        /// What it runs; nil for git's own work.
        public var command: String?
        public var startedAt: Date
        /// How long it took; nil while it runs.
        public var seconds: Double?
        /// With `skipped`.
        public var skip: Skip?
        public var passedAt: Date?
        /// When the command last printed something; only while it runs, and only in `mergeQueue.log`'s answer.
        public var lastOutputAt: Date?

        public var id: Kind { kind }

        public init(
            kind: Kind, state: State, command: String? = nil, startedAt: Date, seconds: Double? = nil, skip: Skip? = nil, passedAt: Date? = nil,
            lastOutputAt: Date? = nil
        ) {
            self.kind = kind
            self.state = state
            self.command = command
            self.startedAt = startedAt
            self.seconds = seconds
            self.skip = skip
            self.passedAt = passedAt
            self.lastOutputAt = lastOutputAt
        }
    }

    /// A job of the build queue in the merge queue's worktree.
    public struct Build: Codable, Hashable, Sendable, Identifiable {
        public enum State: String, Codable, Hashable, Sendable, CaseIterable {
            case waiting, running, passed, failed
            /// Gone without an exit code. Also a state of a newer daemon.
            case ended

            public init(from decoder: any Decoder) throws {
                self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .ended
            }
        }

        /// The build queue's job id, for `slots.follow` while it keeps the run.
        public var id: String
        /// The step it ran in.
        public var step: Step.Kind
        public var label: String
        public var state: State
        public var startedAt: Date?
        public var seconds: Double?
        /// Its place in line, 1-based; only while it waits.
        public var position: Int?
        /// Only with `failed` (244, #1615): its failed tests run again, or passed then. Older clients show the failure.
        public var rerun: SlotRerun?
        /// The build whose failed tests this one runs again (`id`).
        public var rerunOf: String?

        public init(
            id: String, step: Step.Kind, label: String, state: State, startedAt: Date? = nil, seconds: Double? = nil, position: Int? = nil,
            rerun: SlotRerun? = nil, rerunOf: String? = nil
        ) {
            self.id = id
            self.step = step
            self.label = label
            self.state = state
            self.startedAt = startedAt
            self.seconds = seconds
            self.position = position
            self.rerun = rerun
            self.rerunOf = rerunOf
        }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(String.self, forKey: .id)
            step = try container.decode(Step.Kind.self, forKey: .step)
            label = try container.decode(String.self, forKey: .label)
            state = try container.decode(State.self, forKey: .state)
            startedAt = try container.decodeIfPresent(Date.self, forKey: .startedAt)
            seconds = try container.decodeIfPresent(Double.self, forKey: .seconds)
            position = try container.decodeIfPresent(Int.self, forKey: .position)
            // What a newer daemon says of a rerun must not cost the build.
            rerun = (try? container.decodeIfPresent(SlotRerun.self, forKey: .rerun)) ?? nil
            rerunOf = (try? container.decodeIfPresent(String.self, forKey: .rerunOf)) ?? nil
        }
    }

    public struct Commit: Codable, Hashable, Sendable, Identifiable {
        public var id: String
        public var title: String

        public init(id: String, title: String) {
            self.id = id
            self.title = title
        }
    }

    public var projectID: ProjectID
    /// The queue's entry; nil for a check of the target branch alone.
    public var entryID: String?
    /// Nil for the target branch alone, and for a state of a newer daemon.
    public var state: QueuedLanding.State?
    /// Short name (`main`).
    public var branch: String?
    /// The commit it landed as, else the submitted one.
    public var commit: String
    /// The target's commit it was rebased onto.
    public var base: String?
    /// In the order they ran, one per kind.
    public var steps: [Step]
    /// Oldest first, at most `maxBuilds` of `buildCount`.
    public var builds: [Build]
    public var buildCount: Int
    /// Newest first, at most `maxCommits` of `commitCount`.
    public var commits: [Commit]
    public var commitCount: Int
    /// What the target gained since the work was last checked, newest first, at most `maxNewCommits`; `newCommitCount` nil:
    /// not known.
    public var newCommits: [Commit]
    public var newCommitCount: Int?
    /// From the submission to its first run.
    public var waitSeconds: Double?
    public var failure: QueuedLanding.Failure?
    /// What went wrong after it landed, one line.
    public var notice: String?

    public init(
        projectID: ProjectID, entryID: String?, state: QueuedLanding.State? = nil, branch: String? = nil, commit: String, base: String? = nil,
        steps: [Step] = [], builds: [Build] = [], buildCount: Int? = nil, commits: [Commit] = [], commitCount: Int? = nil,
        newCommits: [Commit] = [], newCommitCount: Int? = nil, waitSeconds: Double? = nil, failure: QueuedLanding.Failure? = nil,
        notice: String? = nil
    ) {
        self.projectID = projectID
        self.entryID = entryID
        self.state = state
        self.branch = branch
        self.commit = commit
        self.base = base
        self.steps = steps
        self.builds = builds
        self.buildCount = buildCount ?? builds.count
        self.commits = commits
        self.commitCount = commitCount ?? commits.count
        self.newCommits = newCommits
        self.newCommitCount = newCommitCount
        self.waitSeconds = waitSeconds
        self.failure = failure
        self.notice = notice
    }

    public func step(_ kind: Step.Kind) -> Step? { steps.first { $0.kind == kind } }

    /// The build of the failed step that failed last: most likely why. Not one whose tests passed on the second run, and the
    /// build itself rather than the second run of its failed tests.
    public var failedBuild: Build? {
        guard let step = steps.first(where: { $0.state == .failed }) else { return nil }
        let failed = builds.filter { $0.step == step.kind && $0.state == .failed && $0.rerun != .passed }
        return failed.last { $0.rerunOf == nil } ?? failed.last
    }

    private enum CodingKeys: String, CodingKey {
        case projectID, entryID, state, branch, commit, base, steps, builds, buildCount, commits, commitCount, newCommits, newCommitCount
        case waitSeconds, failure, notice
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func tolerant<T: Decodable>(_ type: T.Type, _ key: CodingKeys) -> T? { (try? container.decodeIfPresent(type, forKey: key)) ?? nil }
        projectID = try container.decode(ProjectID.self, forKey: .projectID)
        commit = try container.decode(String.self, forKey: .commit)
        entryID = tolerant(String.self, .entryID)
        state = tolerant(QueuedLanding.State.self, .state)
        branch = tolerant(String.self, .branch)
        base = tolerant(String.self, .base)
        // A step of a kind this version doesn't know is dropped.
        steps = container.decodeLossyList(Step.self, forKey: .steps) ?? []
        builds = container.decodeLossyList(Build.self, forKey: .builds) ?? []
        commits = container.decodeLossyList(Commit.self, forKey: .commits) ?? []
        newCommits = container.decodeLossyList(Commit.self, forKey: .newCommits) ?? []
        buildCount = tolerant(Int.self, .buildCount) ?? builds.count
        commitCount = tolerant(Int.self, .commitCount) ?? commits.count
        newCommitCount = tolerant(Int.self, .newCommitCount)
        waitSeconds = tolerant(Double.self, .waitSeconds)
        failure = tolerant(QueuedLanding.Failure.self, .failure)
        notice = tolerant(String.self, .notice)
    }
}
