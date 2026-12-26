import Foundation
import PercolatorProtocol
import PercolatorStore
import Synchronization
import Testing
@testable import PercolatorCore

/// What the queue told the rest of the daemon, and what it answers.
final class FakeMergeQueueHost: Sendable {
    struct State {
        var approval: MergeQueueApproval?
        var takesReturns = true
        var returned: [MergeQueueEntry] = []
        var landed: [MergeQueueEntry] = []
        var paused: [MergeQueuePause] = []
        var working: [Bool] = []
        var prioritized: [String] = []
        var isBuilding = false
        var buildChecks = 0
        /// What the build queue has, by the step asked for; nil: it can't be read.
        var builds: [LandingSummary.Step.Kind: [LandingSummary.Build]]? = [:]
        /// The build queue never answers.
        var hangsBuilds = false
        /// Followers of the builds now.
        var followers: [(step: LandingSummary.Step.Kind, sink: AsyncStream<[LandingSummary.Build]>.Continuation)] = []
    }

    let state = Mutex(State())
    /// Runs while a session takes its returned entry.
    let whileReturning = Shared<(@Sendable () async -> Void)?>(nil)

    var returned: [MergeQueueEntry] { state.withLock(\.returned) }
    var landed: [MergeQueueEntry] { state.withLock(\.landed) }
    var paused: [MergeQueuePause] { state.withLock(\.paused) }
    var buildChecks: Int { state.withLock(\.buildChecks) }

    /// The build queue changed for `step`.
    func build(_ step: LandingSummary.Step.Kind, _ builds: [LandingSummary.Build]) {
        let sinks = state.withLock { state in
            state.builds?[step] = builds
            return state.followers.filter { $0.step == step }.map(\.sink)
        }
        for sink in sinks { sink.yield(builds) }
    }

    var host: MergeQueueHost {
        MergeQueueHost(
            approvalOverride: { _ in self.state.withLock(\.approval) },
            returned: { entry in
                await self.whileReturning.value?()
                return self.state.withLock {
                    guard $0.takesReturns else { return .later }
                    $0.returned.append(entry)
                    return .taken
                }
            },
            landed: { entry in self.state.withLock { $0.landed.append(entry) } },
            paused: { _, pause, _ in self.state.withLock { $0.paused.append(pause) } },
            working: { _, working in self.state.withLock { $0.working.append(working) } },
            prioritize: { checkout, _ in self.state.withLock { $0.prioritized.append(checkout) } },
            isBuilding: { _, _ in
                self.state.withLock {
                    $0.buildChecks += 1
                    return $0.isBuilding
                }
            },
            builds: { _, step, _ in
                if self.state.withLock({ $0.hangsBuilds }) { try? await Task.sleep(for: .seconds(3_600)) }
                return self.state.withLock { state in state.builds.map { $0[step] ?? [] } } },
            buildChanges: { _, step, _ in
                let (stream, sink) = AsyncStream.makeStream(of: [LandingSummary.Build].self)
                self.state.withLock { $0.followers.append((step, sink)) }
                return stream
            })
    }
}

/// A project with a local bare remote, sessions in worktrees of their own, and a merge queue on a manual clock that runs
/// real git and `/bin/zsh`.
struct MergeQueueRig {
    let f: ManagerFixture
    let project: Project
    /// The bare remote.
    let remote: URL
    /// Another person's clone: moves the remote's branch.
    let other: URL
    let probe = FakeMergeQueueHost()
    let clock = ManualClock()
    let date = Shared(ManagerFixture.now)
    /// The main checkout's state at the start.
    let mainBefore: String

    var target: MergeQueueTarget { MergeQueueTarget(remote: "origin", url: remote.path, branch: "main") }
    var temp: URL { f.temp.url }
    /// One line per verify run: base, head, `[verified base]`.
    var runs: [String] { lines("runs") }

