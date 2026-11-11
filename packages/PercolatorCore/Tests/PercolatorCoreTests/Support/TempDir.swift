import Foundation
@testable import PercolatorCore

/// A short, symlink-resolved scratch directory: `<run root>/xxxxxxxx` under `scripts/test.sh` (`TestRoot`), else
/// `/private/tmp/percolator-xxxxxxxx`. Short on purpose: Unix socket paths must stay under 104 bytes.
struct TempDir {
    let url: URL

    init() throws {
        let name = UUID().uuidString.prefix(8).lowercased()
        let raw = TestRoot.isRunScoped
            ? TestRoot.url.appending(path: name, directoryHint: .isDirectory)
            : URL(fileURLWithPath: "/tmp/percolator-\(name)", isDirectory: true)
        try FileManager.default.createDirectory(at: raw, withIntermediateDirectories: true)
        url = raw.canonicalized
    }

    func remove() {
        try? FileManager.default.removeItem(at: url)
    }
}
