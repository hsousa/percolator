import Darwin
import Foundation
import Slots
import Testing

/// A sandbox with fake `swift`/`xcodebuild` (record ticket env, ticket-file count and argv), shims installed from a copy of
/// `xcslot` (so the copy can be deleted to simulate "xcslot is gone").
private struct ShimFixture {
    let box: CLISandbox
    let shims: URL
    let fakes: URL
    let xcslotCopy: URL

    init(box: CLISandbox) async throws {
        self.box = box
        shims = try box.makeDir("shims")
        fakes = try box.makeDir("fakes")
        xcslotCopy = box.dir.appending(path: "xcslot-copy")
        try FileManager.default.copyItem(atPath: box.binary, toPath: xcslotCopy.path)
        for tool in ["swift", "xcodebuild"] {
            let script = """
            #!/bin/sh
            {
              echo "TICKET=$XCSLOT_TICKET"
              echo "COUNT=$(ls '\(box.ticketsDir().path)' 2>/dev/null | grep -c json)"
              for a in "$@"; do echo "ARG=$a"; done
            } > '\(record(tool).path)'
            exit ${FAKE_EXIT:-0}
            """
            let url = fakes.appending(path: tool)
            try script.write(to: url, atomically: true, encoding: .utf8)
            #expect(chmod(url.path, 0o755) == 0)
        }
        let install = try await Self.install(copy: xcslotCopy, box: box, into: shims)
        #expect(install.status == 0)
    }

    static func install(copy: URL, box: CLISandbox, into dir: URL) async throws -> (status: Int32?, job: CLIJob) {
        try await box.run(["shims", "install"], launcher: [copy.path], useBinary: false, env: ["XCSLOT_SHIMS_DIR": dir.path])
    }

    func record(_ tool: String) -> URL { box.dir.appending(path: "record-\(tool)") }

    func recorded(_ tool: String) -> [String]? {
        (try? String(contentsOf: record(tool), encoding: .utf8)).map { $0.split(separator: "\n", omittingEmptySubsequences: false).dropLast().map(String.init) }
    }

    func path(_ directories: [String]) -> String { (directories + ["/usr/bin", "/bin"]).joined(separator: ":") }

    /// Runs the generated shim script for `tool` directly.
    func runShim(
        _ tool: String, _ args: [String], path: String? = nil, env: [String: String] = [:]
    ) async throws -> (status: Int32?, job: CLIJob) {
        var environment = env
        environment["PATH"] = path ?? self.path([shims.path, fakes.path])
        return try await box.run([shims.appending(path: tool).path] + args, useBinary: false, env: environment)
    }
}

/// `xcslot shim` and `xcslot shims …` end to end, including the generated shim scripts under `/bin/sh`.
@Suite(.serialized, .timeLimit(.minutes(1)))
struct ShimCLITests {
    /// A queued run alone gets every core as its `-j`/`-jobs` (#682); a nested shim inherits it.
    static let cores = ProcessInfo.processInfo.activeProcessorCount

    @Test func shimmedSwiftBuildGetsATicketAndExactArgv() async throws {
        let fixture = try await ShimFixture(box: CLISandbox())
        let (status, _) = try await fixture.runShim("swift", ["build", "--arg with space", "it's"])
        #expect(status == 0)
        #expect(fixture.recorded("swift") == ["TICKET=xcode:1", "COUNT=1", "ARG=build", "ARG=-j", "ARG=\(Self.cores)", "ARG=--arg with space", "ARG=it's"])
        #expect(fixture.box.tickets().isEmpty, "ticket released")
    }