    /// Logs the run, then `check`.
    func verify(_ check: String = "true") -> String {
        "echo \"$PERCOLATOR_QUEUE_BASE $PERCOLATOR_QUEUE_HEAD [$PERCOLATOR_QUEUE_VERIFIED_BASE]\" >> '\(temp.path)/runs'\n\(check)"
    }

    static func make(verify check: String? = "true", agentClock: any Clock<Duration> = ContinuousClock()) async throws -> MergeQueueRig {
        let f = try await ManagerFixture.make(agentClock: agentClock, recordConversations: true, loginShell: URL(fileURLWithPath: "/bin/zsh"))
        for (key, value) in [("user.name", "Percolator"), ("user.email", "percolator@example.com"), ("commit.gpgsign", "false")] {
            try await GitFixture.git(["config", key, value], in: f.repo)
        }
        // A developer's own `core.hooksPath` would hide the hooks a test installs.
        try await GitFixture.git(["config", "core.hooksPath", f.repo.path + "/.git/hooks"], in: f.repo)
        try await GitFixture.addOrigin(to: f.repo)
        let remote = f.repo.deletingLastPathComponent().appending(path: "snout-origin.git", directoryHint: .isDirectory)
        let other = f.temp.url.appending(path: "other", directoryHint: .isDirectory)
        try await GitFixture.git(["clone", "--quiet", remote.path, other.path], in: f.temp.url)
        let project = try await f.manager.addProject(path: f.repo.path)
        let url = try #require(try await WorktreeService().pushURLs(remote: "origin", repository: f.repo).first)
        let rig = MergeQueueRig(
            f: f, project: project, remote: URL(fileURLWithPath: url, isDirectory: true), other: other, mainBefore: try await Self.mainState(f.repo))
        rig.approve(check)
        return rig
    }

    func approve(_ check: String?) {
        let approval = MergeQueueApproval(target: target, verify: check.map { verify($0) })
        probe.state.withLock { $0.approval = approval }
    }

    /// A queue as a daemon makes it; each call is another daemon's, reading the rows anew.
    func queue(database: DaemonDatabase? = nil) async throws -> MergeQueue {
        let queue = MergeQueue(
            manager: f.manager, worktrees: WorktreeService(), database: try database ?? testDatabase(in: f.paths.root), paths: f.paths, host: probe.host,
            registry: f.registry, clock: clock, now: { [date] in date.value })
        await f.manager.setMergeQueue(queue.link)
        await queue.start()
        return queue
    }

    /// A session in a worktree of its own with `files` (name: text) in one commit on top of `main`.
    func session(_ name: String, _ files: [String: String]? = nil) async throws -> Session {
        let session = try await f.manager.createSession(
            SessionCreateParams(projectID: project.id, name: name, workspace: .newWorktree(branch: "work-\(name)", baseRef: "origin/main"))
        ).session
        try await commit(files ?? ["\(name).txt": "\(name)\n"], name, in: checkout(session))
        return session
    }

    func commit(_ files: [String: String], _ message: String, in checkout: URL) async throws {
        for (name, text) in files { try GitFixture.write(text, to: name, in: checkout) }
        try await GitFixture.commitAll(message, in: checkout)
    }

    func checkout(_ session: Session) -> URL { session.workspace(in: project) }

    /// Lands `files` on the remote's `main` behind the queue's back.
    @discardableResult
    func moveMain(_ files: [String: String]) async throws -> String {
        try await GitFixture.git(["pull", "--quiet", "--ff-only"], in: other)
        try await commit(files, "moved", in: other)
        try await GitFixture.git(["push", "--quiet", "origin", "main"], in: other)
        return try await tip()
    }

    func tip() async throws -> String { try await revision("main", in: remote) }

