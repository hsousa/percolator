import Darwin
import Foundation
import Slots

/// `xcslot vm stage` (hidden): the part of `vm test` that holds the VM seat. Sweeps leftover clones, clones the golden
/// image, boots it (`VMBoot`, under an `xcode` ticket), copies the checkout and products in, runs the tests under a
/// `tests` ticket, collects the results, and stops and deletes the clone on every path.
struct VMStage {
    /// What `vm test` found out, handed over on the command line (never the caller's environment values).
    struct Options: Equatable {
        var tart: String
        var image: String
        var xcodeBuild: String
        var root: String
        var git: Bool
        var xctestrun: String
        var label: String
        var result: String?
        var testArguments: [String]

        var arguments: [String] {
            var list = ["--tart", tart, "--image", image, "--xcode", xcodeBuild, "--root", root, "--xctestrun", xctestrun, "--label", label]
            if git { list.append("--git") }
            if let result { list += ["--result", result] }
            return list + ["--"] + testArguments
        }

        static func parse(_ arguments: [String]) -> Options? {
            var values: [String: String] = [:], git = false
            var rest = arguments[...]
            while let argument = rest.popFirst(), argument != "--" {
                if argument == "--git" { git = true } else { values[argument] = rest.popFirst() }
            }
            guard let tart = values["--tart"], let image = values["--image"], let build = values["--xcode"], let root = values["--root"],
                  let xctestrun = values["--xctestrun"], let label = values["--label"] else { return nil }
            return Options(
                tart: tart, image: image, xcodeBuild: build, root: root, git: git, xctestrun: xctestrun, label: label,
                result: values["--result"], testArguments: Array(rest)
            )
        }
    }

    /// A step that failed: its name for the `xcslot: vm <step> failed:` line, and the exit status.
    private struct Failure: Error {
        var step: String
        var why: String
        var status: Int32 = ExitCode.failure
    }

    private static let envFile = ".xcslot-vm-env"
    static let chunkBytes = 16 << 20
    /// `$1` the file under `$HOME`, `$2` 0 for the first chunk (truncates), else 1.
    private static let uploadScript = #"if [ "$2" = 0 ]; then cat > "$HOME/$1"; else cat >> "$HOME/$1"; fi"#
    /// `$1` the file under `$HOME`, `$2` its size on the host, `$3` `tar` or `aa`, `$4` the target folder.
    private static let extractScript = """
        f="$HOME/$1"
        got=$(stat -f %z "$f") || exit 1
        [ "$got" = "$2" ] || { echo "$1: $got of $2 bytes arrived" >&2; exit 1; }
        case "$3" in
          tar) /usr/bin/tar -xf "$f" -C "$4" || exit 1 ;;
          aa) /usr/bin/aa extract -i "$f" -d "$4" || exit 1 ;;
          *) exit 64 ;;
        esac
        rm -f "$f"
        """
    private static let guestDirectoryScript = #"rm -rf "$1" && mkdir -p "$1" && chown "$SUDO_USER" "$1""#
    /// `$1` the checkout, `$2` the `.xctestrun` (named in the arguments too), then `xcodebuild`'s.
    private static let testScript = """
        if [ -x /opt/homebrew/bin/brew ]; then eval "$(/opt/homebrew/bin/brew shellenv)"; fi
        . "$HOME/\(envFile)" || exit 1
        rm -f "$HOME/\(envFile)"
        cd "$1" || exit 1
        shift 2
        rm -rf "$HOME/results.xcresult"
        xcodebuild "$@" -resultBundlePath "$HOME/results.xcresult" 2>&1
        """

    let options: Options
    let environment: [String: String]
    let xcslot: String
    private let steps: VMSteps
    private let slot: String
    private var clone: String { VMPlan.clonePrefix + slot }
    private var resultsRoot: String { "\(options.root)/\(VMPlan.directory)/results" }

