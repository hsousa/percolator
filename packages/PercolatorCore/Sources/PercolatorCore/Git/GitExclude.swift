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
        try await ensure(entry: entry, probe: ConfigLoader.localFileName, root: root, git: git)
    }

    /// The line that keeps an imported project icon (`.percolator/icon.<ext>`, #133) out of `git status`.
    static let iconEntry = "/.percolator/icon.*"

    /// `ensureLocalFileExcluded` for `iconEntry`, probing `path` (the imported icon, repo-relative): idempotent, and a
    /// `.gitignore` already ignoring that file leaves the exclude alone.
    static func ensureIconExcluded(root: URL, path: String, git: Git = Git()) async throws {
        try await ensure(entry: iconEntry, probe: path, root: root, git: git)
    }

    /// Removes the `iconEntry` line (and only it) from the exclude file; nothing when the file or line is missing.
    static func removeIconExclude(root: URL, git: Git = Git()) async throws {
        let file = try await excludeFile(root: root, git: git)
        guard let text = try? String(contentsOf: file, encoding: .utf8), contains(iconEntry, in: text) else { return }
        let kept = text.components(separatedBy: "\n").filter { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\r")) != iconEntry }
        try Data(kept.joined(separator: "\n").utf8).write(to: file, options: .atomic)
    }

    private static func excludeFile(root: URL, git: Git) async throws -> URL {
        let path = try await git.run(DiffComputer.readOnly + ["rev-parse", "--git-path", "info/exclude"], in: root).trimmingCharacters(in: .whitespacesAndNewlines)
        return path.hasPrefix("/") ? URL(fileURLWithPath: path) : root.appending(path: path)
    }

    private static func ensure(entry: String, probe: String, root: URL, git: Git) async throws {
        do {
            try await git.run(DiffComputer.readOnly + ["check-ignore", "-q", "--", probe], in: root)
            return
        } catch let error as GitError where error.status == 1 {
            // Not ignored: add the entry.
        }
        let file = try await excludeFile(root: root, git: git)
        let manager = FileManager.default
        try manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        var text = manager.fileExists(atPath: file.path) ? try String(contentsOf: file, encoding: .utf8) : ""
        guard !contains(entry, in: text) else { return }
        if !text.isEmpty, !text.hasSuffix("\n") { text += "\n" }
        text += entry + "\n"
        try Data(text.utf8).write(to: file, options: .atomic)
    }

    /// `text` (an exclude file, LF or CRLF line ends) has `entry` on a line of its own.
    static func contains(entryIn text: String) -> Bool { contains(entry, in: text) }

    private static func contains(_ line: String, in text: String) -> Bool {
        // `.newlines` splits at `\r` too (a CRLF line end leaves an extra empty piece, which never matches).
        text.components(separatedBy: .newlines).contains(line)
    }
}
