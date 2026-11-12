import CryptoKit
import Foundation
import PercolatorProtocol

/// The files a repo commits that Claude Code loads on its own in `claude -p`, with no trust dialog: `.claude/settings.json`
/// (hooks, env, permissions) and `.mcp.json` (MCP servers). They are trust items of the project's shared gate (#518, ADR 0007).
enum ClaudeProjectFiles {
    static let paths = [".claude/settings.json", ".mcp.json"]

    /// Beyond this a file is listed as `tooLarge` instead of hashed.
    static let sizeLimit = 8 * 1024 * 1024

    static let notRegular = "not a regular file"
    static let tooLarge = "too large"
    static let unreadable = "unreadable"

    /// One item per file present under `root`. A symbolic link or other non-regular file (also behind a linked `.claude`) is
    /// listed without being read through; its value never equals a regular file's.
    static func items(root: URL) -> [TrustItem] {
        paths.compactMap { path in
            guard let value = value(of: root.appending(path: path), root: root) else { return nil }
            return TrustItem(file: path, key: "contents", value: value)
        }
    }

    /// True when `item`'s value is a content hash; a link, oversized or unreadable file is never approvable.
    static func isHashed(_ item: TrustItem) -> Bool { item.value.hasPrefix("sha256:") }

    private static func value(of file: URL, root: URL) -> String? {
        // `.claude` itself linked elsewhere would let `lstat` on the file see through it.
        if file.deletingLastPathComponent() != root, let kind = kind(of: file.deletingLastPathComponent()), kind != S_IFDIR {
            return notRegular
        }
        guard let kind = kind(of: file) else { return nil }
        guard kind == S_IFREG else { return notRegular }
        guard let handle = try? FileHandle(forReadingFrom: file) else { return unreadable }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: sizeLimit + 1) else { return unreadable }
        guard data.count <= sizeLimit else { return tooLarge }
        let hex = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return "sha256:\(hex) (\(data.count) bytes)"
    }

    /// The file type bits of `url` without following a final link; nil when it doesn't exist.
    private static func kind(of url: URL) -> mode_t? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        return info.st_mode & S_IFMT
    }
}