    static func execute(_ arguments: [String], environment: [String: String], dispositions: SignalDispositions) -> Int32 {
        guard let options = Options.parse(arguments), let xcslot = ShimsCommand.runningExecutable() else {
            Console.error("xcslot: vm stage: run it as `xcslot vm test`")
            return ExitCode.usage
        }
        let steps = VMSteps(environment: environment, dispositions: dispositions)
        let stage = VMStage(
            options: options, environment: environment, xcslot: xcslot, steps: steps,
            slot: VMPlan.slot(ticket: environment["XCSLOT_TICKET"], pid: getpid())
        )
        return stage.run()
    }

    private func run() -> Int32 {
        let scratch = FileManager.default.temporaryDirectory.appending(path: "xcslot-vm-\(UUID().uuidString)")
        var cloned = false
        var results: URL?
        var status: Int32
        var image: VMImageLock?
        do {
            try attempt("setup") {
                try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            }
            sweep()
            image = try holdImage()
            cloned = true
            try step("clone", [options.tart, "clone", options.image, clone])
            try setDisplay()
            try boot(scratch)
            try checkXcode()
            try copyIn(scratch)
            let folder = try makeResultsFolder()
            results = folder
            status = try test(folder)
        } catch {
            status = error.status
            if steps.interrupted == nil { Console.error("xcslot: vm \(error.step) failed: \(error.why)") }
        }
        steps.cleanUp()
        if cloned { discardClone(scratch) }
        image?.release()
        try? FileManager.default.removeItem(at: scratch)
        if let snapshot = environment[VMSnapshot.variable] { VMSnapshot.remove(snapshot) }
        if let results {
            try? FileManager.default.removeItem(at: results.appending(path: ".running"))
            Console.error("xcslot: vm results in \(results.path)")
        }
        prune()
        return steps.interrupted.map { 128 + $0 } ?? status
    }

    /// `XCSLOT_VM_DISPLAY` (#1185): the clone's screen, set before it boots (e.g. `1440x900pt` = a 2880×1800 Scale-2 screen
    /// for retina captures). Invalid = a note and the image's own display, never a failure.
    private func setDisplay() throws(Failure) {
        switch VMPlan.display(environment["XCSLOT_VM_DISPLAY"]) {
        case .unset: return
        case .invalid:
            Console.error("xcslot: ignoring XCSLOT_VM_DISPLAY=\(environment["XCSLOT_VM_DISPLAY"] ?? "") (want <W>x<H>[pt|px])")
        case .set(let display):
            try step("display", [options.tart, "set", clone, "--display", display])
        }
    }

    private func attempt(_ step: String, _ body: () throws -> Void) throws(Failure) {
        do { try body() } catch { throw Failure(step: step, why: error.localizedDescription) }
    }

    private func step(_ name: String, _ argv: [String]) throws(Failure) {
        let status = steps.run(argv)
        guard status == 0 else { throw Failure(step: name, why: "\(URL(fileURLWithPath: argv[0]).lastPathComponent) exited \(status)") }
    }

    /// Clones left by runs that died: ours whose stage is gone. The list before the seats: a run admitted in between
    /// makes its clone after the list. The seats (only for older writers' seat-only names, which only the default store's
    /// seqs can tell) are read under the pool lock; seqs only grow, so a dead one stays dead.
    private func sweep() {
        let list = VMHost.output(options.tart, ["list"]) ?? ""
        let root = SlotStore.defaultRoot(environment: environment)
        let store = SlotStore(root: root)
        let seats = SlotStore.isSharedDefault(root) ? (try? store.snapshot(environment: environment)).map { snapshot in
            Set(snapshot.pools.filter { $0.name == PoolConfig.vmPool }.flatMap { $0.running + $0.waiting }.map(\.seq))
        } : nil
        let names = VMPlan.localImages(tartList: list)
        var leftovers = VMPlan.leftoverClones(names, liveSeats: seats) { kill($0, 0) == 0 || errno == EPERM }
        // Our own name left over from an earlier run (a recycled pid).
        if names.contains(clone), !leftovers.contains(clone) { leftovers.append(clone) }
        for name in leftovers {
            Console.error("xcslot: removing leftover VM clone \(name)")
            _ = SimCommand.run(options.tart, ["stop", name, "--timeout", "5"], timeout: 60)
            _ = SimCommand.run(options.tart, ["delete", name], timeout: 60)
        }
    }

