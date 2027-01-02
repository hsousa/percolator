import CryptoKit
import Foundation
import PercolatorProtocol
import Synchronization

/// Compares the files a project's setup relied on with the project folder (#1731). No rules per stack: what the setup chat listed is
/// compared, nothing else. Blocking: call from `BlockingIO`.
enum ProjectSetupFiles {
    enum Reading: Equatable {
        case absent
        case present(String)
        /// Something is there or not, but it can't be told: never a change.
        case unreadable
    }

    /// Largest file whose content is compared; of a larger one only the size is.
    static let maxContentBytes = 1 << 20

    /// `path` in `root` now. Only a file inside `root` (links resolved) has its content read.
    static func read(_ path: String, in root: URL, comparesContent: Bool) -> Reading {
        let url = root.appending(path: path)
        var info = stat()
        guard stat(url.path, &info) == 0 else { return [ENOENT, ENOTDIR, ELOOP].contains(errno) ? .absent : .unreadable }
        guard info.st_mode & S_IFMT == S_IFREG else { return .present(info.st_mode & S_IFMT == S_IFDIR ? "folder" : "other") }
        let canonicalRoot = root.resolvingSymlinksInPath().standardizedFileURL.path
        guard comparesContent, url.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(canonicalRoot + "/") else { return .present("file") }
        guard info.st_size <= maxContentBytes else { return .present("size \(info.st_size)") }
        guard let data = FileManager.default.contents(atPath: url.path) else { return .unreadable }
        return .present(digest(data))
    }

    /// `files` as they are in `root` now; one that can't be read keeps its state.
    static func current(_ files: [ProjectSetupRecord.File], in root: URL) -> [ProjectSetupRecord.File] {
        files.map { file in
            var now = file
            switch read(file.path, in: root, comparesContent: file.comparesContent) {
            case .absent: now.state = nil
            case .present(let state): now.state = state
            case .unreadable: break
            }
            return now
        }
    }

    /// How `now` differs from `then`, the same files in the same order; nil when it doesn't.
    static func change(from then: [ProjectSetupRecord.File], to now: [ProjectSetupRecord.File]) -> ProjectSetupChange? {
        struct Group: Hashable { let folder: String, comparesContent: Bool }
        var files: [ProjectSetupFileChange] = []
        var states: [String: String] = [:]
        var removed: [Group: [String]] = [:], added: [Group: [String]] = [:]
        for (old, new) in zip(then, now) where old.state != new.state {
            let group = Group(folder: (old.path as NSString).deletingLastPathComponent, comparesContent: old.comparesContent)
            states[old.path] = new.state ?? ""
            if old.state == nil {
                added[group, default: []].append(old.path)
            } else if new.state == nil {
                removed[group, default: []].append(old.path)
            } else {
                files.append(ProjectSetupFileChange(path: old.path, kind: .changed))
            }
        }
        for (group, gone) in removed {
            // One for one in a folder: a replacement. With more, which took whose place can't be told.
            if gone.count == 1, let new = added[group], new.count == 1 {
                files.append(ProjectSetupFileChange(path: gone[0], kind: .replaced, replacement: new[0]))
                added[group] = nil
            } else {
                files += gone.map { ProjectSetupFileChange(path: $0, kind: .removed) }
            }
        }
        files += added.values.joined().map { ProjectSetupFileChange(path: $0, kind: .added) }
        guard !files.isEmpty else { return nil }
        files.sort { $0.path < $1.path }
        let text = states.sorted { $0.key < $1.key }.map { "\($0.key)\u{0}\($0.value)" }.joined(separator: "\u{0}")
        return ProjectSetupChange(id: String(digest(Data(text.utf8)).prefix(32)), files: files)
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func exists(_ path: String, in root: URL) -> Bool {
        var info = stat()
        return lstat(root.appending(path: path).path, &info) == 0
    }
}

/// The files each project's setup is compared by, and the copied ones, shared by the check (writes) and `ProjectConfigWatcher`
/// (reads in its event filter), as `IconWatchPaths` is for the icon (#1731).
final class SetupWatchPaths: Sendable {
    private struct Watched {
        /// Last components of the files and of the folders on their way: most events stop here.
        var names: Set<String>
        /// Canonical absolute paths of the files and of those folders (a folder moved away takes its files along).
        var paths: Set<String>
    }

    private let watched = Mutex<[ProjectID: Watched]>([:])

    func set(_ id: ProjectID, paths: some Sequence<String>, root: URL) {
        let root = root.canonicalized.path
        var all: Set<String> = []
        for path in paths {
            var current = root
            for component in path.split(separator: "/") where component != "." {
                current += "/" + component
                all.insert(current)
            }
        }
        let entry = all.isEmpty ? nil : Watched(names: Set(all.map { ($0 as NSString).lastPathComponent }), paths: all)
        watched.withLock { $0[id] = entry }
    }

    func forget(_ id: ProjectID) { watched.withLock { $0[id] = nil } }

    func matches(_ id: ProjectID, eventPath: String) -> Bool {
        guard let watched = watched.withLock({ $0[id] }) else { return false }
        let url = URL(fileURLWithPath: eventPath)
        guard watched.names.contains(url.lastPathComponent) else { return false }
        return watched.paths.contains(url.path) || watched.paths.contains(url.canonicalized.path)
    }
}
