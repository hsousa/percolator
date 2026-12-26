import Foundation
import os
import PercolatorProtocol

/// What a landing does and did (#1607), kept with its entry: xcslot forgets its runs, and a notice needs it after a restart.
/// Only shown, never decided on. Every text was plain and bounded when it was noted.
struct MergeQueueActivity: Codable, Sendable, Equatable {
    /// The target branch alone: what was checked.
    var commit: String?
    var branch: String?
    private(set) var steps: [LandingSummary.Step] = []
    private(set) var builds: [LandingSummary.Build] = []
    private(set) var buildCount = 0
    var commits: LandingCommits?
    /// On the target since the work was last checked.
    var newCommits: LandingCommits?

    init(commit: String? = nil, branch: String? = nil) {
        self.commit = commit
        self.branch = branch
    }

    private enum CodingKeys: CodingKey { case commit, branch, steps, builds, buildCount, commits, newCommits }

    /// Never throws: an unreadable one must not make its entry, or the queue's record, unreadable.
    init(from decoder: any Decoder) {
        guard let container = try? decoder.container(keyedBy: CodingKeys.self) else { return }
        func read<T: Decodable>(_ type: T.Type, _ key: CodingKeys) -> T? { (try? container.decodeIfPresent(type, forKey: key)) ?? nil }
        commit = read(String.self, .commit)
        branch = read(String.self, .branch)
        steps = read([LandingSummary.Step].self, .steps) ?? []
        builds = read([LandingSummary.Build].self, .builds) ?? []
        buildCount = read(Int.self, .buildCount) ?? builds.count
        commits = read(LandingCommits.self, .commits)
        newCommits = read(LandingCommits.self, .newCommits)
    }

    /// What runs now ended well, and `kind` starts.
    mutating func begin(_ kind: LandingSummary.Step.Kind, _ command: String? = nil, at now: Date) {
        end(.passed, at: now)
        steps.removeAll { $0.kind == kind }
        steps.append(.init(kind: kind, state: .running, command: command.map { MergeQueueText.line($0) }, startedAt: now))
    }

    mutating func skip(_ kind: LandingSummary.Step.Kind, _ command: String? = nil, _ skip: LandingSummary.Step.Skip, passedAt: Date? = nil, at now: Date) {
        end(.passed, at: now)
        steps.removeAll { $0.kind == kind }
        steps.append(.init(
            kind: kind, state: .skipped, command: command.map { MergeQueueText.line($0) }, startedAt: now, seconds: 0, skip: skip, passedAt: passedAt))
    }

    /// Ends the step that runs, if one does.
    mutating func end(_ state: LandingSummary.Step.State, at now: Date) {
        for index in steps.indices where steps[index].state == .running {
            steps[index].state = state
            if steps[index].seconds == nil { steps[index].seconds = max(0, now.timeIntervalSince(steps[index].startedAt)) }
        }
    }

    /// The command of the step that runs ended; how it went isn't known yet (a push whose remote must be read first).
    mutating func stopClock(at now: Date) {
        for index in steps.indices where steps[index].state == .running && steps[index].seconds == nil {
            steps[index].seconds = max(0, now.timeIntervalSince(steps[index].startedAt))
        }
    }

    /// `found`: the builds of `step`, oldest first, as the build queue has them; it may have forgotten earlier ones. `isFinal`:
    /// the step's command ended, so nothing of it goes on.
    mutating func note(_ found: [LandingSummary.Build], of step: LandingSummary.Step.Kind, isFinal: Bool) {
        for build in found {
            if let index = builds.firstIndex(where: { $0.id == build.id }) {
                builds[index] = Self.merged(build, into: builds[index])
            } else {
                builds.append(build)
                buildCount += 1
            }
        }
        builds.removeFirst(max(0, builds.count - LandingSummary.maxBuilds))
        if isFinal { Self.stop(&builds) }
    }
}

private extension MergeQueueActivity {
    /// Nothing of `builds` goes on: a second run without a verdict leaves its failure.
    static func stop(_ builds: inout [LandingSummary.Build]) {
        for index in builds.indices {
            if builds[index].rerun == .running { builds[index].rerun = nil }
            guard builds[index].state == .waiting || builds[index].state == .running else { continue }
            builds[index].state = .ended
            builds[index].position = nil
        }
    }

