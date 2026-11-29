import Foundation
@testable import Slots
import Testing

@Suite(.timeLimit(.minutes(1))) struct TestSplitTests {
    @Test func aTestRunSplitsIntoABuildAndATestStep() {
        let command = ["xcodebuild", "test", "-scheme", "App", "-destination", "platform=iOS Simulator,id=X",
                       "-only-testing:AppTests", "-resultBundlePath", "out.xcresult", "-quiet"]
        #expect(TestSplit.plan(command, environment: [:]) == .split(
            build: ["xcodebuild", "-scheme", "App", "-destination", "platform=iOS Simulator,id=X", "-quiet", "build-for-testing"],
            test: ["xcodebuild", "-scheme", "App", "-destination", "platform=iOS Simulator,id=X", "-only-testing:AppTests",
                   "-resultBundlePath", "out.xcresult", "-quiet", "test-without-building"]
        ))
    }

    /// `build` builds the whole scheme, `build-for-testing` only what the tests need: both stay in the build step.
    @Test func cleanAndBuildStayWithTheBuild() {
        let command = ["/usr/bin/xcodebuild", "clean", "build", "-scheme", "App", "test", "FOO=bar"]
        #expect(TestSplit.plan(command, environment: [:]) == .split(
            build: ["/usr/bin/xcodebuild", "clean", "-scheme", "App", "FOO=bar", "build", "build-for-testing"],
            test: ["/usr/bin/xcodebuild", "-scheme", "App", "FOO=bar", "test-without-building"]
        ))
    }

    @Test func xcrunKeepsItsOwnOptionsOnBothSteps() {
        let command = ["xcrun", "--sdk", "iphonesimulator", "xcodebuild", "test", "-scheme", "App"]
        #expect(TestSplit.plan(command, environment: [:]) == .split(
            build: ["xcrun", "--sdk", "iphonesimulator", "xcodebuild", "-scheme", "App", "build-for-testing"],
            test: ["xcrun", "--sdk", "iphonesimulator", "xcodebuild", "-scheme", "App", "test-without-building"]
        ))
    }

    /// A flag's value that spells an action word is a value, not an action.
    @Test func anActionWordAsAValueStays() {
        let command = ["xcodebuild", "test", "-scheme", "test", "-configuration", "build"]
        #expect(TestSplit.plan(command, environment: [:]) == .split(
            build: ["xcodebuild", "-scheme", "test", "-configuration", "build", "build-for-testing"],
            test: ["xcodebuild", "-scheme", "test", "-configuration", "build", "test-without-building"]
        ))
    }

    @Test(arguments: [
        ["xcodebuild", "test-without-building", "-scheme", "App"],
        ["xcodebuild", "-xctestrun", "A.xctestrun", "test-without-building", "-destination", "platform=macOS"],
        ["xcrun", "xcodebuild", "test-without-building", "-scheme", "App"],
    ])
    func aPrebuiltRunGoesToTheTestsPool(command: [String]) {
        #expect(TestSplit.plan(command, environment: [:]) == .testsPool)
    }

    @Test(arguments: [
        ["xcodebuild", "build", "-scheme", "App"],
        ["xcodebuild", "build-for-testing", "-scheme", "App"],
        ["xcodebuild", "archive", "test", "-scheme", "App"],
        ["xcodebuild", "test", "test-without-building", "-scheme", "App"],
        ["xcodebuild", "clean", "test-without-building", "-scheme", "App"],
        ["xcodebuild", "build-for-testing", "test-without-building", "-scheme", "App"],
        ["xcodebuild", "test", "-showTestPlans", "-scheme", "App"],
        ["xcodebuild", "test", "-enumerate-tests", "-scheme", "App"],
        ["xcodebuild", "test-without-building", "-enumerate-tests", "-scheme", "App"],
        ["xcodebuild", "test", "-xctestrun", "A.xctestrun"],
        ["swift", "test"],
        ["xcrun", "swift", "test"],
        ["ls", "test"],
    ])
    func leavesAlone(command: [String]) {
        #expect(TestSplit.plan(command, environment: [:]) == nil)
    }

    @Test(arguments: [
        ["XCSLOT_TEST_SPLIT": "0"], ["XCSLOT_DISABLE": "1"], ["XCSLOT_TICKET": "xcode:3"], ["XCSLOT_HELD": "xcode"],
    ])
    func theEnvironmentOptsOut(environment: [String: String]) {
        #expect(TestSplit.plan(["xcodebuild", "test", "-scheme", "App"], environment: environment) == nil)
        #expect(TestSplit.plan(["xcodebuild", "test-without-building", "-scheme", "App"], environment: environment) == nil)
    }

    @Test(arguments: [["XCSLOT_TEST_SPLIT": "1"], ["XCSLOT_TEST_SPLIT": ""], ["XCSLOT_TICKET": ""]])
    func otherValuesDoNot(environment: [String: String]) {
        #expect(TestSplit.plan(["xcodebuild", "test", "-scheme", "App"], environment: environment) != nil)
    }
}
