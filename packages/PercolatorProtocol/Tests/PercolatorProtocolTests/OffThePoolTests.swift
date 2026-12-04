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
}
