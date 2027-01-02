import Foundation

/// Temp folders of this test process, all under one root removed when it ends: a fixture that can't say when its store is
/// done with its folder leaves nothing behind. Under `$PERCOLATOR_TEST_ROOT` when `scripts/test.sh` set it (it removes
/// that after a crash too).
enum TestScratch {
    private static let root: URL = {
        let parent = ProcessInfo.processInfo.environment["PERCOLATOR_TEST_ROOT"].flatMap { path in
            path.hasPrefix("/") ? URL(fileURLWithPath: path, isDirectory: true) : nil
        } ?? FileManager.default.temporaryDirectory
        atexit { try? FileManager.default.removeItem(at: TestScratch.root) }
        return parent.appending(path: "percolator-scratch-\(UUID().uuidString)", directoryHint: .isDirectory)
    }()

    /// A folder nobody else uses. Not created.
    static func folder(_ name: String) -> URL {
        root.appending(path: "\(name)-\(UUID().uuidString)", directoryHint: .isDirectory)
    }
}
