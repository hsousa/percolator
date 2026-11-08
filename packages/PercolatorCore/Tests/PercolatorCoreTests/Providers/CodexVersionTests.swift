import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct CodexVersionTests {
    @Test func parsesTheRecordedVersionLine() {
        #expect(CodexVersion.parse("codex-cli 0.165.0") == CodexVersion(0, 165, 0))
        #expect(CodexVersion.parse("codex-cli 0.165.0\n") == CodexVersion(0, 165, 0))
        #expect(CodexVersion.parse("\n  codex-cli   12.34.56  \nextra") == CodexVersion(12, 34, 56))
    }

    @Test func parsesAPrereleaseSuffix() {
        let version = CodexVersion.parse("codex-cli 0.166.0-alpha.3")
        #expect(version == CodexVersion(0, 166, 0, prerelease: "alpha.3"))
        #expect(version?.description == "0.166.0-alpha.3")
    }

    @Test(arguments: [
        "", "   \n", "garbage", "codex-cli", "codex-cli 0.165", "codex-cli 0.165.0.1", "codex-cli a.b.c", "codex-cli 0.165.x",
        "codex-cli -1.0.0", "codex-cli 0.165.0-", "codex-cli 0.165.0-al pha", "other-cli 0.165.0", "codex-cli 0.165.0 extra",
        "codex 0.165.0", "codex-cli ٠.١.٢", "codex-cli 0..1",
    ])
    func rejectsGarbage(_ text: String) {
        #expect(CodexVersion.parse(text) == nil)
    }

    @Test func ordersLikeSemver() {
        #expect(CodexVersion(0, 164, 99) < CodexVersion(0, 165, 0))
        #expect(CodexVersion(0, 165, 9) < CodexVersion(0, 165, 10))
        #expect(CodexVersion(1, 0, 0) > CodexVersion(0, 999, 999))
        #expect(CodexVersion(0, 165, 0, prerelease: "rc.1") < CodexVersion(0, 165, 0))
        #expect(CodexVersion(0, 165, 0, prerelease: "alpha") < CodexVersion(0, 165, 0, prerelease: "beta"))
    }

    @Test func theTestedRangeIsClosedAndExcludesPrereleasesOfItsFloor() {
        let range = CodexProvider.testedVersions
        #expect(range.contains(CodexVersion(0, 165, 0)))
        #expect(range.contains(CodexVersion(0, 165, 99)))
        #expect(!range.contains(CodexVersion(0, 164, 99)))
        #expect(!range.contains(CodexVersion(0, 166, 0)))
        #expect(!range.contains(CodexVersion(0, 165, 0, prerelease: "rc.1")))
        #expect(range.contains(CodexVersion(0, 165, 5, prerelease: "rc.1")))
    }
}
