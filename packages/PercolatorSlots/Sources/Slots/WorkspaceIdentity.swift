import Darwin
import Foundation

/// Which project and worktree a job belongs to, from the filesystem alone (no `git` subprocess).
public struct WorkspaceIdentity: Sendable, Equatable {
    public var project: String
    public var worktree: String

    public init(project: String, worktree: String) {
        self.project = project
        self.worktree = worktree
    }

    /// Walks up from `cwd` (canonical, symlinks resolved) to the first `.git`. A directory: worktree = its parent,
    /// project = that name. A file (`gitdir: …`, linked worktree): worktree = its parent, project = the main checkout's
    /// name via the gitdir's `commondir` (a bare `x.git` → `x`); no readable `commondir` (submodule) → the worktree's
    /// name. No `.git`: worktree = cwd, project = its name.
    public static func detect(from cwd: URL) -> WorkspaceIdentity {
        let start = canonicalPath(cwd.path)
        var dir = start
        while true {
            let dotGit = join(dir, ".git")
            var info = stat()
            if stat(dotGit, &info) == 0 {
                let type = info.st_mode & S_IFMT
                if type == S_IFDIR { return WorkspaceIdentity(project: name(of: dir), worktree: dir) }
                if type == S_IFREG {
                    return WorkspaceIdentity(project: mainCheckoutName(gitFile: dotGit, worktree: dir) ?? name(of: dir), worktree: dir)
                }
            }
            guard dir != "/" else { break }
            dir = (dir as NSString).deletingLastPathComponent
            if dir.isEmpty { break }
        }
        return WorkspaceIdentity(project: name(of: start), worktree: start)
    }

    /// Whether `dir` is the top of a checkout of its own: a `.git` directory, or a `.git` file whose gitdir has a
    /// `commondir` (linked worktree). A submodule's `.git` file has none: it belongs to the checkout around it.
    public static func isCheckoutRoot(_ dir: String) -> Bool {
        let dotGit = join(dir, ".git")
        var info = stat()
        guard stat(dotGit, &info) == 0 else { return false }
        switch info.st_mode & S_IFMT {
        case S_IFDIR: return true
        case S_IFREG: return mainCheckoutName(gitFile: dotGit, worktree: dir) != nil
        default: return false
        }
    }

    static func mainCheckoutName(gitFile: String, worktree: String) -> String? {
        guard let data = StoreFiles.read(URL(fileURLWithPath: gitFile), limit: 4096) else { return nil }
        let line = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).first { $0.hasPrefix("gitdir:") }
        guard let line else { return nil }
        let target = line.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
        guard !target.isEmpty else { return nil }
        let gitdir = canonicalPath(target.hasPrefix("/") ? target : join(worktree, target))
        guard let common = StoreFiles.read(URL(fileURLWithPath: join(gitdir, "commondir")), limit: 4096)
            .map({ String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }),
            !common.isEmpty else { return nil }
        let commonPath = canonicalPath(common.hasPrefix("/") ? common : join(gitdir, common))
        let commonName = name(of: commonPath)
        if commonName == ".git" { return name(of: (commonPath as NSString).deletingLastPathComponent) }
        return commonName.hasSuffix(".git") ? String(commonName.dropLast(4)) : commonName
    }

    /// `realpath` of `path`; a missing tail is resolved through its deepest existing ancestor and appended as is.
    static func canonicalPath(_ path: String) -> String {
        let standardized = (path as NSString).standardizingPath
        var head = standardized
        var tail: [String] = []
        while true {
            if let resolved = realpath(head, nil) {
                defer { free(resolved) }
                return tail.reversed().reduce(String(cString: resolved)) { join($0, $1) }
            }
            guard head != "/", !head.isEmpty else { return standardized }
            tail.append((head as NSString).lastPathComponent)
            head = (head as NSString).deletingLastPathComponent
        }
    }

    static func join(_ dir: String, _ component: String) -> String {
        dir.hasSuffix("/") ? dir + component : dir + "/" + component
    }

    static func name(of path: String) -> String { (path as NSString).lastPathComponent }
}
