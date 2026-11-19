import Foundation
import Testing

/// No package test spins the run loop (#452): a nested `RunLoop.run` holds the main actor while it waits, so hosted tests
/// doing it starved every other main-actor test of a full run past its time limit. Wait with `runMainLoop(for:)`;
/// catch a transient with `sampleWhileSpinning` (bounded, in `MainRunLoop.swift`).
/// Benchmarks (opt-in, run alone) are exempt.
@Suite(.timeLimit(.minutes(1))) struct HostedTestWaitGuardTests {
    static let testsRoot = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    static let sourcesRoot = testsRoot.deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Sources/PercolatorUI")
    static let spins = ["RunLoop.main.run(", "RunLoop.current.run(", "CFRunLoopRunInMode("]

    @Test func noTestSpinsTheRunLoop() throws {
        let (offenders, scanned) = try Self.lines(containing: Self.spins, under: Self.testsRoot) { name in
            !name.hasSuffix("Benchmark.swift") && name != "MainRunLoop.swift" && name != "HostedTestWaitGuardTests.swift"
        }
        #expect(scanned > 50, "scanned only \(scanned) files under \(Self.testsRoot.path)")
        #expect(offenders.isEmpty, "spins the run loop (use runMainLoop(for:)): \(offenders)")
    }

    /// #825: `performClick` waits out the button's flash in a nested event loop; the HIToolbox blocks it leaves stop the
    /// main run loop's next outer run, which in a package test run is the async `main`'s: the process exits 0 mid-run
    /// and `swift test` reports success. Send the button's action instead (`sendAction(_:to:)`).
    @Test func nothingWaitsOutAButtonsFlash() throws {
        var offenders: [String] = []
        for root in [Self.testsRoot, Self.sourcesRoot] {
            let (found, scanned) = try Self.lines(containing: ["performClick("], under: root) { $0 != "HostedTestWaitGuardTests.swift" }
            #expect(scanned > 50, "scanned only \(scanned) files under \(root.path)")
            offenders += found
        }
        #expect(offenders.isEmpty, "performClick runs a nested event loop (send the action): \(offenders)")
    }

    /// The non-comment lines of the Swift files under `root` (those `include` keeps, by name) holding any of `needles`.
    static func lines(containing needles: [String], under root: URL, include: (String) -> Bool) throws -> ([String], Int) {
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else {
            Issue.record("cannot list \(root.path)")
            return ([], 0)
        }
        var offenders: [String] = []
        var scanned = 0
        for case let url as URL in walker where url.pathExtension == "swift" && include(url.lastPathComponent) {
            scanned += 1
            let text = try String(contentsOf: url, encoding: .utf8)
            for (index, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated()
            where !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") && needles.contains(where: line.contains) {
                offenders.append("\(url.lastPathComponent):\(index + 1)")
            }
        }
        return (offenders, scanned)
    }
}
