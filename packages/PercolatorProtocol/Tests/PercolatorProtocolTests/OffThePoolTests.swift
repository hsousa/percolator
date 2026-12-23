import Dispatch
import Foundation
import Testing

/// The label of the dispatch queue running the caller.
private func currentQueueLabel() -> String {
    String(cString: __dispatch_queue_get_label(nil))
}

@Suite(.timeLimit(.minutes(1)), .offThePool) struct OffThePoolTests {
    /// A synchronous test (how every repo guard is written) runs on the scan executor's queue, never a cooperative
    /// thread: a CPU-bound scan can't starve the async tests running beside it (#1234).
    @Test func aSynchronousTestRunsOnTheScanQueue() {
        #expect(currentQueueLabel() == ScanExecutor.label)
    }

    @Test func anAsyncTestStaysThereAcrossAnAwait() async {
        await Task.yield()
        #expect(currentQueueLabel() == ScanExecutor.label)
    }

    /// Task-locals survive (`#expect` attributes its issue to the running test through one).
    @Test func theRunningTestIsStillKnown() {
        #expect(Test.current?.name == "theRunningTestIsStillKnown()")
    }
}

@Suite(.timeLimit(.minutes(1))) struct SwiftFilesScanTests {
    /// `.build` holds SwiftPM checkouts and build intermediates: never a source the guards judge, and on CI most of
    /// the files under `packages/` (#1234).
    @Test func buildFoldersAreNotWalked() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "swift-files-scan-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        for path in ["Sources/A.swift", "Sources/Deep/B.swift", ".build/checkouts/dep/C.swift", "Tests/.build/D.swift"] {
            let file = root.appending(path: path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: file)
        }
        #expect(LayeringGuardTests.swiftFiles(under: root).map(\.lastPathComponent).sorted() == ["A.swift", "B.swift"])
    }

    /// A test here that reads the repo runs `.offThePool`, a guard suite with 3 minutes, and only `swiftFiles` walks
    /// folders: guards without these hit their limit on a loaded Mac, two of them walking 220,000 `.build` files (#1554).
    @Test(.offThePool) func everyRepoScanFollowsTheConvention() throws {
        // StringCatalog looks for catalogs, not Swift files, and skips hidden folders.
        let walkers: Set = ["LayeringGuardTests.swift", "StringCatalogGuardTests.swift", "OffThePoolTests.swift"]
        let folder = LayeringGuardTests.repo.appending(path: "packages/PercolatorProtocol/Tests")
        var scans = 0
        for file in LayeringGuardTests.swiftFiles(under: folder) {
            let name = file.lastPathComponent
            let source = try String(contentsOf: file, encoding: .utf8)
            #expect(walkers.contains(name) || !source.contains(".enumerator(at:"), "\(name): walk with LayeringGuardTests.swiftFiles(under:)")
            guard ["repoRoot", "LayeringGuardTests.repo", "swiftFiles(under:", "EmptyStateFillGuardTests.sources"].contains(where: source.contains)
            else { continue }
            scans += 1
            #expect(source.contains(".offThePool"), "\(name) scans the repo: add .offThePool")
            if name.hasSuffix("GuardTests.swift") {
                #expect(source.contains(".timeLimit(.minutes(3)), .offThePool"), "\(name): a guard suite takes .timeLimit(.minutes(3)), .offThePool")
            }
        }
        #expect(scans > 10)
    }
}
