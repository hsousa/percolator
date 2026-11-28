import Foundation
import Slots

/// `xcslot vm image` (ADR 0029). `status` and `delete` answer at once; building an image becomes
/// `xcslot run --pool vm -- xcslot vm image stage …` (`VMImageStage`): it boots a VM.
struct VMImageCommand {
    let environment: [String: String]
    let dispositions: SignalDispositions

    /// The build's cap when `XCSLOT_MAX_RUN` says nothing, and its idle limit likewise: a 60 GB download.
    static let defaultRun = Duration.seconds(6 * 3600)
    static let defaultIdle = Duration.seconds(3600)

    func execute(_ command: VMImagePlan.Command) -> Int32 {
        switch command {
        case .status(let json): status(json: json)
        case .delete(let build): delete(build: build)
        case .create(let options): build(options, update: false)
        case .update(let options): build(options, update: true)
        // `main` dispatches it.
        case .stage: ExitCode.usage
        }
    }

    private func status(json: Bool) -> Int32 {
        let tart = VMHost.tartPath(environment)
        var images: [VMImagePlan.Image] = []
        var version: String?
        if let tart {
            version = VMHost.output(tart, ["--version"])?.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let entries = VMImages(tart: tart).entries() else { return fail("status", "tart list failed") }
            images = VMImagePlan.images(entries)
        }
        let build = xcodeVersionOutput().flatMap(VMPlan.xcodeBuild)
        let status = VMImagePlan.Status(
            tart: tart != nil, tartVersion: version, images: images, current: images.contains { $0.build == build },
            currentBuild: build
        )
        if json {
            do { Console.out(try JSONOutput.encode(status)) } catch { return fail("status", error.localizedDescription) }
            return ExitCode.ok
        }
        Console.out(tart.map { "tart \(version ?? "(unknown version)") at \($0)" } ?? VMImagePlan.installHint)
        for image in images {
            let mark = image.build == build ? "  (this Mac's Xcode)" : ""
            Console.out("\(image.name)  \(image.sizeBytes / 1_000_000_000) GB\(mark)")
        }
        if !status.current { Console.out("no image for this Mac's Xcode (\(build ?? "unknown build")): xcslot vm image create") }
        return ExitCode.ok
    }

    private func delete(build requested: String?) -> Int32 {
        guard let tart = VMHost.tartPath(environment) else { return fail("delete", VMImagePlan.installHint) }
        guard let build = requested ?? xcodeVersionOutput().flatMap(VMPlan.xcodeBuild) else {
            return fail("delete", "cannot read the Xcode build (xcodebuild -version)")
        }
        let name = VMImagePlan.name(build: build)
        let images = VMImages(tart: tart)
        do {
            guard let lock = try VMImageLock.acquire(folder: VMImageLock.folder(environment: environment), image: name, shared: false)
            else { return fail("delete", "\(name) is in use") }
            defer { lock.release() }
            guard let entries = images.entries() else { return fail("delete", "tart list failed") }
            guard entries.contains(where: { $0.source == "local" && $0.name == name }) else { return fail("delete", "no image \(name)") }
            guard images.delete(name) else { return fail("delete", "tart delete \(name) failed") }
        } catch {
            return fail("delete", "\(error)")
        }
        Console.error("xcslot: vm image: deleted \(name)")
        return ExitCode.ok
    }

