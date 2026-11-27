import Foundation
import Slots

/// `xcslot vm image stage` (hidden): holds the VM seat while it builds the image under a temporary name: pull, clone,
/// delete the pulled copy, configure, boot (`VMBoot`, under an `xcode` ticket), install the tools, check the guest, stop,
/// rename. Any failure or signal deletes the temporary clone.
struct VMImageStage {
    struct Options: Equatable {
        var tart: String
        var build: String
        var source: String
        var cpu: Int
        var memory: Int
        var update: Bool

        var arguments: [String] {
            ["--tart", tart, "--build", build, "--source", source, "--cpu", "\(cpu)", "--memory", "\(memory)"]
                + (update ? ["--update"] : [])
        }

        static func parse(_ arguments: [String]) -> Options? {
            var values: [String: String] = [:], update = false
            var rest = arguments[...]
            while let argument = rest.popFirst() {
                if argument == "--update" { update = true } else { values[argument] = rest.popFirst() }
            }
            guard let tart = values["--tart"], let build = values["--build"], VMImagePlan.isBuild(build),
                  let source = values["--source"], let cpu = values["--cpu"].flatMap(Int.init),
                  let memory = values["--memory"].flatMap(Int.init) else { return nil }
            return Options(tart: tart, build: build, source: source, cpu: cpu, memory: memory, update: update)
        }
    }

    /// A step that failed: its name for the `xcslot: vm image <step> failed:` line, and the exit status.
    private struct Failure: Error {
        var step: String
        var why: String
        var status: Int32 = ExitCode.failure
    }

    private static let installScript = #"eval "$(/opt/homebrew/bin/brew shellenv)" && brew install xcsift"#

    let options: Options
    let environment: [String: String]
    let xcslot: String
    private let steps: VMSteps
    private var name: String { VMImagePlan.name(build: options.build) }
    private var temporary: String { VMImagePlan.temporaryName(build: options.build) }
    private var images: VMImages { VMImages(tart: options.tart) }

    static func execute(_ arguments: [String], environment: [String: String], dispositions: SignalDispositions) -> Int32 {
        guard let options = Options.parse(arguments), let xcslot = ShimsCommand.runningExecutable() else {
            Console.error("xcslot: vm image stage: run it as `xcslot vm image create`")
            return ExitCode.usage
        }
        let steps = VMSteps(environment: environment, dispositions: dispositions)
        return VMImageStage(options: options, environment: environment, xcslot: xcslot, steps: steps).run()
    }

    private func run() -> Int32 {
        let root = SlotStore.defaultRoot(environment: environment)
        do {
            try create(root)
        } catch {
            if let signal = steps.interrupted { return 128 + signal }
            Console.error("xcslot: vm image \(error.step) failed: \(error.why)")
            return error.status
        }
        if let signal = steps.interrupted { return 128 + signal }
        return options.update ? images.prune(currentBuild: options.build, root: root, interrupted: { steps.interrupted }) : ExitCode.ok
    }

