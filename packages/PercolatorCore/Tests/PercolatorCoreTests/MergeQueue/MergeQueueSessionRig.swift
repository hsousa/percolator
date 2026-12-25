import Foundation
import PercolatorProtocol
import PercolatorStore
import Synchronization
import Testing
@testable import PercolatorCore

/// The queue as the daemon wires it (#1591): the person's stored approval, the sessions behind it and the notifications.
/// Builds, priority and the assertion stay fakes.
extension MergeQueueRig {
    /// Without a submission approved: each test answers for the person.
    static func unapproved() async throws -> MergeQueueRig { try await make() }

    /// Another daemon's queue on the same rows. `notifications` gets what the person is told.
    func connected(_ notifications: Shared<[HostNotification]> = Shared([]), database: DaemonDatabase? = nil) async throws -> MergeQueue {
        let store = f.store, hub = f.hub
        let notifier = HostNotifier(hub: hub, initialSessions: { (await store.snapshot.sessions, hub.lastSeq) })
        let events = await notifier.subscribe(kinds: Set(NotificationKind.allCases), viewing: []).events
        Task { for await item in events { notifications.value.append(item) } }
        var host = probe.host
        host.approvalOverride = nil
        host.connect(manager: f.manager, notifier: notifier)
        // The notifier lives as long as the queue.
        host.working = { [working = host.working] in
            _ = notifier
            await working($0, $1)
        }
        let queue = MergeQueue(
            manager: f.manager, worktrees: WorktreeService(), database: try database ?? testDatabase(in: f.paths.root), paths: f.paths, host: host,
            registry: f.registry, clock: clock, now: { [date] in date.value })
        await f.manager.setMergeQueue(queue.link)
        await queue.restore()
        await queue.start()
        return queue
    }

    /// Sets top-level keys of the global (trusted) config; nil removes one.
    func configure(_ key: String, _ value: Any?) throws {
        var config = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: f.paths.configFile)) as? [String: Any])
        config[key] = value
        try JSONSerialization.data(withJSONObject: config).write(to: f.paths.configFile)
    }

    /// The project's queue as clients have it, once `condition` holds.
    func shown(_ condition: (ProjectMergeQueue) -> Bool = { _ in true }) async -> ProjectMergeQueue? {
        _ = await waitFor { await f.store.snapshot.mergeQueues.first.map(condition) == true }
        return await f.store.snapshot.mergeQueues.first
    }

    /// Answers what is asked now as the person: `verify` as they left it.
    func answer(_ queue: MergeQueue, allow: Bool = true, verify: String?) async throws {
        let request = try #require(await request(queue))
        try await queue.answerConsent(MergeQueueConsentAnswerParams(projectID: project.id, requestID: request.id, allow: allow, verify: verify, landed: allow ? request.landed : nil))
        await queue.waitUntilIdle(project.id)
    }

    func request(_ queue: MergeQueue) async -> MergeQueueConsentRequest? { await queue.request(of: project.id) }

    /// Submits and waits until the queue has nothing left to do.
    @discardableResult
    func submit(_ queue: MergeQueue, _ session: Session, verify: String? = nil, outcome: MergeQueueOutcome? = nil) async throws -> MergeQueueEntry {
        let entry = try await queue.submit(
            MergeQueueSubmission(sessionID: session.id, agentID: session.agents.first?.id, verify: verify, outcome: outcome))
        await queue.waitUntilIdle(project.id)
        return await queue.entry(entry.id, in: project.id) ?? entry
    }

    /// A queue the person approved `check` for, by answering a submission that was then taken out.
    func approved(_ check: String? = "true", _ notifications: Shared<[HostNotification]> = Shared([])) async throws -> MergeQueue {
        let queue = try await connected(notifications)
        try await queue.approveForTesting(project.id, target: target, verify: check.map { verify($0) })
        return queue
    }

    func stop() async {
        await f.agents.stop(await f.allSessions().flatMap { $0.agents.map(\.id) })
        f.temp.remove()
    }
}

extension MergeQueue {
    func request(of id: ProjectID) async -> MergeQueueConsentRequest? {
        let settings = await settings(id)
        return queues[id].flatMap { consentRequest($0, settings) }
    }

    func approveForTesting(_ id: ProjectID, target: MergeQueueTarget, verify: String?) throws {
        try change(id) { record, _ in record.consent = MergeQueueStoredConsent(target: target, verify: verify, answered: [], at: ManagerFixture.now) }
    }

    func consent(of id: ProjectID) throws -> MergeQueueStoredConsent? { try loaded(id).record.consent }
}
