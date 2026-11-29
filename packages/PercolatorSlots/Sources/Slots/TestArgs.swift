/// An `xcodebuild` argument list split into what only the test step takes and the rest (`TestSplit`, `vm test`, VM
/// routing): a new test-only `xcodebuild` option goes in these lists.
public struct TestArgs: Equatable, Sendable {
    /// Build settings, `-configuration`, `-derivedDataPath`, `-quiet`, `-testPlan`, actions, ….
    public var build: [String]
    /// Test selection, result bundle, iterations, retries, parallelism, time allowances, test configurations.
    public var test: [String]

    public init(build: [String] = [], test: [String] = []) {
        self.build = build
        self.test = test
    }

    /// Test-only options that take a value as the next argument.
    static let valued: Set<String> = [
        "-only-testing", "-skip-testing", "-resultBundlePath", "-resultBundleVersion", "-test-iterations",
        "-test-timeouts-enabled", "-default-test-execution-time-allowance", "-maximum-test-execution-time-allowance",
        "-parallel-testing-enabled", "-parallel-testing-worker-count", "-maximum-parallel-testing-workers",
        "-maximum-concurrent-test-device-destinations", "-maximum-concurrent-test-simulator-destinations",
        "-only-test-configuration", "-skip-test-configuration", "-testLanguage", "-testRegion", "-test-repetition-relaunch-enabled",
        "-collect-test-diagnostics",
    ]
    /// Test-only flags without a value.
    static let flags: Set<String> = ["-retry-tests-on-failure", "-run-tests-until-failure"]

    public static func split(_ arguments: [String]) -> TestArgs {
        var split = TestArgs()
        var rest = arguments[...]
        while let argument = rest.popFirst() {
            if argument.hasPrefix("-only-testing:") || argument.hasPrefix("-skip-testing:") || flags.contains(argument) {
                split.test.append(argument)
            } else if valued.contains(argument) {
                split.test.append(argument)
                if let value = rest.popFirst() { split.test.append(value) }
            } else {
                split.build.append(argument)
            }
        }
        return split
    }
}
