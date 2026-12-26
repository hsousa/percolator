import Foundation
import PercolatorProtocol

/// The queue as clients and agents see it (#1591), and what they ask of it by session.
extension MergeQueue {
    /// Most of each log a client gets.
    static let maxLogBytes = 256 * 1024
    static let logNames = ["setup", "verify", "push", "landed"]
    private static let maxPauseOutput = 2000

    // MARK: State

    /// Sends the project's queue to the clients, soon: changes made in one go are one event, always of the newest state.
    func publish(_ id: ProjectID) {
        guard publishing.insert(id).inserted else {
            republish.insert(id)
            return
        }
        Task { [weak self] in await self?.publishNow(id) }
    }

    func publishNow(_ id: ProjectID) async {
        repeat {
            republish.remove(id)
            let settings = await settings(id)
            // Without an approval there may still be a branch that says how work lands.
            var shared: MergeQueueCommands?
            if queues[id]?.record.consent == nil, queues[id]?.isUsed == true, host.approvalOverride == nil { shared = await landing(of: id)?.shared }
            let isShown = await manager.store.hasMergeQueue(id)
            // One paused and resumed before any use is shown once more, or it stays paused on every client.
            guard let queue = queues[id], queue.isUsed || isShown, !isClosed else { break }
            await manager.store.setMergeQueue(view(queue, of: id, settings, shared: shared))
        } while republish.contains(id)
        publishing.remove(id)
    }

    private func view(_ queue: ProjectQueue, of id: ProjectID, _ settings: SettingsByTarget, shared: MergeQueueCommands?) -> ProjectMergeQueue {
        let (live, past) = Self.ordered(queue.entries)
        return ProjectMergeQueue(
            projectID: id, pause: queue.record.pause.map(Self.shown), consent: queue.record.consent.map { $0.shown(settings[$0.target]) },
            request: consentRequest(queue, settings), entries: live.map(\.shown),
            recent: past.prefix(ProjectMergeQueue.maxRecent).map(\.shown),
            shared: queue.record.consent.map { settings[$0.target]?.shared } ?? shared,
            folder: queue.record.consent.flatMap { _ in folders[id]?.shown })
    }

    /// Entries in the queue in landing order, the running one first, and those that left it, newest first.
    static func ordered(_ entries: [MergeQueueEntry]) -> (live: [MergeQueueEntry], past: [MergeQueueEntry]) {
        (entries.filter(\.state.isLive).sorted { ($0.state.isRunning ? 0 : 1, $0.position) < ($1.state.isRunning ? 0 : 1, $1.position) },
         entries.filter { !$0.state.isLive }.sorted { ($0.finishedAt ?? .distantPast) > ($1.finishedAt ?? .distantPast) })
    }

    private static func shown(_ pause: MergeQueuePause) -> MergeQueuePauseInfo {
        MergeQueuePauseInfo(
            reason: MergeQueuePauseInfo.Reason(rawValue: pause.reason.rawValue) ?? .unknown, message: MergeQueueText.line(pause.message),
            output: MergeQueueText.end(pause.output, limit: maxPauseOutput), at: pause.at)
    }

    // MARK: By session

    /// What `session`'s agent sees of its own work.
    func ticket(_ session: SessionID) async throws -> MergeQueueTicket {
        let id = try await project(of: session)
        let approval = (try? await approval(id)) ?? nil
        let queue = try loaded(id)
        let (live, past) = Self.ordered(queue.entries)
        // The newest submission: behind one being pushed, the one waiting.
        let entry = live.last { $0.sessionID == session } ?? past.first { $0.sessionID == session }
        let ahead = entry.flatMap { entry in live.firstIndex { $0.id == entry.id } } ?? 0
        return MergeQueueTicket(
            landing: entry?.shown, ahead: ahead, pause: queue.record.pause.map(Self.shown), destination: approval?.target.shown,
            verify: approval?.verify, output: entry?.state == .returned ? MergeQueueText.end(entry?.failure?.output) : nil)
    }

