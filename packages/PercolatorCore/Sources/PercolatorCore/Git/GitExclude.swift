import Foundation

/// Keeps `.percolator.local.json` (the User layer, #248) out of `git status`: the repo's exclude file lists it.
enum GitExclude {
    /// The line written to the exclude file: anchored to the repo root.
    static let entry = "/" + ConfigLoader.localFileName

    /// Adds `entry` to `git rev-parse --git-path info/exclude` (resolved against `root`; the common dir's for a worktree;
    /// creates `info/` and the file if missing; on its own line, after a newline when the file lacks a trailing one) unless
    /// `git check-ignore` already reports the file ignored or the line is already there. Throws a `GitError` outside a
    /// repository, or the write's error.
    static func ensureLocalFileExcluded(root: URL, git: Git = Git()) async throws {
        do {
            try await git.run(["check-ignore", "-q", "--", ConfigLoader.localFileName], in: root)
            return
        } catch let error as GitError where error.status == 1 {
            // Not ignored: add the entry.
        }
        let path = try await git.run(["rev-parse", "--git-path", "info/exclude"], in: root).trimmingCharacters(in: .whitespacesAndNewlines)
        let file = path.hasPrefix("/") ? URL(fileURLWithPath: path) : root.appending(path: path)
        let manager = FileManager.default
        try manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        var text = manager.fileExists(atPath: file.path) ? try String(contentsOf: file, encoding: .utf8) : ""
        guard !contains(entryIn: text) else { return }
        if !text.isEmpty, !text.hasSuffix("\n") { text += "\n" }
        text += entry + "\n"
        try Data(text.utf8).write(to: file, options: .atomic)
    }

    /// `text` (an exclude file, LF or CRLF line ends) has `entry` on a line of its own.
    static func contains(entryIn text: String) -> Bool {
        // `.newlines` splits at `\r` too (a CRLF line end leaves an extra empty piece, which never matches).
        text.components(separatedBy: .newlines).contains(entry)
    }
}