    /// The image's shared lock, so `vm image` doesn't delete it under our clone. A lock we cannot take at all (I/O) never
    /// stops the run.
    private func holdImage() throws(Failure) -> VMImageLock? {
        do {
            guard let lock = try VMImageLock.acquire(folder: VMImageLock.folder(environment: environment), image: options.image, shared: true) else {
                throw Failure(step: "clone", why: "\(options.image) is being rebuilt or deleted")
            }
            return lock
        } catch let failure as Failure {
            throw failure
        } catch {
            Console.error("xcslot: vm cannot lock \(options.image): \(error)")
            return nil
        }
    }

    private func boot(_ scratch: URL) throws(Failure) {
        let timeout = VMBoot.timeout(environment)
        let status = steps.run([
            xcslot, "run", "--pool", PoolConfig.xcodePool, "--label", "boot \(options.label)", "--max-idle", "0",
            "--max-run", "\(Int(timeout) + 300)", "--", xcslot, "vm", "boot", "--tart", options.tart, "--clone", clone,
            "--log", scratch.appending(path: "run.log").path, "--pid", scratch.appending(path: "pid").path,
        ])
        guard status == 0 else { throw Failure(step: "boot", why: "the VM did not come up (exit \(status))", status: VMPlan.stepExit(status)) }
    }

    /// The products embed this Mac's XCTest and run against the guest's testing services.
    private func checkXcode() throws(Failure) {
        let output = VMHost.output(options.tart, ["exec", clone, "xcodebuild", "-version"])
        let guest = output.flatMap(VMPlan.xcodeBuild)
        guard guest == options.xcodeBuild else {
            throw Failure(
                step: "xcode",
                why: "the guest's Xcode build (\(guest ?? "unknown")) is not this Mac's (\(options.xcodeBuild)): rebuild \(options.image)"
            )
        }
    }

    /// The checkout (as git sees it, else all but build folders) and the products, at this Mac's own paths: tests find
    /// fixtures by `#filePath`, and the `.xctestrun` names products by path.
    private func copyIn(_ scratch: URL) throws(Failure) {
        Console.error("xcslot: vm copying \(options.root) and the built products into the guest")
        let list = scratch.appending(path: "files"), env = scratch.appending(path: "env")
        let paths = try copySet()
        try attempt("copy") {
            // `./`: a name starting with `-` is a file, not an option.
            try Data(paths.flatMap { Array("./\($0)".utf8) + [0] }).write(to: list)
            try Data(VMPlan.guestEnvironmentScript(environment).utf8).write(to: env)
        }
        try guestDirectory(options.root)
        let checkout = scratch.appending(path: "checkout.tar")
        try step("copy", [
            "/bin/bash", "-c", #"COPYFILE_DISABLE=1 exec /usr/bin/tar -C "$1" --null -T "$2" -cf "$3""#, "archive", options.root, list.path,
            checkout.path,
        ])
        try upload(checkout, as: ".xcslot-vm-checkout.tar", format: "tar", into: options.root, scratch: scratch)
        let products = URL(fileURLWithPath: options.xctestrun).deletingLastPathComponent().path
        // What our own build left, kept apart from whatever has been built in that folder since.
        let source = environment[VMSnapshot.variable] ?? products
        // Never emptied when it holds the checkout we just copied.
        if !"\(options.root)/".hasPrefix("\(products)/") { try guestDirectory(products) }
        // Compressed (about a quarter of the size), without the build intermediates no test loads.
        let archive = scratch.appending(path: "products.aar")
        try step("copy", [
            "/usr/bin/aa", "archive", "-d", source, "-o", archive.path, "-a", "lzfse", "-exclude-regex", #"\.o$"#,
            "-exclude-regex", #"\.swiftmodule(/|$)"#,
        ])
        try upload(archive, as: ".xcslot-vm-products.aar", format: "aa", into: products, scratch: scratch)
        try step("copy", [
            "/bin/bash", "-c", #""$1" exec -i "$2" sh -c 'umask 077; cat > "$HOME/\#(Self.envFile)"' < "$3""#,
            "copy-env", options.tart, clone, env.path,
        ])
    }

