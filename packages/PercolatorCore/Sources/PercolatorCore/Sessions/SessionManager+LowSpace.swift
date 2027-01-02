import Foundation
import os
import PercolatorProtocol

/// The low-space monitor (#803, ADR 0017): per volume holding a worktrees root, below `disk.lowSpace` -> the
/// `disk.disposable` and ownerless sweeps, then free pool slots trashed oldest-released first across projects until above;
/// one `disk.lowSpace` event per episode. Checks every 10 min and after each committed archive (none at start, ADR 0017);
/// at start only a read-only probe fills the live list (`lowSpaceVolumes`, #806).
extension SessionManager {
    static let lowSpaceCheckInterval: Duration = .seconds(10 * 60)

    func setVolumeSpaceForTesting(_ reader: any VolumeSpaceReading) { volumeSpace = reader }
    func setLowSpaceMonitorEnabled(_ enabled: Bool) { lowSpaceMonitorEnabled = enabled }

    /// A check every `lowSpaceCheckInterval` until cancelled (the Daemon owns the task).
    func runLowSpaceMonitor(clock: any Clock<Duration>) async {
        await probeLowSpace()
        // A cancelled sleep throws: the loop ends.
        while (try? await clock.sleep(for: Self.lowSpaceCheckInterval)) != nil {
            requestLowSpaceCheck()
            await waitForLowSpaceChecks()
        }
    }

    /// Queues a check after the running one; one already queued and not started covers this request. Returns at once.
    func requestLowSpaceCheck() {
        guard lowSpaceMonitorEnabled, !lowSpaceCheckPending else { return }
        lowSpaceCheckPending = true
        let previous = lowSpaceCheck
        lowSpaceCheck = Task { [self] in
            await previous?.value
            lowSpaceCheckPending = false
            await checkLowSpace()
        }
    }

    /// Returns once no check is queued or running (including ones queued while waiting).
    func waitForLowSpaceChecks() async {
        var waited: Task<Void, Never>?
        while let task = lowSpaceCheck, task != waited {
            await task.value
            waited = task
        }
    }

    /// The live list without a reclaim (#806): the volumes below the threshold now, read at the monitor's start so a
    /// restarted daemon's clients see a low disk before the first check. Deletes nothing, reports nothing, leaves episodes.
    func probeLowSpace() async {
        guard !shuttingDown else { return }
        let loader = configs.loader
        let configuredGB = await BlockingIO.runToCompletion { loader.load(repositoryRoot: nil).config.lowSpaceGB }
        let volumes = configuredGB == 0 ? [] : await watchedVolumes(configuredGB: configuredGB)
        await publishLowSpace(volumes.filter { $0.space.free < $0.threshold }.map {
            DiskLowVolume(volumePath: $0.space.mountPath, freeBytes: $0.space.free, thresholdBytes: $0.threshold)
        })
    }

    /// Sets the live list, sorted by mount point; a stopping daemon publishes nothing more (its clients are leaving).
    private func publishLowSpace(_ volumes: [DiskLowVolume]) async {
        guard !shuttingDown else { return }
        await store.setLowSpaceVolumes(volumes.sorted { $0.volumePath < $1.volumePath })
    }

    /// The check itself (a queued one or a test's direct call; anything else requests one).
    func checkLowSpace() async {
        guard !shuttingDown else { return }
        // Global only: read now, so an edit applies on the next check.
        let loader = configs.loader
        let configuredGB = await BlockingIO.runToCompletion { loader.load(repositoryRoot: nil).config.lowSpaceGB }
        guard configuredGB != 0 else {
            lowSpaceEpisodes = []
            await publishLowSpace([])
            return
        }
        var low: [WatchedVolume] = []
        let volumes = await watchedVolumes(configuredGB: configuredGB)
        // A volume no longer watched or readable ends its episode: back and low again is reported again.
        lowSpaceEpisodes.formIntersection(volumes.map(\.space.mountPath))
        for volume in volumes {
            if volume.space.free < volume.threshold {
                low.append(volume)
            } else {
                lowSpaceEpisodes.remove(volume.space.mountPath)
            }
        }
        guard !low.isEmpty else {
            await publishLowSpace([])
            return
        }
        // What the daemon frees without costing a warm slot goes first; queued, never run beside another sweep.
        let projects = await store.projects.filter { $0.isGitRepository && !removingProjects.contains($0.id) }
        for project in projects { scheduleDisposableSweep(project.id) }
        scheduleOwnerlessSweep()
        for project in projects { await waitForDisposableSweeps(project.id) }
        await waitForOwnerlessSweeps()
        var stillLow: [DiskLowVolume] = []
        for volume in low {
            guard let left = await reclaim(volume) else { continue }
            stillLow.append(left)
        }
        await publishLowSpace(stillLow)
    }

    struct WatchedVolume: Sendable {
        /// A path on the volume, read again for its free space.
        var probe: URL
        var space: VolumeSpace
        var threshold: Int64
    }

    /// The volumes holding Percolator's worktrees root or a git project's worktree folder, once each; a missing or
    /// refused folder is skipped.
    private func watchedVolumes(configuredGB: Double?) async -> [WatchedVolume] {
        var roots = [paths.worktreesRoot]
        for project in await store.projects where project.isGitRepository {
            if let folder = try? await worktreeRoot(for: project, config: configs.config(for: project)) { roots.append(folder) }
        }
        let reader = volumeSpace
        let read = await BlockingIO.runToCompletion { [roots] in roots.map { ($0, reader.space(of: $0)) } }
        var seen = Set<String>()
        var result: [WatchedVolume] = []
        for case let (probe, space?) in read where seen.insert(space.mountPath).inserted {
            guard let threshold = LowSpaceThreshold.bytes(configuredGB: configuredGB, total: space.total) else { continue }
            result.append(WatchedVolume(probe: probe, space: space, threshold: threshold))
        }
        return result
    }

