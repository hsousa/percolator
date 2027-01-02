import Foundation
import os
import PercolatorProtocol

/// `disk.buildLimit` (ADR 0080): past it, the build folders of Percolator's worktrees unused the longest go, folder by
/// folder across projects, until the volume is within it. Every worktree counts; only free slots and sessions idle for
/// `buildLimitKeepAge` lose one, and never a folder used within it: work in progress may pass the limit.
extension SessionManager {
    static let buildLimitKeepAge: TimeInterval = 60 * 60

    private struct Candidate: Sendable {
        var checkout: IdleCheckout
        var folder: BuildFolder
        /// Of the folder or a build kept in it (`BuildOutput.lastUse`).
        var usedAt: Date
        /// Without the builds kept in it.
        var bytes: Int64
        var volume: VolumeSpace
    }

    /// After the idle sweep, hourly.
    func enforceBuildLimit() async {
        let loader = configs.loader
        let configuredGB = await BlockingIO.runToCompletion { loader.load(repositoryRoot: nil).config.buildLimitGB }
        guard configuredGB != 0 else { return }
        let candidates = await buildCandidates()
        let cutoff = now().addingTimeInterval(-Self.buildLimitKeepAge)
        for (mountPath, onVolume) in Dictionary(grouping: candidates, by: \.volume.mountPath) {
            guard let limit = BuildLimit.bytes(configuredGB: configuredGB, total: onVolume[0].volume.total) else { continue }
            var total = onVolume.reduce(Int64(0)) { $0 + $1.bytes }
            guard total > limit else { continue }
            let before = total
            // A build kept in another sorts before it: an outer folder is never used before what it holds.
            let order = onVolume.filter { $0.usedAt <= cutoff }.sorted {
                $0.usedAt != $1.usedAt ? $0.usedAt < $1.usedAt : $0.folder.path > $1.folder.path
            }
            for candidate in order where total > limit {
                guard !shuttingDown else { return }
                let removed = await serializedWithDisposableSweeps(candidate.checkout.project.id) {
                    await self.deleteBuild(candidate.folder, of: candidate.checkout, unusedSince: cutoff, idleSince: cutoff)
                }
                if removed { total -= candidate.bytes }
            }
            Self.logger.notice(
                "Build output on \(mountPath, privacy: .public) passed its limit of \(limit) bytes: \(before) before, \(total) after")
        }
    }

    /// Every build folder of every worktree Percolator made, measured.
    private func buildCandidates() async -> [Candidate] {
        let reader = volumeSpace
        var result: [Candidate] = []
        var sizes: [String: BuildSize] = [:]
        for checkout in await idleCheckouts(since: nil) + freeCheckouts() {
            let folders = await buildFolders(of: checkout)
            let known = buildSizes
            let measured = await BlockingIO.runToCompletion { () -> [(folder: BuildFolder, size: BuildSize, volume: VolumeSpace)] in
                folders.compactMap { folder in
                    guard let usedAt = BuildOutput.lastUse(folder.path),
                          let volume = reader.space(of: URL(fileURLWithPath: folder.path, isDirectory: true)) else { return nil }
                    if let size = known[folder.path], size.usedAt == usedAt { return (folder, size, volume) }
                    return (folder, BuildSize(usedAt: usedAt, bytes: DiskSizer.allocatedBytes(of: folder.path)), volume)
                }
            }
            for entry in measured {
                sizes[entry.folder.path] = entry.size
                let nested = measured.filter { $0.folder.path.hasPrefix(entry.folder.path + "/") }
                // Only the outermost of them: an inner one is in its size already.
                let held = nested.filter { inner in !nested.contains { inner.folder.path.hasPrefix($0.folder.path + "/") } }
                result.append(Candidate(
                    checkout: checkout, folder: entry.folder, usedAt: entry.size.usedAt,
                    bytes: max(0, entry.size.bytes - held.reduce(0) { $0 + $1.size.bytes }), volume: entry.volume))
            }
        }
        buildSizes = sizes
        return result
    }
}
