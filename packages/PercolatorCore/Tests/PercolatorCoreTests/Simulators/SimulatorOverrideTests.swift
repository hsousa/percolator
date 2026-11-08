import Foundation
@testable import PercolatorCore
import Testing

@Suite(.timeLimit(.minutes(1))) struct SimulatorOverrideTests {
    /// A script that prints its arguments, in a fresh temp dir (removed by the caller).
    private static func echoScript() throws -> (dir: URL, script: URL) {
        let dir = FileManager.default.temporaryDirectory.appending(path: "sim-override-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let script = dir.appending(path: "fake-simctl")
        try "#!/bin/zsh -f\nprint -r -- \"$*\"\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return (dir, script)
    }

    @Test func aReleaseDaemonIgnoresBothVariables() throws {
        let (dir, script) = try Self.echoScript()
        defer { try? FileManager.default.removeItem(at: dir) }
        let env = ["PERCOLATOR_SIMCTL": script.path, "PERCOLATOR_SIM_WORKER": script.path]
        #expect(SimulatorOverride.simctl(environment: env, debug: false) == nil)
        #expect(SimulatorOverride.workerFactory(environment: env, debug: false) == nil)
        let overrides = SimulatorOverride.current(environment: env, debug: false)
        #expect(overrides.simctl == nil)
        #expect(overrides.workerFactory == nil)
    }

    @Test func aMissingOrNonExecutablePathIsIgnored() throws {
        let (dir, script) = try Self.echoScript()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: script.path)
        let env = ["PERCOLATOR_SIMCTL": script.path, "PERCOLATOR_SIM_WORKER": dir.appending(path: "missing").path]
        #expect(SimulatorOverride.simctl(environment: env, debug: true) == nil)
        #expect(SimulatorOverride.workerFactory(environment: env, debug: true) == nil)
        #expect(SimulatorOverride.simctl(environment: [:], debug: true) == nil)
        #expect(SimulatorOverride.simctl(environment: ["PERCOLATOR_SIMCTL": ""], debug: true) == nil)
    }

    @Test func aDebugDaemonRunsTheExecutableWithSimctlsArguments() async throws {
        let (dir, script) = try Self.echoScript()
        defer { try? FileManager.default.removeItem(at: dir) }
        let env = ["PERCOLATOR_SIMCTL": script.path, "PERCOLATOR_SIM_WORKER": script.path]
        let runner = try #require(SimulatorOverride.simctl(environment: env, debug: true))
        let output = try await runner.run(["list", "devices", "-j"])
        #expect(String(decoding: output, as: UTF8.self) == "list devices -j\n")
        #expect(SimulatorOverride.workerFactory(environment: env, debug: true) != nil)
        #expect(SimulatorOverride.current(environment: env, debug: true).simctl != nil)
    }
}
