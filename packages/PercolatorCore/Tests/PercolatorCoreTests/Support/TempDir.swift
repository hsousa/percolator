import Foundation
@testable import PercolatorCore

/// A short, symlink-resolved scratch directory (`/private/tmp/percolator-xxxxxxxx`).
/// Short on purpose: Unix socket paths must stay under 104 bytes.
struct TempDir {
    let url: URL

    init() throws {
        let raw = URL(fileURLWithPath: "/tmp/percolator-\(UUID().uuidString.prefix(8).lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: raw, withIntermediateDirectories: true)
        url = raw.canonicalized
    }

    func remove() {
        try? FileManager.default.removeItem(at: url)
    }
}
