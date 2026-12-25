import Foundation
import PercolatorClient
import PercolatorProtocol

/// `POST /daemons/<id>/merge-queue` body (#1593): what happens to `FixtureSpec.queuedSession`'s work next. Empty: nothing,
/// only the state is read.
public struct FixtureQueueStep: Codable, Equatable, Sendable {
    /// The agent submits the same work again, proposing this command.
    public var propose: String?
    /// The seeded command ends, passing.
    public var finish: Bool?

    public init(propose: String? = nil, finish: Bool? = nil) {
        self.propose = propose
        self.finish = finish
    }
}

/// The queue as the daemon has it now, in words a UI test compares.
public struct FixtureQueueState: Codable, Equatable, Sendable {
    /// The queued entry's `QueuedLanding.State`; nil when nothing is queued.
    public var queued: String?
    /// The newest finished entry's.
    public var finished: String?
    /// The pause's reason.
    public var pause: String?
    /// The command the open approval request shows; nil without one.
    public var asked: String?
    /// The approved command; nil when nothing, or landing without checks, is approved.
    public var approved: String?
    public var archivesSession: Bool
    /// `origin`'s main has the work.
    public var isOnRemote: Bool
}

extension FixtureDaemon {
    private var remote: URL { home.appending(path: "origin.git", directoryHint: .isDirectory) }
    private var gate: URL { home.appending(path: "merge-queue-go") }
    private static let work = "queued-work.txt"

    /// The project's `origin`: a bare folder in the home. The queue commits as the repository's own person and runs its
    /// command with the terminals' shell, which must then be a real one.
    func addRemote(to repo: URL) async throws {
        try Self.executable("#!/bin/zsh -f\nexec /bin/zsh -f \"$@\"\n", at: home.appending(path: "fake-shell"))
        try FileManager.default.createDirectory(at: remote, withIntermediateDirectories: true)
        try await git(["init", "--bare", "-b", "main"], in: remote)
        for (key, value) in [("user.name", "Test"), ("user.email", "test@example.com"), ("commit.gpgsign", "false")] {
            try await git(["config", key, value], in: repo)
        }
        try await git(["remote", "add", "origin", remote.path], in: repo)
        try await git(["push", "origin", "main"], in: repo)
    }

    /// One commit in `session`'s worktree, submitted by its agent.
    func commitAndSubmit(_ session: Session) async throws {
        guard case .worktree(let path, _, _, _) = session.workspace else {
            throw FixtureError.unexpectedResponse("session.create \(session.name): not in a worktree")
        }
        let worktree = URL(fileURLWithPath: path, isDirectory: true)
        try Data("work\n".utf8).write(to: worktree.appending(path: Self.work))
        try await git(["add", Self.work], in: worktree)
        try await git(["commit", "-m", "work"], in: worktree)
        queuedSession = session.id
        try await submit("echo checking; while [ ! -e \(gate.path) ]; do sleep 0.2; done; echo checked")
    }

    private func submit(_ verify: String) async throws {
        guard let queuedSession else { throw FixtureError.unexpectedResponse("merge-queue: the spec has no queuedSession") }
        let env = try await mcpEnvironment(for: queuedSession, timeout: .seconds(30))
        guard let socket = env["PERCOLATOR_MCP_SOCKET"], let token = env["PERCOLATOR_MCP_TOKEN"] else {
            throw FixtureError.unexpectedResponse("the queued session's MCP config")
        }
        let (tool, _) = try await DaemonClient.connect(socketPath: URL(fileURLWithPath: socket), clientKind: .tool, token: token)
        let params = MergeQueueSubmitParams(sessionID: queuedSession, verify: verify, summary: "Added the work")
        let response: Response
        do {
            response = try await tool.request(.mergeQueueSubmit(params))
            await tool.close()
        } catch {
            await tool.close()
            throw error
        }
        guard case .mergeQueueTicket = response else { throw FixtureError.unexpectedResponse("mergeQueue.submit: \(response)") }
    }

    func mergeQueue(_ step: FixtureQueueStep) async throws -> FixtureQueueState {
        if let command = step.propose { try await submit(command) }
        if step.finish == true { try Data().write(to: gate) }
        let (client, welcome) = try await DaemonClient.connect(socketPath: socket, clientKind: .test)
        await client.close()
        // The sample sidebar has queues of its own.
        let project = welcome.snapshot.sessions.first { $0.id == queuedSession }?.projectID
        let queue = welcome.snapshot.mergeQueues.first { queue in
            queue.projectID == project || (queue.entries + queue.recent).contains { $0.sessionID == queuedSession }
        }
        let isOnRemote = (try? await git(["cat-file", "-e", "main:\(Self.work)"], in: remote)) != nil
        return FixtureQueueState(
            queued: queue?.entries.first?.state.rawValue, finished: queue?.recent.first?.state.rawValue, pause: queue?.pause?.reason.rawValue,
            asked: queue?.request?.verify, approved: queue?.consent?.verify, archivesSession: queue?.entries.first?.archivesSession == true,
            isOnRemote: isOnRemote)
    }
}
