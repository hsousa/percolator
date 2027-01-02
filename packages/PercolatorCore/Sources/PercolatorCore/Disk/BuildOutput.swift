import Darwin
import Foundation
import PercolatorProtocol

/// The build output a checkout can make again, found without a project's config (ADR 0080): SwiftPM scratch folders up to
/// two levels down, the second ones kept in them (`--scratch-path .build/coverage`), and the DerivedData folders scripts keep
/// under `.build` (`xcslot vm test`'s). Xcode's own DerivedData is the artifact cleaner's. Never "every ignored file": `.env`
/// and local config are ignored too.
enum BuildOutput {
    /// Matched by `DisposableSweeper` with retention ignored: only what git ignores. `olderThanDays` only makes them valid.
    static let rules = (["", "*/", "*/*/"].flatMap { [$0 + ".build", $0 + ".build/*"] } + [".build/*/DerivedData"])
        .map { DisposableRule(glob: $0, olderThanDays: 1) }

    /// A `.build`, or a folder in one, is SwiftPM's only with its `workspace-state.json` in it: another may hold results
    /// nobody can make again. Blocking.
    static func isRebuildable(_ path: String) -> Bool {
        guard (path as NSString).lastPathComponent == ".build" || isExtra(path) else { return true }
        var info = stat()
        return lstat(path + "/workspace-state.json", &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG
    }

    /// Maybe a second build: directly in a `.build`.
    static func isExtra(_ path: String) -> Bool {
        ((path as NSString).deletingLastPathComponent as NSString).lastPathComponent == ".build"
    }

    /// When `folder` or something directly in it last changed (every build rewrites its lock or state there); nil when it
    /// can't be read. Blocking.
    static func lastChange(_ folder: String) -> Date? {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else { return nil }
        var latest = Date.distantPast
        for path in [folder] + names.map({ folder + "/" + $0 }) {
            var info = stat()
            guard lstat(path, &info) == 0 else { return nil }
            latest = max(latest, Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec)))
        }
        return latest
    }

    /// `lastChange` of `folder` and of the builds kept in it, which go with it. Blocking.
    static func lastUse(_ folder: String) -> Date? {
        guard let own = lastChange(folder) else { return nil }
        guard (folder as NSString).lastPathComponent == ".build" else { return own }
        let children = ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).map { folder + "/" + $0 }
        let nested = children.filter(isRebuildable) + children.map { $0 + "/DerivedData" }.filter(FileManager.default.fileExists)
        return nested.compactMap(lastChange).reduce(own, max)
    }
}

/// One build folder of a checkout.
struct BuildFolder: Sendable, Hashable {
    /// Absolute.
    var path: String
    /// In the checkout; nil = Xcode's DerivedData, outside it.
    var relative: String?

    var isExtra: Bool { relative != nil && BuildOutput.isExtra(path) }
}

/// A build folder's measured size, good while its `BuildOutput.lastUse` stays `usedAt`.
struct BuildSize: Sendable, Equatable {
    var usedAt: Date
    var bytes: Int64
}
