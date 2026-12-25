import Darwin
import Foundation
import Slots

/// `xcslot vm test <xcodebuild args>` (ADR 0029): checks the host, builds the tests here under an `xcode` ticket, then
/// becomes `xcslot run --pool vm -- xcslot vm stage …` (`VMStage`).
struct VMTestCommand {
    let arguments: [String]
    let environment: [String: String]
    let dispositions: SignalDispositions

    /// The test step's cap when `XCSLOT_MAX_RUN` says nothing, and its idle limit likewise (`XCSLOT_MAX_IDLE`).
    static let defaultTestRun = VMRoute.uiTestRun
    static let defaultTestIdle = Duration.seconds(30 * 60)

    func execute() -> Int32 {
        guard let xcslot = ShimsCommand.runningExecutable() else { return fail("setup", "cannot determine the path of the running executable") }
        let tools: VMHost.Tools
        switch VMHost.probe(environment) {
        case .success(let found): tools = found
        case .failure(let unavailable):
            Console.error("xcslot: vm unavailable: \(unavailable.why)")
            return ExitCode.failure
        }
        let directory = Paths.currentDirectory
        let split = TestArgs.split(arguments)
        let (root, git) = VMHost.checkout(directory: directory, arguments: split.build)
        let home = VMHost.canonical(environment["HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory())
        if let why = VMPlan.refusedCopyRoot(root, home: home) { return fail("copy", why) }
        let result = VMPlan.value(of: "-resultBundlePath", in: split.test).map { VMHost.absolute($0, in: directory) }
        if let result, FileManager.default.fileExists(atPath: result) { return fail("test", "-resultBundlePath \(result) already exists") }
        let label = ShimLabel.make(command: ["xcodebuild"] + arguments, directory: directory.path, root: root) ?? "xcodebuild"

        let xctestrun: String
        if let prebuilt = VMPlan.prebuiltTestRun(split.build) {
            xctestrun = VMHost.canonical(VMHost.absolute(prebuilt, in: directory))
            guard FileManager.default.fileExists(atPath: xctestrun) else { return fail("build", "no file at -xctestrun \(xctestrun)") }
            if let why = VMPlan.refusedCopyRoot(URL(fileURLWithPath: xctestrun).deletingLastPathComponent().path, home: home) {
                return fail("copy", why)
            }
            unsetenv(VMSnapshot.variable)
        } else {
            let derived = VMPlan.value(of: "-derivedDataPath", in: split.build).map { VMHost.absolute($0, in: directory) }
                ?? "\(root)/\(VMPlan.directory)/DerivedData"
            let products = "\(derived)/Build/Products"
            if let why = VMPlan.refusedCopyRoot(products, home: home) { return fail("copy", why) }
            let snapshot = VMSnapshot.prepare(root: root)
            let command = [tools.xcodebuild] + VMPlan.hostBuildArguments(split.build, derivedData: derived)
            let started = Date()
            let status = Self.hostBuild(
                command, derived: derived, snapshot: snapshot, xcslot: xcslot, directory: directory, root: root,
                environment: environment, dispositions: dispositions
            )
            guard status == 0 else {
                VMSnapshot.remove(snapshot)
                Console.error("xcslot: vm build failed: the host build exited \(status)")
                return status
            }
            switch VMPlan.testRun(
                Self.files(in: snapshot), scheme: VMPlan.value(of: "-scheme", in: split.build),
                plan: VMPlan.value(of: "-testPlan", in: split.build), since: started
            ) {
            case .found(let name): xctestrun = "\(products)/\(name)"
            case .missing:
                VMSnapshot.remove(snapshot)
                return fail("build", "no .xctestrun in \(products) after the host build")
            case .ambiguous(let names):
                VMSnapshot.remove(snapshot)
                return fail("build", "several .xctestrun files (\(names.joined(separator: ", "))): pick one with -testPlan")
            }
        }

        // A seat the caller already holds is shared with its other runs: not a name of our own.
        if Nesting.decide(pool: PoolConfig.vmPool, environment: environment) == .passthrough { unsetenv("XCSLOT_TICKET") }
        let stage = VMStage.Options(
            tart: tools.tart, image: tools.image, xcodeBuild: tools.xcodeBuild, root: root, git: git, xctestrun: xctestrun, label: label,
            result: result, testArguments: split.test
        )
        return ChildProcess.exec(
            Self.seatCommand(stage, xcslot: xcslot, environment: environment), mask: dispositions.inheritedMask
        )
    }

    /// `xcslot run --pool vm -- xcslot vm stage …`.
    static func seatCommand(_ stage: VMStage.Options, xcslot: String, environment: [String: String]) -> [String] {
        // The seat's ticket: silent while its steps wait for slots of their own, so no idle watchdog; its cap leaves the
        // test step, which sees the guest's output, to fire first.
        let testRun = limit("XCSLOT_MAX_RUN", defaultTestRun, environment)
        let wait = limit("XCSLOT_MAX_WAIT", CLIParse.defaultMaxWait, environment)
        let cap = testRun == .zero ? .zero : wait + testRun + .seconds(900)
        return [xcslot, "run", "--pool", PoolConfig.vmPool, "--label", "vm \(stage.label)", "--max-idle", "0",
                "--max-run", "\(cap.components.seconds)", "--", xcslot, "vm", "stage"] + stage.arguments
    }

    static func limit(_ key: String, _ fallback: Duration, _ environment: [String: String]) -> Duration {
        environment[key].flatMap(CLIParse.duration) ?? fallback
    }

    /// `xcslot run` on the host build (`VMBuild`, which keeps the products while the ticket holds the build folder). The
    /// snapshot's path goes by variable: the command stays the same on a retry (#1008).
    static func hostBuild(
        _ command: [String], derived: String, snapshot: String, xcslot: String, directory: URL, root: String,
        environment: [String: String], dispositions: SignalDispositions
    ) -> Int32 {
        let label = ShimLabel.make(command: command, directory: directory.path, root: root) ?? "xcodebuild"
        let run = [xcslot, "run", "--pool", PoolConfig.xcodePool, "--weight", "auto:1", "--label", label, "--",
                   xcslot, "vm", "build", "--derived", derived, "--"] + command
        setenv(VMSnapshot.variable, snapshot, 1)
        var child = environment
        child[VMSnapshot.variable] = snapshot
        child[BuildState.folderVariable] = derived
        return foreground(run, environment: child, dispositions: dispositions)
    }

    /// Runs `command` to its end as our one child: signals relayed to it, the terminal handed over.
    static func foreground(_ command: [String], environment: [String: String], dispositions: SignalDispositions) -> Int32 {
        let outcome = supervised(command, environment: environment, dispositions: dispositions)
        if let sig = outcome.cooperativeSignal { ChildProcess.propagateTerminalSignal(sig) }
        return outcome.status
    }

    /// `foreground` whose caller propagates the terminal signal itself, after its cleanup.
    static func supervised(
        _ command: [String], environment: [String: String], dispositions: SignalDispositions
    ) -> ChildProcess.Outcome {
        let terminal = Terminal.open()
        let suspended = isatty(0) == 1 && terminal?.isForeground == true
        let relay = SignalRelay(waiting: nil, signals: dispositions.active)
        let pid: pid_t
        do {
            pid = try relay.start { () throws(ChildProcess.SpawnError) -> pid_t in
                try ChildProcess.spawn(
                    command, environment: environment, defaults: relay.signals, mask: dispositions.inheritedMask,
                    inherit: dispositions.openStandardFds, suspended: suspended
                )
            }
        } catch {
            relay.uninstall()
            Console.error(error.message)
            return ChildProcess.Outcome(status: error.exitCode)
        }
        let outcome = ChildProcess.supervise(pid, terminal: terminal, suspended: suspended) { relay.finish() }
        relay.uninstall()
        return outcome
    }

    static func files(in folder: String) -> [(name: String, modified: Date)] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).map { name in
            let date = (try? FileManager.default.attributesOfItem(atPath: "\(folder)/\(name)"))?[.modificationDate] as? Date
            return (name, date ?? .distantPast)
        }
    }

    private func fail(_ step: String, _ why: String) -> Int32 {
        Console.error("xcslot: vm \(step) failed: \(why)")
        return ExitCode.failure
    }
}
