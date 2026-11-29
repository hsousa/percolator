import Darwin
import Foundation
import Slots

/// The `xcodebuild` shim's VM routing (ADR 0029): builds a Mac test run's products, runs its UI bundles in the VM (on
/// this screen without one) and the rest here, both at once. Decisions: `VMRoute`.
struct VMRouteCommand {
    /// argv with the real tool (or `xcrun`) first.
    let command: [String]
    let environment: [String: String]
    let dispositions: SignalDispositions

    private static let mergeTimeout = 600

    /// What every step needs of the run being routed.
    private struct Context {
        var build: BuildCommand
        var arguments: TestArgs
        var directory: URL
        var root: String
        var git: Bool
        var xcslot: String
        /// The tool as the caller named it: `xcodebuild`, or `xcrun …options xcodebuild`.
        var tool: [String]
        var label: String
        var result: String?
        /// A UI side without a VM may use this screen (`VMRoute.screenAllowed`).
        var screen: Bool
        /// `XCSLOT_VM=0` or `.percolator.json` `uiTests.vm: false`: run as if there were no VM.
        var vmOff: Bool
    }

    /// Built products and where each side finds them.
    private struct Products {
        var xctestrun: String
        var targets: [XCTestRun.Target]
        /// nil = no VM: everything runs here.
        var vm: VMHost.Tools?
        /// No VM only for lack of Tart or the image.
        var needsSetup: Bool
        var snapshot: String?
    }

    /// The run's exit status; nil = not routed: run it as it is.
    func execute() -> Int32? {
        guard let build = BuildCommand.parse(command), let xcslot = ShimsCommand.runningExecutable() else { return nil }
        let directory = Paths.currentDirectory
        let arguments = TestArgs.split(build.arguments)
        let (root, git) = VMHost.checkout(directory: directory, arguments: arguments.build)
        let project = FileManager.default.contents(atPath: "\(root)/.percolator.json")
        let result = VMPlan.value(of: "-resultBundlePath", in: arguments.test).map { VMHost.absolute($0, in: directory) }
        // `xcodebuild` refuses it better than we would.
        if let result, FileManager.default.fileExists(atPath: result) { return nil }
        let context = Context(
            build: build, arguments: arguments, directory: directory, root: root, git: git, xcslot: xcslot,
            tool: Array(command[0...build.index]),
            label: ShimLabel.make(command: command, directory: directory.path, root: root) ?? "xcodebuild", result: result,
            screen: VMRoute.screenAllowed(environment: environment, project: project),
            vmOff: environment[VMRoute.optOutVariable] == "0" || VMRoute.optedOut(project)
        )
        let prebuilt = VMRoute.actions(build.arguments).contains("test-without-building")
        if prebuilt, let named = VMPlan.value(of: "-xctestrun", in: arguments.build) {
            return runPrebuilt(VMHost.absolute(named, in: directory), context)
        }
        guard let container = container(context), var uiTargets = uiTargets(of: container) else { return nil }
        // Without a build, the test run itself says the platform.
        if prebuilt { uiTargets = uiTargets.map { .init(name: $0.name, isMac: true) } }
        guard VMRoute.worthRouting(uiTargets, arguments: build.arguments) else { return nil }
        if prebuilt { return runSchemeTestRun(container: container, context) }
        return buildAndRun(container: container, context)
    }

    // MARK: - The three ways in

    private func runPrebuilt(_ path: String, _ context: Context) -> Int32? {
        let xctestrun = VMHost.canonical(path)
        guard let targets = readTargets(xctestrun), targets.contains(where: \.isUI), allMac(targets),
              worthSplitting(targets, context) else { return nil }
        let vm = virtualMachine(context, products: URL(fileURLWithPath: xctestrun).deletingLastPathComponent().path)
        return runSides(Products(xctestrun: xctestrun, targets: targets, vm: vm.tools, needsSetup: vm.needsSetup), context)
    }