    private func guestDirectory(_ path: String) throws(Failure) {
        try step("copy", [options.tart, "exec", clone, "sudo", "-n", "sh", "-c", Self.guestDirectoryScript, "guest-dir", path])
    }

    /// `archive` into `target` in the guest: appended to `$HOME/<name>` a chunk per `tart exec -i`, then checked for size
    /// and extracted once. One exec never carries more than `chunkBytes`.
    private func upload(_ archive: URL, as name: String, format: String, into target: String, scratch: URL) throws(Failure) {
        let chunk = scratch.appending(path: "chunk"), limit = chunkBytes
        var size = 0
        do {
            let input = try FileHandle(forReadingFrom: archive)
            defer { try? input.close() }
            // At least one exec, so even an empty archive leaves its guest file.
            var data: Data
            repeat {
                data = try input.read(upToCount: limit) ?? Data()
                try data.write(to: chunk)
                try step("copy", [
                    "/bin/bash", "-c", #""$1" exec -i "$2" sh -c "$3" xcslot-upload "$4" "$5" < "$6""#, "upload", options.tart, clone,
                    Self.uploadScript, name, size == 0 ? "0" : "1", chunk.path,
                ])
                size += data.count
            } while data.count == limit
        } catch let failure as Failure {
            throw failure
        } catch {
            throw Failure(step: "copy", why: error.localizedDescription)
        }
        try? FileManager.default.removeItem(at: archive)
        try step("copy", [options.tart, "exec", clone, "sh", "-c", Self.extractScript, "xcslot-extract", name, "\(size)", format, target])
    }

    /// Bytes one `tart exec -i` carries: tart 2.43.0 drops an exec once its stdin passes ~23 MB (#1473).
    /// `XCSLOT_VM_CHUNK` (tests) only lowers it.
    private var chunkBytes: Int {
        guard let value = environment["XCSLOT_VM_CHUNK"].flatMap(Int.init), value > 0 else { return Self.chunkBytes }
        return min(value, Self.chunkBytes)
    }

    private func copySet() throws(Failure) -> [String] {
        if options.git { return try gitFiles(in: options.root).filter { VMPlan.isCopied($0, git: true) } }
        guard let walk = FileManager.default.enumerator(atPath: options.root) else {
            throw Failure(step: "copy", why: "cannot read \(options.root)")
        }
        var paths: [String] = []
        while let path = walk.nextObject() as? String {
            let directory = walk.fileAttributes?[.type] as? FileAttributeType == .typeDirectory
            if !VMPlan.isCopied(path, git: false) {
                if directory { walk.skipDescendants() }
            } else if !directory {
                paths.append(path)
            }
        }
        return paths
    }

    /// What git sees under `directory`. A submodule or nested repository is listed as one entry (tar would take all of
    /// it, ignored files included): asked in its own turn.
    private func gitFiles(in directory: String) throws(Failure) -> [String] {
        let manager = FileManager.default
        let result = SimCommand.run(
            "/usr/bin/git", ["-C", directory, "ls-files", "-z", "--cached", "--others", "--exclude-standard", "--deduplicate"],
            timeout: VMHost.queryTimeout
        )
        guard result.launchError == nil, result.status == 0 else { throw Failure(step: "copy", why: "git ls-files: \(result.failureDetail)") }
        var paths: [String] = []
        for path in VMPlan.gitCopySet(result.stdout, exists: { (try? manager.attributesOfItem(atPath: "\(directory)/\($0)")) != nil }) {
            let entry = path.hasSuffix("/") ? String(path.dropLast()) : path
            if manager.fileExists(atPath: "\(directory)/\(entry)/.git") {
                paths += try gitFiles(in: "\(directory)/\(entry)").map { "\(entry)/\($0)" }
            } else {
                paths.append(path)
            }
        }
        return paths
    }

