import Darwin
import Foundation
import Slots
import SlotsClient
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
        for tool in ["swift", "xcodebuild", "xcrun"] {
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

    func replaceXcslot(with binary: String) throws {
        try FileManager.default.removeItem(at: xcslotCopy)
        try FileManager.default.createSymbolicLink(atPath: xcslotCopy.path, withDestinationPath: binary)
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

    @Test(arguments: [["xcodebuild", "-scheme", "X", "build"], ["--sdk", "macosx", "-r", "swift", "build"]])
    func heavyXcrunRunIsQueuedWhole(arguments: [String]) async throws {
        let fixture = try await ShimFixture(box: CLISandbox())
        #expect(try await fixture.runShim("xcrun", arguments).status == 0)
        let recorded = try #require(fixture.recorded("xcrun"))
        #expect(recorded.prefix(2) == ["TICKET=xcode:1", "COUNT=1"])
        // The whole xcrun command, plus the wrapped tool's jobs flag.
        var expected = arguments
        if arguments.contains("swift") {
            expected.insert(contentsOf: ["-j", "\(Self.cores)"], at: expected.count)
        } else {
            expected += ["-jobs", "\(Self.cores)"]
        }
        #expect(recorded.dropFirst(2) == ArraySlice(expected.map { "ARG=\($0)" }))
        #expect(fixture.box.tickets().isEmpty, "ticket released")
    }

    /// Anything that isn't a build never starts `xcslot` (here: a copy that only records that it ran).
    @Test(arguments: [
        ["simctl", "list"], ["--find", "swift"], ["-f", "xcodebuild"], ["--sdk", "macosx", "--show-sdk-path"],
        ["--sdk", "swift", "clang"], ["simctl", "spawn", "X", "swift", "build"], ["--version"],
    ])
    func otherXcrunUsesNeverStartXcslot(arguments: [String]) async throws {
        let fixture = try await ShimFixture(box: CLISandbox())
        // `true` accepts anything: had the script started it, the status would be 0 and nothing recorded.
        try fixture.replaceXcslot(with: "/usr/bin/true")
        #expect(try await fixture.runShim("xcrun", arguments, env: ["FAKE_EXIT": "3"]).status == 3)
        #expect(fixture.recorded("xcrun") == ["TICKET=", "COUNT=0"] + arguments.map { "ARG=\($0)" })
        #expect(fixture.box.tickets().isEmpty)
    }

    /// #1020: the script hands a `simctl … booted` of an isolated checkout to `xcslot`, whose rewrite reaches the real tool.
    @Test func simctlBootedIsRewrittenThroughTheScript() async throws {
        let fixture = try await ShimFixture(box: CLISandbox())
        let sim = try SimEnsureCLITests.Fixture(devices: #"{"rt-27":[{"name":"p","udid":"U-ON","state":"Booted"}]}"#)
        try fixture.box.store.sims.register(udid: "U-ON", worktree: sim.worktree.path, name: "p")
        let (status, job) = try await fixture.runShim("xcrun", ["--sdk", "iphonesimulator", "simctl", "io", "booted", "screenshot", "a b.png"], env: [
            "XCSLOT_CHECKOUT": sim.worktree.path, "XCSLOT_XCRUN": SimEnsureCLITests.fakeXcrun, "FAKE_SIM_DIR": sim.sims.path,
        ])
        #expect(status == 0)
        #expect(job.stderr == "xcslot: booted -> U-ON (p)\n")
        #expect(fixture.recorded("xcrun") == ["TICKET=", "COUNT=0"]
            + ["--sdk", "iphonesimulator", "simctl", "io", "U-ON", "screenshot", "a b.png"].map { "ARG=\($0)" })
    }

    /// `simctl` calls with nothing to rewrite never start `xcslot`.
    @Test(arguments: [
        (["simctl", "list", "devices", "booted"], [String: String]()),
        (["simctl", "boot", "U-1"], [:]),
        (["simctl"], [:]),
        (["simctl", "boot", "booted"], ["XCSLOT_CHECKOUT": ""]),
        (["simctl", "boot", "booted"], ["XCSLOT_SIM_ISOLATION": "0"]),
        (["simctl", "boot", "booted"], ["XCSLOT_DISABLE": "1"]),
    ])
    func otherSimctlUsesNeverStartXcslot(arguments: [String], env: [String: String]) async throws {
        let fixture = try await ShimFixture(box: CLISandbox())
        try fixture.replaceXcslot(with: "/usr/bin/true")
        let environment = ["XCSLOT_CHECKOUT": fixture.box.dir.path, "FAKE_EXIT": "3"].merging(env) { $1 }
        #expect(try await fixture.runShim("xcrun", arguments, env: environment).status == 3)
        #expect(fixture.recorded("xcrun") == ["TICKET=", "COUNT=0"] + arguments.map { "ARG=\($0)" })
    }

    /// The script's subcommand list is `SimctlBooted`'s: each one reaches `xcslot`.
    @Test(arguments: SimctlBooted.deviceSubcommands)
    func everyDeviceSubcommandReachesXcslot(subcommand: String) async throws {
        let fixture = try await ShimFixture(box: CLISandbox())
        try fixture.replaceXcslot(with: "/usr/bin/true")
        let environment = ["XCSLOT_CHECKOUT": fixture.box.dir.path, "FAKE_EXIT": "3"]
        #expect(try await fixture.runShim("xcrun", ["simctl", subcommand, "booted"], env: environment).status == 0)
        #expect(fixture.recorded("xcrun") == nil)
    }

    @Test func cheapXcrunBuildToolUsePassesThrough() async throws {
        let fixture = try await ShimFixture(box: CLISandbox())
        #expect(try await fixture.runShim("xcrun", ["xcodebuild", "-version"]).status == 0)
        #expect(fixture.recorded("xcrun") == ["TICKET=", "COUNT=0", "ARG=xcodebuild", "ARG=-version"])
    }

    @Test func xcrunInsideAnOuterRunTakesNoSecondTicket() async throws {
        let fixture = try await ShimFixture(box: CLISandbox())
        let shim = fixture.shims.appending(path: "xcrun").path
        let (status, _) = try await fixture.box.run(
            ["run", "--", shim, "swift", "build"], env: ["PATH": fixture.path([fixture.shims.path, fixture.fakes.path])]
        )
        #expect(status == 0)
        let recorded = try #require(fixture.recorded("xcrun"))
        #expect(recorded.prefix(2) == ["TICKET=xcode:1", "COUNT=1"])
    }

    @Test func xcrunFallbackSkipsShimsWhenXcslotIsGone() async throws {
        let fixture = try await ShimFixture(box: CLISandbox())
        let other = try fixture.box.makeDir("shims-other")
        #expect(try await ShimFixture.install(copy: fixture.xcslotCopy, box: fixture.box, into: other).status == 0)
        try FileManager.default.removeItem(at: fixture.xcslotCopy)
        let path = fixture.path([fixture.shims.path, "", other.path, fixture.fakes.path])
        #expect(try await fixture.runShim("xcrun", ["swift", "build", "it's", "a b", "*"], path: path).status == 0)
        #expect(fixture.recorded("xcrun") == ["TICKET=", "COUNT=0", "ARG=swift", "ARG=build", "ARG=it's", "ARG=a b", "ARG=*"])
    }

    /// An older `xcslot` installed over ours rejects the `xcrun` tool: the build runs, unqueued.
    @Test func xcrunShimRunsTheBuildWhenXcslotIsTooOld() async throws {
        let fixture = try await ShimFixture(box: CLISandbox())
        // `false` rejects the probe, as an older binary does.
        try fixture.replaceXcslot(with: "/usr/bin/false")
        #expect(try await fixture.runShim("xcrun", ["swift", "build"]).status == 0)
        #expect(fixture.recorded("xcrun") == ["TICKET=", "COUNT=0", "ARG=swift", "ARG=build"])
    }

    /// The script's own variables never overwrite the caller's exported ones.
    @Test func xcrunShimLeavesTheEnvironmentAlone() async throws {
        let fixture = try await ShimFixture(box: CLISandbox())
        let names = ["tool", "skip", "argument", "dir", "candidate", "xcslot"]
        let (status, job) = try await fixture.runShim(
            "xcrun", ["--run", "env"], path: fixture.path([fixture.shims.path]), env: Dictionary(uniqueKeysWithValues: names.map { ($0, "mine-\($0)") })
        )
        #expect(status == 0)
        let lines = Set(job.stdout.split(separator: "\n").map(String.init))
        for name in names { #expect(lines.contains("\(name)=mine-\(name)")) }
    }

    @Test func shimSupportsNamesTheKnownTools() async throws {
        let box = try CLISandbox()
        #expect(try await box.run(["shim-supports", "xcrun"]).status == 0)
        #expect(try await box.run(["shim-supports", "make"]).status == 64)
    }

    @Test func xcrunShimWithoutXcrunOnPathRunsTheSystemOne() async throws {
        let fixture = try await ShimFixture(box: CLISandbox())
        // PATH = only the shims dir: the real /usr/bin/xcrun, never a loop.
        let (status, job) = try await fixture.runShim("xcrun", ["--version"], path: fixture.shims.path)
        #expect(status == 0)
        #expect(job.stdout.hasPrefix("xcrun version"))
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
        for tool in ["swift", "xcodebuild", "xcrun"] {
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

    private func document<D: Decodable & Sendable & Equatable>(
        _ box: CLISandbox, _ arguments: [String], kind: String, as: D.Type = D.self, env: [String: String] = [:]
    ) async throws -> (Int32?, SlotsQueueReply<D>) {
        let (status, job) = try await box.run(["shims"] + arguments + ["--json", "--api", "1"], env: env)
        #expect(!job.stdout.contains("export PATH"), "one document, nothing else")
        return (status, SlotsQueueReply<D>.decode(Data(job.stdout.utf8), kind: kind))
    }

    @Test func shimsJSONInstallsIntoTheNamedDirectoryAndSaysWhatChanged() async throws {
        let box = try CLISandbox()
        let dir = box.dir.appending(path: "named shims")
        let user = box.dir.appending(path: "user-shims")
        let env = ["XCSLOT_SHIMS_DIR": user.path]
        for expected in ["written", "unchanged"] {
            let (status, reply): (Int32?, SlotsQueueReply<SlotsShims>) = try await document(
                box, ["install", dir.path], kind: SlotsShims.kind, env: env)
            guard case .value(let shims) = reply else { Issue.record("expected shims: \(reply)"); return }
            #expect(status == 0 && shims.directory == dir.path)
            #expect(shims.shims.map(\.tool) == ["xcodebuild", "swift", "xcrun", "xcslot"])
            #expect(shims.shims.map(\.path) == ["xcodebuild", "swift", "xcrun", "xcslot"].map { dir.appending(path: $0).path })
            #expect(shims.shims.allSatisfy { $0.change == expected })
        }
        #expect(!FileManager.default.fileExists(atPath: user.path), "a named directory leaves the user's alone")
        // The shims exec this binary, symlinks resolved.
        let link = box.dir.appending(path: "link-xcslot")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: box.binary)
        let (status, _) = try await box.run(["shims", "install", dir.path, "--json"], launcher: [link.path], useBinary: false)
        #expect(status == 0)
        let real = try #require(realpath(box.binary, nil))
        defer { free(real) }
        #expect(try String(contentsOf: dir.appending(path: "swift"), encoding: .utf8)
            == ShimScript.render(tool: .swift, xcslot: String(cString: real), defaults: ["XCSLOT_HOME": box.home.path]))
    }

    /// #1011: the installer's store (a daemon's home) is every script's default; the installed `xcslot` runs this
    /// binary on that store when the caller names none.
    @Test func theInstallersStoreIsTheShimsDefault() async throws {
        let box = try CLISandbox()
        let dir = box.dir.appending(path: "shims-store")
        let (status, _) = try await box.run(["shims", "install", dir.path, "--json"], env: ["XCSLOT_SIM_PREFIX": "ptr-"])
        #expect(status == 0)
        for name in ["xcodebuild", "swift", "xcrun", "xcslot"] {
            let text = try String(contentsOf: dir.appending(path: name), encoding: .utf8)
            #expect(text.contains("XCSLOT_HOME='\(box.home.path)'") && text.contains("XCSLOT_SIM_PREFIX='ptr-'"), "\(name): \(text)")
        }
        let process = Process()
        process.executableURL = dir.appending(path: "xcslot")
        process.arguments = ["budget", "tests", "7", "--json"]
        // No XCSLOT_HOME: the baked default must name the store. The coverage profile path passes through (#468).
        var environment = ["PATH": "/usr/bin:/bin", "HOME": box.dir.path]
        environment["LLVM_PROFILE_FILE"] = ProcessInfo.processInfo.environment["LLVM_PROFILE_FILE"]
        process.environment = environment
        process.currentDirectoryURL = box.dir
        process.standardOutput = FileHandle.nullDevice
        let (exited, continuation) = AsyncStream<Never>.makeStream()
        process.terminationHandler = { _ in continuation.finish() }
        try process.run()
        for await _ in exited {}
        #expect(process.terminationStatus == 0)
        let config = try String(contentsOf: box.home.appending(path: "v1/config.json"), encoding: .utf8)
        #expect(config.contains("\"tests\""), "\(config)")
    }

    @Test func shimsJSONRefusesAForeignFileWithoutTouchingIt() async throws {
        let box = try CLISandbox()
        let dir = try box.makeDir("shims-foreign")
        let foreign = dir.appending(path: "swift")
        try "mine".write(to: foreign, atomically: true, encoding: .utf8)
        let (status, reply): (Int32?, SlotsQueueReply<SlotsShims>) = try await document(box, ["install", dir.path], kind: SlotsShims.kind)
        guard case .error(let error) = reply else { Issue.record("expected an error: \(reply)"); return }
        #expect(status == 1 && error.code == .foreignFile && error.message.contains(foreign.path))
        #expect(try String(contentsOf: foreign, encoding: .utf8) == "mine")
        #expect(!FileManager.default.fileExists(atPath: dir.appending(path: "xcodebuild").path))
    }

    @Test func shimsJSONInstallFailureIsAnErrorDocument() async throws {
        let box = try CLISandbox()
        let file = box.dir.appending(path: "a-file")
        try "x".write(to: file, atomically: true, encoding: .utf8)
        let (status, reply): (Int32?, SlotsQueueReply<SlotsShims>) = try await document(
            box, ["install", file.appending(path: "shims").path], kind: SlotsShims.kind)
        guard case .error(let error) = reply else { Issue.record("expected an error: \(reply)"); return }
        #expect(status == 1 && error.code == .failed)
    }

    @Test func shimsJSONStatusAndUninstall() async throws {
        let box = try CLISandbox()
        let dir = box.dir.appending(path: "shims-s")
        let env = ["XCSLOT_SHIMS_DIR": dir.path]
        func installed() async throws -> Bool? {
            let (_, reply): (Int32?, SlotsQueueReply<SlotsShimsStatus>) = try await document(box, ["status"], kind: SlotsShimsStatus.kind, env: env)
            guard case .value(let status) = reply else { return nil }
            #expect(status.directory == dir.path)
            return status.installed
        }
        #expect(try await installed() == false)
        #expect(try await box.run(["shims", "install"], env: env).status == 0)
        #expect(try await installed() == true)
        let foreign = dir.appending(path: "keep-me")
        try "x".write(to: foreign, atomically: true, encoding: .utf8)
        for count in [4, 0] {
            let (status, reply): (Int32?, SlotsQueueReply<SlotsShimsRemoved>) = try await document(
                box, ["uninstall", dir.path], kind: SlotsShimsRemoved.kind)
            guard case .value(let removed) = reply else { Issue.record("expected removed: \(reply)"); return }
            #expect(status == 0 && removed.directory == dir.path && removed.removed.count == count)
        }
        #expect(FileManager.default.fileExists(atPath: foreign.path))
        #expect(try await installed() == false)
    }

    @Test func shimsJSONUninstallFailureIsAnErrorDocument() async throws {
        let box = try CLISandbox()
        let dir = box.dir.appending(path: "shims-locked")
        #expect(try await box.run(["shims", "install", dir.path]).status == 0)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: dir.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path) }
        let (status, reply): (Int32?, SlotsQueueReply<SlotsShimsRemoved>) = try await document(
            box, ["uninstall", dir.path], kind: SlotsShimsRemoved.kind)
        guard case .error(let error) = reply else { Issue.record("expected an error: \(reply)"); return }
        #expect(status == 1 && error.code == .failed && error.message.contains(dir.path))
    }

    @Test func shimsTextStatusAndUnsupportedVersion() async throws {
        let box = try CLISandbox()
        let dir = box.dir.appending(path: "shims-t")
        let env = ["XCSLOT_SHIMS_DIR": dir.path]
        #expect(try await box.run(["shims", "status"], env: env).job.stdout == "not installed in \(dir.path)\n")
        #expect(try await box.run(["shims", "install"], env: env).status == 0)
        #expect(try await box.run(["shims", "status"], env: env).job.stdout == "installed in \(dir.path)\n")
        let refused = try await box.run(["shims", "uninstall", "--json", "--api", "2"], env: env)
        #expect(refused.status == 64 && refused.job.stdout.isEmpty)
        #expect(FileManager.default.fileExists(atPath: dir.appending(path: "swift").path))
    }

    @Test func shimsPathHonoursTheOverrideAndHome() async throws {
        let box = try CLISandbox()
        let override = try await box.run(["shims", "path"], env: ["XCSLOT_SHIMS_DIR": "/tmp/xcslot-x"])
        #expect(override.job.stdout == "/tmp/xcslot-x\n")
        let home = try await box.run(["shims", "path"], env: ["HOME": "/tmp/xcslot-home"])
        #expect(home.job.stdout == "/tmp/xcslot-home/.local/share/xcslot/shims\n")
    }
}