    /// `new` over what was noted of the same build. An ended one's own time includes its wait in line: it counts from when it
    /// was seen to start, and isn't known when it was only seen waiting.
    static func merged(_ new: LandingSummary.Build, into old: LandingSummary.Build) -> LandingSummary.Build {
        if old.state == .passed || old.state == .failed {
            // Its times are right already. The build queue may forget a second run that passed.
            var build = old
            if old.state == new.state, old.rerun != .passed { build.rerun = new.rerun }
            return build
        }
        var build = new
        // One queued as the step before ended stays with it.
        build.step = old.step
        guard new.state != .waiting, new.state != .running else { return build }
        switch old.state {
        case .running:
            guard let start = old.startedAt else { break }
            let end = new.startedAt.flatMap { called in new.seconds.map(called.addingTimeInterval) }
            build.startedAt = start
            build.seconds = end.map { max(0, $0.timeIntervalSince(start)) }
        case .waiting:
            build.startedAt = nil
            build.seconds = nil
        case .passed, .failed, .ended: break
        }
        return build
    }
}

/// Commits of a range, newest first, at most as many as asked for of `count`.
struct LandingCommits: Codable, Sendable, Equatable {
    var list: [LandingSummary.Commit]
    var count: Int
}

extension MergeQueue {
    /// Whose steps are noted.
    enum Subject: Sendable, Equatable {
        case entry(String)
        /// The target branch alone.
        case target

        var logName: String {
            switch self {
            case .entry(let id): id
            case .target: MergeQueue.targetLogs
            }
        }
    }

    /// Notes what a run does. Never holds one up or fails it: a note that can't be stored is lost, and a run cancelled
    /// meanwhile notes nothing.
    func note(_ subject: Subject, in id: ProjectID, _ body: (inout MergeQueueActivity, Date) -> Void) {
        guard !Task.isCancelled else { return }
        let now = now()
        do {
            try change(id) { record, entries in
                switch subject {
                case .target:
                    guard var activity = record.target else { return }
                    body(&activity, now)
                    record.target = activity
                case .entry(let entryID):
                    guard let index = entries.firstIndex(where: { $0.id == entryID }) else { return }
                    var activity = entries[index].activity ?? MergeQueueActivity()
                    body(&activity, now)
                    entries[index].activity = activity
                }
            }
        } catch {
            Self.logger.notice("Couldn't note what a landing does: \(String(describing: error), privacy: .public)")
        }
    }

    /// The commits the entry brings to `base`, and those `base` gained since the work was checked on `verifiedBase`.
    func noteCommits(of entry: MergeQueueEntry, base: String, verifiedBase: String?, repository: URL) async {
        let commits = try? await worktrees.landingCommits(from: base, to: entry.commit, limit: LandingSummary.maxCommits, repository: repository)
        var newCommits: LandingCommits?
        if let verifiedBase, verifiedBase != base, (try? await worktrees.holds(base, verifiedBase, repository: repository)) == true {
            newCommits = try? await worktrees.landingCommits(from: verifiedBase, to: base, limit: LandingSummary.maxNewCommits, repository: repository)
        }
        note(.entry(entry.id), in: entry.projectID) { activity, _ in
            activity.commits = commits
            activity.newCommits = newCommits
        }
    }

    // MARK: Builds

    /// Runs `body`, noting the builds of `checkout` meanwhile and, unless it was cancelled, how they ended.
    func followingBuilds<T: Sendable>(
        of checkout: URL, _ subject: Subject, in id: ProjectID, step: LandingSummary.Step.Kind, _ body: () async throws -> T
    ) async rethrows -> T {
        let since = now(), host = host
        let follower = Task {
            for await builds in await host.buildChanges(checkout.path, step, since) {
                note(subject, in: id) { activity, _ in activity.note(builds, of: step, isFinal: false) }
            }
        }
        defer { follower.cancel() }
        let result = try await body()
        guard !Task.isCancelled else { return result }
        follower.cancel()
        let builds = await lastBuilds { await host.builds(checkout.path, step, since) }
        note(subject, in: id) { activity, _ in activity.note(builds, of: step, isFinal: true) }
        return result
    }

