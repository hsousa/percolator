import Foundation
import PercolatorProtocol

/// The builds of the merge queue's worktree (#1607).
extension SlotMonitor {
    /// Clocks are read in two processes, and xcslot's times are cut on the wire.
    private static let landingSlack: TimeInterval = 1

    /// The builds queued in `checkout` since `since`, oldest first, finished ones too while xcslot keeps them; nil when it
    /// can't be read. A build started inside another one isn't listed: its parent is.
    func landingBuilds(in checkout: String, step: LandingSummary.Step.Kind, since: Date, live: [SlotJob] = []) async -> [LandingSummary.Build]? {
        guard let timelines = try? await timelines() else { return nil }
        let recent = timelines.filter { $0.parent == nil && ($0.enqueuedAt ?? .distantPast) >= since.addingTimeInterval(-Self.landingSlack) }
        let inside = await paths(Set(recent.map(\.worktree)), in: checkout)
        let jobs = Dictionary(live.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return recent.filter { inside.contains($0.worktree) }
            .sorted { ($0.enqueuedAt ?? .distantPast, $0.jobID) < ($1.enqueuedAt ?? .distantPast, $1.jobID) }
            .map { LandingSummary.Build($0, step: step, job: jobs[$0.jobID]) }
    }

    /// `landingBuilds`, each time the queue changes for `checkout`, until its reader ends.
    nonisolated func landingBuildChanges(in checkout: String, step: LandingSummary.Step.Kind, since: Date) -> AsyncStream<[LandingSummary.Build]> {
        let (stream, continuation) = AsyncStream.makeStream(of: [LandingSummary.Build].self, bufferingPolicy: .bufferingNewest(1))
        let task = Task { [weak self] in
            defer { continuation.finish() }
            guard let (snapshot, events) = await self?.subscribe() else { return }
            var last: [SlotJob] = []
            var settling: Task<Void, Never>?
            defer { settling?.cancel() }
            func look(_ snapshot: SlotSnapshot) async {
                guard let self else { return }
                let inside = await self.paths(Set(snapshot.jobs.map(\.worktree)), in: checkout)
                let jobs = snapshot.jobs.filter { inside.contains($0.worktree) }
                guard jobs != last else { return }
                last = jobs
                settling?.cancel()
                let builds = await self.landingBuilds(in: checkout, step: step, since: since, live: jobs)
                if let builds { continuation.yield(builds) }
                settling = Task { [weak self] in
                    await self?.settle(builds, live: jobs, in: checkout, step: step, since: since) { continuation.yield($0) }
                }
            }
            await look(snapshot)
            for await snapshot in events { await look(snapshot) }
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    /// Reads after a queue change that look for a second run of a failed build: its shim first judges what failed.
    static let quickReads = 10

    /// Whether `builds` can change without the queue changing: they couldn't be read, a second run waits for a simulator or is
    /// being judged, neither of which the queue sees, or a failed build may still get one. `reads`: since the queue changed.
    static func changesUnseen(_ builds: [LandingSummary.Build]?, live: [SlotJob], reads: Int) -> Bool {
        guard let builds else { return true }
        let live = Set(live.map(\.id))
        let queued = Set(builds.filter { live.contains($0.id) }.compactMap(\.rerunOf))
        return builds.contains { build in
            guard build.state == .failed else { return false }
            return build.rerun == .running ? !queued.contains(build.id) : build.rerun == nil && reads < quickReads
        }
    }

    /// Reads the builds again while they can change unseen.
    private func settle(
        _ builds: [LandingSummary.Build]?, live: [SlotJob], in checkout: String, step: LandingSummary.Step.Kind, since: Date,
        _ changed: ([LandingSummary.Build]) -> Void
    ) async {
        var last = builds, reads = 0
        while Self.changesUnseen(last, live: live, reads: reads) {
            do { try await clock.sleep(for: .seconds(reads < Self.quickReads ? 1 : 5)) } catch { return }
            let read = await landingBuilds(in: checkout, step: step, since: since, live: live)
            guard !Task.isCancelled else { return }
            reads += 1
            guard let read else { continue }
            if read != last { changed(read) }
            last = read
        }
    }

    /// Those of `worktrees` in `checkout`.
    private func paths(_ worktrees: Set<String>, in checkout: String) async -> Set<String> {
        guard !worktrees.isEmpty else { return [] }
        return await BlockingIO.runToCompletion {
            let ignoresCase = URL(fileURLWithPath: checkout, isDirectory: true).isOnCaseInsensitiveVolume
            return worktrees.filter {
                !$0.isEmpty && Confinement.isInside(URL(fileURLWithPath: $0, isDirectory: true).canonicalized.path, checkout, caseInsensitive: ignoresCase)
            }
        }
    }
}

extension LandingSummary.Build {
    /// `job`: it in the queue now. Only that tells a wait from a run: a timeline's `startedAt` is when `xcslot` was called,
    /// before any wait (`MergeQueueActivity.note` takes a known wait out of an ended one's time).
    init(_ run: SlotTimelineSummary, step: LandingSummary.Step.Kind, job: SlotJob?) {
        let state: State = if run.ended {
            switch run.exit {
            case 0: .passed
            case nil: .ended
            default: .failed
            }
        } else {
            job?.state == .running ? .running : .waiting
        }
        let start = run.ended ? run.startedAt : state == .running ? job?.admittedAt : nil
        let label = run.label.isEmpty ? run.command : run.label
        self.init(
            id: run.jobID, step: step, label: MergeQueueText.line(label, limit: 200), state: state, startedAt: start,
            seconds: run.ended ? start.flatMap { start in run.endedAt.map { max(0, $0.timeIntervalSince(start)) } } : nil,
            position: state == .waiting ? job?.position : nil, rerun: run.rerun, rerunOf: run.rerunOf)
    }
}
