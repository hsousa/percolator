import Foundation

/// A scratch directory under `$PERCOLATOR_TEST_ROOT` (set by `scripts/test.sh`, which removes it after the run), else
/// `/tmp`. Core's `TempDir` lives in another test module; GRDB's operators stay out of that one (#998: importing GRDB
/// anywhere in a module slows type-checking every file's operator expressions).
struct StoreTempDir {
    let url: URL

    init() throws {
        let environment = ProcessInfo.processInfo.environment["PERCOLATOR_TEST_ROOT"]
        let root = environment.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? URL(fileURLWithPath: "/tmp", isDirectory: true)
        url = root.appending(path: "store-\(UUID().uuidString.prefix(8).lowercased())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    func remove() {
        try? FileManager.default.removeItem(at: url)
    }
}