    /// #1006: a shimmed run is labelled from its command, takes that label's history weight (1 until there is one) and,
    /// admitted alone, records a run the next suggestion can sample.
    @Test func shimmedRunPicksUpAHistorySuggestion() async throws {
        let box = try CLISandbox(budget: 3)
        let fixture = try await ShimFixture(box: box)
        // A warm scratch folder: the seeded records are warm.
        try Data().write(to: box.makeDir(".build").appending(path: "build.db"))
        #expect(try await fixture.runShim("swift", ["build"]).status == 0)
        let first = try #require(box.store.history.records().first)
        #expect(first.label == "swift build" && first.weight == 1)
        #expect(first.usedAtAdmission == 0 && first.cpuSeconds != nil && first.cold == false)

        let cores = ProcessInfo.processInfo.activeProcessorCount
        for seq in UInt64(100)..<105 {
            let end = Date()
            try box.store.history.append(RunRecord(
                pool: "xcode", seq: seq, pid: 1, label: first.label, command: "c", project: first.project, worktree: first.worktree,
                weight: 1, budget: 3, usedAtAdmission: 0, jobs: cores, cores: cores, enqueuedAt: end.addingTimeInterval(-60),
                admittedAt: end.addingTimeInterval(-60), endedAt: end, exit: 0, cpuSeconds: 60 * Double(cores * 2) / 3,
                peakMemoryBytes: nil
            ))
        }
        #expect(try await fixture.runShim("swift", ["build", "--configuration", "debug"]).status == 0)
        let last = try #require(box.store.history.records().last)
        #expect(last.label == "swift build" && last.weight == 2)
    }

    @Test func swiftPackageResolvePassesThroughWithoutTicket() async throws {
        let fixture = try await ShimFixture(box: CLISandbox())
        #expect(try await fixture.runShim("swift", ["package", "resolve"]).status == 0)
        #expect(fixture.recorded("swift") == ["TICKET=", "COUNT=0", "ARG=package", "ARG=resolve"])
    }

    @Test func xcodebuildShowBuildSettingsPassesThrough() async throws {
        let fixture = try await ShimFixture(box: CLISandbox())
        #expect(try await fixture.runShim("xcodebuild", ["-showBuildSettings", "-scheme", "X"]).status == 0)
        #expect(fixture.recorded("xcodebuild") == ["TICKET=", "COUNT=0", "ARG=-showBuildSettings", "ARG=-scheme", "ARG=X"])
    }

    @Test func xcodebuildBuildIsQueued() async throws {
        let fixture = try await ShimFixture(box: CLISandbox())
        #expect(try await fixture.runShim("xcodebuild", ["-scheme", "X", "build"]).status == 0)
        #expect(fixture.recorded("xcodebuild") == ["TICKET=xcode:1", "COUNT=1", "ARG=-scheme", "ARG=X", "ARG=build", "ARG=-jobs", "ARG=\(Self.cores)"])
    }

    @Test func shimInsideAnOuterRunPassesThroughWithoutASecondTicket() async throws {
        let fixture = try await ShimFixture(box: CLISandbox())
        let shim = fixture.shims.appending(path: "swift").path
        let (status, _) = try await fixture.box.run(["run", "--", shim, "build"], env: ["PATH": fixture.path([fixture.shims.path, fixture.fakes.path])])
        #expect(status == 0)
        #expect(fixture.recorded("swift") == ["TICKET=xcode:1", "COUNT=1", "ARG=build", "ARG=-j", "ARG=\(Self.cores)"])
    }

    @Test func shimRunsUnqueuedInsteadOfRefusingOnLockOrder() async throws {
        let fixture = try await ShimFixture(box: CLISandbox())
        let shim = fixture.shims.appending(path: "swift").path
        let (status, job) = try await fixture.box.run(
            ["run", "--pool", "zzz", "--", shim, "build"], env: ["PATH": fixture.path([fixture.shims.path, fixture.fakes.path])]
        )
        #expect(status == 0)
        #expect(job.stderr.contains("running swift unqueued"))
        let recorded = try #require(fixture.recorded("swift"))
        #expect(recorded.first == "TICKET=zzz:1")
        #expect(recorded.contains("ARG=build"))
        #expect(fixture.box.tickets().isEmpty)
    }

    @Test func disableRunsWithoutATicket() async throws {
        let fixture = try await ShimFixture(box: CLISandbox())
        #expect(try await fixture.runShim("swift", ["build"], env: ["XCSLOT_DISABLE": "1"]).status == 0)
        #expect(fixture.recorded("swift") == ["TICKET=", "COUNT=0", "ARG=build"])
    }

    @Test func exitStatusIsPropagated() async throws {
        let fixture = try await ShimFixture(box: CLISandbox())
        #expect(try await fixture.runShim("swift", ["build"], env: ["FAKE_EXIT": "7"]).status == 7)
        #expect(try await fixture.runShim("swift", ["package", "resolve"], env: ["FAKE_EXIT": "9"]).status == 9)
    }

