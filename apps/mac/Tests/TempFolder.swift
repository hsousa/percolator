import Foundation

/// A temp folder of real files for tests that read the filesystem; removed off the cooperative pool when released.
final class TempFolder: Sendable {
    let root: URL

    init(_ prefix: String) throws {
        root = FileManager.default.temporaryDirectory.appending(path: "\(prefix)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit {
        let root = root
        DispatchQueue.global().async { try? FileManager.default.removeItem(at: root) }
    }

    /// A one-byte file at `name` (relative to the root, parent folders created).
    func file(_ name: String, executable: Bool = false) throws -> URL {
        let url = root.appending(path: name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: url)
        if executable { try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: Self.path(url)) }
        return url
    }

    func folder(_ name: String) throws -> URL {
        let url = root.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func symlink(_ name: String, to destination: URL) throws -> URL {
        let url = root.appending(path: name)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: destination)
        return url
    }

    func alias(_ name: String, to destination: URL) throws -> URL {
        let url = root.appending(path: name)
        let bookmark = try destination.bookmarkData(options: .suitableForBookmarkFile, includingResourceValuesForKeys: nil, relativeTo: nil)
        try URL.writeBookmarkData(bookmark, to: url)
        return url
    }

    static func path(_ url: URL) -> String { url.path(percentEncoded: false) }

    /// Whether `url` carries `com.apple.quarantine` (#536).
    static func isQuarantined(_ url: URL) -> Bool { getxattr(path(url), "com.apple.quarantine", nil, 0, 0, 0) >= 0 }

    /// The physical path (`realpath`; the temp folder itself sits behind `/var` -> `/private/var`, which Foundation's
    /// `resolvingSymlinksInPath` strips back off).
    static func real(_ url: URL) -> String {
        guard let real = realpath(path(url), nil) else { return path(url) }
        defer { free(real) }
        return String(cString: real)
    }
}
