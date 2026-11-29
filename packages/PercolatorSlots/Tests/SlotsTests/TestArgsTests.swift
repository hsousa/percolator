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
}
