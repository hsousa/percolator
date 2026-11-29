import Foundation

/// Pure decisions of the `xcodebuild` shim's VM routing (ADR 0029): which runs, which side each test runs on, the
/// merged exit. The I/O is `Sources/xcslot/VMRouteCommand.swift`.
public enum VMRoute {
    /// `0` opts a run out.
    public static let optOutVariable = "XCSLOT_VM"

    private static let testActions: Set<String> = ["test", "test-without-building"]
    /// Prints the tests instead of running them: nothing to split.
    private static let enumerationFlag = "-enumerate-tests"
    private static let companionActions: Set<String> = ["build", "clean", "build-for-testing"]

    /// Flags the run over an `.xctestrun` rejects or ignores; it takes everything else.
    private static let buildOnlyFlags: Set<String> = [
        "-scheme", "-project", "-workspace", "-target", "-sdk", "-testPlan", "-configuration", "-xctestrun",
        "-testProductsPath", "-clonedSourcePackagesDirPath", "-xcconfig", "-jobs",
    ]

    /// Each side's test-only arguments (without `-resultBundlePath`); nil = nothing selected there.
    public struct Sides: Equatable, Sendable {
        public var host: [String]?
        public var vm: [String]?

        public init(host: [String]? = nil, vm: [String]? = nil) {
            self.host = host
            self.vm = vm
        }
    }

    /// A Mac (or destination-less) `test` / `test-without-building` of a top-level run that hasn't opted out.
    public static func isCandidate(_ command: [String], environment: [String: String]) -> Bool {
        guard let build = BuildCommand.parse(command), build.tool == .xcodebuild,
              !build.arguments.contains(where: ShimPlan.xcodebuildInfoFlags.contains), !build.arguments.contains(enumerationFlag),
              // `XCSLOT_VM=0` still routes: no VM, so the screen guard and pool `screen` apply (`VMRouteCommand`).
              environment["XCSLOT_DISABLE"] != "1",
              // Inside a slot, the caller has decided where the run goes (and a second ticket would nest).
              (environment["XCSLOT_TICKET"] ?? "").isEmpty, (environment["XCSLOT_HELD"] ?? "").isEmpty else { return false }
        let actions = actions(build.arguments)
        let tests = Set(actions).intersection(testActions)
        // `test-without-building` reads built products: with `clean` or a build beside it, ours would skip those.
        let allowed = tests == ["test"] ? companionActions : []
        guard tests.count == 1, Set(actions).subtracting(tests).isSubset(of: allowed) else { return false }
        let destinations = values("-destination", in: build.arguments)
        if destinations.isEmpty {
            return values("-sdk", in: build.arguments).last.map { URL(fileURLWithPath: $0).lastPathComponent.lowercased()
                .hasPrefix("macosx") } ?? true
        }
        return destinations.allSatisfy { $0.split(separator: ",").contains("platform=macOS") }
    }

    /// `.percolator.json` says `"uiTests": {"vm": false}`; a missing or bad file doesn't.
    /// A Mac UI test run's cap, VM or this screen (a full suite passes the 60 min default); `XCSLOT_MAX_RUN` overrides.
    public static let uiTestRun = Duration.seconds(3 * 3600)

    /// `--max-run` for a routed run here: pool `screen` (UI tests) gets `uiTestRun`, the rest the default.
    public static func hostRunCap(pool: String, environment: [String: String]) -> [String] {
        guard pool == "screen" else { return [] }
        let cap = environment["XCSLOT_MAX_RUN"].flatMap(CLIParse.duration) ?? uiTestRun
        return ["--max-run", "\(cap.components.seconds)"]
    }

    public static func optedOut(_ data: Data?) -> Bool {
        uiTestsFlag("vm", in: data) == false
    }

    /// `0` refuses UI tests on this screen when there is no VM, `1` allows them (the daemon sets it per launch).
    public static let screenVariable = "XCSLOT_UI_SCREEN"

    /// Whether a UI side without a VM may run on this screen (#1011): `XCSLOT_UI_SCREEN` (`0` no, `1` yes), else
    /// `.percolator.json` `"uiTests": {"screen": false}` says no; anything else yes.
    public static func screenAllowed(environment: [String: String], project: Data?) -> Bool {
        switch environment[screenVariable] {
        case "0": false
        case "1": true
        default: uiTestsFlag("screen", in: project) != false
        }
    }

