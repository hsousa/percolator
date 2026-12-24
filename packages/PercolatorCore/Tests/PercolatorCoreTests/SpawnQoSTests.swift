import Darwin
import Foundation
import Testing
@testable import PercolatorCore

/// #1576: children and their descendants run at default QoS whatever thread spawns them (a utility thread here).
@Suite(.timeLimit(.minutes(1))) struct SpawnQoSTests {
    /// Runs `body` on a thread of its own at utility QoS (`launch` blocks on `SpawnGate`: never a cooperative thread).
    private func onUtilityThread<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            let thread = Thread { continuation.resume(with: Result { try body() }) }
            thread.qualityOfService = .utility
            thread.start()
        }
    }

    private func managed(_ script: String) async throws -> ManagedProcess {
        try await onUtilityThread {
            try ManagedProcess.launch(ProcessConfiguration(
                executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script], environment: ["PATH": "/usr/bin:/bin"],
                currentDirectory: URL(fileURLWithPath: "/")
            ))
        }
    }

    private func pty(in dir: URL) async throws -> PTYProcess {
        try await onUtilityThread {
            try PTYProcess.launch(
                PTYConfiguration(executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"], environment: [:],
                                 currentDirectory: dir, size: PTYSize(cols: 80, rows: 24)),
                onOutput: { _ in }
            )
        }
    }

    /// The first child of `pid` (the shell's `sleep`), once it exists.
    private func child(of pid: pid_t) async -> pid_t? {
        @Sendable func first() -> pid_t? {
            var pids = [pid_t](repeating: 0, count: 8)
            let count = proc_listchildpids(pid, &pids, Int32(pids.count * MemoryLayout<pid_t>.size))
            return count > 0 ? pids[0] : nil
        }
        _ = await TerminalProbe.eventually { first() != nil }
        return first()
    }

    @Test func aDefaultChildRunsAtDefaultFromAUtilityThread() async throws {
        let expected = try await SchedulingPriority.expectedDefault()
        let process = try await managed("/bin/sleep 30 & wait")
        #expect(SchedulingPriority.of(process.pid) == expected)
        let grandchild = try #require(await child(of: process.pid), "the shell never started sleep")
        #expect(SchedulingPriority.of(grandchild) == expected)
        _ = await process.terminate(grace: .milliseconds(200))
    }

    @Test func aPTYProgramRunsAtDefaultFromAUtilityThread() async throws {
        let dir = try TempDir()
        defer { dir.remove() }
        let expected = try await SchedulingPriority.expectedDefault()
        let process = try await pty(in: dir.url)
        #expect(SchedulingPriority.of(process.pid) == expected)
        _ = await process.terminate(grace: .milliseconds(200))
    }
}
