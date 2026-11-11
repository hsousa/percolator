import Foundation
import Testing

/// No package test spins the run loop (#452): a nested `RunLoop.run` holds the main actor while it waits, so hosted tests
/// doing it starved every other main-actor test of a full run past its time limit. Wait with `runMainLoop(for:)`;
/// catch a transient with `sampleWhileSpinning` (bounded, in `MainRunLoop.swift`).
/// Benchmarks (opt-in, run alone) are exempt.
@Suite(.timeLimit(.minutes(1))) struct HostedTestWaitGuardTests {
    static let testsRoot = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    static let spins = ["RunLoop.main.run(", "RunLoop.current.run(", "CFRunLoopRunInMode("]

    @Test func noTestSpinsTheRunLoop() throws {
        guard let walker = FileManager.default.enumerator(at: Self.testsRoot, includingPropertiesForKeys: nil) else {
            Issue.record("cannot list \(Self.testsRoot.path)"); return
        }
        var offenders: [String] = []
        var scanned = 0
        for case let url as URL in walker where url.pathExtension == "swift" {
            let name = url.lastPathComponent
            guard !name.hasSuffix("Benchmark.swift"), name != "MainRunLoop.swift", name != "HostedTestWaitGuardTests.swift" else { continue }
            scanned += 1
            let text = try String(contentsOf: url, encoding: .utf8)
            for (index, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated()
            where !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") && Self.spins.contains(where: line.contains) {
                offenders.append("\(name):\(index + 1)")
            }
        }
        #expect(scanned > 50, "scanned only \(scanned) files under \(Self.testsRoot.path)")
        #expect(offenders.isEmpty, "spins the run loop (use runMainLoop(for:)): \(offenders)")
    }
}