    @Test func scriptFallbackRunsTheRealToolWhenXcslotIsGone() async throws {
        let fixture = try await ShimFixture(box: CLISandbox())
        try FileManager.default.removeItem(at: fixture.xcslotCopy)
        // An empty PATH entry (= ".") in the middle must not break the loop or word splitting.
        let path = fixture.path([fixture.shims.path, "", fixture.fakes.path])
        let (status, _) = try await fixture.runShim("swift", ["build", "--arg with space", "it's", "*"], path: path)
        #expect(status == 0)
        #expect(fixture.recorded("swift") == ["TICKET=", "COUNT=0", "ARG=build", "ARG=--arg with space", "ARG=it's", "ARG=*"])
        #expect(try await fixture.runShim("xcodebuild", ["-version"], path: path).status == 0)
        #expect(fixture.recorded("xcodebuild") == ["TICKET=", "COUNT=0", "ARG=-version"])
    }

    @Test func scriptFallbackWithoutRealToolOrCoreutilsIs127() async throws {
        let fixture = try await ShimFixture(box: CLISandbox())
        try FileManager.default.removeItem(at: fixture.xcslotCopy)
        // PATH = only the shims dir (no /usr/bin): must neither loop on itself nor hang.
        let (status, job) = try await fixture.runShim("swift", ["build"], path: fixture.shims.path)
        #expect(status == 127)
        #expect(job.stderr.contains("swift: not found (xcslot shim)"))
        #expect(try await fixture.runShim("swift", ["build"], path: "").status == 127)
    }

    @Test func cliShimWithOnlySandboxDirsOnPathIs127() async throws {
        let fixture = try await ShimFixture(box: CLISandbox())
        let (status, job) = try await fixture.box.run(
            ["shim", "swift", "--", "build"], env: ["PATH": "\(fixture.shims.path):\(fixture.box.dir.path)"]
        )
        #expect(status == 127)
        #expect(job.stderr.contains("xcslot: swift not found on PATH (outside xcslot shims)"))
    }

    @Test func twoShimDirectoriesDoNotLoop() async throws {
        let fixture = try await ShimFixture(box: CLISandbox())
        let other = try fixture.box.makeDir("shims-other")
        #expect(try await ShimFixture.install(copy: fixture.xcslotCopy, box: fixture.box, into: other).status == 0)
        let path = fixture.path([fixture.shims.path, other.path, fixture.fakes.path])
        let (status, _) = try await fixture.runShim("swift", ["build"], path: path)
        #expect(status == 0)
        #expect(fixture.recorded("swift") == ["TICKET=xcode:1", "COUNT=1", "ARG=build", "ARG=-j", "ARG=\(Self.cores)"])
        // Same with xcslot gone: the script fallback skips both shims.
        try FileManager.default.removeItem(at: fixture.xcslotCopy)
        #expect(try await fixture.runShim("swift", ["test"], path: path).status == 0)
        #expect(fixture.recorded("swift") == ["TICKET=", "COUNT=0", "ARG=test"])
    }

    @Test func realToolMissingIs127() async throws {
        let box = try CLISandbox()
        let empty = try box.makeDir("empty")
        let (status, job) = try await box.run(["shim", "swift", "--", "build"], env: ["PATH": empty.path])
        #expect(status == 127)
        #expect(job.stderr.contains("xcslot: swift not found on PATH (outside xcslot shims)"))
        #expect(box.tickets().isEmpty)
    }

