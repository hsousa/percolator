import Foundation

/// A short, symlink-resolved scratch directory (`/private/tmp/percolator-xxxxxxxx`).
/// Short on purpose: Unix socket paths must stay under 104 bytes.
struct TempDir {
    let url: URL

    init() throws {
        let raw = URL(fileURLWithPath: "/tmp/percolator-\(UUID().uuidString.prefix(8).lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: raw, withIntermediateDirectories: true)
        // Foundation's resolvingSymlinksInPath() strips the `/private` prefix on macOS, which
        // disagrees with the real paths git reports; use realpath(3) (`realPath`) instead.
        url = raw.realPath
    }

    func remove() {
        try? FileManager.default.removeItem(at: url)
    }
}

extension URL {
    /// The symlink-resolved directory URL via realpath(3); falls back to `self` on failure.
    var realPath: URL {
        guard let resolved = realpath(path, nil) else { return self }
        defer { free(resolved) }
        return URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
    }
}
