import Darwin
import Foundation
import Slots
import Synchronization

/// The `xcslot` built by `swift test` itself (the test target depends on the executable target): it sits next to the
/// test bundle (`<bin>/PercolatorSlotsPackageTests.xctest` → `<bin>/xcslot`). Found through this image's path, so no
/// build happens inside a time-limited test.
enum XcslotBinary {
    static let path: String? = {
        var info = Dl_info()
        guard dladdr(#dsohandle, &info) != 0, let name = info.dli_fname else { return nil }
        var dir = URL(fileURLWithPath: String(cString: name)).deletingLastPathComponent()
        var probe = dir
        while probe.path != "/" {
            if probe.pathExtension == "xctest" {
                dir = probe.deletingLastPathComponent()
                break
            }
            probe.deleteLastPathComponent()
        }
        let candidate = dir.appending(path: "xcslot").path
        return FileManager.default.isExecutableFile(atPath: candidate) ? candidate : nil
    }()

    struct Missing: Error, CustomStringConvertible {
        var description: String { "xcslot binary not found next to the test bundle" }
    }
}

/// One `xcslot` process with stdout/stderr captured to files (readable while it runs).
final class CLIJob: Sendable {
    let process: Process
    let stdoutURL: URL
    let stderrURL: URL
    let started = Date()

    init(process: Process, stdoutURL: URL, stderrURL: URL) {
        self.process = process
        self.stdoutURL = stdoutURL
        self.stderrURL = stderrURL
    }

    var pid: Int32 { process.processIdentifier }
    var stdout: String { (try? String(contentsOf: stdoutURL, encoding: .utf8)) ?? "" }
    var stderr: String { (try? String(contentsOf: stderrURL, encoding: .utf8)) ?? "" }
    var isRunning: Bool { process.isRunning }

    /// Exit status (a signal death n is reported as 128+n), or nil if still running when the test's time limit cancels
    /// the wait.
    func wait() async -> Int32? {
        guard await waitFor({ !process.isRunning }) else { return nil }
        return process.terminationReason == .uncaughtSignal ? 128 + process.terminationStatus : process.terminationStatus
    }

    func signal(_ sig: Int32) { kill(pid, sig) }
}

/// A per-test sandbox: temp dir, its own `XCSLOT_HOME` and `XCSLOT_BUDGET` (nil: unset, `config.json` decides), blocker
/// scripts released by `go-*` files.
/// Deinit releases every blocker and kills leftover `xcslot`s.
final class CLISandbox: Sendable {
    let dir: URL
    let binary: String
    let budget: Int?
    private let jobs = Mutex<[CLIJob]>([])

