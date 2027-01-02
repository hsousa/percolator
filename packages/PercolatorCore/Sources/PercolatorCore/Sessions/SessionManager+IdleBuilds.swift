import Foundation
import os
import PercolatorProtocol

/// Build output of worktrees whose sessions are idle (ADR 0080): deleted after `disk.idleBuildHours`, checked hourly, and
/// sooner (`lowSpaceIdleBuildAge`) by the low-space monitor. The worktree, its changes and its session stay; the next build
/// there is a cold one. A second build kept beside the plain one (coverage, a benchmark) goes after `extraBuildAge` unused,
/// free slots' too. Only worktrees Percolator made: never a project's own folder nor an adopted worktree.
extension SessionManager {
    static let idleBuildCheckInterval: Duration = .seconds(60 * 60)
    /// Under low space: long enough that a person between two prompts keeps a warm build.
    static let lowSpaceIdleBuildAge: TimeInterval = 60 * 60
    /// A few changes measured in one day reuse it; overnight it goes.
    static let extraBuildAge: TimeInterval = 12 * 60 * 60

    /// A check every `idleBuildCheckInterval` until cancelled (the Daemon owns the task); none at start.
    func runIdleBuildSweeps(clock: any Clock<Duration>) async {
        while (try? await clock.sleep(for: Self.idleBuildCheckInterval)) != nil {
            await sweepIdleBuilds()
            await enforceBuildLimit()
        }
    }

    func sweepIdleBuilds() async {
        guard let age = await idleBuildAge() else { return }
        for checkout in await idleCheckouts(since: now().addingTimeInterval(-age)) {
            guard !shuttingDown else { return }
            await clearBuilds(of: checkout, age: age)
        }
        // Whatever the last activity: nothing may run there now, and the build itself is the one unused.
        for checkout in await idleCheckouts(since: .distantFuture) + freeCheckouts() {
            guard !shuttingDown else { return }
            await clearBuilds(of: checkout, age: min(age, Self.extraBuildAge), idleSince: .distantFuture, extraOnly: true)
        }
    }

    /// `disk.idleBuildHours` as seconds, read now; nil = off.
    func idleBuildAge() async -> TimeInterval? {
        let loader = configs.loader
        let hours = await BlockingIO.runToCompletion { loader.load(repositoryRoot: nil).config.idleBuildHours }
        return hours > 0 ? hours * 3600 : nil
    }

    struct IdleCheckout: Sendable {
        var project: Project
        /// Canonical.
        var path: String
        var lastActivityAt: Date
        /// A free pool slot, no session's.
        var isFreeSlot = false
    }

    /// Every git project's free slots nobody live works in.
    func freeCheckouts() async -> [IdleCheckout] {
        var result: [IdleCheckout] = []
        for project in await store.projects where project.isGitRepository && !removingProjects.contains(project.id) {
            let live = await livePaths(in: project.id)
            result += poolSlots(project.id).filter { $0.isFree && !live.contains($0.path) }.map {
                IdleCheckout(project: project, path: $0.path, lastActivityAt: $0.releasedAt ?? .distantPast, isFreeSlot: true)
            }
        }
        return result
    }