    /// Takes the session's work out of the queue (`entryID`: only that entry).
    func remove(session: SessionID, entryID: String?) async throws {
        let id = try await project(of: session)
        let mine = try loaded(id).entries.filter { $0.sessionID == session && $0.state.isLive && (entryID == nil || $0.id == entryID) }
        guard !mine.isEmpty else { throw ProtocolError(code: .notFound, message: "Nothing of this session is in the merge queue") }
        var removed = false
        for entry in mine where try await remove(entry.id, in: id) { removed = true }
        guard removed else { throw ProtocolError(code: .sessionBusy, message: "Its push has started: it lands or comes back in a moment") }
    }

    /// The person's Archive When Landed, kept with the session's work in the queue.
    func setArchiveWhenLanded(_ params: MergeQueueArchiveParams) async throws {
        let id = try await project(of: params.sessionID)
        guard try loaded(id).entries.contains(where: { $0.sessionID == params.sessionID && $0.state.isLive }) else {
            throw ProtocolError(code: .invalidRequest, message: "Nothing of this session is in the merge queue")
        }
        try change(id) { _, entries in
            for index in entries.indices where entries[index].sessionID == params.sessionID && entries[index].state.isLive {
                entries[index].archives = params.archives ? true : nil
            }
        }
    }

    private func project(of session: SessionID) async throws -> ProjectID {
        guard let id = await manager.store.session(session)?.projectID else {
            throw ProtocolError(code: .notFound, message: "No such session \(session)")
        }
        return id
    }

    // MARK: Logs

    /// The kept output of an entry's commands, or of the last check of the target alone, and what it did.
    func log(_ params: MergeQueueLogParams) async throws -> MergeQueueLog {
        guard await manager.store.project(params.projectID) != nil else {
            throw ProtocolError(code: .notFound, message: "No such project \(params.projectID)")
        }
        // The id names a folder: only one the queue knows.
        let queue = try loaded(params.projectID)
        if let entry = params.entryID, !queue.entries.contains(where: { $0.id == entry }) {
            throw ProtocolError(code: .notFound, message: "The merge queue has no such entry")
        }
        let subject = params.entryID.map(Subject.entry) ?? .target
        let folder = logs(subject.logName, in: params.projectID)
        let noted = summary(subject, in: params.projectID)
        return await BlockingIO.runToCompletion {
            var summary = noted
            for index in summary?.steps.indices ?? 0 ..< 0 {
                guard let step = summary?.steps[index], step.state == .running, let name = Self.logName(step.kind) else { continue }
                let file = folder.appending(path: "\(name).log")
                // Made empty as the command starts. An earlier run's log until then.
                guard QueueProcess.size(of: file) > 0 else { continue }
                summary?.steps[index].lastOutputAt = QueueProcess.lastWrite(to: file).flatMap { $0 >= step.startedAt ? $0 : nil }
            }
            return MergeQueueLog(parts: Self.logNames.compactMap { name in
                let file = folder.appending(path: "\(name).log")
                guard let text = QueueProcess.tail(of: file, limit: Self.maxLogBytes) else { return nil }
                return MergeQueueLog.Part(name: name, text: MergeQueueText.plain(text), isCut: QueueProcess.size(of: file) > Self.maxLogBytes)
            }, summary: summary)
        }
    }
}

extension MergeQueueEntry {
    /// Without what only the queue needs; every text from outside plain and bounded.
    var shown: QueuedLanding {
        QueuedLanding(
            id: id, sessionID: sessionID, commit: commit, landedCommit: state == .landed ? head : nil,
            state: QueuedLanding.State(rawValue: state.rawValue) ?? .waiting, awaitsConsent: state == .waiting && awaitsConsent == true,
            outcome: outcome?.state, summary: outcome?.summary, archivesSession: archives == true, submittedAt: submittedAt, startedAt: runStartedAt ?? startedAt,
            finishedAt: finishedAt,
            failure: failure.map {
                QueuedLanding.Failure(kind: QueuedLanding.Failure.Kind(rawValue: $0.kind.rawValue) ?? .unknown, message: MergeQueueText.line($0.message))
            },
            isUndeliverable: undelivered && undeliverable == true, notice: notice)
    }
}

extension MergeQueue.ProjectQueue {
    /// Whether there is anything to show: a project that never used its queue has none.
    var isUsed: Bool { !entries.isEmpty || record != MergeQueueRecord() }
}