    private func makeResultsFolder() throws(Failure) -> URL {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyyMMdd-HHmmss"
        let folder = URL(fileURLWithPath: resultsRoot).appending(path: "\(format.string(from: Date()))-\(slot)")
        try attempt("collect") {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            // In use until cleanup: no retention sweep removes a folder whose pid lives.
            try Data("\(getpid())".utf8).write(to: folder.appending(path: ".running"))
            try Data().write(to: folder.appending(path: "ui.log"))
        }
        return folder
    }

    /// The tests' exit status, after collecting the result bundle.
    private func test(_ folder: URL) throws(Failure) -> Int32 {
        let log: FileHandle
        do { log = try FileHandle(forWritingTo: folder.appending(path: "ui.log")) } catch {
            throw Failure(step: "collect", why: error.localizedDescription)
        }
        defer { try? log.close() }
        let run = VMTestCommand.limit("XCSLOT_MAX_RUN", VMTestCommand.defaultTestRun, environment)
        let idle = VMTestCommand.limit("XCSLOT_MAX_IDLE", VMTestCommand.defaultTestIdle, environment)
        // The seat's own `--max-idle 0` doesn't reach us: flags are not variables.
        let outcome = steps.runTeed([
            xcslot, "run", "--pool", PoolConfig.vmTestsPool, "--label", "test \(options.label) vm", "--max-run", "\(run.components.seconds)",
            "--max-idle", "\(idle.components.seconds)", "--", options.tart, "exec", clone, "bash", "-c", Self.testScript, "xcslot-vm",
            options.root, options.xctestrun,
        ] + VMPlan.guestTestArguments(options.testArguments, xctestrun: options.xctestrun), log: log)
        guard steps.interrupted == nil, outcome.status != ExitCode.gaveUp else { return outcome.status }
        do {
            try collect(into: folder)
        } catch {
            // A killed run keeps its status: the missing bundle is its consequence.
            guard outcome.status == ExitCode.hung else { throw error }
        }
        let (status, note) = VMPlan.testExit(status: outcome.status, log: outcome.log)
        if let note { Console.error("xcslot: vm test failed: \(note)") }
        return status
    }

    private func collect(into folder: URL) throws(Failure) {
        let script = #"set -o pipefail; "$1" exec "$2" sh -c 'cd "$HOME" && tar -cf - results.xcresult' | /usr/bin/tar -xf - -C "$3""#
        try step("collect", ["/bin/bash", "-c", script, "collect", options.tart, clone, folder.path])
        guard let result = options.result else { return }
        try attempt("collect") {
            let target = URL(fileURLWithPath: result)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: folder.appending(path: "results.xcresult"), to: target)
        }
    }

    private func discardClone(_ scratch: URL) {
        VMBoot.stop(tart: options.tart, clone: clone, pidFile: scratch.appending(path: "pid"))
        guard environment["XCSLOT_VM_KEEP"] == "1" else {
            _ = SimCommand.run(options.tart, ["delete", clone], timeout: 60)
            return
        }
        // Renamed out of the `xcslot-run-*` names, so no sweep takes it.
        let kept = VMPlan.keepPrefix + slot
        if SimCommand.run(options.tart, ["rename", clone, kept], timeout: 60).status == 0 {
            Console.error("xcslot: vm kept clone \(kept) (stopped; delete it with `tart delete \(kept)`)")
        } else {
            Console.error("xcslot: vm kept clone \(clone) (stopped; the next run's sweep may delete it)")
        }
    }

    private func prune() {
        let value = environment["XCSLOT_VM_RESULTS_KEEP"]
        let keep = VMPlan.resultsKeep(value)
        if keep == nil { Console.error("xcslot: ignoring invalid XCSLOT_VM_RESULTS_KEEP=\(value ?? "")") }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: resultsRoot)) ?? []
        let stale = VMPlan.staleResults(names, keep: keep ?? VMPlan.defaultResultsKeep) { name in
            guard let text = try? String(contentsOfFile: "\(resultsRoot)/\(name)/.running", encoding: .utf8),
                  let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 0 else { return false }
            return kill(pid, 0) == 0 || errno == EPERM
        }
        for name in stale { try? FileManager.default.removeItem(atPath: "\(resultsRoot)/\(name)") }
    }
}
