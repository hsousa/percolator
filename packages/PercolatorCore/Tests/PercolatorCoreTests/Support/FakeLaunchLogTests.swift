import Foundation
import Testing

/// `launches()` of the fakes returns only launches that finished logging: the scripts write argv first and the pid after it.
@Suite struct FakeLaunchLogTests {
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
}
