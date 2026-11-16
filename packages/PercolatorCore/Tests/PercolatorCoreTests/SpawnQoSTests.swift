import Darwin
import Foundation
import Testing
@testable import PercolatorCore

/// #644: a spawn's `qos` sets the child's QoS, which its descendants inherit; `.default` is default whatever thread
/// spawns it (launched from a utility thread here).
@Suite(.timeLimit(.minutes(1))) struct SpawnQoSTests {
    /// Runs `body` on a thread of its own at utility QoS (`launch` blocks on `SpawnGate`: never a cooperative thread).
    private func onUtilityThread<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            let thread = Thread { continuation.resume(with: Result { try body() }) }
            thread.qualityOfService = .utility
            thread.start()
        }
    }

    private func managed(_ script: String, qos: SpawnQoS) async throws -> ManagedProcess {
        try await onUtilityThread {
            try ManagedProcess.launch(ProcessConfiguration(
                executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script], environment: ["PATH": "/usr/bin:/bin"],
                currentDirectory: URL(fileURLWithPath: "/"), qos: qos
            ))
        }
    }

    private func pty(qos: SpawnQoS, in dir: URL) async throws -> PTYProcess {
        try await onUtilityThread {
            try PTYProcess.launch(
                PTYConfiguration(executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"], environment: [:],
                                 currentDirectory: dir, size: PTYSize(cols: 80, rows: 24), qos: qos),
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

    @Test func aUtilityChildAndItsDescendantsRunAtUtility() async throws {
        let process = try await managed("/bin/sleep 30 & wait", qos: .utility)
        #expect(SchedulingPriority.of(process.pid) == SchedulingPriority.utility)
        let grandchild = try #require(await child(of: process.pid), "the shell never started sleep")
        #expect(SchedulingPriority.of(grandchild) == SchedulingPriority.utility)
        _ = await process.terminate(grace: .milliseconds(200))
    }

    @Test func aDefaultChildRunsAtDefaultFromAUtilityThread() async throws {
        let expected = try await SchedulingPriority.expectedDefault()
        let process = try await managed("/bin/sleep 30 & wait", qos: .default)
        #expect(SchedulingPriority.of(process.pid) == expected)
        let grandchild = try #require(await child(of: process.pid), "the shell never started sleep")
        #expect(SchedulingPriority.of(grandchild) == expected)
        _ = await process.terminate(grace: .milliseconds(200))
    }

    /// The QoS is set on the pty helper and survives its exec of the program.
    @Test func aPTYProgramRunsAtItsQoS() async throws {
        let dir = try TempDir()
        defer { dir.remove() }
        let expected = try await SchedulingPriority.expectedDefault()
        let utility = try await pty(qos: .utility, in: dir.url)
        let standard = try await pty(qos: .default, in: dir.url)
        #expect(SchedulingPriority.of(utility.pid) == SchedulingPriority.utility)
        #expect(SchedulingPriority.of(standard.pid) == expected)
        _ = await utility.terminate(grace: .milliseconds(200))
        _ = await standard.terminate(grace: .milliseconds(200))
    }
}