    /// The worktrees Percolator made whose every live session is idle since before `cutoff` (nil: idle or not), longest idle first.
    func idleCheckouts(since cutoff: Date?) async -> [IdleCheckout] {
        let snapshot = await store.snapshot
        let projects = Dictionary(snapshot.projects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let live: [(session: Session, project: Project, owned: Bool)] = snapshot.sessions.compactMap { session in
            guard session.status != .archived, let project = projects[session.projectID] else { return nil }
            guard case .worktree(_, _, _, true) = session.workspace else { return (session, project, false) }
            return (session, project, project.isGitRepository && !removingProjects.contains(project.id))
        }
        return await BlockingIO.runToCompletion {
            var byKey: [String: IdleCheckout] = [:]
            var inUse = Set<String>()
            for (session, project, owned) in live {
                guard let folder = Self.existingFolder(session.workspace(in: project)) else { continue }
                guard owned, cutoff.map({ Self.isIdle(session, since: $0) }) ?? true else {
                    inUse.insert(folder.key)
                    continue
                }
                let last = max(byKey[folder.key]?.lastActivityAt ?? .distantPast, session.lastActivityAt)
                byKey[folder.key] = IdleCheckout(project: project, path: folder.url.path, lastActivityAt: last)
            }
            return byKey.filter { !inUse.contains($0.key) }.map(\.value)
                .sorted { ($0.lastActivityAt, $0.path) < ($1.lastActivityAt, $1.path) }
        }
    }

    /// No turn, task or program in a terminal (a server may run from the build folder), nor activity since `cutoff`.
    nonisolated static func isIdle(_ session: Session, since cutoff: Date) -> Bool {
        session.status != .creating && !isBusy(session) && session.lastActivityAt < cutoff
            && !session.terminals.contains { $0.program != nil || ($0.command != nil && $0.state == .running) }
    }

    /// Deletes the checkout's build output untouched for `age`, as one of the project's disposable sweeps. True when
    /// something went. `idleSince`: what its sessions must be idle since, nil = for `age` too. `extraOnly`: second builds.
    @discardableResult
    func clearBuilds(of checkout: IdleCheckout, age: TimeInterval, idleSince: Date? = nil, extraOnly: Bool = false) async -> Bool {
        let cutoff = now().addingTimeInterval(-age)
        return await serializedWithDisposableSweeps(checkout.project.id) {
            let folders = await self.buildFolders(of: checkout).filter { !extraOnly || $0.isExtra }
            var removed = false
            // Nested ones after the folder holding them: gone with it, or left to go on their own.
            for folder in folders.sorted(by: { $0.path < $1.path }) {
                removed = await self.deleteBuild(folder, of: checkout, unusedSince: cutoff, idleSince: idleSince ?? cutoff) || removed
            }
            return removed
        }
    }

    /// The checkout's build folders now, in use or not (`deleteBuild` checks); none when git or the slot store can't be read.
    func buildFolders(of checkout: IdleCheckout) async -> [BuildFolder] {
        guard !shuttingDown, let context = await disposableContext(checkout.project) else { return [] }
        let plan = await disposableSweeper.plan(
            checkout: URL(fileURLWithPath: checkout.path, isDirectory: true), rules: BuildOutput.rules, protected: context.protected,
            needs: context.needs, ignoringRetention: true)
        let derived = await cleaner?.artifacts(of: [checkout.path])[checkout.path]?.derivedData.map(\.path) ?? []
        return await BlockingIO.runToCompletion {
            plan.targets.map { BuildFolder(path: plan.root.path + "/" + $0, relative: $0) }.filter { BuildOutput.isRebuildable($0.path) }
                + derived.map { BuildFolder(path: $0, relative: nil) }
        }
    }

    /// Deletes one build folder of the checkout if nothing used it since `unusedSince`. Everything is read again right
    /// before: a folder can take minutes, and the person may be back, or a build queued, by the next one. Only inside the
    /// project's disposable queue.
    func deleteBuild(_ folder: BuildFolder, of checkout: IdleCheckout, unusedSince: Date, idleSince: Date) async -> Bool {
        guard let plan = await clearable(checkout, idleSince: idleSince) else { return false }
        let removed = await BlockingIO.runToCompletion {
            guard let change = BuildOutput.lastUse(folder.path), change <= unusedSince else { return false }
            guard let relative = folder.relative else { return ReclaimDeletion.folders([folder.path]).removedAny }
            return DisposableSweeper.delete(relative, of: plan)
        }
        if removed {
            dropDiskUsage(checkout.project.id)
            Self.logger.notice("Deleted unused build output \(folder.path, privacy: .public)")
        }
        return removed
    }

    /// Still a free slot, or still a worktree whose sessions are idle since `idleSince`; no build queued or running in it:
    /// an empty plan with what the project needs now, for `DisposableSweeper.delete`. Nil = not, or that can't be known.
    private func clearable(_ checkout: IdleCheckout, idleSince: Date) async -> DisposableSweeper.Plan? {
        guard !shuttingDown, let context = await disposableContext(checkout.project) else { return nil }
        let path = checkout.path
        let caseInsensitive = await BlockingIO.runToCompletion { URL(fileURLWithPath: path, isDirectory: true).isOnCaseInsensitiveVolume }
        guard !context.isTicketed(path, caseInsensitive: caseInsensitive) else { return nil }
        let candidates = checkout.isFreeSlot ? await freeCheckouts() : await idleCheckouts(since: idleSince)
        guard candidates.contains(where: { $0.path == path }) else { return nil }
        var plan = DisposableSweeper.Plan(root: URL(fileURLWithPath: path, isDirectory: true))
        plan.needs = context.needs
        plan.caseInsensitive = caseInsensitive
        return plan
    }
}
