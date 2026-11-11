import Foundation
import Testing

/// `TestProcess` (Tests/Support) itself.
@Suite(.timeLimit(.minutes(1))) struct TestProcessTests {
    static let profile = ["LLVM_PROFILE_FILE": "/coverage/raw/%p-%m.profraw"]

    static func lines(_ output: TestProcess.Output) -> [String] {
        output.text.split(separator: "\n").map(String.init).sorted()
    }

    /// A fixed environment still carries the coverage run's `LLVM_PROFILE_FILE`: an instrumented child (`percolator-mcp`)
    /// started without it wrote `default.profraw` into the package dir, its cwd (#468).
    @Test func aFixedEnvironmentKeepsTheCoverageProfile() async throws {
        let result = try await TestProcess.run(URL(filePath: "/usr/bin/env"), environment: ["MARK": "1"], coverage: Self.profile)
        #expect(Self.lines(result) == ["LLVM_PROFILE_FILE=/coverage/raw/%p-%m.profraw", "MARK=1"])
        // The caller's own value wins.
        let own = try await TestProcess.run(
            URL(filePath: "/usr/bin/env"), environment: ["LLVM_PROFILE_FILE": "/mine"], coverage: Self.profile
        )
        #expect(Self.lines(own) == ["LLVM_PROFILE_FILE=/mine"])
    }

    /// The default is this run's own setting (none outside a coverage run).
    @Test func theDefaultCoverageIsThisRuns() async throws {
        let result = try await TestProcess.run(URL(filePath: "/usr/bin/env"), environment: ["MARK": "1"])
        let expected = ["MARK": "1"].merging(CoverageEnvironment.passthrough) { mine, _ in mine }.map { "\($0.key)=\($0.value)" }
        #expect(Self.lines(result) == expected.sorted())
    }

    @Test func noEnvironmentInheritsOurs() async throws {
        let result = try await TestProcess.run(URL(filePath: "/usr/bin/env"), coverage: Self.profile)
        let path = try #require(ProcessInfo.processInfo.environment["PATH"])
        #expect(result.text.split(separator: "\n").contains { $0 == "PATH=\(path)" })
    }
}
