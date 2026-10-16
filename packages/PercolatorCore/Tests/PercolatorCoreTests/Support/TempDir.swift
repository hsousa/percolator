import Foundation

/// A short, symlink-resolved scratch directory (`/private/tmp/percolator-xxxxxxxx`).
/// Short on purpose: Unix socket paths must stay under 104 bytes.
struct TempDir {
    let url: URL

    init() throws {
        let raw = URL(fileURLWithPath: "/tmp/percolator-\(UUID().uuidString.prefix(8).lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: raw, withIntermediateDirectories: true)
        // Foundation's resolvingSymlinksInPath() strips the `/private` prefix on macOS, which
        // disagrees with the real paths git reports; use realpath(3) instead.
        url = URL(fileURLWithPath: realpath(raw.path, nil).map { String(cString: $0) } ?? raw.path, isDirectory: true)
    }

    func remove() {
        try? FileManager.default.removeItem(at: url)
    }
}