    /// The refusal when the screen is off limits and no VM can run the UI side.
    public static let screenRefused = "xcslot: no VM for Mac UI tests and this screen is off limits (\(screenVariable)=0 or "
        + "\".percolator.json\" uiTests.screen false): nothing ran; set up the VM image (xcslot vm image create, or "
        + "Percolator Settings), or skip the UI targets"

    /// A boolean under `uiTests` (JSON5, as the daemon reads the file); nil when missing, not a boolean, or unreadable.
    private static func uiTestsFlag(_ key: String, in data: Data?) -> Bool? {
        guard let data, let json = (try? JSONSerialization.jsonObject(with: data, options: .json5Allowed)) as? [String: Any],
              let flag = (json["uiTests"] as? [String: Any])?[key] as? NSNumber,
              // `0` is a number, not `false`.
              CFGetTypeID(flag) == CFBooleanGetTypeID() else { return nil }
        return flag.boolValue
    }

    /// An `.xctestrun` in a products folder; `scheme` = the one its metadata names.
    public struct TestRunFile: Equatable, Sendable {
        public var name: String
        public var modified: Date
        public var scheme: String?

        public init(name: String, modified: Date, scheme: String?) {
            self.name = name
            self.modified = modified
            self.scheme = scheme
        }
    }

    /// The newest Mac `.xctestrun` of `scheme` (and `plan`); nil when there is none, or when they differ in more than
    /// their SDK (several plans, or a scheme whose name starts with ours).
    public static func schemeTestRun(_ files: [TestRunFile], scheme: String, plan: String?) -> String? {
        let stem = plan.map { "\(scheme)_\($0)" }
        let found = files.compactMap { file -> (stem: String, file: TestRunFile)? in
            guard file.name.hasSuffix(".xctestrun"), file.name.hasPrefix("\(scheme)_"), file.scheme.map({ $0 == scheme }) ?? true,
                  let platform = file.name.range(of: "_macosx", options: .backwards) else { return nil }
            let own = String(file.name[..<platform.lowerBound])
            return stem.map({ $0 == own }) ?? true ? (own, file) : nil
        }
        guard Set(found.map(\.stem)).count == 1 else { return nil }
        return found.max { $0.file.modified < $1.file.modified }?.file.name
    }

    /// Whether the project's UI targets make this run worth building for: some is selected, and without a destination
    /// every selected one is known to build for macOS.
    public static func worthRouting(_ targets: [XcodeProjectScan.UITarget], arguments: [String]) -> Bool {
        let filters = Filters(arguments)
        let selected = targets.filter { filters.selects($0.name) }
        guard !selected.isEmpty else { return false }
        return !values("-destination", in: arguments).isEmpty || selected.allSatisfy(\.isMac)
    }

    public static func split(_ testArguments: [String], targets: [XCTestRun.Target]) -> Sides {
        let filters = Filters(testArguments)
        let ui = Set(targets.filter(\.isUI).map(\.name))
        func skips(ui isUI: Bool) -> [String] {
            filters.skip.filter { ui.contains(target($0)) == isUI }.map { "-skip-testing:\($0)" }
        }
        var sides = Sides()
        if filters.only.isEmpty {
            let selectedUI = targets.filter { $0.isUI && filters.selects($0.name) }.map(\.name)
            if !selectedUI.isEmpty {
                // A whole-target skip of an unselected target changes nothing in the VM.
                sides.vm = selectedUI.map { "-only-testing:\($0)" }
                    + filters.skip.filter { $0.contains("/") && ui.contains(target($0)) }.map { "-skip-testing:\($0)" }
                    + filters.rest
            }
            if targets.contains(where: { !$0.isUI && filters.selects($0.name) }) {
                sides.host = ui.sorted().map { "-skip-testing:\($0)" } + skips(ui: false) + filters.rest
            }
        } else {
            // A name the test run doesn't have goes to the host, which reports it as `xcodebuild` would.
            let only = filters.only.filter { !filters.skip.contains(target($0)) }
            for isUI in [true, false] {
                let entries = only.filter { ui.contains(target($0)) == isUI }
                guard !entries.isEmpty else { continue }
                let partial = skips(ui: isUI).filter { $0.contains("/") || !isUI }
                let arguments = entries.map { "-only-testing:\($0)" } + partial + filters.rest
                if isUI { sides.vm = arguments } else { sides.host = arguments }
            }
        }
        return sides
    }