    init(budget: Int? = 1) throws {
        guard let binary = XcslotBinary.path else { throw XcslotBinary.Missing() }
        self.binary = binary
        let raw = FileManager.default.temporaryDirectory.appending(path: "xcslot-cli-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: raw, withIntermediateDirectories: true)
        // realpath, not resolvingSymlinksInPath (which maps /private/var back to /var): xcslot canonicalizes with realpath.
        guard let resolved = realpath(raw.path, nil) else { throw CocoaError(.fileNoSuchFile) }
        defer { free(resolved) }
        dir = URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
        self.budget = budget
    }

    deinit {
        FileManager.default.createFile(atPath: dir.appending(path: "go-all").path, contents: nil)
        for job in jobs.withLock({ $0 }) where job.isRunning { kill(job.pid, SIGKILL) }
        // Blockers orphaned by a killed xcslot see go-all within 50 ms; give them a moment before deleting the dir.
        usleep(200_000)
        try? FileManager.default.removeItem(at: dir)
    }

    var home: URL { dir.appending(path: "home") }
    /// The host-level image locks (`VMImageLock.folder`), moved into the sandbox.
    var vmImages: URL { dir.appending(path: "vm-images", directoryHint: .isDirectory) }
    /// The sandbox's store, as the daemon would open it.
    var store: SlotStore { SlotStore(root: home.appending(path: "v1", directoryHint: .isDirectory)) }
    var order: URL { dir.appending(path: "order") }
    func ticketsDir(_ pool: String = "xcode") -> URL { home.appending(path: "v1/pools/\(pool)/tickets") }

    func tickets(_ pool: String = "xcode") -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: ticketsDir(pool).path)) ?? []).filter { $0.hasSuffix(".json") }.sorted()
    }

    func orderLines() -> [String] {
        ((try? String(contentsOf: order, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    func environment(_ extra: [String: String] = [:]) -> [String: String] {
        var environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("XCSLOT_") }
        environment["XCSLOT_HOME"] = home.path
        environment["XCSLOT_VM_IMAGES_DIR"] = vmImages.path
        if let budget { environment["XCSLOT_BUDGET"] = "\(budget)" }
        // The test Mac's real memory pressure must not serialise concurrent runs (#685); tests fake a level via `extra`.
        environment["XCSLOT_MEMORY_PRESSURE"] = "normal"
        environment.merge(extra) { $1 }
        return environment
    }

    /// `sh -c` that appends `<name>-start` to the order file, waits for `go-<name>` (or `go-all`), appends `<name>-end`.
    func blocker(_ name: String) -> [String] {
        let path = dir.path
        return ["sh", "-c", "echo \(name)-start >> '\(order.path)'; "
            + "while [ ! -e '\(path)/go-\(name)' ] && [ ! -e '\(path)/go-all' ]; do sleep 0.05; done; "
            + "echo \(name)-end >> '\(order.path)'"]
    }

    /// `sh -c` that appends `<name>` to the order file.
    func marker(_ name: String) -> [String] { ["sh", "-c", "echo \(name) >> '\(order.path)'"] }

    func go(_ name: String) {
        FileManager.default.createFile(atPath: dir.appending(path: "go-\(name)").path, contents: nil)
    }

    /// `launcher` (e.g. a `sh -c … exec "$0" "$@"` wrapper) runs with the binary and `args` appended.
    /// `useBinary: false` runs `launcher + args` without the `xcslot` binary in between (e.g. a generated shim script).
    /// `qos`: the spawned process's QoS (else the calling thread's, often utility under the test runner).
    func launch(
        _ args: [String], cwd: URL? = nil, launcher: [String] = [], useBinary: Bool = true, env extra: [String: String] = [:],
        qos: QualityOfService? = nil
    ) throws -> CLIJob {
        let id = UUID().uuidString
        let stdoutURL = dir.appending(path: "out-\(id)"), stderrURL = dir.appending(path: "err-\(id)")
        FileManager.default.createFile(atPath: stdoutURL.path, contents: nil)
        FileManager.default.createFile(atPath: stderrURL.path, contents: nil)
        let process = Process()
        let argv = launcher + (useBinary ? [binary] : []) + args
        process.executableURL = URL(fileURLWithPath: argv[0])
        process.arguments = Array(argv.dropFirst())
        process.environment = environment(extra)
        process.currentDirectoryURL = cwd ?? dir
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = try FileHandle(forWritingTo: stdoutURL)
        process.standardError = try FileHandle(forWritingTo: stderrURL)
        if let qos { process.qualityOfService = qos }
        try process.run()
        let job = CLIJob(process: process, stdoutURL: stdoutURL, stderrURL: stderrURL)
        jobs.withLock { $0.append(job) }
        return job
    }

    /// Launches and waits; nil status = still running when the test's time limit hit.
    func run(
        _ args: [String], cwd: URL? = nil, launcher: [String] = [], useBinary: Bool = true, env extra: [String: String] = [:],
        qos: QualityOfService? = nil
    ) async throws -> (status: Int32?, job: CLIJob) {
        let job = try launch(args, cwd: cwd, launcher: launcher, useBinary: useBinary, env: extra, qos: qos)
        return (await job.wait(), job)
    }

    /// Runs `xcslot args…` on a pseudo-terminal via `script(1)`: a non-interactive `sh` is the session leader, so
    /// `xcslot` is in the terminal's foreground process group. `xcslot`'s exit status goes to the returned file (the
    /// outer `sh` survives a Ctrl-C delivered only to the child's group). Write terminal input to `input`.
    /// `stdinFromNull`: `xcslot`'s stdin is `/dev/null` (the terminal is still its controlling tty, via `/dev/tty`).
    func launchOnTerminal(
        _ args: [String], stdinFromNull: Bool = false, env extra: [String: String] = [:]
    ) throws -> (job: CLIJob, input: FileHandle, status: URL) {
        let status = dir.appending(path: "tty-status-\(UUID().uuidString)")
        let redirect = stdinFromNull ? " < /dev/null" : ""
        let (job, input) = try launchScriptOnTerminal(
            #""$0" "$@"\#(redirect); echo $? > '\#(status.path)'"#, args: args, env: extra
        )
        return (job, input, status)
    }

    /// Runs `shell -c script` on a pseudo-terminal via `script(1)` (session leader, foreground). In `script`, `$0` is
    /// the `xcslot` binary and `$@` = `args`.
    func launchScriptOnTerminal(
        _ script: String, shell: String = "/bin/sh", args: [String] = [], env extra: [String: String] = [:]
    ) throws -> (job: CLIJob, input: FileHandle) {
        let id = UUID().uuidString
        let stdoutURL = dir.appending(path: "out-\(id)"), stderrURL = dir.appending(path: "err-\(id)")
        FileManager.default.createFile(atPath: stdoutURL.path, contents: nil)
        FileManager.default.createFile(atPath: stderrURL.path, contents: nil)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/script")
        process.arguments = ["-q", "/dev/null", shell, "-c", script, binary] + args
        process.environment = environment(extra)
        process.currentDirectoryURL = dir
        let input = Pipe()
        process.standardInput = input
        process.standardOutput = try FileHandle(forWritingTo: stdoutURL)
        process.standardError = try FileHandle(forWritingTo: stderrURL)
        try process.run()
        let job = CLIJob(process: process, stdoutURL: stdoutURL, stderrURL: stderrURL)
        jobs.withLock { $0.append(job) }
        return (job, input.fileHandleForWriting)
    }

    func makeDir(_ name: String) throws -> URL {
        let url = dir.appending(path: name)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