    /// Trashes the volume's free slots, oldest released first across projects, then the builds of idle sessions (ADR 0080), then idle merge queue worktrees, then those
    /// queues' caches, until it is above the threshold, then reports once per episode: slots trashed, or still low with nothing left to free. Returns the volume when it is
    /// still below the threshold (or nil: above again, or the daemon is stopping); unreadable now = the check's figure.
    private func reclaim(_ volume: WatchedVolume) async -> DiskLowVolume? {
        let mountPath = volume.space.mountPath
        let reader = volumeSpace
        let probe = volume.probe
        let readFree = { await BlockingIO.runToCompletion { reader.space(of: probe)?.free } }
        // Low at the check: a failed re-read keeps it listed (no reclaim, no report) rather than calling it fine.
        guard let before = await readFree() else {
            return DiskLowVolume(volumePath: mountPath, freeBytes: volume.space.free, thresholdBytes: volume.threshold)
        }
        var free = before
        var trashed = 0
        if free < volume.threshold {
            for (slot, project) in await freeSlotsOldestFirst(onVolume: mountPath) {
                // A stopping daemon trashes nothing more (its store may close and another daemon own the home).
                guard !shuttingDown else { return nil }
                guard !removingProjects.contains(project.id) else { continue }
                // Re-checked free right before the move (a create may have reserved it); a git-locked slot stays.
                guard await trashSlot(slot, project: project, reason: "Low disk space: trashed", onlyIfFree: true) else { continue }
                trashed += 1
                // Its bytes are gone only once its cleanup deleted the trashed folder and its artifacts.
                await waitForWorktreeCleanups(project.id)
                free = await readFree() ?? free
                if free >= volume.threshold { break }
            }
            // Then the builds of idle sessions, longest idle first.
            if free < volume.threshold, let age = await idleBuildAge().map({ min($0, Self.lowSpaceIdleBuildAge) }) {
                for checkout in await idleCheckouts(since: now().addingTimeInterval(-age)) where free < volume.threshold {
                    guard !shuttingDown else { return nil }
                    let mount = await BlockingIO.runToCompletion { reader.space(of: URL(fileURLWithPath: checkout.path, isDirectory: true))?.mountPath }
                    guard mount == mountPath, await clearBuilds(of: checkout, age: age) else { continue }
                    free = await readFree() ?? free
                }
            }
            // Last: an idle merge queue's worktree costs its next landing a cold build.
            for project in await store.projects where free < volume.threshold && project.isGitRepository && !removingProjects.contains(project.id) {
                guard !shuttingDown else { return nil }
                guard let queue = await mergeQueue?.checkout(project.id), !queue.isWorking,
                      await BlockingIO.runToCompletion({ reader.space(of: URL(fileURLWithPath: queue.path, isDirectory: true))?.mountPath }) == mountPath,
                      await mergeQueue?.remove(project.id, .ifIdle) == true else { continue }
                trashed += 1
                await waitForWorktreeCleanups(project.id)
                free = await readFree() ?? free
            }
            let queues = paths.mergeQueueRoot
            if free < volume.threshold, await BlockingIO.runToCompletion({ reader.space(of: queues)?.mountPath }) == mountPath {
                for project in await store.projects where free < volume.threshold && project.isGitRepository && !removingProjects.contains(project.id) {
                    guard !shuttingDown else { return nil }
                    if await mergeQueue?.removeCache(project.id, false) == true { free = await readFree() ?? free }
                }
            }
        }
        let stillLow = free < volume.threshold
        if trashed > 0 || stillLow, lowSpaceEpisodes.insert(mountPath).inserted {
            Self.logger.notice(
                "Low disk space on \(mountPath, privacy: .public): trashed \(trashed) free worktree slot(s), \(free) bytes free"
            )
            await store.publishNotice(.diskLowSpace(DiskLowSpace(
                volumePath: mountPath, freeBytes: free, thresholdBytes: volume.threshold, freedBytes: max(0, free - before),
                trashedSlots: trashed, stillLow: stillLow
            )))
        }
        // Above again: the episode is over, the next drop reports again.
        if !stillLow { lowSpaceEpisodes.remove(mountPath) }
        return stillLow ? DiskLowVolume(volumePath: mountPath, freeBytes: free, thresholdBytes: volume.threshold) : nil
    }

    /// Every git project's free slots nobody live works in that lie on the volume, oldest `releasedAt` first (tie: path).
    private func freeSlotsOldestFirst(onVolume mountPath: String) async -> [(WorktreePoolSlot, Project)] {
        var candidates: [(WorktreePoolSlot, Project)] = []
        for project in await store.projects where project.isGitRepository && !removingProjects.contains(project.id) {
            let live = await livePaths(in: project.id)
            for slot in poolSlots(project.id) where slot.isFree && !live.contains(slot.path) {
                candidates.append((slot, project))
            }
        }
        let reader = volumeSpace
        let paths = candidates.map(\.0.path)
        let mounts = await BlockingIO.runToCompletion { paths.map { reader.space(of: URL(fileURLWithPath: $0, isDirectory: true))?.mountPath } }
        return zip(candidates, mounts).filter { $0.1 == mountPath }.map(\.0)
            .sorted { ($0.0.releasedAt ?? .distantPast, $0.0.path) < ($1.0.releasedAt ?? .distantPast, $1.0.path) }
    }
}