    private func build(_ options: VMImagePlan.Options, update: Bool) -> Int32 {
        let verb = update ? "update" : "create"
        guard let tart = VMHost.tartPath(environment) else { return fail(verb, VMImagePlan.installHint) }
        guard let output = xcodeVersionOutput(), let build = VMPlan.xcodeBuild(versionOutput: output) else {
            return fail(verb, "cannot read the Xcode build (xcodebuild -version)")
        }
        let version = VMImagePlan.xcodeVersion(versionOutput: output)
        guard let source = options.source ?? version.map({ VMImagePlan.sourceRef(xcodeVersion: $0) }) else {
            return fail(verb, "cannot read the Xcode version (xcodebuild -version): pass --source")
        }
        let images = VMImages(tart: tart)
        guard let entries = images.entries() else { return fail(verb, "tart list failed") }
        let name = VMImagePlan.name(build: build)
        let lockFolder = VMImageLock.folder(environment: environment)
        // Nothing to build: no seat needed.
        if entries.contains(where: { $0.source == "local" && $0.name == name }) {
            Console.error("xcslot: vm image: \(name) already exists")
            return update ? images.prune(currentBuild: build, locks: lockFolder) : ExitCode.ok
        }
        guard let xcslot = ShimsCommand.runningExecutable() else { return fail(verb, "cannot determine the path of the running executable") }
        let stage = VMImageStage.Options(tart: tart, build: build, source: source, cpu: options.cpu, memory: options.memory, update: update)
        let run = VMTestCommand.limit("XCSLOT_MAX_RUN", Self.defaultRun, environment)
        let idle = VMTestCommand.limit("XCSLOT_MAX_IDLE", Self.defaultIdle, environment)
        // One build of an image at a time (#815): a second one waits, then finds the image there.
        setenv(BuildState.folderVariable, lockFolder.appending(path: "\(build).d").path, 1)
        return ChildProcess.exec(
            [xcslot, "run", "--pool", PoolConfig.vmPool, "--label", "vm image \(build)", "--max-run", "\(run.components.seconds)",
             "--max-idle", "\(idle.components.seconds)", "--", xcslot, "vm", "image", "stage"] + stage.arguments,
            mask: dispositions.inheritedMask
        )
    }

    /// `xcodebuild -version` of the active `DEVELOPER_DIR`, past our own shims.
    private func xcodeVersionOutput() -> String? {
        ShimResolver.resolve(
            tool: .xcodebuild, path: environment["PATH"], isExecutableFile: ShimCommand.isExecutableFile, isShim: ShimCommand.isShim
        ).flatMap { VMHost.output($0, ["-version"]) }
    }

    private func fail(_ step: String, _ why: String) -> Int32 {
        Console.error("xcslot: vm image \(step) failed: \(why)")
        return ExitCode.failure
    }
}

/// The local VMs, through `tart`.
struct VMImages {
    let tart: String

    /// A delete that takes longer is stuck.
    private static let deleteTimeout = 300

    func entries() -> [VMImagePlan.Entry]? {
        VMHost.output(tart, ["list", "--format", "json"]).flatMap { VMImagePlan.parse(tartList: Data($0.utf8)) }
    }

    @discardableResult
    func delete(_ name: String) -> Bool { SimCommand.run(tart, ["delete", name], timeout: Self.deleteTimeout).status == 0 }

    /// `update`'s deletions, each under its image's lock.
    func prune(currentBuild: String, locks folder: URL, interrupted: () -> Int32? = { nil }) -> Int32 {
        guard let entries = entries() else {
            Console.error("xcslot: vm image update failed: tart list failed")
            return ExitCode.failure
        }
        let names = entries.filter { $0.source == "local" }.map(\.name)
        var locks: [String: VMImageLock] = [:]
        defer { for lock in locks.values { lock.release() } }
        var busy: Set<String> = []
        for name in VMImagePlan.updatePlan(names: names, currentBuild: currentBuild, inUse: []).delete {
            let image = VMImagePlan.lockedImage(of: name)
            guard locks[image] == nil, !busy.contains(image) else { continue }
            // Unlockable (I/O) counts as in use: never delete what we cannot prove free.
            if let lock = try? VMImageLock.acquire(folder: folder, image: image, shared: false) { locks[image] = lock } else { busy.insert(image) }
        }
        let plan = VMImagePlan.updatePlan(names: names, currentBuild: currentBuild, inUse: busy)
        for name in plan.inUse { Console.error("xcslot: vm image: \(name) is in use, keeping it") }
        var status = ExitCode.ok
        for name in plan.delete {
            // The stage catches its signals: they stop the deletions here.
            if let signal = interrupted() { return 128 + signal }
            // A killed build may have left its clone running.
            if name.hasSuffix(VMImagePlan.temporarySuffix) {
                _ = SimCommand.run(tart, ["stop", name, "--timeout", "20"], timeout: 60)
            }
            if delete(name) {
                Console.error("xcslot: vm image: deleted \(name)")
            } else {
                Console.error("xcslot: vm image update failed: tart delete \(name) failed")
                status = ExitCode.failure
            }
        }
        return interrupted().map { 128 + $0 } ?? status
    }
}
