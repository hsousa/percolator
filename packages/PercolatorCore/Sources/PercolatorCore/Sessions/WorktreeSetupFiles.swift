import Darwin
import Foundation

/// `worktrees.setup.copy`/`link` (#1374, ADR 0047). Applied from every layer without approval, so everything stays inside
/// the project root (sources) and the worktree (destinations): relative entries only, no `..`, a source symlink is copied
/// as a link (never followed), a link's source must resolve inside the root, and nothing is written through a symlinked
/// folder of the worktree. Existing destinations are kept. Blocking: call from `BlockingIO`. Returns notices for the
/// Setup terminal, one per thing not done.
enum WorktreeSetupFiles {
    /// Why `entry` can't be a copy glob or link path, or nil.
    static func refusal(of entry: String) -> String? {
        if entry.isEmpty { return "an empty path" }
        if entry.hasPrefix("/") || entry.hasPrefix("~") { return "not relative to the project" }
        if entry.hasPrefix(":") { return "a git pathspec" }
        let components = entry.split(separator: "/", omittingEmptySubsequences: true)
        if components.isEmpty || components.allSatisfy({ $0 == "." }) { return "the project itself" }
        if components.contains("..") { return "leaves the project" }
        return nil
    }

    /// Clones `files` (root-relative, as `WorktreeService.ignoredFiles` lists them) from `root` into `worktree`.
    static func copy(_ files: [String], from root: URL, to worktree: URL) -> [String] {
        var notices: [String] = []
        for file in files {
            if let reason = refusal(of: file) {
                notices.append("Not copied: \(file) (\(reason))")
                continue
            }
            let source = root.appending(path: file)
            let destination = worktree.appending(path: file)
            guard exists(destination) != true else { continue }
            guard makeParents(of: file, in: worktree) else {
                notices.append("Not copied: \(file) (a folder on its way is a link or not a folder)")
                continue
            }
            // Copy-on-write where the volume allows it, else a plain copy (another volume, no clone support).
            if clonefile(source.path, destination.path, UInt32(CLONE_NOFOLLOW)) == 0 { continue }
            if copyfile(source.path, destination.path, nil, copyfile_flags_t(COPYFILE_ALL | COPYFILE_NOFOLLOW | COPYFILE_EXCL)) == 0 { continue }
            notices.append("Not copied: \(file) (\(String(cString: strerror(errno))))")
        }
        return notices
    }

    /// Symlinks each of `entries` in `worktree` to the same path in `root`.
    static func link(_ entries: [String], from root: URL, to worktree: URL) -> [String] {
        var notices: [String] = []
        let canonicalRoot = root.resolvingSymlinksInPath().standardizedFileURL.path
        for entry in entries {
            if let reason = refusal(of: entry) {
                notices.append("Not linked: \(entry) (\(reason))")
                continue
            }
            let trimmed = entry.split(separator: "/", omittingEmptySubsequences: true).filter { $0 != "." }.joined(separator: "/")
            let source = root.appending(path: trimmed)
            guard exists(source) == true else {
                notices.append("Not linked: \(trimmed) (not in the project)")
                continue
            }
            let resolved = source.resolvingSymlinksInPath().standardizedFileURL.path
            guard resolved.hasPrefix(canonicalRoot + "/") else {
                notices.append("Not linked: \(trimmed) (resolves outside the project)")
                continue
            }
            let destination = worktree.appending(path: trimmed)
            guard exists(destination) != true else { continue }
            guard makeParents(of: trimmed, in: worktree) else {
                notices.append("Not linked: \(trimmed) (a folder on its way is a link or not a folder)")
                continue
            }
            if symlink(source.path, destination.path) != 0 {
                notices.append("Not linked: \(trimmed) (\(String(cString: strerror(errno))))")
            }
        }
        return notices
    }

    /// Whether anything (a dangling link too) is at `url`; nil when that can't be told.
    private static func exists(_ url: URL) -> Bool? {
        var info = stat()
        if lstat(url.path, &info) == 0 { return true }
        return errno == ENOENT ? false : nil
    }

    /// Makes `relative`'s parent folders under `base`, refusing to pass through anything but a real folder.
    private static func makeParents(of relative: String, in base: URL) -> Bool {
        var current = base
        for component in relative.split(separator: "/", omittingEmptySubsequences: true).dropLast() where component != "." {
            current = current.appending(path: String(component), directoryHint: .isDirectory)
            var info = stat()
            if lstat(current.path, &info) == 0 {
                guard info.st_mode & S_IFMT == S_IFDIR else { return false }
            } else if errno == ENOENT {
                guard mkdir(current.path, 0o755) == 0 || errno == EEXIST else { return false }
            } else {
                return false
            }
        }
        return true
    }
}