    /// `test-without-building -scheme S`: the scheme's test run where this run would look (`VMRoute.schemeTestRun`).
    private func runSchemeTestRun(container: String, _ context: Context) -> Int32? {
        guard let scheme = VMPlan.value(of: "-scheme", in: context.arguments.build) else { return nil }
        let products = "\(derivedData(context) ?? defaultDerivedData(container))/Build/Products"
        let plan = VMPlan.value(of: "-testPlan", in: context.arguments.build)
        let files = VMTestCommand.files(in: products).map { file in
            VMRoute.TestRunFile(
                name: file.name, modified: file.modified,
                scheme: FileManager.default.contents(atPath: "\(products)/\(file.name)").flatMap(XCTestRun.scheme)
            )
        }
        guard let name = VMRoute.schemeTestRun(files, scheme: scheme, plan: plan) else {
            return skip("no .xctestrun of \(scheme) alone in \(products)")
        }
        let xctestrun = VMHost.canonical("\(products)/\(name)")
        guard let targets = readTargets(xctestrun), targets.contains(where: \.isUI), allMac(targets),
              worthSplitting(targets, context) else { return nil }
        let vm = virtualMachine(context, products: products)
        return runSides(Products(xctestrun: xctestrun, targets: targets, vm: vm.tools, needsSetup: vm.needsSetup), context)
    }

    /// `test`: `build-for-testing` first, ad-hoc signed into our own DerivedData when a VM will run it.
    private func buildAndRun(container: String, _ context: Context) -> Int32? {
        let given = derivedData(context)
        let vmDerived = given ?? "\(context.root)/\(VMPlan.directory)/DerivedData"
        let (vm, needsSetup) = virtualMachine(context, products: "\(vmDerived)/Build/Products")
        // Selected UI targets, no VM, no screen: refused before anything builds.
        if vm == nil, !context.screen { return refuseScreen(needsSetup: needsSetup) }
        let derived = vm != nil ? vmDerived : given ?? defaultDerivedData(container)
        let products = "\(derived)/Build/Products"
        let snapshot = vm.map { _ in VMSnapshot.prepare(root: context.root) }
        defer { snapshot.map(VMSnapshot.remove) }
        let started = Date()
        let status: Int32
        if let snapshot {
            status = VMTestCommand.hostBuild(
                context.tool + VMPlan.hostBuildArguments(context.arguments.build, derivedData: derived), derived: derived,
                snapshot: snapshot, xcslot: context.xcslot, directory: context.directory, root: context.root,
                environment: environment, dispositions: dispositions
            )
        } else {
            status = localBuild(derived: derived, context)
        }
        guard status == 0 else { return status }
        let choice = VMPlan.testRun(
            VMTestCommand.files(in: snapshot ?? products), scheme: VMPlan.value(of: "-scheme", in: context.arguments.build),
            plan: VMPlan.value(of: "-testPlan", in: context.arguments.build), since: started
        )
        guard case .found(let name) = choice else { return skip("cannot tell which .xctestrun in \(products) this run built") }
        // The snapshot's copy: nobody else rebuilds it while we read.
        guard let targets = readTargets("\(snapshot ?? products)/\(name)") else {
            // Built already: don't build it again.
            guard context.screen else {
                _ = skip("cannot read \(products)/\(name)")
                return refuseScreen(needsSetup: false)
            }
            _ = skip("cannot read \(products)/\(name); its tests run here, running on this screen")
            if needsSetup { markScreenRun() }
            return VMTestCommand.foreground(
                hostRun("\(products)/\(name)", side: context.arguments.test, pool: "screen", context),
                environment: environment, dispositions: dispositions
            )
        }
        guard allMac(targets) else { return nil }
        return runSides(
            Products(xctestrun: "\(products)/\(name)", targets: targets, vm: vm, needsSetup: needsSetup, snapshot: snapshot), context
        )
    }

    /// The caller's own build, as `build-for-testing`.
    private func localBuild(derived: String, _ context: Context) -> Int32 {
        let build = context.tool + VMRoute.localBuildArguments(context.arguments.build)
        let label = ShimLabel.make(command: build, directory: context.directory.path, root: context.root) ?? "xcodebuild"
        var child = environment
        child[BuildState.folderVariable] = derived
        return VMTestCommand.foreground(
            [context.xcslot, "run", "--pool", PoolConfig.xcodePool, "--weight", "auto:1", "--label", label, "--"] + build,
            environment: child, dispositions: dispositions
        )
    }

    // MARK: - Sides