    /// What `read` answers, or none: a build queue that hangs holds a landing up for `lastBuildsTimeout` at most.
    private func lastBuilds(_ read: @escaping @Sendable () async -> [LandingSummary.Build]?) async -> [LandingSummary.Build] {
        let (answers, sink) = AsyncStream.makeStream(of: [LandingSummary.Build].self)
        let reading = Task {
            sink.yield(await read() ?? [])
            sink.finish()
        }
        let limit = Task { [clock] in
            try? await clock.sleep(for: Self.lastBuildsTimeout)
            sink.finish()
        }
        defer {
            reading.cancel()
            limit.cancel()
        }
        return await answers.first { _ in true } ?? []
    }

    // MARK: Summary

    /// What `log` answers beside the output: the entry's, or the last check's of the target alone.
    func summary(_ subject: Subject, in id: ProjectID) -> LandingSummary? {
        guard let queue = queues[id] else { return nil }
        switch subject {
        case .entry(let entryID):
            guard let entry = queue.entries.first(where: { $0.id == entryID }) else { return nil }
            // A push whose answer never came stays `pushing` while the queue is paused; nothing runs then, unless its git does.
            let runs = queue.current?.job == .entry(entryID) || queue.current?.job == .landed(entryID) || entry.push != nil
            return entry.summary(isRunning: runs)
        case .target:
            guard let activity = queue.record.target, let commit = activity.commit else { return nil }
            var summary = LandingSummary(projectID: id, entryID: nil, branch: activity.branch, commit: commit)
            summary.take(activity, isRunning: queue.current?.job == .target)
            return summary
        }
    }

    /// The log of a step's command.
    static func logName(_ kind: LandingSummary.Step.Kind) -> String? {
        switch kind {
        case .rebase: nil
        case .setup: "setup"
        case .checks: "verify"
        case .push: "push"
        case .landed: "landed"
        }
    }
}

extension MergeQueueEntry {
    /// The landing as clients show it. `notice`: said with it instead of the entry's own.
    func summary(isRunning: Bool = false, notice: String? = nil) -> LandingSummary {
        let shown = shown
        var summary = LandingSummary(
            projectID: projectID, entryID: id, state: shown.state, branch: target.map { MergeQueueText.line($0.branch) },
            commit: shown.landedCommit ?? commit, base: base, waitSeconds: waitSeconds.map { max(0, $0) }, failure: shown.failure,
            notice: notice ?? shown.notice)
        summary.take(activity ?? MergeQueueActivity(), isRunning: isRunning)
        return summary
    }
}

private extension LandingSummary {
    /// `isRunning` false: a step noted as running was cut short.
    mutating func take(_ activity: MergeQueueActivity, isRunning: Bool) {
        steps = activity.steps
        builds = activity.builds
        buildCount = activity.buildCount
        commits = activity.commits?.list ?? []
        commitCount = activity.commits?.count ?? 0
        newCommits = activity.newCommits?.list ?? []
        newCommitCount = activity.newCommits?.count
        guard !isRunning else { return }
        for index in steps.indices where steps[index].state == .running { steps[index].state = .stopped }
        MergeQueueActivity.stop(&builds)
    }
}

extension WorktreeService {
    /// The commits of `base..head`, newest first, titles plain and short.
    func landingCommits(from base: String, to head: String, limit: Int, repository: URL) async throws -> LandingCommits {
        let output = try await read(
            [
                "log", "-z", "--max-count=\(limit)", "--no-patch", "--no-show-signature", "--no-notes", "--no-color", "--no-decorate",
                "--format=%H %s", "\(base)..\(head)", "--",
            ],
            in: repository)
        let list = output.split(separator: "\0").map { line in
            LandingSummary.Commit(id: String(line.prefix { $0 != " " }), title: MergeQueueText.line(String(line.drop { $0 != " " }), limit: 200))
        }
        guard list.count == limit else { return LandingCommits(list: list, count: list.count) }
        let count = try await read(["rev-list", "--count", "\(base)..\(head)", "--"], in: repository)
        return LandingCommits(list: list, count: Int(count.trimmingCharacters(in: .whitespacesAndNewlines)) ?? list.count)
    }
}