    /// Without a VM the products stay on this Mac: the caller's own build settings, as `build-for-testing`.
    public static func localBuildArguments(_ build: [String]) -> [String] {
        var arguments: [String] = []
        var isValue = false
        for argument in build {
            if !isValue, testActions.union(["build", "build-for-testing"]).contains(argument) { continue }
            arguments.append(argument)
            isValue = !isValue && ShimLabel.xcodebuildValueFlags.contains(argument)
        }
        return arguments + ["build-for-testing"]
    }

    /// The host side's `xcodebuild` arguments over a built `.xctestrun`.
    public static func hostTestArguments(_ build: [String], xctestrun: String, side: [String]) -> [String] {
        var kept: [String] = []
        var cursor = build[...]
        while let argument = cursor.popFirst() {
            if ShimLabel.xcodebuildValueFlags.contains(argument) {
                let value = cursor.popFirst()
                if !buildOnlyFlags.contains(argument) { kept += [argument] + (value.map { [$0] } ?? []) }
            } else if !isAction(argument), argument.hasPrefix("-") || !argument.contains("=") {
                kept.append(argument)
            }
        }
        // Without one, a Mac with several would pick for us.
        if !kept.contains("-destination") { kept = ["-destination", "platform=macOS"] + kept }
        return ["test-without-building", "-xctestrun", xctestrun] + kept + side
    }

    /// 124 (watchdog) over 75 (gave up) over any other failure (the host's first).
    public static func mergedStatus(host: Int32?, vm: Int32?) -> Int32 {
        let statuses = [host, vm].compactMap { $0 }
        return statuses.first { $0 == 124 } ?? statuses.first { $0 == 75 } ?? statuses.first { $0 != 0 } ?? 0
    }

    /// The action words of `xcodebuild`'s arguments (a flag's value never is one).
    public static func actions(_ arguments: [String]) -> [String] {
        var actions: [String] = []
        var cursor = arguments[...]
        while let argument = cursor.popFirst() {
            if ShimLabel.xcodebuildValueFlags.contains(argument) {
                _ = cursor.popFirst()
            } else if isAction(argument) {
                actions.append(argument)
            }
        }
        return actions
    }

    /// The values given to `flag` as its next argument.
    public static func values(_ flag: String, in arguments: [String]) -> [String] {
        arguments.indices.dropLast().filter { arguments[$0] == flag }.map { arguments[$0 + 1] }
    }

    private static func isAction(_ argument: String) -> Bool {
        ShimPlan.heavyActions.contains(argument) || ShimPlan.cheapActions.contains(argument)
    }

    private static func target(_ identifier: String) -> String {
        String(identifier.prefix { $0 != "/" })
    }

    /// `-only-testing` / `-skip-testing` in either form; `rest` is everything else but `-resultBundlePath`.
    private struct Filters {
        var only: [String] = []
        var skip: [String] = []
        var rest: [String] = []

        init(_ arguments: [String]) {
            var cursor = arguments[...]
            while let argument = cursor.popFirst() {
                let parts = argument.split(separator: ":", maxSplits: 1).map(String.init)
                switch parts.first {
                case "-only-testing": if let value = parts.count > 1 ? parts[1] : cursor.popFirst() { only.append(value) }
                case "-skip-testing": if let value = parts.count > 1 ? parts[1] : cursor.popFirst() { skip.append(value) }
                case "-resultBundlePath": _ = cursor.popFirst()
                default: rest.append(argument)
                }
            }
        }

        /// Whether any of the target's tests may run.
        func selects(_ name: String) -> Bool {
            !skip.contains(name) && (only.isEmpty || only.contains { VMRoute.target($0) == name })
        }
    }
}
