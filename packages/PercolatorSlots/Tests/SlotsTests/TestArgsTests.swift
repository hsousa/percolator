import Foundation
@testable import Slots
import Testing

@Suite(.timeLimit(.minutes(1))) struct TestArgsTests {
    @Test func splitsTestOnlyFromBuildArguments() {
        let split = TestArgs.split([
            "test", "-scheme", "App", "-only-testing:AppUITests/A", "-only-testing", "AppUITests/B", "-configuration", "Debug",
            "-retry-tests-on-failure", "-test-iterations", "3", "-resultBundlePath", "r.xcresult", "FOO=1", "-quiet",
        ])
        #expect(split.build == ["test", "-scheme", "App", "-configuration", "Debug", "FOO=1", "-quiet"])
        #expect(split.test == [
            "-only-testing:AppUITests/A", "-only-testing", "AppUITests/B", "-retry-tests-on-failure", "-test-iterations", "3",
            "-resultBundlePath", "r.xcresult",
        ])
    }

    @Test func aValuedOptionAtTheEndKeepsNoValue() {
        #expect(TestArgs.split(["-skip-testing"]) == TestArgs(test: ["-skip-testing"]))
    }

    @Test func theTestLocaleGoesToTheTestStep() {
        #expect(TestArgs.split(["-testLanguage", "pt-PT", "-testRegion", "PT"]).build.isEmpty)
    }

    /// `scripts/test-args.sh` keeps working beside this list until #1011.
    @Test func listsMatchTheScript() throws {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        let script = try String(contentsOf: root.appending(path: "scripts/test-args.sh"), encoding: .utf8)
        func list(_ name: String) throws -> Set<String> {
            let start = try #require(script.range(of: "\(name)=\""))
            let rest = script[start.upperBound...]
            let end = try #require(rest.firstIndex(of: "\""))
            return Set(rest[..<end].split(whereSeparator: \.isWhitespace).map(String.init))
        }
        #expect(try list("test_only_valued") == TestArgs.valued)
        #expect(try list("test_only_flags") == TestArgs.flags)
    }
}
