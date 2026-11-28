import Foundation
import Slots
import SlotsClient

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
        case .status(let json, let xcode): status(json: json, xcode: xcode)
        case .delete(let build): delete(build: build)
        case .create(let options): build(options, update: false)
        case .update(let options): build(options, update: true)
        // `main` dispatches it.
        case .stage: ExitCode.usage
        }
    }

    private func status(json: Bool, xcode: String?) -> Int32 {
        // Unreadable active Xcode: reported as an unknown build; a named one that isn't installed: refused.
        var chosen: InstalledXcode?
        if xcode != nil {
            switch choose(xcode) {
            case .success(let found): chosen = found
            case .failure(let refusal): return fail("status", refusal.why)
            }
        }
        // The active build alone: no inventory (Spotlight) on a command the daemon polls.
        let build = chosen?.build ?? (xcode == nil ? xcodeVersionOutput().flatMap(VMPlan.xcodeBuild) : nil)
        let tart = VMHost.tartPath(environment)
        var images: [VMImagePlan.Image] = []
        var version: String?
        if let tart {
            version = VMHost.output(tart, ["--version"])?.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let entries = VMImages(tart: tart).entries() else { return fail("status", "tart list failed") }
            images = VMImagePlan.images(entries)
        }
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
            let mark = image.build == build ? (xcode == nil ? "  (this Mac's Xcode)" : "  (that Xcode)") : ""
            Console.out("\(image.name)  \(image.sizeBytes / 1_000_000_000) GB\(mark)")
        }
        if !status.current {
            if let xcode, let chosen {
                Console.out("no image for Xcode \(XcodeShimChoice.describe(chosen)) (\(chosen.build)): xcslot vm image create --xcode \(xcode)")
            } else {
                Console.out("no image for this Mac's Xcode (\(build ?? "unknown build")): xcslot vm image create")
            }
        }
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
        if options.json, let refusal = APIVersion.refusal(options.api) { return refusal }
        guard let tart = VMHost.tartPath(environment) else { return fail(verb, VMImagePlan.installHint) }
        let xcode: InstalledXcode
        switch choose(options.xcode) {
        case .success(let found): xcode = found
        case .failure(let refusal): return fail(verb, refusal.why)
        }
        let build = xcode.build
        let images = VMImages(tart: tart)
        guard let entries = images.entries() else { return fail(verb, "tart list failed") }
        let name = VMImagePlan.name(build: build)
        let lockFolder = VMImageLock.folder(environment: environment)
        // Nothing to build: no seat needed.
        if entries.contains(where: { $0.source == "local" && $0.name == name }) {
            Console.error("xcslot: vm image: \(name) already exists")
            return update ? images.prune(building: build, locks: lockFolder, environment: environment) : ExitCode.ok
        }
        let source: String
        let checked = options.source.map { (check: VMImagePlan.SourceCheck.found($0), why: "") } ?? checkSource(xcode)
        switch checked.check {
        case .found(let ref): source = ref
        case .missing(let document):
            if options.json {
                do { Console.out(try SlotsAPI.line(document)) } catch { return fail(verb, error.localizedDescription) }
            }
            return fail(verb, "\(checked.why): \(document.hint)")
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

    struct Refusal: Error { var why: String }

    /// The Xcode an image is for (ADR 0031): `--xcode` matched among the installed ones, else the active one.
    private func choose(_ text: String?) -> Result<InstalledXcode, Refusal> {
        guard let text else {
            guard let xcode = xcodeVersionOutput().flatMap({ VMImagePlan.activeXcode(versionOutput: $0, installed: installed()) }) else {
                return .failure(Refusal(why: "cannot read the Xcode build (xcodebuild -version)"))
            }
            return .success(xcode)
        }
        guard let xcode = VMImagePlan.xcode(matching: text, in: installed(), read: XcodeInventory.read(app:)) else {
            return .failure(Refusal(why: "no installed Xcode matches '\(text)' (xcslot xcode list)"))
        }
        guard VMImagePlan.isBuild(xcode.build) else { return .failure(Refusal(why: "cannot read the build of \(xcode.path)")) }
        return .success(xcode)
    }

    private func installed() -> [InstalledXcode] { XcodeCommand.installed(environment: environment) }

    /// The registry pre-check: no download; unreadable tags = a note, the pull of the mapped tag goes ahead.
    private func checkSource(_ xcode: InstalledXcode) -> (check: VMImagePlan.SourceCheck, why: String) {
        let tags = VMRegistry.tags(environment: environment)
        let check = VMImagePlan.checkSource(xcode: xcode, tags: tags)
        if tags == nil, case .found = check {
            Console.error("xcslot: vm image: cannot read the registry's tags (\(VMImagePlan.sourceRepository)), pulling anyway")
        }
        let which = xcode.version.isEmpty ? "of unknown version" : XcodeShimChoice.describe(xcode)
        let list = tags.map { $0.isEmpty ? "no tags" : "tags: " + $0.sorted().joined(separator: ", ") } ?? "tags unreadable"
        return (check, "no registry image of Xcode \(which) (\(xcode.build)) (\(list))")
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

    /// `update`'s deletions, each under its image's lock: images of no installed Xcode (read from disk now, never a
    /// home's config) other than `building`'s, and leftover clones.
    func prune(building: String, locks folder: URL, environment: [String: String], interrupted: () -> Int32? = { nil }) -> Int32 {
        guard let entries = entries() else {
            Console.error("xcslot: vm image update failed: tart list failed")
            return ExitCode.failure
        }
        let keep = VMImagePlan.keptBuilds(installed: XcodeCommand.installed(environment: environment), building: building)
        if keep == nil {
            Console.error("xcslot: vm image: no installed Xcode found, or one whose build can't be read: keeping every image")
        }
        let names = entries.filter { $0.source == "local" }.map(\.name)
        var locks: [String: VMImageLock] = [:]
        defer { for lock in locks.values { lock.release() } }
        var busy: Set<String> = []
        for name in VMImagePlan.updatePlan(names: names, keep: keep, inUse: []).delete {
            let image = VMImagePlan.lockedImage(of: name)
            guard locks[image] == nil, !busy.contains(image) else { continue }
            // Unlockable (I/O) counts as in use: never delete what we cannot prove free.
            if let lock = try? VMImageLock.acquire(folder: folder, image: image, shared: false) { locks[image] = lock } else { busy.insert(image) }
        }
        let plan = VMImagePlan.updatePlan(names: names, keep: keep, inUse: busy)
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