    private func create(_ root: URL) throws(Failure) {
        // Built while we waited for the seat: no lock needed, and a run using it holds the lock.
        if try exists() { return progress("\(name) already exists") }
        let lock: VMImageLock?
        do { lock = try VMImageLock.acquire(root: root, image: name, shared: false) } catch {
            throw Failure(step: "setup", why: "\(error)")
        }
        guard let lock else { throw Failure(step: "setup", why: "\(name) is being built or is in use") }
        defer { lock.release() }
        // Again: built between the check and the lock (an unqueued run).
        if try exists() { return progress("\(name) already exists") }

        let scratch = FileManager.default.temporaryDirectory.appending(path: "xcslot-vm-image-\(UUID().uuidString)")
        do {
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            throw Failure(step: "setup", why: error.localizedDescription)
        }
        defer { try? FileManager.default.removeItem(at: scratch) }
        let pidFile = scratch.appending(path: "pid")
        var cloned = false
        var renamed = false
        defer {
            if cloned, !renamed {
                // A second Ctrl-C never leaves the clone behind.
                steps.cleanUp()
                VMBoot.stop(tart: options.tart, clone: temporary, pidFile: pidFile)
                if !images.delete(temporary) { progress("could not delete \(temporary): delete it with `tart delete \(temporary)`") }
            }
        }

        // A killed build's leftover, maybe still running. We hold the image's lock: nobody else is on it.
        if try entries().contains(where: { $0.source == "local" && $0.name == temporary }), !images.delete(temporary) {
            VMBoot.stop(tart: options.tart, clone: temporary, pidFile: pidFile)
            guard images.delete(temporary) else { throw Failure(step: "setup", why: "cannot delete the leftover \(temporary)") }
        }
        // After the leftover is gone: it may be what fills the disk.
        if let why = VMImagePlan.spaceShortfall(free: freeBytes()) { throw Failure(step: "space", why: why) }
        let before = try entries()
        progress("pulling \(options.source) (about 60 GB)")
        try step("pull", [options.tart, "pull", options.source])
        // Kept on disk: a retry of a failed clone can no longer tell which digest rows the download added.
        let record = root.appending(path: "vm-images/\(name).pulled")
        let earlier = (try? String(contentsOf: record, encoding: .utf8))?.split(separator: "\n").map(String.init) ?? []
        let added = VMImagePlan.pulledRows(ref: options.source, before: before, after: try entries())
        let pulled = added + earlier.filter { !added.contains($0) }
        try? Data(pulled.joined(separator: "\n").utf8).write(to: record)
        progress("cloning it as \(temporary)")
        cloned = true
        try step("clone", [options.tart, "clone", options.source, temporary])
        let present = Set(try entries().filter { $0.source != "local" }.map(\.name))
        for row in pulled where present.contains(row) {
            // Deleting the ref may take its digest row along.
            if !images.delete(row), (images.entries() ?? []).contains(where: { $0.name == row }) {
                progress("could not delete the pulled copy \(row): delete it with `tart delete \(row)`")
            }
        }
        try? FileManager.default.removeItem(at: record)
        try step("set", [options.tart, "set", temporary, "--cpu", "\(options.cpu)", "--memory", "\(options.memory)"])
        progress("booting \(temporary)")
        try boot(scratch, pidFile: pidFile)
        progress("installing xcsift in the guest")
        try step("xcsift", [options.tart, "exec", temporary, "sh", "-c", Self.installScript])
        progress("checking the guest")
        try checkXcode()
        try step("sudo", [options.tart, "exec", temporary, "sudo", "-n", "true"])
        try step("stop", [options.tart, "stop", temporary, "--timeout", "60"])
        try step("rename", [options.tart, "rename", temporary, name])
        renamed = true
        progress("\(name) is ready")
        progress("check it once by hand: run one UI test suite in its window (`tart run \(name)`) and allow any Accessibility "
            + "or Automation prompt (those grants cannot be set from the command line), then stop the VM")
    }

    private func progress(_ text: String) { Console.error("xcslot: vm image: \(text)") }

    private func entries() throws(Failure) -> [VMImagePlan.Entry] {
        guard let entries = images.entries() else { throw Failure(step: "list", why: "tart list failed") }
        return entries
    }

    private func exists() throws(Failure) -> Bool {
        try entries().contains { $0.source == "local" && $0.name == name }
    }

    private func step(_ name: String, _ argv: [String]) throws(Failure) {
        let status = steps.run(argv)
        guard status == 0 else { throw Failure(step: name, why: "\(URL(fileURLWithPath: argv[0]).lastPathComponent) exited \(status)") }
    }

    private func boot(_ scratch: URL, pidFile: URL) throws(Failure) {
        let timeout = VMBoot.timeout(environment)
        let status = steps.run([
            xcslot, "run", "--pool", PoolConfig.xcodePool, "--label", "boot vm image \(options.build)", "--max-idle", "0",
            "--max-run", "\(Int(timeout) + 300)", "--", xcslot, "vm", "boot", "--tart", options.tart, "--clone", temporary,
            "--log", scratch.appending(path: "run.log").path, "--pid", pidFile.path,
        ])
        guard status == 0 else { throw Failure(step: "boot", why: "the VM did not come up (exit \(status))", status: VMPlan.stepExit(status)) }
    }

    private func checkXcode() throws(Failure) {
        let output = VMHost.output(options.tart, ["exec", temporary, "xcodebuild", "-version"])
        let guest = output.flatMap(VMPlan.xcodeBuild)
        guard guest == options.build else {
            throw Failure(
                step: "xcode",
                why: "the guest's Xcode build (\(guest ?? "unknown")) is not this Mac's (\(options.build)): choose another --source"
            )
        }
    }

    /// Free space where Tart keeps its VMs (`TART_HOME`, else `~/.tart`). `XCSLOT_VM_FREE_BYTES`: test hook. Unknown never
    /// blocks.
    private func freeBytes() -> Int64 {
        if let value = environment["XCSLOT_VM_FREE_BYTES"].flatMap(Int64.init) { return value }
        let home = environment["HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory()
        var folder = URL(fileURLWithPath: environment["TART_HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? "\(home)/.tart")
        while folder.path != "/", !FileManager.default.fileExists(atPath: folder.path) { folder.deleteLastPathComponent() }
        let values = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        // 0 for "important usage" on volumes that don't report it.
        if let important = values?.volumeAvailableCapacityForImportantUsage, important > 0 { return important }
        return values?.volumeAvailableCapacity.map(Int64.init) ?? .max
    }
}