    private func runSides(_ products: Products, _ context: Context) -> Int32? {
        let sides = VMRoute.split(context.arguments.test, targets: products.targets)
        guard sides.host != nil || sides.vm != nil else { return nil }
        if sides.vm != nil, products.vm == nil, !context.screen { return refuseScreen(needsSetup: products.needsSetup) }
        let scratch = FileManager.default.temporaryDirectory.appending(path: "xcslot-route-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: scratch) }
        // Two sides can't write one bundle.
        let two = sides.host != nil && sides.vm != nil
        if two { try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true) }
        func bundle(_ side: String) -> String? {
            context.result.map { two ? scratch.appending(path: "\(side).xcresult").path : $0 }
        }
        func local(_ side: [String], pool: String, result: String?) -> [String] {
            hostRun(products.xctestrun, side: side + (result.map { ["-resultBundlePath", $0] } ?? []), pool: pool, context)
        }

        var first: SideRun?, second: SideRun?
        if let ui = sides.vm {
            if let tools = products.vm {
                let count = Set(products.targets.filter(\.isUI).map(\.name)).filter { name in
                    ui.contains { $0 == "-only-testing:\(name)" || $0.hasPrefix("-only-testing:\(name)/") }
                }.count
                Console.error("xcslot: Mac UI tests → VM (\(count) UI targets)")
                let stage = VMStage.Options(
                    tart: tools.tart, image: tools.image, xcodeBuild: tools.xcodeBuild, root: context.root, git: context.git,
                    xctestrun: products.xctestrun, label: context.label, result: bundle("vm"), testArguments: ui
                )
                var child = environment
                child[VMSnapshot.variable] = products.snapshot
                first = SideRun(
                    command: VMTestCommand.seatCommand(stage, xcslot: context.xcslot, environment: environment), environment: child
                )
            } else {
                Console.error("xcslot: no VM for Mac UI tests, running on this screen (xcslot vm image create)")
                if products.needsSetup { markScreenRun() }
                first = SideRun(command: local(ui, pool: "screen", result: bundle("vm")), environment: environment)
            }
        }
        if let rest = sides.host {
            second = SideRun(command: local(rest, pool: "tests", result: bundle("host")), environment: environment)
        }

        guard let first, let second else {
            guard let only = first ?? second else { return nil }
            return VMTestCommand.foreground(only.command, environment: only.environment, dispositions: dispositions)
        }
        // With a VM the UI side streams and the other's output follows as one block (`xcsift` and people read one run at
        // a time). Without one they take turns: both would launch the app on this screen.
        let pair = SidePair(dispositions: dispositions)
        let outcome = products.vm != nil
            ? pair.run(live: first, held: second, scratch: scratch) : pair.takeTurns(live: first, held: second)
        if let signal = outcome.signal { return 128 + signal }
        if let result = context.result {
            merge([bundle("host"), bundle("vm")].compactMap { $0 }, into: result, preferred: outcome.held != 0 ? 0 : 1)
        }
        return VMRoute.mergedStatus(host: outcome.held, vm: outcome.live)
    }

    /// A queued `test-without-building` on this Mac.
    private func hostRun(_ xctestrun: String, side: [String], pool: String, _ context: Context) -> [String] {
        [context.xcslot, "run", "--pool", pool, "--label", "\(context.label) host"]
            + VMRoute.hostRunCap(pool: pool, environment: environment) + ["--"] + context.tool
            + VMRoute.hostTestArguments(context.arguments.build, xctestrun: xctestrun, side: side)
    }

    /// One bundle from both sides'; when that can't be done, a copy of one (`preferred`: its index, when there).
    private func merge(_ bundles: [String], into result: String, preferred: Int) {
        let manager = FileManager.default
        let written = bundles.filter { manager.fileExists(atPath: $0) }
        try? manager.createDirectory(
            at: URL(fileURLWithPath: result).deletingLastPathComponent(), withIntermediateDirectories: true
        )
        if written.count == 2 {
            let named = environment["XCSLOT_XCRUN"].flatMap { $0.isEmpty ? nil : $0 } ?? "/usr/bin/xcrun"
            let merged = SimCommand.run(
                named, ["xcresulttool", "merge"] + written + ["--output-path", result], timeout: Self.mergeTimeout
            )
            if merged.launchError == nil, merged.status == 0 { return }
            Console.error("xcslot: cannot merge the result bundles: \(merged.failureDetail)")
        }
        let kept = written.count == 2 ? written[preferred] : written.first
        guard let kept else { return }
        try? manager.removeItem(atPath: result)
        do {
            try manager.copyItem(atPath: kept, toPath: result)
            Console.error("xcslot: \(result) holds one side's results only")
        } catch {
            Console.error("xcslot: cannot write \(result): \(error.localizedDescription)")
        }
    }

    // MARK: - Reading