    func revision(_ name: String, in repository: URL) async throws -> String {
        try await GitFixture.git(["rev-parse", "\(name)^{commit}"], in: repository).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Subjects of the remote's `main`, newest first.
    func log() async throws -> [String] {
        try await GitFixture.git(["log", "--format=%s", "main"], in: remote).split(separator: "\n").map(String.init)
    }

    func file(_ name: String) -> URL { temp.appending(path: name) }
    func touch(_ name: String) throws { try Data().write(to: file(name)) }
    func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: file(name).path) }
    func lines(_ name: String) -> [String] {
        ((try? String(contentsOf: file(name), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    /// The project's `worktrees.setup.command` and `copy`, in the global (trusted) config.
    func setUp(_ command: String, copy: String = "") throws {
        let text = try String(contentsOf: f.paths.configFile, encoding: .utf8)
        guard let start = text.range(of: #""worktrees": {"reuse": false"#), let end = text.range(of: #", "disk""#) ?? text.range(of: ",\n \"disk\"") else { return }
        let table = #""worktrees": {"reuse": false, "setup": {"command": "\#(command)", "copy": [\#(copy.isEmpty ? "" : "\"\(copy)\"")]}}"#
        try text.replacingCharacters(in: start.lowerBound ..< end.lowerBound, with: table).write(to: f.paths.configFile, atomically: true, encoding: .utf8)
    }

    /// A hook of the project.
    func hook(_ script: String, named name: String = "pre-push") throws {
        let hooks = f.repo.appending(path: ".git/hooks", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: hooks, withIntermediateDirectories: true)
        try FakeExecutable.install("#!/bin/sh\n\(script)\n", at: hooks.appending(path: name))
    }

    /// Branch, commit and status of the main checkout: nothing the queue does may change them.
    static func mainState(_ repo: URL) async throws -> String {
        try await GitFixture.git(["status", "--porcelain=v2", "--branch"], in: repo).split(separator: "\n")
            // How far it is behind the remote changes with every fetch.
            .filter { !$0.hasPrefix("# branch.ab") }.joined(separator: "\n")
    }

    func isMainUntouched() async throws -> Bool { try await Self.mainState(f.repo) == mainBefore }

    /// The refs that keep submitted commits.
    func keptRefs() async throws -> [String] {
        try await GitFixture.git(["for-each-ref", "--format=%(refname)", "refs/percolator/merge-queue"], in: f.repo)
            .split(separator: "\n").map(String.init)
    }

    /// Moves the clock on by `step` whenever something sleeps on it, until `condition`.
    func pump(_ step: Duration, until condition: () async throws -> Bool) async rethrows -> Bool {
        try await waitFor {
            if try await condition() { return true }
            if clock.sleeperCount > 0 { clock.advance(by: step) }
            return false
        }
    }
}

/// A `Mutex` a closure can capture.
final class Shared<Value: Sendable>: Sendable {
    private let state: Mutex<Value>
    init(_ value: Value) { state = Mutex(value) }
    var value: Value {
        get { state.withLock { $0 } }
        set { state.withLock { $0 = newValue } }
    }
}

extension MergeQueue {
    func entries(_ id: ProjectID) throws -> [MergeQueueEntry] { try snapshot(id).entries }
    func state(of entry: MergeQueueEntry) -> MergeQueueState? { self.entry(entry.id, in: entry.projectID)?.state }

    /// Submits the session's work and waits until the queue has nothing left to do.
    @discardableResult
    func land(_ session: Session, verified: Bool = false) async throws -> MergeQueueEntry {
        let entry = try await submit(MergeQueueSubmission(sessionID: session.id, verified: verified))
        await waitUntilIdle(session.projectID)
        return self.entry(entry.id, in: session.projectID) ?? entry
    }

    /// Holds the run at `point` until it is cancelled or `gate` opens.
    func hold(at point: HookPoint, _ reached: Shared<Bool>, gate: Shared<Bool> = Shared(false)) {
        setHook { here, _ in
            guard here == point, !gate.value else { return }
            reached.value = true
            while !gate.value, (try? await Task.sleep(for: .milliseconds(10))) != nil {}
        }
    }
}
