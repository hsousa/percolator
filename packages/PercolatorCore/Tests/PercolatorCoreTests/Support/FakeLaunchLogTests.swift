import Foundation
import Testing

/// `launches()` of the fakes returns only launches that finished logging: the scripts write argv first and the pid after it.
@Suite(.timeLimit(.minutes(1))) struct FakeLaunchLogTests {
    private static let log = "--- launch\na\nb\n--- launch\n--"

    @Test func claudeReportsOnlyLaunchesWithAPid() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let fake = try FakeClaude.make(in: temp.url)
        try Self.log.write(to: fake.directory.appending(path: "argv.log"), atomically: true, encoding: .utf8)
        #expect(fake.launches().isEmpty)
        try "42\n".write(to: fake.directory.appending(path: "pid.log"), atomically: true, encoding: .utf8)
        #expect(fake.launches() == [["a", "b"]])
    }

    @Test func codexReportsOnlyLaunchesWithAPid() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let fake = try FakeCodex.make(in: temp.url)
        try Self.log.write(to: fake.directory.appending(path: "argv.log"), atomically: true, encoding: .utf8)
        #expect(fake.launches().isEmpty)
        try "42\n".write(to: fake.directory.appending(path: "pid.log"), atomically: true, encoding: .utf8)
        #expect(fake.launches() == [["a", "b"]])
    }

    @Test func claudeEnvironmentsSkipALaunchWithoutAPid() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let fake = try FakeClaude.make(in: temp.url)
        // Second launch: header on disk, variables not yet (the race behind #229).
        try "--- launch\nCLAUDE_CONFIG_DIR=/a\nCLAUDE_SECURESTORAGE_CONFIG_DIR=/b\n--- launch\n".write(to: fake.directory.appending(path: "env.log"), atomically: true, encoding: .utf8)
        try "42\n".write(to: fake.directory.appending(path: "pid.log"), atomically: true, encoding: .utf8)
        #expect(fake.launchEnvironments() == [["CLAUDE_CONFIG_DIR": "/a", "CLAUDE_SECURESTORAGE_CONFIG_DIR": "/b"]])
    }

    @Test func codexHomesSkipALaunchWithoutAPid() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let fake = try FakeCodex.make(in: temp.url)
        try "--- launch\nCODEX_HOME=/h\n--- launch\n".write(to: fake.directory.appending(path: "env.log"), atomically: true, encoding: .utf8)
        try "42\n".write(to: fake.directory.appending(path: "pid.log"), atomically: true, encoding: .utf8)
        #expect(fake.launchCodexHomes() == ["/h"])
    }
}
