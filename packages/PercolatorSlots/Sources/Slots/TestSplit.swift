import Foundation

/// The `xcodebuild` shim's split of a test run (#1011): its build under pool `xcode`, its tests (mostly waiting on a
/// simulator, the app or the screen) under pool `tests`, which holds no build budget. The I/O is
/// `Sources/xcslot/TestSplitCommand.swift`.
public enum TestSplit {
    /// `0` opts a run out.
    public static let optOutVariable = "XCSLOT_TEST_SPLIT"

    public enum Plan: Equatable, Sendable {
        /// `build-for-testing`, then `test-without-building`: whole commands, the tool (or `xcrun …`) first.
        case split(build: [String], test: [String])
        /// Already built: the command as it is, under pool `tests`.
        case testsPool
    }

    /// nil = not a test run the shim splits: queue it as any other build.
    public static func plan(_ command: [String], environment: [String: String]) -> Plan? {
        guard let build = BuildCommand.parse(command), build.tool == .xcodebuild,
              !build.arguments.contains(where: ShimPlan.xcodebuildInfoFlags.contains), !build.arguments.contains("-enumerate-tests"),
              environment["XCSLOT_DISABLE"] != "1", environment[optOutVariable] != "0",
              // Inside a slot the caller has decided where the run goes (and a second ticket would nest).
              (environment["XCSLOT_TICKET"] ?? "").isEmpty, (environment["XCSLOT_HELD"] ?? "").isEmpty else { return nil }
        let actions = Set(VMRoute.actions(build.arguments))
        if actions == ["test-without-building"] { return .testsPool }
        // `-xctestrun` reads built products: a `test` over one has nothing to build.
        guard actions.contains("test"), actions.isSubset(of: ["test", "build", "build-for-testing", "clean"]),
              !build.arguments.contains("-xctestrun") else { return nil }
        let tool = Array(command[0...build.index])
        let split = TestArgs.split(build.arguments)
        // `build` (the whole scheme) beside `build-for-testing` (what the tests need).
        var buildArguments = VMRoute.localBuildArguments(split.build)
        if actions.contains("build") { buildArguments.insert("build", at: buildArguments.count - 1) }
        return .split(
            build: tool + buildArguments,
            test: tool + withoutActions(build.arguments, dropping: ["test", "build", "build-for-testing", "clean"])
                + ["test-without-building"]
        )
    }

    /// `arguments` without the action words in `dropping` (a flag's value never is one).
    private static func withoutActions(_ arguments: [String], dropping: Set<String>) -> [String] {
        var kept: [String] = []
        var isValue = false
        for argument in arguments {
            if !isValue, dropping.contains(argument) { continue }
            kept.append(argument)
            isValue = !isValue && ShimLabel.xcodebuildValueFlags.contains(argument)
        }
        return kept
    }
}
