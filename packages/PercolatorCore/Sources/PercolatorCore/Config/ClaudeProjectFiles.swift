import CryptoKit
import Foundation
import PercolatorProtocol

/// The files a repo commits that Claude Code loads on its own when non-interactive, with no trust dialog: `.claude/settings.json`
/// (hooks, env, permissions) and `.mcp.json` (MCP servers). They are trust items of the project's shared gate (#518, ADR 0007).
enum ClaudeProjectFiles {
    static let paths = TrustItem.claudeFiles

    static let sizeLimit = TrustItem.claudeFileSizeLimit
    static let notRegular = TrustItem.notRegularFile
    static let tooLarge = TrustItem.tooLargeFile
    static let unreadable = TrustItem.unreadableFile

    /// One item per file present under `root`. A symbolic link or other non-regular file (also behind a linked `.claude`) is
    /// listed without being read through; its value never equals a regular file's.
    static func items(root: URL) -> [TrustItem] {
        paths.compactMap { path in
            let value: String
            switch read(root.appending(path: path), root: root, limit: sizeLimit) {
            case .absent: return nil
            case .notRegular: value = notRegular
            case .unreadable: value = unreadable
            case .tooLarge: value = tooLarge
            case .data(let data): value = hashValue(of: data)
            }
            return TrustItem(file: path, key: TrustItem.contentsKey, value: value)
        }
    }

    /// True when `item`'s value is a content hash; a link, oversized or unreadable file is never approvable.
    static func isHashed(_ item: TrustItem) -> Bool { item.value.hasPrefix(TrustItem.hashPrefix) }

    /// `path` (one of `paths`) as a trust review shows it now, read like `items` reads it (#744).
    static func review(root: URL, path: String) -> TrustFileVersion {
        switch read(root.appending(path: path), root: root, limit: TrustFileVersion.maxShownBytes) {
        case .absent: .absent
        case .notRegular: TrustFileVersion(exists: true, unshownReason: unshownReason(for: notRegular))
        case .unreadable: TrustFileVersion(exists: true, unshownReason: unshownReason(for: unreadable))
        case .tooLarge: TrustFileVersion(exists: true, unshownReason: unshownReason(for: tooLarge))
        case .data(let data): shown(data)
        }
    }

    /// The bytes of each of `items`' hashed files that still hash to the item, at most `TrustFileVersion.maxShownBytes`:
    /// what an approval of `items` keeps as the approved version (#744). A file changed since `items` were read is left out.
    static func contents(root: URL, matching items: [TrustItem]) -> [String: Data] {
        var result: [String: Data] = [:]
        for item in items where item.isClaudeFile && isHashed(item) {
            guard case .data(let data) = read(root.appending(path: item.file), root: root, limit: TrustFileVersion.maxShownBytes),
                  hashValue(of: data) == item.value
            else { continue }
            result[item.file] = data
        }
        return result
    }

    /// `data` shown as text, or why not.
    static func shown(_ data: Data) -> TrustFileVersion {
        guard data.count <= TrustFileVersion.maxShownBytes else {
            return TrustFileVersion(exists: true, unshownReason: unshownReason(for: tooLarge))
        }
        // `String(data:encoding:)`: nil only for invalid UTF-8; an empty file is "".
        guard let text = String(data: data, encoding: .utf8) else {
            return TrustFileVersion(exists: true, unshownReason: "It isn't text, so it can't be shown.")
        }
        return TrustFileVersion(exists: true, text: text)
    }

    /// Why a file whose item value is `value` isn't shown (the value isn't a hash, or the file is past the shown limit).
    static func unshownReason(for value: String) -> String {
        switch value {
        case notRegular: "It's a symbolic link or not a regular file, so Percolator never reads it and can't approve it."
        case unreadable: "Percolator can't read it, so it can't be shown or approved."
        default: "It's too large to show."
        }
    }

    static func hashValue(of data: Data) -> String { TrustItem.hashValue(hex: hex(of: data), bytes: data.count) }

    static func hex(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private enum Read { case absent, notRegular, unreadable, tooLarge, data(Data) }

    /// `file` read without following a link, `tooLarge` past `limit` bytes.
    private static func read(_ file: URL, root: URL, limit: Int) -> Read {
        // `.claude` itself linked elsewhere would let `lstat` on the file see through it.
        if file.deletingLastPathComponent() != root, let kind = kind(of: file.deletingLastPathComponent()), kind != S_IFDIR {
            return .notRegular
        }
        guard let kind = kind(of: file) else { return .absent }
        guard kind == S_IFREG else { return .notRegular }
        guard let handle = try? FileHandle(forReadingFrom: file) else { return .unreadable }
        defer { try? handle.close() }
        // nil without an error: nothing to read (an empty file, hashed like any other).
        guard let data = try? handle.read(upToCount: limit + 1) ?? Data() else { return .unreadable }
        guard data.count <= limit else { return .tooLarge }
        return .data(data)
    }

    /// The file type bits of `url` without following a final link; nil when it doesn't exist.
    private static func kind(of url: URL) -> mode_t? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        return info.st_mode & S_IFMT
    }
}