    /// Best effort: only the daemon's one-time notice depends on it.
    private func markScreenRun() {
        let root = SlotStore.defaultRoot(environment: environment)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? Data().write(to: root.appending(path: VMImagePlan.screenRunMarker), options: .atomic)
    }

    /// The VM tools, nil when this run can't use one (no tart or image, or a folder we never copy); `needsSetup`: only for
    /// lack of tart or the image.
    private func virtualMachine(_ context: Context, products: String) -> (tools: VMHost.Tools?, needsSetup: Bool) {
        if context.vmOff { return (nil, false) }
        let home = VMHost.canonical(environment["HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory())
        guard VMPlan.refusedCopyRoot(context.root, home: home) == nil, VMPlan.refusedCopyRoot(products, home: home) == nil else {
            return (nil, false)
        }
        switch VMHost.probe(environment) {
        case .success(let tools): return (tools, false)
        case .failure(let unavailable): return (nil, unavailable.needsSetup)
        }
    }

    private func derivedData(_ context: Context) -> String? {
        VMPlan.value(of: "-derivedDataPath", in: context.arguments.build).map { VMHost.absolute($0, in: context.directory) }
    }

    private func defaultDerivedData(_ container: String) -> String {
        let name = URL(fileURLWithPath: container).deletingPathExtension().lastPathComponent
        return "\(DerivedData.root(environment: environment))/\(name)-\(BuildState.derivedDataHash(container))"
    }

    /// The `-workspace` or `-project`, else the one in the current directory (a workspace first, as `xcodebuild`).
    private func container(_ context: Context) -> String? {
        let arguments = context.arguments.build
        if let named = VMPlan.value(of: "-workspace", in: arguments) ?? VMPlan.value(of: "-project", in: arguments) {
            return VMHost.absolute(named, in: context.directory)
        }
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: context.directory.path)) ?? []
        for suffix in [".xcworkspace", ".xcodeproj"] {
            let found = entries.filter { $0.hasSuffix(suffix) }
            if found.count == 1 { return VMHost.absolute(found[0], in: context.directory) }
        }
        return nil
    }

    /// The UI targets of the workspace's or project's files; nil (with a note) when one can't be read.
    private func uiTargets(of container: String) -> [XcodeProjectScan.UITarget]? {
        let manager = FileManager.default
        var projects = [container]
        if container.hasSuffix(".xcworkspace") {
            let data = "\(container)/contents.xcworkspacedata"
            guard let found = manager.contents(atPath: data).flatMap(XcodeProjectScan.workspaceProjects) else {
                return unreadable(data)
            }
            let folder = URL(fileURLWithPath: container).deletingLastPathComponent()
            projects = found.map { VMHost.absolute($0, in: folder.appending(path: "", directoryHint: .isDirectory)) }
        }
        var targets: [XcodeProjectScan.UITarget] = []
        for project in projects {
            let folder = URL(fileURLWithPath: project).deletingLastPathComponent().path
            let file = ["project.pbxproj", "project.xcproj"].map { "\(project)/\($0)" }.first(where: manager.fileExists)
            guard let file, let data = manager.contents(atPath: file),
                  let found = XcodeProjectScan.uiTargets(data, config: { relative in
                      try? String(contentsOfFile: (folder as NSString).appendingPathComponent(relative), encoding: .utf8)
                  }) else { return unreadable(file ?? project) }
            targets += found
        }
        return targets
    }

    private func unreadable(_ path: String) -> [XcodeProjectScan.UITarget]? {
        Console.error("xcslot: Mac UI test routing skipped: cannot read \(path)")
        return nil
    }

    /// Exit 1, nothing run (#1011). The daemon's one-time setup notice still learns a VM was missing.
    private func refuseScreen(needsSetup: Bool) -> Int32 {
        if needsSetup { markScreenRun() }
        Console.error(VMRoute.screenRefused)
        return 1
    }

    private func skip(_ why: String) -> Int32? {
        Console.error("xcslot: Mac UI test routing skipped: \(why)")
        return nil
    }

    private func readTargets(_ xctestrun: String) -> [XCTestRun.Target]? {
        FileManager.default.contents(atPath: xctestrun).flatMap(XCTestRun.targets)
    }

    private func allMac(_ targets: [XCTestRun.Target]) -> Bool { targets.allSatisfy { !$0.isUI || $0.isMac } }

    private func worthSplitting(_ targets: [XCTestRun.Target], _ context: Context) -> Bool {
        VMRoute.split(context.arguments.test, targets: targets).vm != nil
    }
}