    @Test func shimsInstallWritesMarkedExecutablesAndIsIdempotent() async throws {
        let box = try CLISandbox()
        let dir = box.dir.appending(path: "user-shims")
        let env = ["XCSLOT_SHIMS_DIR": dir.path]
        let first = try await box.run(["shims", "install"], env: env)
        #expect(first.status == 0)
        #expect(first.job.stdout.contains("wrote \(dir.appending(path: "swift").path)"))
        #expect(first.job.stdout.contains("wrote \(dir.appending(path: "xcodebuild").path)"))
        #expect(first.job.stdout.contains("  export PATH=\"\(dir.path):$PATH\""))
        #expect(first.job.stdout.contains("~/.zshenv") && first.job.stdout.contains("~/.zprofile"))
        #expect(first.job.stdout.hasSuffix("Percolator agents get their own shims without this.\n"))
        for tool in ["swift", "xcodebuild"] {
            let file = dir.appending(path: tool)
            let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
            #expect((attributes[.posixPermissions] as? Int) == 0o755)
            let text = try String(contentsOf: file, encoding: .utf8)
            #expect(text.split(separator: "\n", omittingEmptySubsequences: false)[1].hasPrefix(ShimScript.marker))
        }
        let second = try await box.run(["shims", "install"], env: env)
        #expect(second.status == 0)
        #expect(second.job.stdout.contains("unchanged \(dir.appending(path: "swift").path)"))
        #expect(!second.job.stdout.contains("wrote "))
    }

    @Test func shimsInstallWarnsForABuildDirectoryBinary() async throws {
        let box = try CLISandbox()
        let buildDir = try box.makeDir(".build/debug")
        let copy = buildDir.appending(path: "xcslot")
        try FileManager.default.copyItem(atPath: box.binary, toPath: copy.path)
        let (status, job) = try await box.run(
            ["shims", "install"], launcher: [copy.path], useBinary: false,
            env: ["XCSLOT_SHIMS_DIR": box.dir.appending(path: "s").path]
        )
        #expect(status == 0)
        #expect(job.stderr.contains("build directory"))
    }

    @Test func shimsInstallRefusesAForeignFile() async throws {
        let box = try CLISandbox()
        let dir = try box.makeDir("user-shims")
        let foreign = dir.appending(path: "swift")
        try "#!/bin/sh\necho mine\n".write(to: foreign, atomically: true, encoding: .utf8)
        let (status, job) = try await box.run(["shims", "install"], env: ["XCSLOT_SHIMS_DIR": dir.path])
        #expect(status == 1)
        #expect(job.stderr.contains("xcslot: \(foreign.path) exists and is not an xcslot shim; not touching it"))
        #expect(try String(contentsOf: foreign, encoding: .utf8) == "#!/bin/sh\necho mine\n")
        #expect(!FileManager.default.fileExists(atPath: dir.appending(path: "xcodebuild").path))
    }

    @Test func shimsUninstallRemovesOursAndLeavesForeignFiles() async throws {
        let box = try CLISandbox()
        let dir = box.dir.appending(path: "user-shims")
        let env = ["XCSLOT_SHIMS_DIR": dir.path]
        #expect(try await box.run(["shims", "install"], env: env).status == 0)
        let foreign = dir.appending(path: "keep-me")
        try "x".write(to: foreign, atomically: true, encoding: .utf8)
        let (status, job) = try await box.run(["shims", "uninstall"], env: env)
        #expect(status == 0)
        #expect(job.stdout.contains("removed \(dir.appending(path: "swift").path)"))
        #expect(job.stdout.contains("removed \(dir.appending(path: "xcodebuild").path)"))
        #expect(FileManager.default.fileExists(atPath: foreign.path))
        #expect(!FileManager.default.fileExists(atPath: dir.appending(path: "swift").path))
        let again = try await box.run(["shims", "uninstall"], env: env)
        #expect(again.status == 0)
        #expect(again.job.stdout.contains("removed") == false)
    }

    @Test func shimsUninstallWithNothingInstalled() async throws {
        let box = try CLISandbox()
        let dir = box.dir.appending(path: "nowhere")
        let (status, job) = try await box.run(["shims", "uninstall"], env: ["XCSLOT_SHIMS_DIR": dir.path])
        #expect(status == 0)
        #expect(job.stdout == "no shims in \(dir.path)\n")
    }

    @Test func shimsPathHonoursTheOverrideAndHome() async throws {
        let box = try CLISandbox()
        let override = try await box.run(["shims", "path"], env: ["XCSLOT_SHIMS_DIR": "/tmp/xcslot-x"])
        #expect(override.job.stdout == "/tmp/xcslot-x\n")
        let home = try await box.run(["shims", "path"], env: ["HOME": "/tmp/xcslot-home"])
        #expect(home.job.stdout == "/tmp/xcslot-home/.local/share/xcslot/shims\n")
    }
}
